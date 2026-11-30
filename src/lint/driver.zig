//! The lint driver: the walk, the arguments, the per-file dispatch, the `parse` pseudo-rule and
//! the exit status, generic over the rules a project hands it.
//!
//! A project's lint entry point names its rules and forwards `main`:
//!
//! ```zig
//! const Linter = pepegrillo.lint.Linter(.{ heap, file_length, markdown });
//! pub fn main(init: std.process.Init) !void {
//!     return Linter.main(init);
//! }
//! ```
//!
//! Each rule is a type that exports a `name` and a `check(context, file)`. The rule reads the path
//! and decides whether the file is its concern.
//!
//! Run:  lint [--rule NAME]... [--skip-directory NAME]... PATH...
//!
//! Every PATH is a file, or a directory walked recursively with `paths.skipped_directories` left
//! out, and each directory whose basename a `--skip-directory` names, such as `zig-pkg`. A PATH under the working directory is read relative to it, so `zig build`'s absolute and
//! `./` paths reach the rules as `src/...` (`paths.resolve_argument`). Every regular file found is
//! handed to every enabled rule. A `.zig` file is parsed once, and a file that does not parse is
//! reported as a finding of the `parse` pseudo-rule. With no `--rule`, every rule runs; with one
//! or more, only those.
//!
//! One line per finding on standard output, sorted by path, line, column and rule, in the shape
//! `report_line.zig` defines:
//!
//!     path:line:column: error: [rule-name] message
//!
//! A file the walk cannot read is reported on standard error as `path: error: [unreadable] reason`.
//!
//! Exit status: 0 when nothing was found, 1 when any finding was reported or a file failed to
//! read, 2 on a usage error.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Io = std.Io;
const paths = @import("paths.zig");
const report = @import("report.zig");
const report_line = @import("../report_line.zig");

/// The rule name a file that fails to parse is reported under.
pub const parse_rule_name = "parse";

/// The rule name a file the walk cannot read is reported under.
pub const unreadable_rule_name = "unreadable";

/// Longest path the walk builds.
pub const path_len_max: usize = 4096;

/// Files visited per run across every PATH. More is reported as an error.
const files_per_run_max: usize = 65536;

/// Command-line arguments the tool reads before giving up.
const arguments_max: usize = 1024;

/// Bytes buffered for standard output before a flush.
const output_buffer_len: usize = 16 * 1024;

/// Longest parse error message the tool renders.
const parse_error_len_max: usize = 512;

/// Longest line the tool prints about a file it cannot read: the path, and room for the rule name
/// and the reason. A longer line is cut, never an error.
const file_error_line_len_max: usize = path_len_max + 128;

pub const exit_clean: u8 = 0;
pub const exit_findings: u8 = 1;
pub const exit_usage: u8 = 2;

const rule_flag = "--rule";

/// The most rules one driver dispatches to.
pub const rules_max: usize = 32;

/// The driver for one set of rules, and the state of one run: the walk, the per-file dispatch, and
/// the counts the exit status is computed from. `rules` is a tuple of rule types, in the order
/// `--rule` names are looked up and the usage line lists them. Every function here forwards to a
/// top-level one that takes `rules` as a comptime parameter, so each is scored on its own.
pub fn Linter(comptime rules: anytype) type {
    comptime assert_rule_set(rules);

    return struct {
        const Self = @This();

        pub const count = rules.len;

        pub const ArgumentError = error{
            MissingValue,
            UnknownRule,
            UnknownFlag,
            NoPaths,
            /// A `--skip-directory` value that is no basename.
            BadValue,
        } || Allocator.Error;

        /// Which rules run and which paths are walked, as read from the command line.
        pub const Options = struct {
            enabled: [rules.len]bool = @splat(true),
            /// The basenames of the directories the walk leaves out beside
            /// `paths.skipped_directories`.
            skipped: []const []const u8 = &.{},
            paths: []const []const u8 = &.{},
        };

        context: report.Context,
        enabled: [rules.len]bool = @splat(true),
        /// The basenames of the directories the walk leaves out beside
        /// `paths.skipped_directories`.
        skipped: []const []const u8 = &.{},
        files_seen: usize = 0,
        file_errors: usize = 0,
        /// Set by the tests so a passing run writes nothing. `main` leaves it false.
        quiet: bool = false,
        /// The canonical working directory every PATH is made relative to. Empty leaves an
        /// absolute PATH absolute.
        working_directory: []const u8 = "",

        /// The entry point a project forwards. Its parameter is not `init`, the name of the call
        /// below.
        pub fn main(process: std.process.Init) !void {
            return run_main(rules, process);
        }

        /// The driver of one run over `context`, with the rules and the skipped directories that
        /// `options` names.
        pub fn init(context: report.Context, options: *const Options, working_directory: []const u8) Self {
            return .{
                .context = context,
                .enabled = options.enabled,
                .skipped = options.skipped,
                .working_directory = working_directory,
            };
        }

        pub fn parse_arguments(
            arena: Allocator,
            arguments: []const []const u8,
        ) ArgumentError!Options {
            return parse_arguments_for(rules, arena, arguments);
        }

        pub fn rule_index_of(rule_name: []const u8) ?usize {
            return rule_index_in(rules, rule_name);
        }

        /// Lints one PATH: a file, or a directory walked with the skipped directories left out.
        pub fn lint_path(linter: *Self, path: []const u8) !void {
            return lint_path_in(rules, linter, path);
        }

        /// Runs every enabled rule over one file.
        pub fn dispatch(linter: *Self, file: *const report.File) !void {
            return dispatch_in(rules, linter, file);
        }

        /// 0 when nothing was found and every file was read, else 1.
        pub fn exit_status(linter: *const Self) u8 {
            return exit_status_of(linter.context.findings.count(), linter.file_errors);
        }
    };
}

/// Reads `arguments` (without the program name) into `Options`.
fn parse_arguments_for(
    comptime rules: anytype,
    arena: Allocator,
    arguments: []const []const u8,
) Linter(rules).ArgumentError!Linter(rules).Options {
    var options: Linter(rules).Options = .{};
    var selected: [rules.len]bool = @splat(false);
    var any_selected = false;
    var path_list: std.ArrayList([]const u8) = .empty;
    try path_list.ensureTotalCapacity(arena, arguments.len);
    var skipped_list: std.ArrayList([]const u8) = .empty;
    try skipped_list.ensureTotalCapacity(arena, arguments.len);
    var index: usize = 0;
    while (index < arguments.len) : (index += 1) {
        const argument = arguments[index];
        if (std.mem.eql(u8, argument, rule_flag)) {
            const rule_name = try flag_value(arguments, &index);
            selected[rule_index_in(rules, rule_name) orelse return error.UnknownRule] = true;
            any_selected = true;
        } else if (std.mem.eql(u8, argument, paths.skip_directory_flag)) {
            const name = try flag_value(arguments, &index);
            if (!paths.is_directory_name(name)) return error.BadValue;
            skipped_list.appendAssumeCapacity(name);
        } else if (std.mem.startsWith(u8, argument, "--")) {
            return error.UnknownFlag;
        } else {
            path_list.appendAssumeCapacity(argument);
        }
    }
    if (path_list.items.len == 0) return error.NoPaths;
    if (any_selected) options.enabled = selected;
    options.skipped = skipped_list.items;
    options.paths = path_list.items;
    return options;
}

/// The value after the flag at `index`, which moves past it.
fn flag_value(arguments: []const []const u8, index: *usize) error{MissingValue}![]const u8 {
    index.* += 1;
    if (index.* >= arguments.len) return error.MissingValue;
    return arguments[index.*];
}

fn rule_index_in(comptime rules: anytype, rule_name: []const u8) ?usize {
    inline for (rules, 0..) |rule, index| {
        if (std.mem.eql(u8, rule.name, rule_name)) return index;
    }
    return null;
}

fn lint_path_in(comptime rules: anytype, linter: *Linter(rules), argument: []const u8) !void {
    const io = linter.context.io;
    const arena = linter.context.arena;
    const path = paths.resolve_argument(arena, io, linter.working_directory, argument);
    const stat = Io.Dir.cwd().statFile(io, path, .{}) catch |failure| {
        return file_error(rules, linter, path, @errorName(failure));
    };
    if (stat.kind != .directory) return lint_file(rules, linter, path);
    var dir = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |failure| {
        return file_error(rules, linter, path, @errorName(failure));
    };
    defer dir.close(io);
    try walk_directory(rules, linter, dir, path);
}

/// Visits every regular file under `dir`, reported under `root/...`, entering every directory but
/// the skipped ones.
fn walk_directory(
    comptime rules: anytype,
    linter: *Linter(rules),
    dir: Io.Dir,
    root: []const u8,
) !void {
    var walker = try dir.walkSelectively(linter.context.arena);
    defer walker.deinit();
    var path_buffer: [path_len_max]u8 = undefined;
    while (try walker.next(linter.context.io)) |entry| {
        switch (entry.kind) {
            .directory => if (!paths.is_skipped_directory(linter.skipped, entry.basename)) {
                try walker.enter(linter.context.io, entry);
            },
            .file => {
                const joined = paths.join(&path_buffer, root, entry.path) catch {
                    return file_error(rules, linter, entry.path, "PathTooLong");
                };
                try lint_file(rules, linter, joined);
            },
            else => {},
        }
    }
}

fn lint_file(comptime rules: anytype, linter: *Linter(rules), path: []const u8) !void {
    linter.files_seen += 1;
    if (linter.files_seen > files_per_run_max) return error.TooManyFiles;
    const arena = linter.context.arena;
    const source = linter.context.read_file(path) catch {
        return file_error(rules, linter, path, "Unreadable");
    };
    defer arena.free(source);
    var tree: Ast = undefined;
    var tree_pointer: ?*const Ast = null;
    if (paths.has_extension(path, paths.zig_extension)) {
        tree = try Ast.parse(arena, source, .zig);
        if (tree.errors.len == 0) {
            tree_pointer = &tree;
        } else {
            try report_parse_error(&linter.context, path, &tree);
        }
    }
    defer if (tree_pointer != null) tree.deinit(arena);
    try dispatch_in(rules, linter, &.{ .path = path, .source = source, .tree = tree_pointer });
}

fn dispatch_in(comptime rules: anytype, linter: *Linter(rules), file: *const report.File) !void {
    inline for (rules, 0..) |rule, index| {
        if (linter.enabled[index]) try rule.check(&linter.context, file);
    }
}

/// The first parse error, at its token, as the `parse` pseudo-rule.
fn report_parse_error(context: *report.Context, path: []const u8, tree: *const Ast) !void {
    const first = tree.errors[0];
    var message_buffer: [parse_error_len_max]u8 = undefined;
    var writer: Io.Writer = .fixed(&message_buffer);
    tree.renderError(first, &writer) catch {};
    const location = tree.tokenLocation(0, first.token);
    try context.findings.add(
        path,
        location.line + 1,
        location.column + 1,
        parse_rule_name,
        "{s}",
        .{writer.buffered()},
    );
}

/// Counts a file the rules could not read, and prints it unless the caller asked for silence. A
/// test drives `lint_path` over a deliberately missing path and passes; printing there would put
/// the run under `zig build`'s "failed command" heading on a green run, which is how a real
/// failure gets lost in the noise.
fn file_error(comptime rules: anytype, linter: *Linter(rules), path: []const u8, reason: []const u8) void {
    linter.file_errors += 1;
    if (linter.quiet) return;
    var line_buffer: [file_error_line_len_max]u8 = undefined;
    var line: Io.Writer = .fixed(&line_buffer);
    write_file_error(&line, path, reason) catch {};
    std.debug.print("{s}", .{line.buffered()});
}

/// Writes the line for a file the walk cannot read: `path: error: [unreadable] reason`.
pub fn write_file_error(out: *Io.Writer, path: []const u8, reason: []const u8) !void {
    const location: report_line.Location = .{ .source = path };
    try report_line.write(out, &location, .@"error", unreadable_rule_name, "{s}", .{reason});
}

fn print_usage(comptime rules: anytype) void {
    std.debug.print("usage: lint [--rule NAME]... [--skip-directory NAME]... PATH...\nrules:", .{});
    inline for (rules) |rule| std.debug.print(" {s}", .{rule.name});
    std.debug.print("\n", .{});
}

fn run_main(comptime rules: anytype, init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const all_arguments = try init.minimal.args.toSlice(arena);
    if (all_arguments.len > arguments_max) return error.TooManyArguments;
    const arguments = if (all_arguments.len == 0) all_arguments else all_arguments[1..];
    const options = parse_arguments_for(rules, arena, arguments) catch |failure| {
        std.debug.print("error: {s}\n", .{@errorName(failure)});
        print_usage(rules);
        std.process.exit(exit_usage);
    };

    var linter: Linter(rules) = .init(
        .{ .arena = arena, .io = init.io, .findings = .{ .arena = arena } },
        &options,
        paths.canonical_working_directory(arena, init.io),
    );
    for (options.paths) |path| try linter.lint_path(path);
    linter.context.findings.sort();

    var output_buffer: [output_buffer_len]u8 = undefined;
    // Streaming, not positional: a positional writer starts at offset 0 and overwrites earlier
    // output when standard output is redirected to a file.
    var writer = Io.File.stdout().writerStreaming(init.io, &output_buffer);
    try linter.context.findings.write(&writer.interface);
    try writer.interface.flush();
    std.process.exit(linter.exit_status());
}

/// Refuses, at compile time, a rule set the driver cannot run: more rules than `rules_max`, a name
/// that is empty or not lowercase words joined by hyphens, or two rules sharing a name. `--rule`
/// looks rules up by name and the report prints it.
fn assert_rule_set(comptime rules: anytype) void {
    if (rules.len > rules_max) @compileError("more lint rules than rules_max");
    // The checks below read each byte of each name once for its shape and once for each other
    // rule, so their branches grow with the name bytes times the rule count. The default quota of
    // 1000 stopped a set of 12 rules.
    comptime var name_bytes: usize = 0;
    inline for (rules) |rule| name_bytes += rule.name.len;
    @setEvalBranchQuota(1000 + 4 * name_bytes * (rules.len + 1));
    inline for (rules, 0..) |rule, index| {
        assert_rule_name_shape(rule.name);
        inline for (rules, 0..) |other, other_index| {
            if (other_index != index and std.mem.eql(u8, other.name, rule.name)) {
                @compileError("two lint rules share the name " ++ rule.name);
            }
        }
    }
}

fn assert_rule_name_shape(comptime rule_name: []const u8) void {
    if (rule_name.len == 0) @compileError("a lint rule has an empty name");
    for (rule_name) |byte| {
        if (!std.ascii.isLower(byte) and byte != '-') {
            @compileError("lint rule name is not lowercase words and hyphens: " ++ rule_name);
        }
    }
}

/// 0 when nothing was found and every file was read, else 1.
pub fn exit_status_of(finding_count: usize, file_errors: usize) u8 {
    return if (finding_count != 0 or file_errors != 0) exit_findings else exit_clean;
}

test {
    _ = @import("driver_test.zig");
}
