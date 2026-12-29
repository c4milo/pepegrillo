//! thread-local: no variable is `threadlocal`.
//!
//! All tasks of an event loop share such a variable. A task that waits after it wrote to the variable can find
//! there what another task wrote. `docs/design_principles.md`, section 1, says what that does on a server.
//!
//! `global-state` refuses a `var` that every thread shares, and passes a `threadlocal` one. This rule refuses
//! the `threadlocal` one. A project that runs both passes the state as a parameter, and does not follow the
//! other advice of `global-state`, to make the variable `threadlocal`.
//!
//! A project whose loops keep all their state in `threadlocal` variables does not turn the rule on. A project
//! with a few such files names them in `exclude_paths`, with the reason in a comment.
//!
//! The rule reports each `threadlocal` declaration, also an `extern` one, at the name of the variable. It
//! cannot see a shared buffer that is a field of a struct, or a thread-local symbol that `@extern` names.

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

/// Why the rule refuses a variable, and what to do.
const reason = "is shared by every task of the thread: keep it in the task's own memory, or pass it in";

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
                // The parser takes only `var` or `const` between `threadlocal` and the name. The compiler
                // refuses `const` later.
                const name_token: Ast.TokenIndex = @intCast(index + 2);
                const location = ast.token_location(tree, name_token);
                try context.findings.add(
                    file.path,
                    location.line,
                    location.column,
                    name,
                    "threadlocal var {s} " ++ reason,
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
    return "threadlocal var " ++ variable ++
        " is shared by every task of the thread: keep it in the task's own memory, or pass it in";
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
