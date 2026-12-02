//! fuzz-seeds: each entry of a fuzz property's corpus is written by the project's writer module, in
//! the form `std.testing.Smith` reads. A Smith reads a slice as its length in four bytes,
//! little-endian, and then that many bytes. So it reads the first four bytes of plain text as a
//! length, which for text passes the end: "Wikipedia" reads as "pedia", and "Zg==" as an empty
//! slice. A corpus of plain text gives its property none of its seeds as written, in a test run or
//! as the fuzzer's start, and no test fails.
//!
//! The rule reads the text. A line that sets `.corpus` passes when it names the writer module. A
//! line that opens a list, `.corpus = &.{`, passes when each entry of the list is a call, which
//! writes its seed with the writer. An entry that starts with a string literal, or that is a bare
//! name, holds a seed's plain text, and the rule refuses it. The rule refuses every other
//! `.corpus` line too, such as `.corpus = &texts`. A comment is no code.
//!
//! What the rule cannot see: a call in a list that writes plain text, such as a function that
//! returns its argument. A call is the form the writer and each seed helper of a test take.
//!
//! The finding names the writer and the project's reason:
//!
//!     a fuzz corpus entry is written with fuzz_input: std.testing.Smith reads the first four bytes of plain text as a length

const std = @import("std");
const report = @import("../report.zig");
const Scope = @import("../scope.zig").Scope;
const text = @import("../text.zig");

pub const Config = struct {
    /// The rule name findings are reported under and `--rule` selects.
    name: []const u8 = "fuzz-seeds",
    /// The files the rule reads.
    scope: Scope,
    /// The module whose calls write a corpus entry, as a line names it: `fuzz_input`.
    writer: []const u8 = "fuzz_input",
    /// Why the rule refuses an entry, which the finding gives after the writer's name.
    reason: []const u8 = "std.testing.Smith reads the first four bytes of plain text as a length",
};

/// The field of `std.testing.FuzzInputOptions` that holds a property's corpus.
const corpus_field = ".corpus = ";
/// What opens a list of entries after the field, and what starts its closing line.
const list_open = "&.{";
const list_close = "}";
/// What starts a comment line, and a string literal.
const comment_start = "//";
const string_start = "\"";
/// What ends an entry of a list.
const entry_end = ",";

/// The rule for one configuration: a type with the `name` and `check` the driver dispatches to.
pub fn Rule(comptime config: Config) type {
    comptime std.debug.assert(config.name.len != 0);
    comptime std.debug.assert(config.writer.len != 0 and config.reason.len != 0);
    return struct {
        pub const name = config.name;

        pub fn check(context: *report.Context, file: *const report.File) !void {
            if (!config.scope.applies(file.path)) return;
            var in_list = false;
            var lines: text.LineIterator = .{ .source = file.source };
            while (lines.next()) |line| {
                const code = std.mem.trim(u8, line.text, " \t");
                if (std.mem.startsWith(u8, code, comment_start)) continue;
                const at = refused_at(code, config.writer, &in_list) orelse continue;
                const indent_len = line.text.len - std.mem.trimStart(u8, line.text, " \t").len;
                try context.findings.add(file.path, line.number, indent_len + at + 1, name, "{s}{s}: {s}", .{
                    "a fuzz corpus entry is written with ", config.writer, config.reason,
                });
            }
        }
    };
}

/// Reads one line of code, trimmed and no comment, while `in_list` says whether a corpus's list
/// is open, which the call updates. Returns where in `code` a refused entry or field starts, or
/// null.
fn refused_at(code: []const u8, writer: []const u8, in_list: *bool) ?usize {
    if (in_list.*) {
        in_list.* = !std.mem.startsWith(u8, code, list_close);
        return if (in_list.* and plain_entry(code)) 0 else null;
    }
    const index = std.mem.indexOf(u8, code, corpus_field) orelse return null;
    if (std.mem.indexOf(u8, code, writer) != null) return null;
    if (std.mem.eql(u8, code[index + corpus_field.len ..], list_open)) {
        in_list.* = true;
        return null;
    }
    return index;
}

/// Whether an entry of a list holds a seed's plain text: a string literal, or a bare name.
fn plain_entry(code: []const u8) bool {
    if (std.mem.startsWith(u8, code, string_start)) return true;
    const entry = std.mem.trimEnd(u8, code, entry_end);
    if (entry.len == 0) return false;
    for (entry) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
    }
    return true;
}

// Tests.

const testing = std.testing;
const harness = @import("../harness.zig");

const sources: Config = .{ .scope = .{ .extensions = &.{".zig"}, .include_directories = &.{"src"} } };

fn count_of(source: [:0]const u8, path: []const u8) !usize {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    return (try harness.run(arena_state.allocator(), Rule(sources), path, source)).len;
}

/// A test block around `body`, so the source parses as Zig.
fn in_test(comptime body: []const u8) [:0]const u8 {
    return "test {\n" ++ body ++ "}\n";
}

test "the rule refuses each corpus of plain text" {
    const refused = [_][:0]const u8{
        in_test("    try testing.fuzz({}, one, .{ .corpus = &.{ \"\", \"Zg==\" } });\n"),
        in_test("    try testing.fuzz({}, one, .{ .corpus = &texts });\n"),
        in_test("    try testing.fuzz({}, one, .{ .corpus = &.{\n        // A seed.\n        \"a+b\",\n    } });\n"),
        in_test("    try testing.fuzz({}, one, .{ .corpus = &.{\n        seed(\"a\", \"b\"),\n        valid_streams,\n    } });\n"),
    };
    for (refused) |source| try testing.expectEqual(1, try count_of(source, "src/store/page_fuzz_test.zig"));
}

test "the rule passes entries the writer writes, comments, and files outside its scope" {
    const passed = [_][:0]const u8{
        in_test("    try testing.fuzz({}, one, .{ .corpus = fuzz_input.slices(&.{ \"\", \"Zg==\" }) });\n"),
        in_test("    try testing.fuzz({}, one, .{ .corpus = fuzz_input.slices(&texts) });\n"),
        in_test("    try testing.fuzz({}, one, .{ .corpus = &.{\n        // \"plain\",\n        seed(\"a\", \"b\"),\n" ++
            "        fuzz_input.slice_into(&entry, stream.slice()),\n    } });\n    const after = \"text\";\n    _ = after;\n"),
        "// .corpus = &.{ \"Zg==\" }\n",
        // A list of plain text after the corpus's list closes is no corpus.
        in_test("    try testing.fuzz({}, one, .{ .corpus = &.{\n        seed(\"a\", \"b\"),\n    } });\n" ++
            "    const names = [_][]const u8{\n        \"plain\",\n        other,\n    };\n    _ = names;\n"),
    };
    for (passed) |source| try testing.expectEqual(0, try count_of(source, "src/store/page_fuzz_test.zig"));
    try testing.expectEqual(0, try count_of(in_test("    try testing.fuzz({}, one, .{ .corpus = &texts });\n"), "tools/x.zig"));
}

test "the finding names the writer and the reason a project configures, where the entry starts" {
    const config: Config = .{
        .name = "seeds",
        .scope = sources.scope,
        .writer = "seed_writer",
        .reason = "the Smith reads a length first (decision 9)",
    };
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const path = "src/store/page_fuzz_test.zig";
    const source = in_test("    try testing.fuzz({}, one, .{ .corpus = &.{\n        \"plain\",\n    } });\n");
    const found = try harness.run(arena, Rule(config), path, source);
    try testing.expectEqual(1, found.len);
    try testing.expectEqualStrings("seeds", found[0].rule);
    try testing.expectEqualStrings(
        "a fuzz corpus entry is written with seed_writer: the Smith reads a length first (decision 9)",
        found[0].message,
    );
    try testing.expectEqual(3, found[0].line);
    try testing.expectEqual(9, found[0].column);
    // The configured writer passes, and the default one is plain code to this configuration.
    const written = in_test("    try testing.fuzz({}, one, .{ .corpus = seed_writer.slices(&texts) });\n");
    try testing.expectEqual(0, (try harness.run(arena, Rule(config), path, written)).len);
    const other = in_test("    try testing.fuzz({}, one, .{ .corpus = fuzz_input.slices(&texts) });\n");
    try testing.expectEqual(1, (try harness.run(arena, Rule(config), path, other)).len);
}
