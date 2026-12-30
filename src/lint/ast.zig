//! Generic child visitor over `std.zig.Ast`, shared by every tool that walks a parsed Zig file: the
//! cognitive-complexity scorer and the lint rules.
//!
//! `for_each_child` hands every child of one node to `visitor.child`, and the visitor decides
//! whether to descend. Sub-expressions it does not hand over: pointer type qualifiers (`align`,
//! sentinel, address space), a function prototype's `align`, `addrspace`, `linksection` and
//! `callconv` expressions, the variables on the left of a destructuring assignment, and `asm`
//! operands. Every other child of every node is handed over.
//!
//! A function prototype's parameter types are handed over. A forbidden-reference rule reads
//! parameter types — `fn send(socket: std.posix.socket_t) void` names a forbidden type there and
//! nowhere else — so the walk descends into them.
//!
//! The readers of `ast_read.zig` and `ast_scan.zig` are re-exported at the bottom, so a rule
//! imports this file alone.

const std = @import("std");
const Ast = std.zig.Ast;
const Node = Ast.Node;
const ast_read = @import("ast_read.zig");
const ast_scan = @import("ast_scan.zig");

/// Deepest AST node a visitor recurses into. Recursion depth is bounded by the source's
/// syntactic nesting, and this is the ceiling on that.
pub const tree_depth_max: u32 = 512;

/// Every scanned node passes through `for_each_child`, which hands each child node to
/// `visitor.child`. The visitor decides whether to descend further.
pub fn for_each_child(tree: *const Ast, node: Node.Index, visitor: anytype) void {
    const data = tree.nodeData(node);
    switch (tree.nodeTag(node)) {
        .root,
        .identifier,
        .number_literal,
        .string_literal,
        .multiline_string_literal,
        .char_literal,
        .enum_literal,
        .error_value,
        .error_set_decl,
        .anyframe_literal,
        .unreachable_literal,
        => {},

        .@"defer",
        .@"comptime",
        .@"nosuspend",
        .@"suspend",
        .@"resume",
        .deref,
        .bool_not,
        .negation,
        .negation_wrap,
        .bit_not,
        .address_of,
        .@"try",
        .optional_type,
        => visitor.child(data.node),

        .@"return" => visit_optional(visitor, data.opt_node),

        .@"catch",
        .equal_equal,
        .bang_equal,
        .less_than,
        .greater_than,
        .less_or_equal,
        .greater_or_equal,
        .assign_mul,
        .assign_div,
        .assign_mod,
        .assign_add,
        .assign_sub,
        .assign_shl,
        .assign_shl_sat,
        .assign_shr,
        .assign_bit_and,
        .assign_bit_xor,
        .assign_bit_or,
        .assign_mul_wrap,
        .assign_add_wrap,
        .assign_sub_wrap,
        .assign_mul_sat,
        .assign_add_sat,
        .assign_sub_sat,
        .assign,
        .merge_error_sets,
        .mul,
        .div,
        .mod,
        .mul_wrap,
        .mul_sat,
        .add,
        .sub,
        .array_cat,
        .add_wrap,
        .sub_wrap,
        .add_sat,
        .sub_sat,
        .shl,
        .shl_sat,
        .shr,
        .bit_and,
        .bit_xor,
        .bit_or,
        .@"orelse",
        .bool_and,
        .bool_or,
        .error_union,
        .array_type,
        .array_access,
        .array_init_one,
        .array_init_one_comma,
        .slice_open,
        .switch_range,
        .container_field_align,
        .if_simple,
        .while_simple,
        .for_simple,
        .fn_decl,
        => visit_pair(visitor, data.node_and_node),

        .for_range,
        .call_one,
        .call_one_comma,
        .struct_init_one,
        .struct_init_one_comma,
        .container_field_init,
        .aligned_var_decl,
        => {
            visitor.child(data.node_and_opt_node[0]);
            visit_optional(visitor, data.node_and_opt_node[1]);
        },

        .switch_case_one,
        .switch_case_inline_one,
        .ptr_type_aligned,
        .ptr_type_sentinel,
        => {
            visit_optional(visitor, data.opt_node_and_node[0]);
            visitor.child(data.opt_node_and_node[1]);
        },

        .simple_var_decl,
        .array_init_dot_two,
        .array_init_dot_two_comma,
        .struct_init_dot_two,
        .struct_init_dot_two_comma,
        .builtin_call_two,
        .builtin_call_two_comma,
        .block_two,
        .block_two_semicolon,
        .container_decl_two,
        .container_decl_two_trailing,
        .tagged_union_two,
        .tagged_union_two_trailing,
        => {
            visit_optional(visitor, data.opt_node_and_opt_node[0]);
            visit_optional(visitor, data.opt_node_and_opt_node[1]);
        },

        .fn_proto_simple,
        .fn_proto_multi,
        .fn_proto_one,
        .fn_proto,
        => {
            var buffer: [1]Node.Index = undefined;
            const prototype = tree.fullFnProto(&buffer, node).?;
            visit_slice(visitor, prototype.ast.params);
            visit_optional(visitor, prototype.ast.return_type);
        },

        .field_access,
        .unwrap_optional,
        .grouped_expression,
        .asm_simple,
        .asm_input,
        => visitor.child(data.node_and_token[0]),

        .asm_output => visit_optional(visitor, data.opt_node_and_token[0]),
        .test_decl => visitor.child(data.opt_token_and_node[1]),
        .@"errdefer" => visitor.child(data.node),
        .anyframe_type => visitor.child(data.token_and_node[1]),
        .@"break", .@"continue" => visit_optional(visitor, data.opt_token_and_opt_node[1]),

        .array_init_dot,
        .array_init_dot_comma,
        .struct_init_dot,
        .struct_init_dot_comma,
        .builtin_call,
        .builtin_call_comma,
        .block,
        .block_semicolon,
        .container_decl,
        .container_decl_trailing,
        .tagged_union,
        .tagged_union_trailing,
        => visit_slice(visitor, tree.extraDataSlice(data.extra_range, Node.Index)),

        .array_init,
        .array_init_comma,
        .struct_init,
        .struct_init_comma,
        .call,
        .call_comma,
        .@"switch",
        .switch_comma,
        .container_decl_arg,
        .container_decl_arg_trailing,
        .tagged_union_enum_tag,
        .tagged_union_enum_tag_trailing,
        => {
            visitor.child(data.node_and_extra[0]);
            const range = tree.extraData(data.node_and_extra[1], Node.SubRange);
            visit_slice(visitor, tree.extraDataSlice(range, Node.Index));
        },

        .slice => {
            const extra = tree.extraData(data.node_and_extra[1], Node.Slice);
            visitor.child(data.node_and_extra[0]);
            visitor.child(extra.start);
            visitor.child(extra.end);
        },
        .slice_sentinel => {
            const extra = tree.extraData(data.node_and_extra[1], Node.SliceSentinel);
            visitor.child(data.node_and_extra[0]);
            visitor.child(extra.start);
            visit_optional(visitor, extra.end);
            visitor.child(extra.sentinel);
        },
        .array_type_sentinel => {
            const extra = tree.extraData(data.node_and_extra[1], Node.ArrayTypeSentinel);
            visitor.child(data.node_and_extra[0]);
            visitor.child(extra.sentinel);
            visitor.child(extra.elem_type);
        },
        .container_field => {
            const extra = tree.extraData(data.node_and_extra[1], Node.ContainerField);
            visitor.child(data.node_and_extra[0]);
            visitor.child(extra.align_expr);
            visitor.child(extra.value_expr);
        },
        .@"asm" => visitor.child(data.node_and_extra[0]),

        .switch_case, .switch_case_inline => {
            const range = tree.extraData(data.extra_and_node[0], Node.SubRange);
            visit_slice(visitor, tree.extraDataSlice(range, Node.Index));
            visitor.child(data.extra_and_node[1]);
        },
        .assign_destructure,
        .ptr_type,
        .ptr_type_bit_range,
        => visitor.child(data.extra_and_node[1]),

        .global_var_decl => {
            const extra = tree.extraData(data.extra_and_opt_node[0], Node.GlobalVarDecl);
            visit_optional(visitor, extra.type_node);
            visit_optional(visitor, data.extra_and_opt_node[1]);
        },
        .local_var_decl => {
            const extra = tree.extraData(data.extra_and_opt_node[0], Node.LocalVarDecl);
            visitor.child(extra.type_node);
            visit_optional(visitor, data.extra_and_opt_node[1]);
        },
        .while_cont => {
            const extra = tree.extraData(data.node_and_extra[1], Node.WhileCont);
            visitor.child(data.node_and_extra[0]);
            visitor.child(extra.cont_expr);
            visitor.child(extra.then_expr);
        },
        .@"while" => {
            const extra = tree.extraData(data.node_and_extra[1], Node.While);
            visitor.child(data.node_and_extra[0]);
            visit_optional(visitor, extra.cont_expr);
            visitor.child(extra.then_expr);
            visitor.child(extra.else_expr);
        },
        .@"if" => {
            const extra = tree.extraData(data.node_and_extra[1], Node.If);
            visitor.child(data.node_and_extra[0]);
            visitor.child(extra.then_expr);
            visitor.child(extra.else_expr);
        },
        .@"for" => {
            const full_for = tree.forFull(node);
            visit_slice(visitor, full_for.ast.inputs);
            visitor.child(full_for.ast.then_expr);
            visit_optional(visitor, full_for.ast.else_expr);
        },
    }
}

/// Which parameter types a walk reads. `every_prototype` reads every parameter type of every
/// prototype. `simple_prototypes_only` reads the parameter of a `fn_proto_simple`, a prototype
/// that declares at most one parameter and no `align`, `addrspace`, `linksection` or `callconv`,
/// and reads only the return type of every other prototype.
pub const ParameterTypes = enum {
    every_prototype,
    simple_prototypes_only,
};

/// Hands every child of `node` to `visitor.child`, as `for_each_child` does, except that a
/// prototype's parameter types are read as `parameter_types` says.
pub fn for_each_child_reading(
    tree: *const Ast,
    node: Node.Index,
    parameter_types: ParameterTypes,
    visitor: anytype,
) void {
    if (parameter_types == .every_prototype or !is_extended_prototype(tree.nodeTag(node))) {
        return for_each_child(tree, node, visitor);
    }
    var buffer: [1]Node.Index = undefined;
    const prototype = tree.fullFnProto(&buffer, node).?;
    visit_optional(visitor, prototype.ast.return_type);
}

/// A prototype whose parameter list `simple_prototypes_only` does not read: every shape but
/// `fn_proto_simple`, which declares at most one parameter and nothing else.
fn is_extended_prototype(tag: Node.Tag) bool {
    return switch (tag) {
        .fn_proto_multi, .fn_proto_one, .fn_proto => true,
        else => false,
    };
}

pub fn visit_optional(visitor: anytype, node: Node.OptionalIndex) void {
    const index = node.unwrap() orelse return;
    visitor.child(index);
}

pub fn visit_pair(visitor: anytype, pair: struct { Node.Index, Node.Index }) void {
    visitor.child(pair[0]);
    visitor.child(pair[1]);
}

pub fn visit_slice(visitor: anytype, nodes: []const Node.Index) void {
    for (nodes) |node| visitor.child(node);
}

pub fn is_while(tag: Node.Tag) bool {
    return switch (tag) {
        .while_simple, .while_cont, .@"while" => true,
        else => false,
    };
}

// The readers of `ast_read.zig`, re-exported so a rule reaches the whole surface through this
// file: it is the entry point every rule imports.

pub const chain_len_max = ast_read.chain_len_max;
pub const Location = ast_read.Location;
pub const token_location = ast_read.token_location;
pub const node_location = ast_read.node_location;
pub const node_start_location = ast_read.node_start_location;
pub const field_name = ast_read.field_name;
pub const chain_text = ast_read.chain_text;
pub const last_segment = ast_read.last_segment;
pub const first_segment = ast_read.first_segment;
pub const segments = ast_read.segments;
pub const has_segment = ast_read.has_segment;
pub const has_segment_ending_with = ast_read.has_segment_ending_with;
pub const has_prefix_at_dot = ast_read.has_prefix_at_dot;
pub const has_any_prefix_at_dot = ast_read.has_any_prefix_at_dot;
pub const is_call = ast_read.is_call;
pub const callee = ast_read.callee;
pub const imported_path = ast_read.imported_path;

// The subtree reads of `ast_scan.zig`, re-exported for the same reason.

pub const deferred_identifiers_max = ast_scan.deferred_identifiers_max;
pub const Comparison = ast_scan.Comparison;
pub const can_fail = ast_scan.can_fail;
pub const mentions = ast_scan.mentions;
pub const compare_identifiers = ast_scan.compare_identifiers;

// Tests.

const testing = std.testing;

/// Counts every node under the root declarations of `source`.
fn count_nodes(source: [:0]const u8) !usize {
    var tree = try Ast.parse(testing.allocator, source, .{});
    defer tree.deinit(testing.allocator);
    const Counter = struct {
        tree: *const Ast,
        count: usize = 0,
        fn child(self: *@This(), node: Node.Index) void {
            self.count += 1;
            for_each_child(self.tree, node, self);
        }
    };
    var counter: Counter = .{ .tree = &tree };
    for (tree.rootDecls()) |declaration| counter.child(declaration);
    return counter.count;
}

/// Counts every node under the root declarations of `source`, reading parameter types as
/// `parameter_types` says.
fn count_nodes_reading(source: [:0]const u8, parameter_types: ParameterTypes) !usize {
    var tree = try Ast.parse(testing.allocator, source, .{});
    defer tree.deinit(testing.allocator);
    const Counter = struct {
        tree: *const Ast,
        parameter_types: ParameterTypes,
        count: usize = 0,
        fn child(self: *@This(), node: Node.Index) void {
            self.count += 1;
            for_each_child_reading(self.tree, node, self.parameter_types, self);
        }
    };
    var counter: Counter = .{ .tree = &tree, .parameter_types = parameter_types };
    for (tree.rootDecls()) |declaration| counter.child(declaration);
    return counter.count;
}

test "for_each_child reaches the expression of an errdefer as it does that of a defer" {
    const with_defer = try count_nodes("fn run() !void {\n    defer close(1);\n}");
    const with_errdefer = try count_nodes("fn run() !void {\n    errdefer close(1);\n}");
    try testing.expectEqual(with_defer, with_errdefer);
}

test "for_each_child reaches every node of a declaration, parameter types included" {
    // fn_decl, fn_proto_multi, the two parameter type identifiers, the return type identifier,
    // block, the return, the add, and its two operands: 10 nodes.
    try testing.expectEqual(10, count_nodes(
        \\fn add(a: u32, b: u32) u32 {
        \\    return a + b;
        \\}
    ));
}

test "simple_prototypes_only reads the return type alone of a prototype with two parameters" {
    const source =
        \\fn add(a: u32, b: u32) u32 {
        \\    return a + b;
        \\}
    ;
    // Every prototype: 10 nodes, as above. Simple prototypes only: the two parameter types of
    // this `fn_proto_multi` are not handed over, so 8.
    try testing.expectEqual(10, count_nodes_reading(source, .every_prototype));
    try testing.expectEqual(8, count_nodes_reading(source, .simple_prototypes_only));
    // A prototype with one parameter is a `fn_proto_simple`, whose parameter both modes read.
    const single = "fn neg(a: i32) i32 {\n    return -a;\n}";
    try testing.expectEqual(
        count_nodes_reading(single, .every_prototype),
        count_nodes_reading(single, .simple_prototypes_only),
    );
}

test "is_extended_prototype names every prototype shape but the simple one" {
    try testing.expect(is_extended_prototype(.fn_proto_multi));
    try testing.expect(is_extended_prototype(.fn_proto_one));
    try testing.expect(is_extended_prototype(.fn_proto));
    try testing.expect(!is_extended_prototype(.fn_proto_simple));
    try testing.expect(!is_extended_prototype(.fn_decl));
}

test "is_while names the three while shapes" {
    try testing.expect(is_while(.while_simple));
    try testing.expect(is_while(.while_cont));
    try testing.expect(is_while(.@"while"));
    try testing.expect(!is_while(.for_simple));
    try testing.expect(!is_while(.if_simple));
}

test {
    _ = ast_read;
    _ = ast_scan;
}
