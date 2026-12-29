//! The generic rules. Each is configured by the project that runs it: `Rule(config)` returns a type
//! with the `name` and `check` the driver dispatches to.

pub const forbidden_references = @import("forbidden_references.zig");
pub const file_length = @import("file_length.zig");
pub const magic_numbers = @import("magic_numbers.zig");
pub const denied_words = @import("denied_words.zig");
pub const unbounded_loop = @import("unbounded_loop.zig");
pub const relative_import = @import("relative_import.zig");
pub const defer_order = @import("defer_order.zig");
pub const unreleased_acquire = @import("unreleased_acquire.zig");
pub const markdown = @import("markdown.zig");
pub const static_alignment = @import("static_alignment.zig");
pub const global_state = @import("global_state.zig");
pub const undefined_fill = @import("undefined_fill.zig");
pub const type_function_suffix = @import("type_function_suffix.zig");
pub const kept_options_pointer = @import("kept_options_pointer.zig");
pub const slow_std = @import("slow_std.zig");
pub const fuzz_seeds = @import("fuzz_seeds.zig");
pub const threads_and_locks = @import("threads_and_locks.zig");
pub const thread_local = @import("thread_local.zig");
pub const dependency_pins = @import("dependency_pins.zig");
pub const standard_terms = @import("standard_terms.zig");

test {
    _ = forbidden_references;
    _ = file_length;
    _ = magic_numbers;
    _ = denied_words;
    _ = unbounded_loop;
    _ = relative_import;
    _ = defer_order;
    _ = unreleased_acquire;
    _ = markdown;
    _ = static_alignment;
    _ = global_state;
    _ = undefined_fill;
    _ = type_function_suffix;
    _ = kept_options_pointer;
    _ = slow_std;
    _ = fuzz_seeds;
    _ = threads_and_locks;
    _ = thread_local;
    _ = dependency_pins;
    _ = standard_terms;
}
