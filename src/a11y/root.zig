//! A window as assistive technology sees it: what there is by role, name, value and state, built
//! from the element tree (`Tree`), and what a screen reader does to it, through `input`.

pub const Tree = @import("Tree.zig");
pub const Node = Tree.Node;
pub const Readers = @import("Readers.zig").Readers;
pub const Place = @import("Readers.zig").Place;

test {
    _ = Tree;
    _ = @import("Readers.zig");
}
