//! Events passed to handlers, and actions. Handlers are called between frames.

const std = @import("std");
const core = @import("core");
const ev = core.event;
const scene = @import("scene");

/// A callback with a context pointer: `.of(app, App.onSave)`.
pub fn Handler(comptime E: type) type {
    return struct {
        ctx: *anyopaque,
        f: *const fn (ctx: *anyopaque, e: *E) void,
        /// The size of the arguments bound by `on`, in bytes. 0 for `of`.
        bound: u32 = 0,

        /// Does nothing.
        pub const ignore: @This() = .{ .ctx = @ptrCast(@constCast(&{})), .f = struct {
            fn call(_: *anyopaque, _: *E) void {}
        }.call };

        /// The maximum alignment of the arguments bound by `on`.
        pub const max_align = 16;

        /// Returns a copy that remains valid after the render that created it, for storing a
        /// handler. Strings in the arguments are not copied. Release it with `drop`.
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

        /// Binds a method of a view, in `render` or in an event handler: `.on_click = .on(cx, self,
        /// View.save, .{})`. The parameters of
        /// `f` are `ptr`, an optional `*EventCx`, the optional event, and the values in `args`,
        /// which are copied. `ptr` must outlive the view.
        pub fn on(cx: anytype, ptr: anytype, comptime f: anytype, args: anytype) @This() {
            return cx.bindHandler(E, ptr, f, args);
        }

        /// Binds a method without arguments: `.on_dismiss = .on0(cx, self, View.close)`.
        pub fn on0(cx: anytype, ptr: anytype, comptime f: anytype) @This() {
            return cx.bindHandler(E, ptr, f, .{});
        }

        pub fn call(self: @This(), e: *E) void {
            self.f(self.ctx, e);
        }
    };
}

pub const MouseEvent = struct {
    /// The pointer position in window coordinates.
    x: f32,
    y: f32,
    /// The pointer position relative to the top left corner of the element, before transforms.
    local: [2]f32 = .{ 0, 0 },
    /// The size of the element.
    size: [2]f32 = .{ 0, 0 },
    /// The distance a move covered since the previous one.
    delta: [2]f32 = .{ 0, 0 },
    /// The canvas region under the pointer. See `Canvas.region`.
    region: ?usize = null,
    /// The button held during a move. While a button is held, moves are sent to the element that
    /// was pressed.
    held: ?ev.MouseButton = null,
    button: ev.MouseButton = .left,
    /// The number of consecutive clicks: 2 for a double click.
    clicks: u8 = 1,
    mods: ev.Mods = .{},
    propagate: bool = true,
    /// Whether this press closed an overlay by clicking outside of it.
    dismissed: bool = false,
    /// Whether the press preserves the text selection. See `keepSelection`.
    keeps_selection: bool = false,
    /// Whether the press leaves the focus where it was. See `keepFocus`.
    keeps_focus: bool = false,

    /// Stops propagation to ancestors.
    pub fn stop(self: *MouseEvent) void {
        self.propagate = false;
    }

    /// Prevents a press from starting or clearing a text selection and from starting a drag.
    /// Equivalent to `preventDefault` on `mousedown` in a browser.
    pub fn keepSelection(self: *MouseEvent) void {
        self.keeps_selection = true;
    }

    /// Leaves the focus where it was before this press. In `on_mouse_down` of a toolbar, it keeps
    /// single-key shortcuts working after one of its buttons is clicked. The buttons can still be
    /// focused with Tab.
    pub fn keepFocus(self: *MouseEvent) void {
        self.keeps_focus = true;
    }
};

/// A wheel event. Propagates to ancestors. `preventScroll` prevents scroll containers from
/// scrolling.
pub const WheelEvent = struct {
    x: f32,
    y: f32,
    local: [2]f32 = .{ 0, 0 },
    /// The distance in pixels, with 120 per notch. Positive values scroll right and down. Shift
    /// converts vertical into horizontal scrolling.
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

/// A drag gesture with the primary button. It starts when the pointer has moved a few pixels after
/// a press and is sent to the innermost element with a handler, wherever the pointer moves. No
/// click follows. The `cancel` phase is sent if the window loses focus.
pub const PanEvent = struct {
    phase: GesturePhase,
    /// The pointer position in window coordinates.
    x: f32,
    y: f32,
    local: [2]f32 = .{ 0, 0 },
    size: [2]f32 = .{ 0, 0 },
    /// The distance since the previous event.
    delta: [2]f32,
    /// The distance since the press.
    total: [2]f32,
    /// The velocity in pixels per second.
    velocity: [2]f32,
    mods: ev.Mods = .{},
};

/// A pinch gesture on a touchpad or touch screen, or a wheel event with Ctrl. Propagates to
/// ancestors.
pub const PinchEvent = struct {
    phase: GesturePhase,
    /// The scale factor relative to the previous event.
    scale: f32 = 1,
    /// The pointer position in window coordinates. `local` is relative to the element.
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

/// Sent when an element gains or loses focus. Does not propagate.
pub const FocusEvent = struct {
    /// Whether focus was moved with the keyboard, as for `:focus-visible`.
    visible: bool = false,
};

/// Sent when the position of a scroll container changes, by the user or by code.
pub const ScrollEvent = struct {
    offset: [2]f32,
};

/// Sent when the content box of an element is laid out for the first time or changes size. Sent
/// after the frame is painted, so changes made by the handler appear in the next frame.
pub const ResizeEvent = struct {
    size: [2]f32,
};

/// Sent to the topmost overlay on a press outside of it and its anchor, or when Escape is pressed.
pub const DismissEvent = struct {
    reason: Reason,

    /// `done` is used by components that close after completing, such as the command palette.
    pub const Reason = enum { outside_press, escape, done };
};

/// Sent when a transition or animation of the element ends.
pub const MotionEvent = struct {
    /// The index of the animation in the style's `animation` list.
    index: u32 = 0,
};

pub const KeyEvent = struct {
    code: ev.KeyCode,
    mods: ev.Mods,
    repeat: bool,
    propagate: bool = true,

    /// Stops propagation to ancestors and prevents key bindings from being matched.
    pub fn stop(self: *KeyEvent) void {
        self.propagate = false;
    }
};

/// Sent when the text of an input changes. `text` is the new value and is valid during the
/// callback.
pub const ChangeEvent = struct {
    text: []const u8,
};

/// Sent when a link span of rich text is clicked.
pub const LinkEvent = struct {
    link: u32,
    /// The pointer position in window coordinates.
    x: f32 = 0,
    y: f32 = 0,
    /// The pointer position relative to the element with the handler, before transforms.
    local: [2]f32 = .{ 0, 0 },
    propagate: bool = true,

    pub fn stop(self: *LinkEvent) void {
        self.propagate = false;
    }
};

/// Sent when a text selection ends or is cleared. Propagates from the text element in which the
/// selection started.
pub const SelectEvent = struct {
    /// The selected text, or an empty string if the selection was cleared. Valid during the
    /// callback.
    text: []const u8,
    /// The bounds of the selection in window coordinates, or null if it was cleared.
    bounds: ?scene.Bounds,
    propagate: bool = true,

    pub fn stop(self: *SelectEvent) void {
        self.propagate = false;
    }
};

/// Sent when Enter is pressed in an input. `text` is the value and is valid during the callback.
pub const SubmitEvent = struct {
    text: []const u8,
};

/// Sent when the caret, selection or text of an input changes.
pub const CaretEvent = struct {
    /// The start of the selection, as a byte offset. Equal to `end` if nothing is selected.
    start: u32,
    end: u32,
    /// The position of the caret. Equal to `start` or `end`.
    head: u32,
    /// The line and column of the caret, starting at 1. The column is counted in characters.
    line: u32,
    column: u32,
    /// The bounds of the caret in window coordinates.
    bounds: scene.Bounds,
};

pub const TextInputEvent = struct {
    text: []const u8,
    /// How many characters before and after the selection the text also replaces, as when a phone's
    /// keyboard corrects a word. Always 0 on desktops.
    before: u32 = 0,
    after: u32 = 0,
    propagate: bool = true,

    pub fn stop(self: *TextInputEvent) void {
        self.propagate = false;
    }
};

/// Sent while text is being composed with an IME. `text` is valid during the callback.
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

/// A type-erased command: `Action.of(Save{})` or `Action.of(GoToChapter{ .n = 3 })`. Actions are
/// matched to handlers by type.
pub const Action = struct {
    id: ActionId,
    name: []const u8,
    data: *const anyopaque,
    /// Compares two values of the action's type.
    same: *const fn (a: *const anyopaque, b: *const anyopaque) bool,

    pub fn of(comptime value: anytype) Action {
        const T = @TypeOf(value);
        const Static = struct {
            const v: T = value;
        };
        return .{ .id = .of(T), .name = @typeName(T), .data = &Static.v, .same = Same(T).f };
    }

    /// Creates an action from a pointer to a value: `cx.dispatch(.at(&OpenFile{ .id = id }))`. The
    /// value must remain valid while the action is dispatched.
    pub fn at(ptr: anytype) Action {
        const T = @typeInfo(@TypeOf(ptr)).pointer.child;
        return .{ .id = .of(T), .name = @typeName(T), .data = ptr, .same = Same(T).f };
    }

    /// Returns whether both actions have the same type and value.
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

    /// Returns the value if its type is `T`, otherwise null.
    pub fn as(self: Action, comptime T: type) ?*const T {
        return if (self.id == ActionId.of(T)) @ptrCast(@alignCast(self.data)) else null;
    }
};

/// A handler for one action type: `.of(Save, app, App.save)`.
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

    /// Binds a method of a view that takes the action by pointer (`*const Save`): `.actions =
    /// &.{.on0(cx, self, View.save)}`. See `Handler.on`.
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
