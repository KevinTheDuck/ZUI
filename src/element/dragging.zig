//! Drag and drop. A box with `.drag` carries a value of any type; boxes with a `.drops` handler
//! for that type take it:
//!
//!   ui.div(cx, .{ .key = .of(card.id), .drag = .of(cx, CardRef{ .id = card.id }) })
//!   ui.div(cx, .{ .drops = &.{.on(cx, self, Board.place, .{column})} })
//!
//!   fn place(self: *Board, cx: *EventCx, drop: *const zui.Drop(CardRef), column: u32) void
//!
//! A translucent copy of the box follows the pointer. To show something else, turn it off with
//! `.drag_ghost = false` and render an overlay at the pointer while `cx.dragged(CardRef)` gives
//! the value. Files and text dragged in from other apps drop as `Files` and `DroppedText`.
//!
//! A box with `.drag_out` gives other apps files or text once it is dragged out of the window:
//! `.drag_out = .{ .files = &.{path} }`.
//!
//! While a drag is on, the box it came from has the `dragging` state, boxes that take the value
//! have `can_drop`, and the one it would drop on has `drag_over`. Escape cancels it.

const std = @import("std");
const core = @import("core");
const events = @import("events.zig");
const ui = @import("ui.zig");

/// What a box carries when dragged: `.of(cx, value)`.
pub const Item = struct {
    id: Id,
    data: *const anyopaque,
    size: usize,
    alignment: std.mem.Alignment,

    pub const Id = enum(u64) {
        _,

        pub fn of(comptime T: type) Id {
            return @fromBackingInt(@backingInt(events.ActionId.of(T)));
        }
    };

    /// `value`, copied; what a slice or pointer in it points to must outlive the drag, during
    /// which views render again, so carry ids rather than strings made by `ui.fmt`.
    pub fn of(cx: anytype, value: anytype) Item {
        const b = ui.buildOf(cx);
        const T = @TypeOf(value);
        const p = b.arena.create(T) catch {
            b.failed = true;
            return .{ .id = .of(void), .data = undefined, .size = 0, .alignment = .@"1" };
        };
        p.* = value;
        return at(p);
    }

    /// The item `ptr` points to, not copied.
    pub fn at(ptr: anytype) Item {
        const T = @typeInfo(@TypeOf(ptr)).pointer.child;
        return .{ .id = .of(T), .data = ptr, .size = @sizeOf(T), .alignment = .of(T) };
    }

    /// The value, if it is a `T`.
    pub fn as(self: Item, comptime T: type) ?*const T {
        return if (self.id == Id.of(T)) @ptrCast(@alignCast(self.data)) else null;
    }
};

/// Files dropped from another app: `fn add(self: *View, cx: *EventCx, drop: *const zui.Drop(zui.Files)) void`.
pub const Files = struct {
    /// Valid during the callback.
    paths: []const []const u8,
};

/// Text dropped from another app. Inputs take it on their own.
pub const DroppedText = struct {
    /// Valid during the callback.
    text: []const u8,
};

/// What a `.drops` handler receives.
pub fn Drop(comptime T: type) type {
    return struct {
        /// Valid during the callback.
        item: *const T,
        /// In window coordinates.
        x: f32,
        y: f32,
        /// From the top-left of the element the handler is on, before its transforms.
        local: [2]f32,
        /// The size of the element the handler is on.
        size: [2]f32,
        /// The keys held at the drop: apps often copy with Ctrl and move without.
        mods: core.event.Mods,

        pub const Item = T;
    };
}

/// Where something drops, before the handler gives its item a type.
pub const Dropping = struct {
    item: Item,
    x: f32,
    y: f32,
    local: [2]f32,
    size: [2]f32,
    mods: core.event.Mods,

    pub fn as(self: *const Dropping, comptime T: type) Drop(T) {
        return .{ .item = self.item.as(T).?, .x = self.x, .y = self.y, .local = self.local, .size = self.size, .mods = self.mods };
    }
};

/// An element's handler for the drops of one type.
pub const DropHandler = struct {
    id: Item.Id,
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, d: *const Dropping) void,

    pub fn of(comptime T: type, ptr: anytype, comptime f: fn (@TypeOf(ptr), *const Drop(T)) void) DropHandler {
        const P = @TypeOf(ptr);
        return .{ .id = .of(T), .ctx = @ptrCast(@constCast(ptr)), .f = struct {
            fn call(ctx: *anyopaque, d: *const Dropping) void {
                const drop = d.as(T);
                f(@as(P, @ptrCast(@alignCast(ctx))), &drop);
            }
        }.call };
    }

    /// A view's method bound for the drops it takes (`*const Drop(T)`), as `Handler.on` binds:
    /// `.drops = &.{.on(cx, self, Board.place, .{column})}`.
    pub fn on(cx: anytype, ptr: anytype, comptime f: anytype, args: anytype) DropHandler {
        return cx.bindDrop(ptr, f, args);
    }

    pub fn on0(cx: anytype, ptr: anytype, comptime f: anytype) DropHandler {
        return cx.bindDrop(ptr, f, .{});
    }
};

/// Something is dragged over an element, or left it. It bubbles.
pub const DragEvent = struct {
    /// What is dragged; null for what comes from another app, which tells only on the drop.
    item: ?Item,
    x: f32,
    y: f32,
    local: [2]f32 = .{ 0, 0 },
    size: [2]f32 = .{ 0, 0 },
    mods: core.event.Mods = .{},
    propagate: bool = true,
    refused: bool = false,

    /// What is dragged, if it is a `T`.
    pub fn as(self: *const DragEvent, comptime T: type) ?*const T {
        return if (self.item) |i| i.as(T) else null;
    }

    pub fn stop(self: *DragEvent) void {
        self.propagate = false;
    }

    /// Keeps the item from dropping on this element, here and now: a full column. One around
    /// it may still take it.
    pub fn refuse(self: *DragEvent) void {
        self.refused = true;
    }
};

/// A drag of the element ended.
pub const DragEndEvent = struct {
    /// Whether something took it, another app included; false when it was let go elsewhere or canceled.
    dropped: bool,
};

test "items give their value back by type" {
    const Card = struct { id: u32 };
    const Tag = struct { id: u32 };
    const card: Card = .{ .id = 7 };
    const item: Item = .at(&card);
    try std.testing.expectEqual(@as(u32, 7), item.as(Card).?.id);
    try std.testing.expectEqual(null, item.as(Tag));
}
