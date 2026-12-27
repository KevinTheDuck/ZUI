//! A stable sort: what is equal keeps its order.

const std = @import("std");

/// Sorts, leaving those of equal rank in order.
///
/// Never inlined, as it keeps a buffer of 512 items on the stack: in a function that calls itself
/// for every box, that would be there for each of them.
pub noinline fn stableSort(comptime T: type, items: []T, comptime less: fn (void, T, T) bool) void {
    if (items.len > 1) std.sort.block(T, items, {}, less);
}
