//! What element handlers receive, and typed actions. Handlers run between frames, against the
//! tree last painted, so what they point at must live until the next frame is built.

const std = @import("std");
const core = @import("core");
const ev = core.event;
const scene = @import("scene");

/// A callback with its context: `.of(app, App.onSave)`.
pub fn Handler(comptime E: type) type {
    return struct {
        ctx: *anyopaque,
        f: *const fn (ctx: *anyopaque, e: *E) void,
        /// How many bytes at `ctx` are what `on` bound, in the render's memory; 0 for `of`.
        bound: u32 = 0,

        /// What `on` binds starts at no stricter a multiple.
        pub const max_align = 16;

        /// A copy that outlives the render that bound it, for what keeps a handler and calls
        /// it later. Strings in its `args` are not copied. Free it with `drop`.
        pub fn keep(self: @This(), gpa: std.mem.Allocator) error{OutOfMemory}!@This() {
            if (self.bound == 0) return self;
            const mem = try gpa.alignedAlloc(u8, .fromByteUnits(max_align), self.bound);
            @memcpy(mem, @as([*]const u8, @ptrCast(self.ctx))[0..self.bound]);
            return .{ .ctx = mem.ptr, .f = self.f, .bound = self.bound };
        }

        pub fn drop(self: @This(), gpa: std.mem.Allocator) void {
            if (self.bound == 0) return;
            gpa.free(@as([*]align(max_align) u8, @ptrCast(@alignCast(self.ctx)))[0..self.bound]);
        }

        pub fn of(ptr: anytype, comptime f: fn (@TypeOf(ptr), *E) void) @This() {
            const P = @TypeOf(ptr);
            return .{ .ctx = @ptrCast(@constCast(ptr)), .f = struct {
                fn call(ctx: *anyopaque, e: *E) void {
                    f(@as(P, @ptrCast(@alignCast(ctx))), e);
                }
            }.call };
        }

        /// A view's method bound for this event: `.on_click = .on(cx, self, View.save, .{})`.
        /// `f` takes `ptr`, then `*EventCx` if it wants one, then the event if it wants it,
        /// then `args`'s fields, which are copied. `ptr` must outlive the view, as its own
        /// `self` does.
        pub fn on(cx: anytype, ptr: anytype, comptime f: anytype, args: anytype) @This() {
            return cx.bindHandler(E, ptr, f, args);
        }

        /// `on` with no `args`: `.on_dismiss = .on0(cx, self, View.close)`.
        pub fn on0(cx: anytype, ptr: anytype, comptime f: anytype) @This() {
            return cx.bindHandler(E, ptr, f, .{});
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
    /// The size of the element the handler is on: `local[0] / size[0]` is how far across.
    size: [2]f32 = .{ 0, 0 },
    /// The part of a canvas the pointer is on, as its drawing numbered it: see `Canvas.region`.
    region: ?usize = null,
    /// On a move, the button held down, as `buttons`: while it is, moves go to the box it
    /// pressed, wherever the pointer is, which is how a slider's thumb is dragged.
    held: ?ev.MouseButton = null,
    button: ev.MouseButton = .left,
    /// 1 for a single click, 2 for a double click, and so on.
    clicks: u8 = 1,
    mods: ev.Mods = .{},
    propagate: bool = true,
    /// On a press: it closed an overlay it was outside of, as a menu.
    dismissed: bool = false,
    /// A press leaves the window's text selection as it is: see `keepSelection`.
    keeps_selection: bool = false,

    /// Keeps the event from the element's ancestors.
    pub fn stop(self: *MouseEvent) void {
        self.propagate = false;
    }

    /// Keeps a press from starting or clearing a text selection, or the drag of a box with
    /// `.drag`, as `preventDefault` on `mousedown` does in a browser: for a press that starts a
    /// drag of its own.
    pub fn keepSelection(self: *MouseEvent) void {
        self.keeps_selection = true;
    }
};

/// The wheel turned over an element. It bubbles; `preventScroll` keeps boxes from scrolling,
/// as `preventDefault` does.
pub const WheelEvent = struct {
    x: f32,
    y: f32,
    local: [2]f32 = .{ 0, 0 },
    /// In pixels, 120 a notch, positive down and to the right; Shift turns a vertical wheel
    /// sideways.
    dx: f32,
    dy: f32,
    mods: ev.Mods = .{},
    propagate: bool = true,
    scroll: bool = true,

    pub fn stop(self: *WheelEvent) void {
        self.propagate = false;
    }

    pub fn preventScroll(self: *WheelEvent) void {
        self.scroll = false;
    }
};

pub const GesturePhase = enum { start, move, end, cancel };

/// A drag of the pointer over an element with the primary button, from where it was pressed:
/// what moves a map, a sheet or a divider. It starts once the pointer has moved a little, goes to
/// the innermost element that asks wherever the pointer is, and no click follows. `cancel` ends
/// it when the window loses focus.
pub const PanEvent = struct {
    phase: GesturePhase,
    /// In window coordinates.
    x: f32,
    y: f32,
    local: [2]f32 = .{ 0, 0 },
    size: [2]f32 = .{ 0, 0 },
    /// How far since the last event, and since the press.
    delta: [2]f32,
    total: [2]f32,
    /// In pixels a second: at the end, how hard it was thrown.
    velocity: [2]f32,
    mods: ev.Mods = .{},
};

/// Two fingers spread or closed on a touchpad, or the wheel turned with Ctrl, over an element.
/// It bubbles.
pub const PinchEvent = struct {
    phase: GesturePhase,
    /// How much larger since the last event: 1.1 is a tenth. Multiply a zoom by it.
    scale: f32 = 1,
    /// Where the pointer is, which a zoom keeps in place, in window coordinates and `local` ones.
    x: f32,
    y: f32,
    local: [2]f32 = .{ 0, 0 },
    size: [2]f32 = .{ 0, 0 },
    mods: ev.Mods = .{},
    propagate: bool = true,

    pub fn stop(self: *PinchEvent) void {
        self.propagate = false;
    }
};

/// Focus came to an element or left it. It does not bubble.
pub const FocusEvent = struct {
    /// Whether it came from the keyboard, as `:focus-visible` shows it.
    visible: bool = false,
};

/// A scroll container's position changed, from the user or from code.
pub const ScrollEvent = struct {
    offset: [2]f32,
};

/// A box's content box changed size, or was laid out for the first time, as a
/// `ResizeObserver` tells it: after the frame is painted, so a view that renders again to
/// fit draws its next frame.
pub const ResizeEvent = struct {
    size: [2]f32,
};

/// What closes an overlay: a press outside it and its anchor, or Escape that nothing inside
/// handled, for the topmost one.
pub const DismissEvent = struct {
    reason: Reason,

    /// `done`: it did what it is for, as a command palette that ran a command.
    pub const Reason = enum { outside_press, escape, done };
};

/// A transition or animation on the element ended, as `transitionend` and `animationend`.
pub const MotionEvent = struct {
    /// For an animation, which of the element's animations, in `animation` order.
    index: u32 = 0,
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

/// Committed UTF-8 text from the keyboard or IME; `text` is only valid during the callback.
/// An input's text changed; `text` is its value, valid during the callback.
pub const ChangeEvent = struct {
    text: []const u8,
};

/// A click on a link span of rich text: the span's `link`, and where the pointer was.
pub const LinkEvent = struct {
    link: u32,
    /// In window coordinates.
    x: f32 = 0,
    y: f32 = 0,
    /// In the handler's box, before its transforms.
    local: [2]f32 = .{ 0, 0 },
    propagate: bool = true,

    pub fn stop(self: *LinkEvent) void {
        self.propagate = false;
    }
};

/// A text selection ended (the button came up, or all was selected) or was cleared. It goes
/// to the text box the selection started in and up through what holds it.
pub const SelectEvent = struct {
    /// What is selected, as copying it gives it; empty when it was cleared. Valid during the
    /// callback.
    text: []const u8,
    /// Around the highlight, in window coordinates; null when cleared.
    bounds: ?scene.Bounds,
    propagate: bool = true,

    pub fn stop(self: *SelectEvent) void {
        self.propagate = false;
    }
};

/// Enter in an input; `text` is its value, valid during the callback.
pub const SubmitEvent = struct {
    text: []const u8,
};

/// The caret of an input moved, or its selection or text changed.
pub const CaretEvent = struct {
    /// The selection, in bytes; the same when nothing is selected.
    start: u32,
    end: u32,
    /// The caret: one of them.
    head: u32,
    /// Where it is, from 1, the column in characters.
    line: u32,
    column: u32,
    /// Its box in the window.
    bounds: scene.Bounds,
};

pub const TextInputEvent = struct {
    text: []const u8,
    propagate: bool = true,

    pub fn stop(self: *TextInputEvent) void {
        self.propagate = false;
    }
};

/// Active IME composition string; `text` is only valid during the callback.
pub const TextEditingEvent = struct {
    text: []const u8,
    start: i32,
    length: i32,
    propagate: bool = true,

    pub fn stop(self: *TextEditingEvent) void {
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
    /// Compares two values of its type.
    same: *const fn (a: *const anyopaque, b: *const anyopaque) bool,

    pub fn of(comptime value: anytype) Action {
        const T = @TypeOf(value);
        const Static = struct {
            const v: T = value;
        };
        return .{ .id = .of(T), .name = @typeName(T), .data = &Static.v, .same = Same(T).f };
    }

    /// An action made at run time, whose value `ptr` points to: dispatched from a handler,
    /// `cx.dispatch(.at(&OpenFile{ .id = id }))`, the value need only last the call.
    pub fn at(ptr: anytype) Action {
        const T = @typeInfo(@TypeOf(ptr)).pointer.child;
        return .{ .id = .of(T), .name = @typeName(T), .data = ptr, .same = Same(T).f };
    }

    /// Whether both are the same type with the same value.
    pub fn eql(a: Action, b: Action) bool {
        return a.id == b.id and (a.data == b.data or a.same(a.data, b.data));
    }

    fn Same(comptime T: type) type {
        return struct {
            fn f(a: *const anyopaque, b: *const anyopaque) bool {
                return std.meta.eql(@as(*const T, @ptrCast(@alignCast(a))).*, @as(*const T, @ptrCast(@alignCast(b))).*);
            }
        };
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

    /// A view's method bound for the action type it takes (`*const Save`), as `Handler.on`
    /// binds: `.actions = &.{.on0(cx, self, View.save)}`.
    pub fn on(cx: anytype, ptr: anytype, comptime f: anytype, args: anytype) ActionHandler {
        return cx.bindAction(ptr, f, args);
    }

    pub fn on0(cx: anytype, ptr: anytype, comptime f: anytype) ActionHandler {
        return cx.bindAction(ptr, f, .{});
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

test "actions are the same by what they hold, not the bytes between" {
    const Go = struct { a: u8, b: u32 };
    var x: Go = undefined;
    var y: Go = undefined;
    @memset(std.mem.asBytes(&x), 0xaa);
    @memset(std.mem.asBytes(&y), 0x55);
    x.a = 1;
    x.b = 2;
    y.a = 1;
    y.b = 2;
    try std.testing.expect(Action.at(&x).eql(.at(&y)));
    y.b = 3;
    try std.testing.expect(!Action.at(&x).eql(.at(&y)));
}
