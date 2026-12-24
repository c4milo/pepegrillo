//! threads-and-locks: a file starts no thread, takes no lock, and calls nothing that makes its
//! thread wait. The rule is for a program with one event loop on each core, whose loops share no
//! state (`docs/design_principles.md`). A thread beside the loops needs a lock to give them its
//! work, and a loop that waits for a lock, a name server or a clock serves nobody in that time.
//!
//!     reference to std.Io.Mutex: a loop shares no state, so it needs no lock; keep the state in one loop
//!
//! Three lists say what the rule reports, and a project can replace each one:
//!
//! - `threads`: what starts a thread, or work that can run on another thread.
//! - `locks`: what two threads share to wait for each other.
//! - `waits`: what blocks the thread until another machine answers.
//!
//! `calls` names the methods of `std.Io` that a file calls on a value, such as `io.sleep(...)`. The
//! rule reports a method of that name on any receiver, because the AST carries no types.
//!
//! The rule runs `forbidden_references` once for each list, with `resolve_file_aliases` set. It sees
//! what that rule sees, and misses what that rule misses. A file that must have a thread, such as a
//! test, is one that `scope` leaves out. An entry added to a default list changes the verdicts of
//! each project that takes the default, so it is a breaking change.

const std = @import("std");
const report = @import("../report.zig");
const Scope = @import("../scope.zig").Scope;
const forbidden_references = @import("forbidden_references.zig");

pub const threads_default: []const []const u8 = &.{
    "std.Thread.spawn",
    "std.Io.Threaded",
    "std.Io.Group",
    "std.Io.Select",
};

pub const locks_default: []const []const u8 = &.{
    "std.atomic.Mutex",
    "std.Io.Mutex",
    "std.Io.Condition",
    "std.Io.RwLock",
    "std.Io.Semaphore",
    "std.Io.Event",
    "std.Io.Queue",
};

pub const waits_default: []const []const u8 = &.{
    "std.Io.net.HostName.lookup",
    "std.Io.net.HostName.connect",
    "std.Io.net.HostName.connectMany",
};

pub const calls_default: []const []const u8 = &.{
    "async",
    "concurrent",
    "futexWait",
    "futexWaitTimeout",
    "futexWaitUncancelable",
    "sleep",
};

const thread_reason = "one event loop runs on each core, and no other thread; run the work on the loop";
const lock_reason = "a loop shares no state, so it needs no lock; keep the state in one loop";
const wait_reason = "a loop that waits serves nobody; start the operation on the loop";

pub const Config = struct {
    /// The rule name findings are reported under and `--rule` selects.
    name: []const u8 = "threads-and-locks",
    /// The files the rule reads.
    scope: Scope,
    threads: []const []const u8 = threads_default,
    locks: []const []const u8 = locks_default,
    waits: []const []const u8 = waits_default,
    /// The methods the rule reports on any receiver.
    calls: []const []const u8 = calls_default,
};

/// The rule for one configuration: a type with the `name` and `check` the driver dispatches to.
pub fn Rule(comptime config: Config) type {
    comptime std.debug.assert(config.name.len != 0);
    const threads = Walk(config, config.threads, &.{}, thread_reason);
    const locks = Walk(config, config.locks, &.{}, lock_reason);
    const waits = Walk(config, config.waits, config.calls, wait_reason);
    return struct {
        pub const name = config.name;

        pub fn check(context: *report.Context, file: *const report.File) !void {
            try threads.check(context, file);
            try locks.check(context, file);
            try waits.check(context, file);
        }
    };
}

/// One `forbidden_references` rule over `chains` and `calls`, under the name of this rule.
fn Walk(
    comptime config: Config,
    comptime chains: []const []const u8,
    comptime calls: []const []const u8,
    comptime reason: []const u8,
) type {
    return forbidden_references.Rule(.{
        .name = config.name,
        .scope = config.scope,
        .prefixes = chains,
        .method_calls = .{ .methods_on_any_receiver = calls },
        .resolve_file_aliases = true,
        .reason = reason,
    });
}

// Tests.

const testing = std.testing;
const harness = @import("../harness.zig");
const names = @import("../names.zig");

const sources: Config = .{
    .scope = .{ .extensions = &.{".zig"}, .exclude_basename_suffixes = &.{"_test.zig"} },
};

test "the rule reports a thread, a lock and a wait, each with its reason" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const findings = try harness.run(arena_state.allocator(), Rule(sources), "src/mail/sender.zig",
        \\const std = @import("std");
        \\const HostName = std.Io.net.HostName;
        \\pub const Sender = struct { mutex: std.Io.Mutex };
        \\pub fn start(sender: *Sender) !void {
        \\    _ = try std.Thread.spawn(.{}, run, .{sender});
        \\}
        \\fn run(io: std.Io, host: HostName, results: anytype) !void {
        \\    try HostName.lookup(host, io, results, .{});
        \\    try io.sleep(.fromSeconds(1), .awake);
        \\}
    );
    try harness.expect_messages(findings, &.{
        "reference to std.Io.Mutex: " ++ lock_reason,
        "reference to std.Thread.spawn: " ++ thread_reason,
        "reference to std.Io.net.HostName.lookup through HostName: " ++ wait_reason,
        "reference to sleep: " ++ wait_reason,
    });
    try testing.expectEqualStrings("threads-and-locks", findings[0].rule);
    try testing.expectEqual(3, findings[0].line);
}

test "the rule passes what a loop may do, and a file outside its scope" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const allowed =
        \\const std = @import("std");
        \\pub fn read(io: std.Io, reader: *std.Io.Reader) !std.Io.net.IpAddress {
        \\    _ = std.Io.Clock.awake.now(io);
        \\    _ = try std.Thread.getCpuCount();
        \\    _ = std.Io.EventLoop;
        \\    return .parse(try reader.take(4), 53);
        \\}
    ;
    try harness.expect_messages(try harness.run(arena, Rule(sources), "src/mail/sender.zig", allowed), &.{});
    const test_file = "const std = @import(\"std\");\nvar lock: std.Io.Mutex = .init;\n";
    try harness.expect_messages(try harness.run(arena, Rule(sources), "src/mail/sender_test.zig", test_file), &.{});
}

test "a project's lists replace the default lists, and its name replaces the rule's" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const own: Config = .{
        .name = "one-loop",
        .scope = sources.scope,
        .threads = &.{"pool.Pool"},
        .locks = &.{},
        .waits = &.{},
        .calls = &.{"block_on"},
    };
    const findings = try harness.run(arena_state.allocator(), Rule(own), "src/store/page.zig",
        \\const std = @import("std");
        \\var lock: std.Io.Mutex = .init;
        \\pub fn read(io: std.Io, workers: *pool.Pool) !void {
        \\    try io.sleep(.fromSeconds(1), .awake);
        \\    workers.block_on(read);
        \\}
    );
    try harness.expect_messages(findings, &.{
        "reference to pool.Pool: " ++ thread_reason,
        "reference to block_on: " ++ wait_reason,
    });
    try testing.expectEqualStrings("one-loop", findings[0].rule);
}

test "each default entry names a declaration of Zig's standard library" {
    comptime names.assert_all_resolve(std, "std", threads_default ++ locks_default ++ waits_default);
    inline for (calls_default) |call| try testing.expect(@hasDecl(std.Io, call));
}
