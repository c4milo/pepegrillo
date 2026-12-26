//! standard-terms: a name uses the term that programmers already know for a thing.
//!
//! A made-up everyday word makes a reader guess: `silence_ns` is the idle timeout, and
//! `PrimaryNews` is an event. The rule reports such a word in a name that a file declares, and the
//! finding gives the standard terms to choose from.
//!
//! Over every Zig file in `scope`, the rule reads the name of each function, parameter, constant,
//! variable, field and error that the file declares, once for each declaration. It splits the name
//! into words at each `_` and before each capital letter, so `silence_ns`, `StreamSilence` and
//! `silence` all hold `silence`, and `silenced` does not. It reports a name that holds the `word`
//! of one of `terms`, in any case, unless `allowed_names` holds the name.
//!
//! The rule reads declarations and not uses, so it reports no name that another library chose. It
//! does not read a capture, a label or a comment. A phrase in a text that a person reads is the work
//! of `denied_words`, whose `words` can hold spaces.

const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node;
const ast = @import("../ast.zig");
const report = @import("../report.zig");
const Scope = @import("../scope.zig").Scope;

/// A word that hides a standard term.
pub const Term = struct {
    /// The word, in lower case, as one part of a name.
    word: []const u8,
    /// The standard terms to choose from, as the finding prints them.
    instead: []const u8,
};

/// The words that took the place of a standard term in these projects. Each one has an exact term in
/// PostgreSQL, nginx, an RFC or an operating system.
pub const common_terms = [_]Term{
    .{ .word = "silence", .instead = "timeout or idle" },
    .{ .word = "news", .instead = "event, notification or state" },
    .{ .word = "hear", .instead = "receive or read" },
    .{ .word = "heard", .instead = "received" },
    .{ .word = "tell", .instead = "send, notify or report" },
    .{ .word = "told", .instead = "sent, notified or confirmed" },
    .{ .word = "said", .instead = "response, result or output" },
    .{ .word = "says", .instead = "returns, reports or is" },
    .{ .word = "speaks", .instead = "protocol, or supports" },
    .{ .word = "trouble", .instead = "error or failure" },
    .{ .word = "troubled", .instead = "failed" },
    .{ .word = "unwell", .instead = "unavailable or unhealthy" },
    .{ .word = "owe", .instead = "pending" },
    .{ .word = "owes", .instead = "pending" },
    .{ .word = "owed", .instead = "pending" },
    .{ .word = "owing", .instead = "pending" },
    .{ .word = "room", .instead = "capacity, space or buffer" },
    .{ .word = "dear", .instead = "costly or expensive" },
    .{ .word = "judgment", .instead = "result" },
    .{ .word = "tenure", .instead = "term, lease or state" },
    .{ .word = "sight", .instead = "check or result" },
    .{ .word = "goodbye", .instead = "close, exit or shutdown" },
    .{ .word = "farewell", .instead = "close, exit or shutdown" },
    .{ .word = "lend", .instead = "borrow or acquire" },
    .{ .word = "lent", .instead = "borrowed or acquired" },
    .{ .word = "unlend", .instead = "release or return" },
};

pub const Config = struct {
    /// The rule name findings are reported under and `--rule` selects.
    name: []const u8 = "standard-terms",
    /// The files the rule reads.
    scope: Scope,
    /// The words that the rule reports.
    terms: []const Term = &common_terms,
    /// Whole names that may hold such a word, such as one that a specification gives.
    allowed_names: []const []const u8 = &.{},
};

/// The rule for one configuration: a type with the `name` and `check` the driver dispatches to.
pub fn Rule(comptime config: Config) type {
    comptime std.debug.assert(config.name.len != 0);
    comptime for (config.terms) |term| assert_term(term);
    return struct {
        pub const name = config.name;
        const settings: Config = config;

        pub fn check(context: *report.Context, file: *const report.File) !void {
            if (!settings.scope.applies(file.path)) return;
            const tree = file.tree orelse return;
            const reader: Reader = .{
                .tree = tree,
                .findings = &context.findings,
                .path = file.path,
                .config = &settings,
            };
            for (0..tree.nodes.len) |index| try reader.check_node(@enumFromInt(index));
        }
    };
}

/// A word with a capital letter or a `_` can equal no part of a name, so its rule finds nothing.
fn assert_term(comptime term: Term) void {
    std.debug.assert(term.word.len != 0);
    std.debug.assert(term.instead.len != 0);
    for (term.word) |byte| std.debug.assert(std.ascii.isLower(byte));
}

/// The checks over one file.
const Reader = struct {
    tree: *const Ast,
    findings: *report.Findings,
    path: []const u8,
    config: *const Config,

    fn check_node(self: *const Reader, node: Node.Index) !void {
        switch (self.tree.nodeTag(node)) {
            .fn_proto, .fn_proto_multi, .fn_proto_one, .fn_proto_simple => try self.check_prototype(node),
            .global_var_decl, .local_var_decl, .simple_var_decl, .aligned_var_decl => {
                try self.check_name(self.tree.fullVarDecl(node).?.ast.mut_token + 1);
            },
            .container_field, .container_field_init, .container_field_align => {
                const field = self.tree.fullContainerField(node).?;
                // A field with no colon is the type of a tuple's field, or a tag that `check_tags` reads.
                if (!field.ast.tuple_like) try self.check_name(field.ast.main_token);
            },
            .error_set_decl => try self.check_errors(node),
            else => try self.check_tags(node),
        }
    }

    /// The tags of an enum or a union that have no type. The parser reads each one as it reads the type
    /// of a tuple's field, so only the keyword of the container tells them apart.
    fn check_tags(self: *const Reader, node: Node.Index) !void {
        var buffer: [2]Node.Index = undefined;
        const container = self.tree.fullContainerDecl(&buffer, node) orelse return;
        switch (self.tree.tokenTag(container.ast.main_token)) {
            .keyword_enum, .keyword_union => {},
            else => return,
        }
        for (container.ast.members) |member| {
            const field = self.tree.fullContainerField(member) orelse continue;
            if (field.ast.tuple_like) try self.check_name(field.ast.main_token);
        }
    }

    fn check_prototype(self: *const Reader, node: Node.Index) !void {
        var buffer: [1]Node.Index = undefined;
        const prototype = self.tree.fullFnProto(&buffer, node).?;
        if (prototype.name_token) |token| try self.check_name(token);
        var parameters = prototype.iterate(self.tree);
        while (parameters.next()) |parameter| {
            if (parameter.name_token) |token| try self.check_name(token);
        }
    }

    /// Every identifier between the braces of `error{ ... }` is the name of an error.
    fn check_errors(self: *const Reader, node: Node.Index) !void {
        const left_brace, const right_brace = self.tree.nodeData(node).token_and_token;
        for (left_brace..right_brace) |index| {
            const token: Ast.TokenIndex = @intCast(index);
            if (self.tree.tokenTag(token) == .identifier) try self.check_name(token);
        }
    }

    fn check_name(self: *const Reader, token: Ast.TokenIndex) !void {
        const declared = self.tree.tokenSlice(token);
        for (self.config.allowed_names) |allowed| {
            if (std.mem.eql(u8, declared, allowed)) return;
        }
        const term = find_term(declared, self.config.terms) orelse return;
        const location = ast.token_location(self.tree, token);
        try self.findings.add(
            self.path,
            location.line,
            location.column,
            self.config.name,
            "\"{s}\" holds \"{s}\": use the standard term, such as {s}",
            .{ declared, term.word, term.instead },
        );
    }
};

/// The term of the first word of `declared` that one of `terms` holds, or null.
fn find_term(declared: []const u8, terms: []const Term) ?Term {
    var words: WordIterator = .{ .name = declared };
    while (words.next()) |word| {
        for (terms) |term| {
            if (std.ascii.eqlIgnoreCase(word, term.word)) return term;
        }
    }
    return null;
}

/// The words of a name, split at each `_` and before each capital letter. An acronym in capitals
/// comes as one word for each letter, which equals no term.
const WordIterator = struct {
    name: []const u8,
    index: usize = 0,

    fn next(self: *WordIterator) ?[]const u8 {
        while (self.index < self.name.len and self.name[self.index] == '_') self.index += 1;
        if (self.index == self.name.len) return null;
        const start = self.index;
        self.index += 1;
        while (self.index < self.name.len and !starts_word(self.name[self.index])) self.index += 1;
        return self.name[start..self.index];
    }

    fn starts_word(byte: u8) bool {
        return byte == '_' or std.ascii.isUpper(byte);
    }
};

test {
    _ = @import("standard_terms_test.zig");
}
