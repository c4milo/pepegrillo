//! Tests for `driver.zig`: the walk, the arguments, the parse pseudo-rule and the exit status,
//! driven through two probe rules so no generic rule's verdicts are pinned here.

const std = @import("std");
const Ast = std.zig.Ast;
const Io = std.Io;
const testing = std.testing;
const driver = @import("driver.zig");
const paths = @import("paths.zig");
const report = @import("report.zig");

/// Reports every parsed `.zig` file once, at its first line.
const ZigProbe = struct {
    pub const name = "zig-probe";
    pub fn check(context: *report.Context, file: *const report.File) !void {
        if (file.tree == null) return;
        try context.findings.add(file.path, 1, 1, name, "parsed", .{});
    }
};

/// Reports every `.md` file once, at its first line.
const MarkdownProbe = struct {
    pub const name = "markdown-probe";
    pub fn check(context: *report.Context, file: *const report.File) !void {
        if (!paths.has_extension(file.path, ".md")) return;
        try context.findings.add(file.path, 1, 1, name, "read", .{});
    }
};

const Linter = driver.Linter(.{ ZigProbe, MarkdownProbe });

fn new_linter(arena: std.mem.Allocator) Linter {
    return .{ .context = .{ .arena = arena, .io = testing.io, .findings = .{ .arena = arena } } };
}

test "parse_arguments reads --rule and paths, and defaults to every rule" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = [_][]const u8{ "--rule", "markdown-probe", "src", "docs" };
    const options = try Linter.parse_arguments(arena, &arguments);
    try testing.expect(options.enabled[Linter.rule_index_of("markdown-probe").?]);
    try testing.expect(!options.enabled[Linter.rule_index_of("zig-probe").?]);
    try testing.expectEqual(2, options.paths.len);
    try testing.expectEqualStrings("docs", options.paths[1]);

    const defaults = try Linter.parse_arguments(arena, &.{"src"});
    for (defaults.enabled) |enabled| try testing.expect(enabled);
}

test "parse_arguments reads each --skip-directory, and refuses a name that is no basename" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const parse = Linter.parse_arguments;
    const options = try parse(arena, &.{ "--skip-directory", "zig-pkg", "src", "--skip-directory", "vendor" });
    try testing.expectEqual(2, options.skipped.len);
    try testing.expectEqualStrings("zig-pkg", options.skipped[0]);
    try testing.expectEqualStrings("vendor", options.skipped[1]);
    try testing.expectEqual(1, options.paths.len);
    try testing.expectEqual(0, (try parse(arena, &.{"src"})).skipped.len);
    try testing.expectError(error.MissingValue, parse(arena, &.{ "src", "--skip-directory" }));
    try testing.expectError(error.BadValue, parse(arena, &.{ "--skip-directory", "a/zig-pkg", "src" }));
    try testing.expectError(error.BadValue, parse(arena, &.{ "--skip-directory", "", "src" }));
}

test "parse_arguments reports usage errors" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const parse = Linter.parse_arguments;
    try testing.expectError(error.NoPaths, parse(arena, &.{ "--rule", "zig-probe" }));
    try testing.expectError(error.MissingValue, parse(arena, &.{ "src", "--rule" }));
    try testing.expectError(error.UnknownRule, parse(arena, &.{ "--rule", "tabs", "src" }));
    try testing.expectError(error.UnknownFlag, parse(arena, &.{ "--max", "src" }));
}

test "rules are looked up by name in the order they were given" {
    try testing.expectEqual(2, Linter.count);
    try testing.expectEqual(0, Linter.rule_index_of("zig-probe").?);
    try testing.expectEqual(1, Linter.rule_index_of("markdown-probe").?);
    try testing.expectEqual(null, Linter.rule_index_of("zig"));
}

test "the exit status is 1 on a finding or a file error and 0 otherwise" {
    try testing.expectEqual(driver.exit_clean, driver.exit_status_of(0, 0));
    try testing.expectEqual(driver.exit_findings, driver.exit_status_of(1, 0));
    try testing.expectEqual(driver.exit_findings, driver.exit_status_of(0, 1));
    try testing.expectEqual(driver.exit_findings, driver.exit_status_of(3, 2));
}

/// Writes the fixture tree the walk test reads: two files to lint, one under a subdirectory, and
/// one under each skipped directory.
fn write_walk_fixture(dir: Io.Dir) !void {
    const io = testing.io;
    const source = "pub fn spin() void {}\n";
    try dir.createDirPath(io, "src/store");
    try dir.writeFile(io, .{ .sub_path = "src/store/store.zig", .data = source });
    try dir.createDirPath(io, "docs");
    try dir.writeFile(io, .{ .sub_path = "docs/design.md", .data = "# Design\n" });
    try dir.createDirPath(io, ".zig-cache/deep");
    try dir.writeFile(io, .{ .sub_path = ".zig-cache/deep/cached.zig", .data = source });
    try dir.createDirPath(io, "zig-out");
    try dir.writeFile(io, .{ .sub_path = "zig-out/built.zig", .data = source });
    try dir.createDirPath(io, ".git/hooks");
    try dir.writeFile(io, .{ .sub_path = ".git/hooks/hook.md", .data = "# Hook\n" });
}

test "the walk visits every regular file, skips build output and .git, and joins the root" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try write_walk_fixture(tmp.dir);

    var linter = new_linter(arena_state.allocator());
    // The reported path is the root joined with the entry's path.
    var root_buffer: [driver.path_len_max]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    try linter.lint_path(root);
    linter.context.findings.sort();

    try testing.expectEqual(2, linter.files_seen);
    try testing.expectEqual(0, linter.file_errors);
    const findings = linter.context.findings.items.items;
    try testing.expectEqual(2, findings.len);
    try testing.expectEqualStrings("markdown-probe", findings[0].rule);
    try testing.expect(std.mem.endsWith(u8, findings[0].path, "/docs/design.md"));
    try testing.expectEqualStrings("zig-probe", findings[1].rule);
    try testing.expect(std.mem.startsWith(u8, findings[1].path, root));
}

test "the walk enters zig-pkg unless the run names it, at any depth" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const source = "pub fn spin() void {}\n";
    try tmp.dir.createDirPath(testing.io, "zig-pkg/rotor");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "zig-pkg/rotor/loop.zig", .data = source });
    try tmp.dir.createDirPath(testing.io, "examples/h11/zig-pkg/stdx");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "examples/h11/zig-pkg/stdx/stdx.zig", .data = source });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "examples/h11/main.zig", .data = source });
    var root_buffer: [driver.path_len_max]u8 = undefined;
    const root = try std.fmt.bufPrint(&root_buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});

    var every = new_linter(arena);
    try every.lint_path(root);
    try testing.expectEqual(3, every.files_seen);

    const options = try Linter.parse_arguments(arena, &.{ "--skip-directory", "zig-pkg", root });
    var skipping: Linter = .init(.{ .arena = arena, .io = testing.io, .findings = .{ .arena = arena } }, &options, "");
    for (options.paths) |path| try skipping.lint_path(path);
    try testing.expectEqual(1, skipping.files_seen);
    try testing.expect(std.mem.endsWith(u8, skipping.context.findings.items.items[0].path, "/examples/h11/main.zig"));
}

test "lint_path on a single file runs the rules, and a missing path is a file error" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "clean.zig", .data = "const one = 1;\n" });
    var path_buffer: [driver.path_len_max]u8 = undefined;
    const path_format = ".zig-cache/tmp/{s}/clean.zig";
    const path = try std.fmt.bufPrint(&path_buffer, path_format, .{tmp.sub_path});

    const arena = arena_state.allocator();
    var linter = new_linter(arena);
    linter.quiet = true;
    const markdown_only = [_][]const u8{ "--rule", "markdown-probe", "x" };
    linter.enabled = (try Linter.parse_arguments(arena, &markdown_only)).enabled;
    try linter.lint_path(path);
    try testing.expectEqual(1, linter.files_seen);
    try testing.expectEqual(driver.exit_clean, linter.exit_status());
    try linter.lint_path(".zig-cache/tmp/no-such-directory/missing.zig");
    try testing.expectEqual(1, linter.file_errors);
    try testing.expectEqual(driver.exit_findings, linter.exit_status());
}

test "a .zig file that does not parse is reported under the parse pseudo-rule" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "broken.zig", .data = "fn broken( {\n" });
    var path_buffer: [driver.path_len_max]u8 = undefined;
    const path_format = ".zig-cache/tmp/{s}/broken.zig";
    const path = try std.fmt.bufPrint(&path_buffer, path_format, .{tmp.sub_path});

    var linter = new_linter(arena_state.allocator());
    try linter.lint_path(path);
    const findings = linter.context.findings.items.items;
    try testing.expectEqual(1, findings.len);
    try testing.expectEqualStrings(driver.parse_rule_name, findings[0].rule);
    try testing.expectEqual(1, findings[0].line);
    try testing.expect(findings[0].message.len != 0);
}

test "--rule limits the dispatch to the named rules" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const source: [:0]const u8 = "const page = 1;\n";
    var tree = try Ast.parse(arena, source, .zig);
    defer tree.deinit(arena);

    var linter = new_linter(arena);
    const file: report.File = .{ .path = "src/store/page.zig", .source = source, .tree = &tree };
    try linter.dispatch(&file);
    try testing.expectEqual(1, linter.context.findings.count());
    const markdown_only = [_][]const u8{ "--rule", "markdown-probe", "src" };
    linter.enabled = (try Linter.parse_arguments(arena, &markdown_only)).enabled;
    try linter.dispatch(&file);
    try testing.expectEqual(1, linter.context.findings.count());
}

test "a file the walk cannot read prints as path: error: [unreadable] reason" {
    var buffer: [128]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try driver.write_file_error(&out, "src/store/page.zig", "FileNotFound");
    try testing.expectEqualStrings(
        "src/store/page.zig: error: [unreadable] FileNotFound\n",
        out.buffered(),
    );
}

test "an absolute or ./ PATH under the working directory reaches the rules relative to it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "src/store");
    const source = "const a = 1;\n";
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "src/store/page.zig", .data = source });

    var linter = new_linter(arena);
    linter.working_directory = paths.canonical_working_directory(arena, testing.io);
    try testing.expect(linter.working_directory.len != 0);
    const relative = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const absolute = try std.fmt.allocPrint(arena, "{s}/{s}", .{ linter.working_directory, relative });
    const dotted = try std.fmt.allocPrint(arena, "./{s}/src/store/page.zig", .{relative});
    try linter.lint_path(absolute);
    try linter.lint_path(dotted);

    const expected = try std.fmt.allocPrint(arena, "{s}/src/store/page.zig", .{relative});
    const findings = linter.context.findings.items.items;
    try testing.expectEqual(2, findings.len);
    for (findings) |finding| try testing.expectEqualStrings(expected, finding.path);
}

test "a file at the size limit is a file error, and no rule reads it" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const large = try arena.alloc(u8, report.file_len_max);
    @memset(large, '#');
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "large.md", .data = large });
    const path = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/large.md", .{tmp.sub_path});

    var linter = new_linter(arena);
    linter.quiet = true;
    try linter.lint_path(path);
    try testing.expectEqual(1, linter.files_seen);
    try testing.expectEqual(1, linter.file_errors);
    try testing.expectEqual(0, linter.context.findings.count());
}

/// A rule that reports nothing, under a name the caller chooses.
fn NamedProbe(comptime rule_name: []const u8) type {
    return struct {
        pub const name = rule_name;
        pub fn check(context: *report.Context, file: *const report.File) !void {
            _ = context;
            _ = file;
        }
    };
}

/// `rules_max` rules, each with a name of 32 bytes. assert_rule_set checks every byte of every
/// name and compares each pair of names at compile time, so this set holds the largest check the
/// driver takes. rotor's 12 rules exceeded the default branch quota.
const FullLinter = driver.Linter(full_rules: {
    var rules: [driver.rules_max]type = undefined;
    for (&rules, 0..) |*rule, index| {
        const letter = [_]u8{'a' + @as(u8, @intCast(index % 26))};
        const second = [_]u8{'a' + @as(u8, @intCast(index / 26))};
        rule.* = NamedProbe("unreleased-acquire-probe-name-" ++ second ++ letter);
    }
    break :full_rules rules;
});

test "a set of rules_max rules with long names compiles" {
    try testing.expect(FullLinter.rule_index_of("unreleased-acquire-probe-name-aa") != null);
    try testing.expect(FullLinter.rule_index_of("unreleased-acquire-probe-name-bf") != null);
}
