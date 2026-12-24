//! dependency-pins: every project of a repository pins one version of a package.
//!
//! A repository can hold more than one Zig project: the root, and each example or tool that has a
//! `build.zig.zon` of its own. When a commit moves a package in the root alone, an example keeps
//! the old version. Zig then builds two copies of the package, and the types of the two differ.
//!
//! Over every manifest in `scope`, the rule reads each dependency that has a hash. When
//! `root_manifest` holds a dependency of the same name with another hash, the rule reports the
//! hash. It says nothing about a package that the root does not name, or that either one names by
//! path. A manifest that does not parse is a finding, and so is a root manifest that the rule
//! cannot read, because no pin was compared.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Node = Ast.Node;
const ast = @import("../ast.zig");
const report = @import("../report.zig");
const Scope = @import("../scope.zig").Scope;

/// The file name that Zig gives a package's manifest.
const manifest_basename = "build.zig.zon";

/// The fields of a manifest that hold a pin: `.dependencies = .{ .name = .{ .hash = "..." } }`.
const dependencies_field = "dependencies";
const hash_field = "hash";

/// The token of a field's name comes before the `=` and the first token of the value.
const name_token_distance = 2;

/// The fields that `Ast.fullStructInit` needs a buffer for.
const inline_fields_max = 2;

pub const Config = struct {
    /// The rule name findings are reported under and `--rule` selects.
    name: []const u8 = "dependency-pins",
    /// The manifests the rule reads.
    scope: Scope = .{ .basenames = &.{manifest_basename} },
    /// The manifest whose pins the others repeat, relative to the working directory.
    root_manifest: []const u8 = manifest_basename,
};

/// The rule for one configuration: a type with the `name` and `check` the driver dispatches to.
pub fn Rule(comptime config: Config) type {
    comptime std.debug.assert(config.name.len != 0);
    comptime std.debug.assert(config.root_manifest.len != 0);
    return struct {
        pub const name = config.name;

        pub fn check(context: *report.Context, file: *const report.File) !void {
            if (!config.scope.applies(file.path)) return;
            if (std.mem.eql(u8, file.path, config.root_manifest)) return;
            try compare(config, context, file, try read_root(config, context, file) orelse return);
        }
    };
}

/// The text of the root manifest, or null after a finding that says why the rule cannot read it.
fn read_root(
    comptime config: Config,
    context: *report.Context,
    file: *const report.File,
) !?[:0]const u8 {
    return context.read_file(config.root_manifest) catch |failure| {
        const format = "cannot read {s} to compare the pins: {s}";
        const arguments = .{ config.root_manifest, @errorName(failure) };
        try add(config.name, context, file, .start, format, arguments);
        return null;
    };
}

/// Reports each pin of `file` that differs from the one of the same package in `root`.
fn compare(
    comptime config: Config,
    context: *report.Context,
    file: *const report.File,
    root: [:0]const u8,
) !void {
    const root_pins = try read_pins(context.arena, root) orelse {
        return add(config.name, context, file, .start, "{s} does not parse", .{config.root_manifest});
    };
    const file_pins = try read_pins(context.arena, file.source) orelse {
        return add(config.name, context, file, .start, "the manifest does not parse", .{});
    };
    for (file_pins) |*pin| {
        const root_hash = hash_of(root_pins, pin.package) orelse continue;
        if (std.mem.eql(u8, root_hash, pin.hash)) continue;
        const format = "{s} is pinned at {s}, and {s} pins {s}";
        const arguments = .{ pin.package, pin.hash, config.root_manifest, root_hash };
        try add(config.name, context, file, pin.location, format, arguments);
    }
}

fn add(
    comptime rule_name: []const u8,
    context: *report.Context,
    file: *const report.File,
    location: Location,
    comptime format: []const u8,
    arguments: anytype,
) !void {
    const line = location.line;
    try context.findings.add(file.path, line, location.column, rule_name, format, arguments);
}

/// Where a finding is, 1-based. `start` is for a finding about the whole file.
const Location = struct {
    line: usize,
    column: usize,

    const start: Location = .{ .line = 1, .column = 1 };
};

/// One dependency with a hash. The texts are as the manifest spells them, the hash without quotes.
const Pin = struct {
    package: []const u8,
    hash: []const u8,
    location: Location,
};

fn hash_of(pins: []const Pin, package: []const u8) ?[]const u8 {
    for (pins) |*pin| {
        if (std.mem.eql(u8, pin.package, package)) return pin.hash;
    }
    return null;
}

/// The pins of a manifest in the order it holds them, or null when it does not parse.
fn read_pins(arena: Allocator, source: [:0]const u8) !?[]const Pin {
    const tree = try Ast.parse(arena, source, .zon);
    if (tree.errors.len != 0) return null;
    var pins: std.ArrayList(Pin) = .empty;
    const manifest = tree.nodeData(.root).node;
    const dependencies = field_value(&tree, manifest, dependencies_field) orelse return pins.items;
    var buffer: [inline_fields_max]Node.Index = undefined;
    const packages = tree.fullStructInit(&buffer, dependencies) orelse return pins.items;
    for (packages.ast.fields) |package| {
        const hash = field_value(&tree, package, hash_field) orelse continue;
        if (tree.nodeTag(hash) != .string_literal) continue;
        const location = ast.node_location(&tree, hash);
        const token = tree.nodeMainToken(hash);
        try pins.append(arena, .{
            .package = field_name(&tree, package),
            .hash = std.mem.trim(u8, tree.tokenSlice(token), "\""),
            .location = .{ .line = location.line, .column = location.column },
        });
    }
    return pins.items;
}

/// The value of the field `wanted` of a `.{ ... }`, or null when `node` is no such value or has no
/// such field.
fn field_value(tree: *const Ast, node: Node.Index, wanted: []const u8) ?Node.Index {
    var buffer: [inline_fields_max]Node.Index = undefined;
    const structure = tree.fullStructInit(&buffer, node) orelse return null;
    for (structure.ast.fields) |value| {
        if (std.mem.eql(u8, field_name(tree, value), wanted)) return value;
    }
    return null;
}

/// The name of the field that holds `value`.
fn field_name(tree: *const Ast, value: Node.Index) []const u8 {
    return tree.tokenSlice(tree.firstToken(value) - name_token_distance);
}

// Tests.

const testing = std.testing;
const harness = @import("../harness.zig");

const root_source: [:0]const u8 =
    \\.{
    \\    .name = .store,
    \\    .dependencies = .{
    \\        .codec = .{ .url = "git+https://example.com/codec#2", .hash = "codec-2" },
    \\        .@"page-cache" = .{ .url = "git+https://example.com/cache#1", .hash = "cache-1" },
    \\        .local = .{ .path = "local" },
    \\    },
    \\}
;

/// Runs the rule over `source` at `path`, in a repository whose root manifest is `root`.
fn expect_findings(
    root: [:0]const u8,
    source: [:0]const u8,
    expected: []const []const u8,
    location: Location,
) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var context: report.Context = .{
        .arena = arena,
        .io = testing.io,
        .findings = .{ .arena = arena },
    };
    const file: report.File = .{ .path = "examples/page/build.zig.zon", .source = source, .tree = null };
    try compare(.{}, &context, &file, root);
    try harness.expect_messages(context.findings.items.items, expected);
    for (context.findings.items.items) |finding| {
        try testing.expectEqual(location.line, finding.line);
        try testing.expectEqual(location.column, finding.column);
    }
}

test "dependency-pins reports a hash that differs from the root's, at the hash" {
    try expect_findings(root_source,
        \\.{
        \\    .dependencies = .{
        \\        .codec = .{ .hash = "codec-1" },
        \\        .@"page-cache" = .{ .hash = "cache-1" },
        \\    },
        \\}
    , &.{"codec is pinned at codec-1, and build.zig.zon pins codec-2"}, .{ .line = 3, .column = 29 });
}

test "dependency-pins passes a package that one of the two does not pin" {
    try expect_findings(root_source,
        \\.{
        \\    .dependencies = .{
        \\        .codec = .{ .path = "../codec" },
        \\        .local = .{ .hash = "local-9" },
        \\        .other = .{ .hash = "other-7" },
        \\    },
        \\}
    , &.{}, .start);
    try expect_findings(root_source, ".{ .name = .page }", &.{}, .start);
    try expect_findings(root_source, ".{ .dependencies = .{} }", &.{}, .start);
    // Zig itself refuses a hash that is no string.
    const numbered = ".{ .dependencies = .{ .codec = .{ .hash = 2 } } }";
    try expect_findings(root_source, numbered, &.{}, .start);
    try expect_findings(".{ .dependencies = .{} }", root_source, &.{}, .start);
}

test "dependency-pins reports a manifest that does not parse" {
    try expect_findings(root_source, ".{ .dependencies = ", &.{"the manifest does not parse"}, .start);
    try expect_findings(".{ .dependencies = ", root_source, &.{"build.zig.zon does not parse"}, .start);
}

test "dependency-pins reads manifests alone, and never the root's" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The root manifest does not exist, so each manifest that the rule reads is a finding.
    const rule = Rule(.{ .root_manifest = "no-such-directory/build.zig.zon" });
    const unread = "cannot read no-such-directory/build.zig.zon to compare the pins: FileNotFound";
    const read = try harness.run(arena, rule, "examples/page/build.zig.zon", root_source);
    try harness.expect_messages(read, &.{unread});
    for ([_][]const u8{
        "no-such-directory/build.zig.zon",
        "examples/page/settings.zon",
    }) |path| {
        try harness.expect_messages(try harness.run(arena, rule, path, root_source), &.{});
    }
}
