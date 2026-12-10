//! What element handlers receive, and typed actions. Handlers run between frames, against the
//! tree last painted, so what they point at must live until the next frame is built.

const std = @import("std");
const core = @import("core");
const ev = core.event;

/// A callback with its context: `.of(app, App.onSave)`.
pub fn Handler(comptime E: type) type {
    return struct {
        ctx: *anyopaque,
        f: *const fn (ctx: *anyopaque, e: *E) void,

        pub fn of(ptr: anytype, comptime f: fn (@TypeOf(ptr), *E) void) @This() {
            const P = @TypeOf(ptr);
            return .{ .ctx = @ptrCast(@constCast(ptr)), .f = struct {
                fn call(ctx: *anyopaque, e: *E) void {
                    f(@as(P, @ptrCast(@alignCast(ctx))), e);
                }
            }.call };
        }

        pub fn call(self: @This(), e: *E) void {
            self.f(self.ctx, e);
        }
    };
}

pub const MouseEvent = struct {
    /// In window coordinates.
    x: f32,
    y: f32,
    /// From the top-left of the element the handler is on, before its transforms.
    local: [2]f32 = .{ 0, 0 },
    button: ev.MouseButton = .left,
    /// 1 for a single click, 2 for a double click, and so on.
    clicks: u8 = 1,
    mods: ev.Mods = .{},
    propagate: bool = true,

    /// Keeps the event from the element's ancestors.
    pub fn stop(self: *MouseEvent) void {
        self.propagate = false;
    }
};

pub const KeyEvent = struct {
    code: ev.KeyCode,
    mods: ev.Mods,
    repeat: bool,
    propagate: bool = true,

    /// Keeps the key from the element's ancestors and from the keymap.
    pub fn stop(self: *KeyEvent) void {
        self.propagate = false;
    }
};

pub const ActionId = enum(u64) {
    _,

    pub fn of(comptime T: type) ActionId {
        return comptime @fromBackingInt(std.hash.Wyhash.hash(0, @typeName(T)));
    }
};

/// A command, as keys are bound to: a value of any type, `Action.of(Save{})` or
/// `Action.of(GoToChapter{ .n = 3 })`. Elements handle actions by type.
pub const Action = struct {
    id: ActionId,
    name: []const u8,
    data: *const anyopaque,

    pub fn of(comptime value: anytype) Action {
        const T = @TypeOf(value);
        const Static = struct {
            const v: T = value;
        };
        return .{ .id = .of(T), .name = @typeName(T), .data = &Static.v };
    }

    /// The action's value, if it is a `T`.
    pub fn as(self: Action, comptime T: type) ?*const T {
        return if (self.id == ActionId.of(T)) @ptrCast(@alignCast(self.data)) else null;
    }
};

/// An element's handler for one action type: `.of(Save, app, App.save)`.
pub const ActionHandler = struct {
    id: ActionId,
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, data: *const anyopaque) void,

    pub fn of(comptime T: type, ptr: anytype, comptime f: fn (@TypeOf(ptr), *const T) void) ActionHandler {
        const P = @TypeOf(ptr);
        return .{ .id = .of(T), .ctx = @ptrCast(@constCast(ptr)), .f = struct {
            fn call(ctx: *anyopaque, data: *const anyopaque) void {
                f(@as(P, @ptrCast(@alignCast(ctx))), @ptrCast(@alignCast(data)));
            }
        }.call };
    }

    pub fn call(self: ActionHandler, a: Action) void {
        self.f(self.ctx, a.data);
    }
};

test "actions carry typed values to their handlers" {
    const GoTo = struct { n: u32 };
    const Save = struct {};
    const State = struct {
        got: u32 = 0,
        fn go(s: *@This(), g: *const GoTo) void {
            s.got = g.n;
        }
    };
    var state: State = .{};
    const h: ActionHandler = .of(GoTo, &state, State.go);
    const a = Action.of(GoTo{ .n = 7 });
    try std.testing.expect(a.id == h.id);
    try std.testing.expect(Action.of(Save{}).id != h.id);
    h.call(a);
    try std.testing.expectEqual(@as(u32, 7), state.got);
    try std.testing.expectEqual(@as(u32, 7), a.as(GoTo).?.n);
    try std.testing.expectEqual(null, a.as(Save));
}
