//! Element builders: `ui.div(cx, .{ .class = &.{cls.btn} }).child(ui.text(cx, .{}, "Save"))`.
//! Elements go to the frame arena. Builders never fail: when the arena is out of memory they
//! return `none`, and the frame reports it once the tree is built.

const std = @import("std");
const style = @import("style");
const scene = @import("scene");
const Element = @import("Element.zig");
const events = @import("events.zig");
const Scroll = @import("Scroll.zig");

/// What builders allocate from: the frame arena, and whether an allocation failed.
pub const Build = struct {
    arena: std.mem.Allocator,
    failed: bool = false,
};

pub const Options = struct {
    key: Element.Key = .none,
    /// Shared styles, applied in order; they must outlive the frame (they are usually consts).
    class: []const style.Style = &.{},
    /// This element's own style, copied into the frame arena.
    style: ?style.Style = null,
    selected: bool = false,
    /// Disabled elements still hover, but take no focus and run no handlers.
    disabled: bool = false,
    focus: Element.Key = .none,
    /// A position the view keeps for this scroll container, to scroll from code.
    scroll: ?*Scroll = null,
    window_region: Element.WindowRegion = .none,
    key_context: ?[]const u8 = null,
    on_click: ?events.Handler(events.MouseEvent) = null,
    on_mouse_down: ?events.Handler(events.MouseEvent) = null,
    on_mouse_up: ?events.Handler(events.MouseEvent) = null,
    on_mouse_move: ?events.Handler(events.MouseEvent) = null,
    on_key_down: ?events.Handler(events.KeyEvent) = null,
    on_key_down_capture: ?events.Handler(events.KeyEvent) = null,
    on_mouse_down_capture: ?events.Handler(events.MouseEvent) = null,
    /// Copied into the frame arena.
    actions: []const events.ActionHandler = &.{},
};

const none_element: Element = .{ .kind = .none };
/// An element that is not there: `if (open) panel else ui.none`.
pub const none: *const Element = &none_element;

/// The `Build` of a context: a `*Build`, or anything with a `build: *Build` field.
/// A handler that calls `f(ptr, event, args...)`, the arguments copied into the frame arena:
/// `.on_click = ui.bind(cx, self, Rail.select, .{i})` for
/// `fn select(self: *Rail, e: *MouseEvent, i: usize) void`.
pub fn bind(cx: anytype, ptr: anytype, comptime f: anytype, args: anytype) events.Handler(BoundEvent(f)) {
    const E = BoundEvent(f);
    const Bound = struct {
        ptr: @TypeOf(ptr),
        args: @TypeOf(args),

        fn call(ctx: *anyopaque, e: *E) void {
            const self: *const @This() = @ptrCast(@alignCast(ctx));
            @call(.auto, f, .{ self.ptr, e } ++ self.args);
        }

        fn ignore(_: *anyopaque, _: *E) void {}
    };
    const b = buildOf(cx);
    const bound = b.arena.create(Bound) catch {
        b.failed = true;
        return .{ .ctx = undefined, .f = Bound.ignore };
    };
    bound.* = .{ .ptr = ptr, .args = args };
    return .{ .ctx = bound, .f = Bound.call };
}

fn BoundEvent(comptime f: anytype) type {
    return @typeInfo(@typeInfo(@TypeOf(f)).@"fn".param_types[1].?).pointer.child;
}

fn buildOf(cx: anytype) *Build {
    return if (@TypeOf(cx) == *Build) cx else cx.build;
}

fn make(cx: anytype, kind: Element.Kind, opts: Options) *Element {
    const b = buildOf(cx);
    const e = b.arena.create(Element) catch {
        b.failed = true;
        return @constCast(none);
    };
    const own: ?*const style.Style = if (opts.style) |s| blk: {
        const p = b.arena.create(style.Style) catch {
            b.failed = true;
            return @constCast(none);
        };
        p.* = s;
        break :blk p;
    } else null;
    const actions = b.arena.dupe(events.ActionHandler, opts.actions) catch {
        b.failed = true;
        return @constCast(none);
    };
    e.* = .{
        .kind = kind,
        .key = opts.key,
        .class = opts.class,
        .style = own,
        .selected = opts.selected,
        .disabled = opts.disabled,
        .focus = opts.focus,
        .scroll = opts.scroll,
        .window_region = opts.window_region,
        .key_context = opts.key_context,
        .on_click = opts.on_click,
        .on_mouse_down = opts.on_mouse_down,
        .on_mouse_up = opts.on_mouse_up,
        .on_mouse_move = opts.on_mouse_move,
        .on_key_down = opts.on_key_down,
        .on_key_down_capture = opts.on_key_down_capture,
        .on_mouse_down_capture = opts.on_mouse_down_capture,
        .actions = actions,
    };
    return e;
}

/// A box: a layout container with a background, border, shadow and clip.
pub fn div(cx: anytype, opts: Options) *Element {
    return make(cx, .div, opts);
}

/// A box of text. The text must live until the frame is painted.
pub fn text(cx: anytype, opts: Options, s: []const u8) *Element {
    const e = make(cx, .text, opts);
    e.text = s;
    return e;
}

/// An icon `size` px square unless its classes size it, drawn in the text color.
pub fn icon(cx: anytype, opts: Options, what: *const scene.Icon, size: f32) *Element {
    const e = make(cx, .icon, opts);
    e.icon = what;
    e.icon_size = size;
    return e;
}

/// Where view `id`'s tree goes. Apps use their view handles' builder rather than this.
pub fn viewElement(cx: anytype, key: Element.Key, id: u64) *Element {
    const e = make(cx, .view, .{ .key = key });
    e.view = id;
    return e;
}

/// A box of formatted text, formatted into the frame arena.
pub fn textf(cx: anytype, opts: Options, comptime fmt: []const u8, args: anytype) *Element {
    const b = buildOf(cx);
    const s = std.fmt.allocPrint(b.arena, fmt, args) catch {
        b.failed = true;
        return @constCast(none);
    };
    return text(cx, opts, s);
}

test "builders nest, skip none and survive a full arena" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b: Build = .{ .arena = arena.allocator() };
    const root = div(&b, .{}).child(text(&b, .{}, "a")).child(none).child(textf(&b, .{}, "{d}", .{2}));
    var it = root.iterator();
    try std.testing.expectEqualStrings("a", it.next().?.text);
    try std.testing.expectEqualStrings("2", it.next().?.text);
    try std.testing.expectEqual(null, it.next());
    try std.testing.expect(!b.failed);

    var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = 0 });
    var f: Build = .{ .arena = failing.allocator() };
    const dead = div(&f, .{}).child(div(&f, .{}));
    try std.testing.expectEqual(Element.Kind.none, dead.kind);
    try std.testing.expect(f.failed);
}

test "bound handlers carry their arguments" {
    const State = struct {
        got: usize = 0,
        fn pick(s: *@This(), _: *events.MouseEvent, i: usize, j: usize) void {
            s.got = i * 10 + j;
        }
    };
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b: Build = .{ .arena = arena.allocator() };
    var state: State = .{};
    const h = bind(&b, &state, State.pick, .{ @as(usize, 4), @as(usize, 2) });
    var e: events.MouseEvent = .{ .x = 0, .y = 0 };
    h.call(&e);
    try std.testing.expectEqual(@as(usize, 42), state.got);
}
