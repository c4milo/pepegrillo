//! thread-local: no variable is `threadlocal`.
//!
//! On an event loop, many tasks take turns on one thread, and a `threadlocal` variable is shared by all of
//! them. A task that waits after it wrote to the variable can find there what another task wrote. On a server,
//! an answer that one request leaves there can go to the caller of another request. So each task keeps its
//! data in memory of its own.
//!
//! `global-state` refuses a `var` that every thread shares, and passes a `threadlocal` one. This rule refuses
//! the rest. A project whose loops keep their state in `threadlocal` variables does not need it. The `scope`
//! leaves out each file that has a reason for such a variable, for example the buffer of a log line that is
//! written and sent with no wait between the two.
//!
//! The rule reports each `threadlocal` declaration, also an `extern` one, at the name of the variable. It
//! cannot see a shared buffer that is a field of a struct.

const std = @import("std");
const Ast = std.zig.Ast;
const ast = @import("../ast.zig");
const report = @import("../report.zig");
const Scope = @import("../scope.zig").Scope;

pub const Config = struct {
    /// The rule name findings are reported under and `--rule` selects.
    name: []const u8 = "thread-local",
    /// The files the rule reads.
    scope: Scope,
};

/// The rule for one configuration: a type with the `name` and `check` the driver dispatches to.
pub fn Rule(comptime config: Config) type {
    comptime std.debug.assert(config.name.len != 0);
    return struct {
        pub const name = config.name;

        pub fn check(context: *report.Context, file: *const report.File) !void {
            if (!config.scope.applies(file.path)) return;
            const tree = file.tree orelse return;
            for (tree.tokens.items(.tag), 0..) |tag, index| {
                if (tag != .keyword_threadlocal) continue;
                // The grammar has `threadlocal var <name>` alone, and the tree has no parse error.
                const name_token: Ast.TokenIndex = @intCast(index + 2);
                const location = ast.token_location(tree, name_token);
                try context.findings.add(
                    file.path,
                    location.line,
                    location.column,
                    name,
                    "threadlocal var {s} is state every task of a thread shares: keep it in memory of the task",
                    .{tree.tokenSlice(name_token)},
                );
            }
        }
    };
}

// Tests.

const testing = std.testing;
const harness = @import("../harness.zig");

const sources: Config = .{
    .scope = .{ .extensions = &.{".zig"}, .exclude_paths = &.{"src/log.zig"} },
};

fn message(comptime variable: []const u8) []const u8 {
    return "threadlocal var " ++ variable ++ " is state every task of a thread shares: keep it in memory of the task";
}

test "the rule reports each threadlocal variable, exported, extern or inside a container" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const findings = try harness.run(arena_state.allocator(), Rule(sources), "src/store/page.zig",
        \\threadlocal var answer: [8]u8 = undefined;
        \\pub threadlocal var count: usize = 0;
        \\export threadlocal var seen: u32 = 0;
        \\extern threadlocal var last_error: c_int;
        \\const Page = struct {
        \\    threadlocal var @"free list": usize = 0;
        \\};
    );
    try harness.expect_messages(findings, &.{
        message("answer"),
        message("count"),
        message("seen"),
        message("last_error"),
        message("@\"free list\""),
    });
    try testing.expectEqualStrings("thread-local", findings[0].rule);
    try testing.expectEqual(1, findings[0].line);
    try testing.expectEqual(17, findings[0].column);
    try testing.expectEqual(6, findings[4].line);
}

test "the rule passes other variables, comments, texts and a file outside its scope" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const passes =
        \\// a threadlocal var
        \\const word = "threadlocal var";
        \\var count: usize = 0;
        \\fn next() usize {
        \\    var local: usize = 1;
        \\    local += count;
        \\    return local;
        \\}
    ;
    try harness.expect_messages(try harness.run(arena, Rule(sources), "src/a.zig", passes), &.{});
    const refused = "threadlocal var line: [8]u8 = undefined;\n";
    try harness.expect_messages(try harness.run(arena, Rule(sources), "src/log.zig", refused), &.{});
}

test "a project can give the rule another name" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const own: Config = .{ .name = "request-memory", .scope = sources.scope };
    const findings = try harness.run(arena_state.allocator(), Rule(own), "src/a.zig", "threadlocal var count: usize = 0;\n");
    try harness.expect_messages(findings, &.{message("count")});
    try testing.expectEqualStrings("request-memory", findings[0].rule);
}
