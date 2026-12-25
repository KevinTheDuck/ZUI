//! Drag and drop. An element with `.drag` carries a value of any type. Elements with a `.drops`
//! handler for that type accept it:
//!
//!   ui.div(cx, .{ .key = .of(card.id), .drag = .of(cx, CardRef{ .id = card.id }) })
//!   ui.div(cx, .{ .drops = &.{.on(cx, self, Board.place, .{column})} })
//!
//!   fn place(self: *Board, cx: *EventCx, drop: *const zui.Drop(CardRef), column: u32) void
//!
//! By default a translucent copy of the element follows the pointer. To display a custom preview,
//! set `.drag_ghost = false` and render an overlay at the pointer while `cx.dragged(CardRef)`
//! returns a value. Files and text from other apps are received as `Files` and `DroppedText`.
//!
//! `.drag_out` provides files or text to other apps: `.drag_out = .{ .files = &.{path} }`.
//!
//! During a drag, the source has the `dragging` state, elements that accept the value have
//! `can_drop`, and the accepting element under the pointer has `drag_over`. Escape cancels the
//! drag.

const std = @import("std");
const core = @import("core");
const events = @import("events.zig");
const ui = @import("ui.zig");

/// The value carried by a dragged element: `.of(cx, value)`.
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

    /// Copies `value`. Memory it points to is not copied and must outlive the drag, during which
    /// views may render again. Use ids instead of strings created with `ui.fmt`.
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

    /// Creates an item from a pointer, without copying the value.
    pub fn at(ptr: anytype) Item {
        const T = @typeInfo(@TypeOf(ptr)).pointer.child;
        return .{ .id = .of(T), .data = ptr, .size = @sizeOf(T), .alignment = .of(T) };
    }

    /// Returns the value if its type is `T`, otherwise null.
    pub fn as(self: Item, comptime T: type) ?*const T {
        return if (self.id == Id.of(T)) @ptrCast(@alignCast(self.data)) else null;
    }
};

/// Files dropped from another app: `fn add(self: *View, cx: *EventCx, drop: *const
/// zui.Drop(zui.Files)) void`.
pub const Files = struct {
    /// Valid during the callback.
    paths: []const []const u8,
};

/// Text dropped from another app. Inputs accept it automatically.
pub const DroppedText = struct {
    /// Valid during the callback.
    text: []const u8,
};

/// The event passed to a drop handler.
pub fn Drop(comptime T: type) type {
    return struct {
        /// Valid during the callback.
        item: *const T,
        /// The pointer position in window coordinates.
        x: f32,
        y: f32,
        /// The pointer position relative to the top left corner of the element, before transforms.
        local: [2]f32,
        /// The size of the element.
        size: [2]f32,
        /// The modifier keys held during the drop. By convention, Ctrl copies instead of moving.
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

/// Sent while a value is dragged over an element, and when it leaves. Propagates to ancestors.
pub const DragEvent = struct {
    /// The dragged value, or null for data from another app, which is available only on drop.
    item: ?Item,
    x: f32,
    y: f32,
    local: [2]f32 = .{ 0, 0 },
    size: [2]f32 = .{ 0, 0 },
    mods: core.event.Mods = .{},
    propagate: bool = true,
    refused: bool = false,

    /// Returns the dragged value if its type is `T`, otherwise null.
    pub fn as(self: *const DragEvent, comptime T: type) ?*const T {
        return if (self.item) |i| i.as(T) else null;
    }

    pub fn stop(self: *DragEvent) void {
        self.propagate = false;
    }

    /// Rejects the drop at this position. Ancestors can still accept it.
    pub fn refuse(self: *DragEvent) void {
        self.refused = true;
    }
};

/// Sent to the dragged element when the drag ends.
pub const DragEndEvent = struct {
    /// Whether the value was accepted, including by another app.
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
