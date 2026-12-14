//! Test support for the rules: runs one rule over one in-memory file and returns its findings
//! sorted. Only tests reference this file, so nothing in it is compiled into the tool.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const testing = std.testing;
const paths = @import("paths.zig");
const report = @import("report.zig");

/// Runs `rule.check` over `source` presented at `path`. A `.zig` path is parsed first, and a
/// parse error fails the test, since a fixture that does not parse pins nothing.
pub fn run(
    arena: Allocator,
    comptime rule: type,
    path: []const u8,
    source: [:0]const u8,
) ![]const report.Finding {
    var context: report.Context = .{
        .arena = arena,
        .io = testing.io,
        .findings = .{ .arena = arena },
    };
    var tree: Ast = undefined;
    var tree_pointer: ?*const Ast = null;
    if (paths.has_extension(path, paths.zig_extension)) {
        tree = try Ast.parse(arena, source, .{});
        try testing.expectEqual(0, tree.errors.len);
        tree_pointer = &tree;
    }
    try rule.check(&context, &.{ .path = path, .source = source, .tree = tree_pointer });
    context.findings.sort();
    return context.findings.items.items;
}

/// `text` written `count` times, end to end, as a string built at compile time. It takes the place
/// of the `**` operator, which Zig 0.17 removed, in the fixtures of a test. It is inline so that a
/// caller gets a value known at compile time.
pub inline fn repeat(comptime text: []const u8, comptime count: usize) *const [text.len * count:0]u8 {
    const repeated = comptime build: {
        @setEvalBranchQuota(count + repeat_branch_quota_min);
        var out: [text.len * count:0]u8 = @splat(0);
        for (0..count) |index| @memcpy(out[index * text.len ..][0..text.len], text);
        break :build out;
    };
    return &repeated;
}

/// The comptime branches `repeat` takes past one for each copy: the branch quota Zig sets by default.
const repeat_branch_quota_min = 1000;

test "repeat writes the text end to end, the count of times asked" {
    try testing.expectEqualStrings("abab", repeat("ab", 2));
    try testing.expectEqualStrings("", repeat("ab", 0));
    try testing.expectEqual(0, repeat("x", 3)[3]);
    try testing.expectEqual(1503, repeat("//\n", 501).len);
}

/// Checks the messages of `findings`, in sorted order, against `expected`.
pub fn expect_messages(findings: []const report.Finding, expected: []const []const u8) !void {
    if (expected.len != findings.len) {
        std.debug.print("findings reported:\n", .{});
        for (findings) |finding| {
            std.debug.print("  {s}:{d}: [{s}] {s}\n", .{
                finding.path, finding.line, finding.rule, finding.message,
            });
        }
    }
    try testing.expectEqual(expected.len, findings.len);
    for (findings, expected) |finding, message| {
        try testing.expectEqualStrings(message, finding.message);
    }
}
