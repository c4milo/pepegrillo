//! Tests for the standard-terms rule: one fixture for each kind of declaration, for how a name
//! splits into words, and for each setting.

const std = @import("std");
const testing = std.testing;
const harness = @import("../harness.zig");
const standard_terms = @import("standard_terms.zig");
const Config = standard_terms.Config;

const defaults: Config = .{ .scope = .{ .extensions = &.{".zig"} } };

fn expect_findings(comptime config: Config, source: [:0]const u8, expected: []const []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const findings = try harness.run(arena_state.allocator(), standard_terms.Rule(config), "src/a.zig", source);
    try harness.expect_messages(findings, expected);
}

test "standard-terms reads every kind of declaration" {
    try expect_findings(defaults,
        \\const PageNews = struct { silence_ns: u64 = 0 };
        \\const State = enum { told, open };
        \\const Answer = union(enum) { page: u32, said };
        \\const Failure = error{ StoreUnwell, Closed };
        \\fn hear(trouble: u32) void {
        \\    var owed: u32 = trouble;
        \\    _ = &owed;
        \\}
        \\extern fn lend(page: u32) void;
        \\const Callback = *const fn (heard: u32, page: u32) void;
    , &.{
        "\"PageNews\" holds \"news\": use the standard term, such as event, notification or state",
        "\"silence_ns\" holds \"silence\": use the standard term, such as timeout or idle",
        "\"told\" holds \"told\": use the standard term, such as sent, notified or confirmed",
        "\"said\" holds \"said\": use the standard term, such as response, result or output",
        "\"StoreUnwell\" holds \"unwell\": use the standard term, such as unavailable or unhealthy",
        "\"hear\" holds \"hear\": use the standard term, such as receive or read",
        "\"trouble\" holds \"trouble\": use the standard term, such as error or failure",
        "\"owed\" holds \"owed\": use the standard term, such as pending",
        "\"lend\" holds \"lend\": use the standard term, such as borrow or acquire",
        "\"heard\" holds \"heard\": use the standard term, such as received",
    });
}

test "standard-terms gives the line and the column of the name" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const findings = try harness.run(arena_state.allocator(), standard_terms.Rule(defaults), "src/a.zig",
        \\const page = 1;
        \\const news = 2;
    );
    try testing.expectEqual(1, findings.len);
    try testing.expectEqual(2, findings[0].line);
    try testing.expectEqual(7, findings[0].column);
}

test "standard-terms splits a name at each underscore and each capital letter" {
    const config: Config = .{
        .scope = .{ .extensions = &.{".zig"} },
        .terms = &.{.{ .word = "news", .instead = "event" }},
    };
    try expect_findings(config,
        \\const last_news_ns = 0;
        \\const _news = 0;
        \\const LastNewsItem = u8;
        \\const newsletter = 0;
        \\const newSize = 0;
        \\const TCPNews = u8;
    , &.{
        "\"last_news_ns\" holds \"news\": use the standard term, such as event",
        "\"_news\" holds \"news\": use the standard term, such as event",
        "\"LastNewsItem\" holds \"news\": use the standard term, such as event",
        "\"TCPNews\" holds \"news\": use the standard term, such as event",
    });
}

test "standard-terms leaves uses, tuples, comments and texts alone" {
    try expect_findings(defaults,
        \\const library = @import("library.zig");
        \\/// The news of a page.
        \\const Pair = struct { u32, library.News };
        \\fn read(page: *library.Page) void {
        \\    page.silence_ns = library.lend("trouble");
        \\}
    , &.{});
}

test "the common terms hold the words that a name most often hides a term with" {
    try expect_findings(defaults,
        \\const send_owed = false;
        \\const header_room = 0;
    , &.{
        "\"send_owed\" holds \"owed\": use the standard term, such as pending",
        "\"header_room\" holds \"room\": use the standard term, such as capacity, space or buffer",
    });
}

test "standard-terms allows a whole name that the project lists" {
    const config: Config = .{
        .scope = .{ .extensions = &.{".zig"} },
        .allowed_names = &.{"tell"},
    };
    try expect_findings(config,
        \\fn tell() void {}
        \\fn tell_all() void {}
    , &.{"\"tell_all\" holds \"tell\": use the standard term, such as send, notify or report"});
}

test "standard-terms reads only the files in its scope" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const config: Config = .{
        .scope = .{ .extensions = &.{".zig"}, .include_directories = &.{"src"} },
    };
    const findings = try harness.run(
        arena_state.allocator(),
        standard_terms.Rule(config),
        "tools/a.zig",
        "const news = 1;",
    );
    try harness.expect_messages(findings, &.{});
}
