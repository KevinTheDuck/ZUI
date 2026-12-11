//! Element builders: `ui.div(cx, .{ .class = &.{&cls.btn} }).child(ui.text(cx, .{}, "Save"))`.
//! Elements go to the frame arena. Builders never fail: when the arena is out of memory they
//! return `none`, and the frame reports it once the tree is built.

const std = @import("std");
const core = @import("core");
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
    /// Shared styles, applied in order; each pointed Style must outlive the frame (usually consts).
    class: []const *const style.Style = &.{},
    /// This element's own style, copied into the frame arena.
    style: ?style.Style = null,
    selected: bool = false,
    /// Disabled elements still hover, but take no focus and run no handlers.
    disabled: bool = false,
    focus: Element.Key = .none,
    /// A position the view keeps for this scroll container, to scroll from code.
    scroll: ?*Scroll = null,
    window_region: Element.WindowRegion = .none,
    /// Laid over the element when it is dropped from the tree, which shows it until the
    /// animations and transitions this style starts end. Give it a `key`.
    leave: ?*const style.Style = null,
    /// How the children enter while others leave: `.out_in` waits for them.
    presence: Element.Presence = .sync,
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

fn hasHandlers(opts: Options) bool {
    return opts.key_context != null or
        opts.on_click != null or
        opts.on_mouse_down != null or
        opts.on_mouse_up != null or
        opts.on_mouse_move != null or
        opts.on_key_down != null or
        opts.on_key_down_capture != null or
        opts.on_mouse_down_capture != null or
        opts.actions.len > 0;
}

fn makeWithBase(cx: anytype, kind: Element.Kind, base_class: ?*const style.Style, opts: Options) *Element {
    const b = buildOf(cx);
    const e = b.arena.create(Element) catch {
        b.failed = true;
        return @constCast(none);
    };
    const class: []const *const style.Style = if (base_class) |base| blk: {
        if (opts.class.len == 0) {
            const p = b.arena.create(*const style.Style) catch {
                b.failed = true;
                return @constCast(none);
            };
            p.* = base;
            break :blk p[0..1];
        }
        const buf = b.arena.alloc(*const style.Style, opts.class.len + 1) catch {
            b.failed = true;
            return @constCast(none);
        };
        buf[0] = base;
        @memcpy(buf[1..], opts.class);
        break :blk buf;
    } else if (opts.class.len > 0) b.arena.dupe(*const style.Style, opts.class) catch {
        b.failed = true;
        return @constCast(none);
    } else &.{};
    const own: ?*const style.Style = if (opts.style) |s| blk: {
        const p = b.arena.create(style.Style) catch {
            b.failed = true;
            return @constCast(none);
        };
        p.* = s;
        break :blk p;
    } else null;
    const handlers: ?*const Element.Handlers = if (hasHandlers(opts)) blk: {
        const actions: []const events.ActionHandler = if (opts.actions.len > 0) b.arena.dupe(events.ActionHandler, opts.actions) catch {
            b.failed = true;
            return @constCast(none);
        } else &.{};
        const h = b.arena.create(Element.Handlers) catch {
            b.failed = true;
            return @constCast(none);
        };
        h.* = .{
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
        break :blk h;
    } else null;
    e.* = .{
        .kind = kind,
        .key = opts.key,
        .class = class,
        .style = own,
        .selected = opts.selected,
        .disabled = opts.disabled,
        .focus = opts.focus,
        .scroll = opts.scroll,
        .window_region = opts.window_region,
        .leave = opts.leave,
        .presence = opts.presence,
        .handlers = handlers,
    };
    return e;
}

fn make(cx: anytype, kind: Element.Kind, opts: Options) *Element {
    return makeWithBase(cx, kind, null, opts);
}

const semantic_row: style.Style = .{ .name = "row", .display = .flex, .flex_direction = .row };
const semantic_col: style.Style = .{ .name = "col", .display = .flex, .flex_direction = .column };
const semantic_spacer: style.Style = .{ .name = "spacer", .flex_grow = 1 };
const semantic_button: style.Style = .{ .name = "button", .display = .inline_flex, .align_items = .center, .justify_content = .center, .cursor = .pointer };
const semantic_scroll: style.Style = .{ .name = "scroll", .overflow_y = .auto };

/// A box: a layout container with a background, border, shadow and clip.
pub fn div(cx: anytype, opts: Options) *Element {
    return make(cx, .div, opts);
}

/// Horizontal flex container (`display: flex; flex-direction: row`).
pub fn row(cx: anytype, opts: Options) *Element {
    return makeWithBase(cx, .div, &semantic_row, opts);
}

/// Vertical flex container (`display: flex; flex-direction: column`).
pub fn col(cx: anytype, opts: Options) *Element {
    return makeWithBase(cx, .div, &semantic_col, opts);
}

/// Flexible spacer (`flex-grow: 1`).
pub fn spacer(cx: anytype) *Element {
    return makeWithBase(cx, .div, &semantic_spacer, .{});
}

/// Centered inline-flex container with a pointer cursor.
pub fn button(cx: anytype, opts: Options) *Element {
    return makeWithBase(cx, .div, &semantic_button, opts);
}

/// Vertical scroll container (`overflow-y: auto`).
pub fn scroll(cx: anytype, opts: Options) *Element {
    return makeWithBase(cx, .div, &semantic_scroll, opts);
}

/// Lightweight fluent builder over `*Element` backed by the frame arena.
pub const Box = struct {
    el: *Element,
    build: *Build,

    fn ensureStyle(self: Box) ?*style.Style {
        if (self.el.kind == .none) return null;
        if (self.el.style) |s| return @constCast(s);
        const s = self.build.arena.create(style.Style) catch {
            self.build.failed = true;
            return null;
        };
        s.* = .{};
        self.el.style = s;
        return s;
    }

    fn ensureHandlers(self: Box) ?*Element.Handlers {
        if (self.el.kind == .none) return null;
        if (self.el.handlers) |existing| return @constCast(existing);
        const hs = self.build.arena.create(Element.Handlers) catch {
            self.build.failed = true;
            return null;
        };
        hs.* = .{};
        self.el.handlers = hs;
        return hs;
    }

    pub fn row(self: Box) Box {
        if (self.ensureStyle()) |s| {
            s.display = .flex;
            s.flex_direction = .row;
        }
        return self;
    }
    pub fn col(self: Box) Box {
        if (self.ensureStyle()) |s| {
            s.display = .flex;
            s.flex_direction = .column;
        }
        return self;
    }
    pub fn flex(self: Box) Box {
        if (self.ensureStyle()) |s| s.display = .flex;
        return self;
    }
    pub fn inlineFlex(self: Box) Box {
        if (self.ensureStyle()) |s| s.display = .inline_flex;
        return self;
    }
    pub fn grid(self: Box) Box {
        if (self.ensureStyle()) |s| s.display = .grid;
        return self;
    }
    pub fn grow(self: Box, v: f32) Box {
        if (self.ensureStyle()) |s| s.flex_grow = v;
        return self;
    }
    pub fn shrink(self: Box, v: f32) Box {
        if (self.ensureStyle()) |s| s.flex_shrink = v;
        return self;
    }
    pub fn wrap(self: Box) Box {
        if (self.ensureStyle()) |s| s.flex_wrap = .wrap;
        return self;
    }
    pub fn items(self: Box, a: style.Align) Box {
        if (self.ensureStyle()) |s| s.align_items = a;
        return self;
    }
    pub fn justify(self: Box, j: style.Justify) Box {
        if (self.ensureStyle()) |s| s.justify_content = j;
        return self;
    }
    pub fn itemsCenter(self: Box) Box {
        return self.items(.center);
    }
    pub fn justifyCenter(self: Box) Box {
        return self.justify(.center);
    }
    pub fn justifyBetween(self: Box) Box {
        return self.justify(.space_between);
    }
    pub fn gap(self: Box, v: f32) Box {
        if (self.ensureStyle()) |s| s.gap = .px(v);
        return self;
    }
    pub fn w(self: Box, len: style.Len) Box {
        if (self.ensureStyle()) |s| s.width = len;
        return self;
    }
    pub fn h(self: Box, len: style.Len) Box {
        if (self.ensureStyle()) |s| s.height = len;
        return self;
    }
    pub fn wPx(self: Box, v: f32) Box {
        return self.w(.px(v));
    }
    pub fn hPx(self: Box, v: f32) Box {
        return self.h(.px(v));
    }
    pub fn wFull(self: Box) Box {
        return self.w(.pct(100));
    }
    pub fn hFull(self: Box) Box {
        return self.h(.pct(100));
    }
    pub fn minW(self: Box, len: style.Len) Box {
        if (self.ensureStyle()) |s| s.min_width = len;
        return self;
    }
    pub fn maxW(self: Box, len: style.Len) Box {
        if (self.ensureStyle()) |s| s.max_width = len;
        return self;
    }
    pub fn minH(self: Box, len: style.Len) Box {
        if (self.ensureStyle()) |s| s.min_height = len;
        return self;
    }
    pub fn maxH(self: Box, len: style.Len) Box {
        if (self.ensureStyle()) |s| s.max_height = len;
        return self;
    }
    pub fn overflow(self: Box, o: style.Overflow) Box {
        if (self.ensureStyle()) |s| s.overflow = o;
        return self;
    }
    pub fn scrollY(self: Box) Box {
        if (self.ensureStyle()) |s| s.overflow_y = .auto;
        return self;
    }

    pub fn p(self: Box, v: f32) Box {
        if (self.ensureStyle()) |s| s.padding = .all(.px(v));
        return self;
    }
    pub fn px(self: Box, v: f32) Box {
        if (self.ensureStyle()) |s| {
            s.padding.left = .px(v);
            s.padding.right = .px(v);
        }
        return self;
    }
    pub fn py(self: Box, v: f32) Box {
        if (self.ensureStyle()) |s| {
            s.padding.top = .px(v);
            s.padding.bottom = .px(v);
        }
        return self;
    }
    pub fn m(self: Box, v: f32) Box {
        if (self.ensureStyle()) |s| s.margin = .all(.px(v));
        return self;
    }
    pub fn mx(self: Box, v: f32) Box {
        if (self.ensureStyle()) |s| {
            s.margin.left = .px(v);
            s.margin.right = .px(v);
        }
        return self;
    }
    pub fn my(self: Box, v: f32) Box {
        if (self.ensureStyle()) |s| {
            s.margin.top = .px(v);
            s.margin.bottom = .px(v);
        }
        return self;
    }

    pub fn bg(self: Box, c: style.ColorRef) Box {
        const s = self.ensureStyle() orelse return self;
        const paint = self.build.arena.create(style.Paint) catch {
            self.build.failed = true;
            return self;
        };
        paint.* = .color(c);
        s.background = paint[0..1];
        return self;
    }
    pub fn bgHex(self: Box, comptime str: []const u8) Box {
        return self.bg(.hex(str));
    }
    pub fn bgColor(self: Box, c: core.Color) Box {
        return self.bg(.of(c));
    }
    pub fn color(self: Box, c: style.ColorRef) Box {
        if (self.ensureStyle()) |s| s.color = c;
        return self;
    }
    pub fn border(self: Box, width: f32, c: style.ColorRef) Box {
        if (self.ensureStyle()) |s| s.border = .all(width, c);
        return self;
    }
    pub fn rounded(self: Box, r: f32) Box {
        if (self.ensureStyle()) |s| s.radius = .all(.px(r));
        return self;
    }
    pub fn opacity(self: Box, v: f32) Box {
        if (self.ensureStyle()) |s| s.opacity = v;
        return self;
    }
    pub fn cursor(self: Box, cur: style.Cursor) Box {
        if (self.ensureStyle()) |s| s.cursor = cur;
        return self;
    }

    pub fn size(self: Box, px_size: f32) Box {
        if (self.ensureStyle()) |s| s.font_size = .px(px_size);
        return self;
    }
    pub fn weight(self: Box, w_val: u16) Box {
        if (self.ensureStyle()) |s| s.weight = w_val;
        return self;
    }
    pub fn bold(self: Box) Box {
        return self.weight(700);
    }
    pub fn italic(self: Box) Box {
        if (self.ensureStyle()) |s| s.font_style = .italic;
        return self;
    }
    pub fn underline(self: Box) Box {
        if (self.ensureStyle()) |s| {
            var d = s.text_decoration orelse style.TextDecoration.none;
            d.under = true;
            s.text_decoration = d;
        }
        return self;
    }
    pub fn lineThrough(self: Box) Box {
        if (self.ensureStyle()) |s| {
            var d = s.text_decoration orelse style.TextDecoration.none;
            d.through = true;
            s.text_decoration = d;
        }
        return self;
    }
    pub fn alignText(self: Box, a: style.TextAlign) Box {
        if (self.ensureStyle()) |s| s.text_align = a;
        return self;
    }
    pub fn nowrap(self: Box) Box {
        if (self.ensureStyle()) |s| s.white_space = .nowrap;
        return self;
    }
    pub fn ellipsis(self: Box) Box {
        if (self.ensureStyle()) |s| {
            s.white_space = .nowrap;
            s.overflow = .hidden;
            s.text_overflow = .ellipsis;
        }
        return self;
    }

    pub fn key(self: Box, k: Element.Key) Box {
        if (self.el.kind != .none) self.el.key = k;
        return self;
    }
    pub fn class(self: Box, slice: []const *const style.Style) Box {
        if (self.el.kind == .none or slice.len == 0) return self;
        self.el.class = self.build.arena.dupe(*const style.Style, slice) catch {
            self.build.failed = true;
            return self;
        };
        return self;
    }
    pub fn selected(self: Box, b: bool) Box {
        if (self.el.kind != .none) self.el.selected = b;
        return self;
    }
    pub fn disabled(self: Box, b: bool) Box {
        if (self.el.kind != .none) self.el.disabled = b;
        return self;
    }
    pub fn focus(self: Box, k: Element.Key) Box {
        if (self.el.kind != .none) self.el.focus = k;
        return self;
    }
    pub fn scrollRef(self: Box, ptr: ?*Scroll) Box {
        if (self.el.kind != .none) self.el.scroll = ptr;
        return self;
    }
    pub fn onClick(self: Box, handler: events.Handler(events.MouseEvent)) Box {
        if (self.ensureHandlers()) |hs| hs.on_click = handler;
        return self;
    }
    pub fn onMouseDown(self: Box, handler: events.Handler(events.MouseEvent)) Box {
        if (self.ensureHandlers()) |hs| hs.on_mouse_down = handler;
        return self;
    }
    pub fn onKeyDown(self: Box, handler: events.Handler(events.KeyEvent)) Box {
        if (self.ensureHandlers()) |hs| hs.on_key_down = handler;
        return self;
    }
    pub fn actions(self: Box, slice: []const events.ActionHandler) Box {
        if (self.el.kind == .none or slice.len == 0) return self;
        const hs = self.ensureHandlers() orelse return self;
        hs.actions = self.build.arena.dupe(events.ActionHandler, slice) catch {
            self.build.failed = true;
            return self;
        };
        return self;
    }
    pub fn keyContext(self: Box, name: ?[]const u8) Box {
        if (self.ensureHandlers()) |hs| hs.key_context = name;
        return self;
    }

    pub fn child(self: Box, item: anytype) Box {
        _ = self.el.child(item);
        return self;
    }
    pub fn children(self: Box, list: anytype) Box {
        _ = self.el.children(list);
        return self;
    }
    pub fn add(self: Box, item: anytype) void {
        self.el.add(item);
    }
    pub fn finish(self: Box) *Element {
        return self.el;
    }
};

/// Fluent box builder (`ui.box(cx).col().p(12).child(...)`).
pub fn box(cx: anytype) Box {
    return .{ .el = div(cx, .{}), .build = buildOf(cx) };
}

/// Fluent text builder (`ui.label(cx, "Hello").bold()`).
pub fn label(cx: anytype, s: []const u8) Box {
    return .{ .el = text(cx, .{}, s), .build = buildOf(cx) };
}

/// Fluent formatted text builder (`ui.labelf(cx, "{d}", .{n})`).
pub fn labelf(cx: anytype, comptime fmt: []const u8, args: anytype) Box {
    return .{ .el = textf(cx, .{}, fmt, args), .build = buildOf(cx) };
}

/// Wraps an existing `*Element` for fluent styling and child chaining.
pub fn fluent(cx: anytype, el: *Element) Box {
    return .{ .el = el, .build = buildOf(cx) };
}

fn makeText(cx: anytype, opts: Options, s: []const u8) *Element {
    const e = make(cx, .text, opts);
    if (e.kind != .none) e.text = s;
    return e;
}

/// A box of text. Non-empty strings are copied into the frame arena.
pub fn text(cx: anytype, opts: Options, s: []const u8) *Element {
    const copy = if (s.len > 0) blk: {
        const b = buildOf(cx);
        break :blk b.arena.dupe(u8, s) catch {
            b.failed = true;
            return @constCast(none);
        };
    } else "";
    return makeText(cx, opts, copy);
}

/// An icon `size` px square unless its classes size it, drawn in the text color.
pub fn icon(cx: anytype, opts: Options, what: *const scene.Icon, size: f32) *Element {
    const e = make(cx, .icon, opts);
    if (e.kind != .none) {
        e.icon = what;
        e.icon_size = size;
    }
    return e;
}

/// Where view `id`'s tree goes. Apps use their view handles' builder rather than this.
pub fn viewElement(cx: anytype, key: Element.Key, id: u64) *Element {
    const e = make(cx, .view, .{ .key = key });
    if (e.kind != .none) e.view = id;
    return e;
}

/// A box of formatted text, formatted into the frame arena.
pub fn textf(cx: anytype, opts: Options, comptime fmt: []const u8, args: anytype) *Element {
    const b = buildOf(cx);
    const s = std.fmt.allocPrint(b.arena, fmt, args) catch {
        b.failed = true;
        return @constCast(none);
    };
    return makeText(cx, opts, s);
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

test "all builders survive OOM at element or secondary allocations without touching none" {
    const sample_icon: scene.Icon = .{ .parts = &.{} };
    const noop_action: events.ActionHandler = .{ .id = .of(void), .ctx = undefined, .f = struct {
        fn f(_: *anyopaque, _: *const anyopaque) void {}
    }.f };
    var empty_buf: [0]u8 = .{};
    var one_el_buf: [@sizeOf(Element)]u8 = undefined;
    var handlers_oom_buf: [@sizeOf(Element) + @sizeOf(events.ActionHandler) + 16]u8 = undefined;
    for ([_][]u8{ &empty_buf, &one_el_buf }) |buf| {
        inline for (.{ "text", "textf", "icon", "view" }) |which| {
            if (buf.len == 0 or !std.mem.eql(u8, which, "view")) {
                var fba = std.heap.FixedBufferAllocator.init(buf);
                var b: Build = .{ .arena = fba.allocator() };
                const el = if (std.mem.eql(u8, which, "text"))
                    text(&b, .{ .style = .{} }, "hello")
                else if (std.mem.eql(u8, which, "textf"))
                    textf(&b, .{ .style = .{} }, "{s}", .{"hello"})
                else if (std.mem.eql(u8, which, "icon"))
                    icon(&b, .{ .actions = &.{noop_action} }, &sample_icon, 16)
                else
                    viewElement(&b, .none, 99);
                try std.testing.expectEqual(Element.Kind.none, el.kind);
                try std.testing.expect(b.failed);
            }
        }
    }
    var fba = std.heap.FixedBufferAllocator.init(&handlers_oom_buf);
    var b: Build = .{ .arena = fba.allocator() };
    const el = icon(&b, .{ .actions = &.{noop_action} }, &sample_icon, 16);
    try std.testing.expectEqual(Element.Kind.none, el.kind);
    try std.testing.expect(b.failed);
}

test "text copies transient strings into the frame arena" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b: Build = .{ .arena = arena.allocator() };
    var buf: [5]u8 = "hello".*;
    const el = text(&b, .{}, &buf);
    buf = "XXXXX".*;
    try std.testing.expectEqualStrings("hello", el.text);
}

test "optional child, add, children, semantic builders, and fluent Box compose cleanly and survive OOM" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b: Build = .{ .arena = arena.allocator() };

    const show_mid = false;
    const custom: style.Style = .{ .gap = .px(16) };
    const root = row(&b, .{ .class = &.{&custom} })
        .child(if (show_mid) div(&b, .{}) else null)
        .child(box(&b).col().p(8).bgHex("#112233").child(label(&b, "Title").bold().italic().underline()))
        .children(.{
        spacer(&b),
        button(&b, .{}).child(labelf(&b, "#{d}", .{7}).lineThrough()),
        @as(?Box, null),
    });
    root.add(scroll(&b, .{}));

    try std.testing.expect(!b.failed);
    try std.testing.expectEqual(@as(usize, 2), root.class.len);
    try std.testing.expectEqual(style.Display.flex, root.class[0].display.?);
    try std.testing.expectEqual(@as(f32, 16), root.class[1].gap.?.calc.px);

    var it = root.iterator();
    const card = it.next().?;
    try std.testing.expectEqual(style.FlexDirection.column, card.style.?.flex_direction.?);
    try std.testing.expectEqual(@as(f32, 8), card.style.?.padding.left.?.calc.px);
    try std.testing.expect(card.first.?.style.?.font_style.? == .italic);
    try std.testing.expect(card.first.?.style.?.text_decoration.?.under);

    const sp = it.next().?;
    try std.testing.expectEqual(@as(f32, 1), sp.class[0].flex_grow.?);
    const btn = it.next().?;
    try std.testing.expectEqual(style.Cursor.pointer, btn.class[0].cursor.?);
    try std.testing.expectEqualStrings("#7", btn.first.?.text);
    try std.testing.expect(btn.first.?.style.?.text_decoration.?.through);
    const sc = it.next().?;
    try std.testing.expectEqual(style.Overflow.auto, sc.class[0].overflow_y.?);
    try std.testing.expectEqual(@as(?*Element, null), it.next());

    // Fluent OOM on zero-byte allocator must never crash or mutate none.
    var empty_buf: [0]u8 = .{};
    var fba = std.heap.FixedBufferAllocator.init(&empty_buf);
    var fb: Build = .{ .arena = fba.allocator() };
    const dead = box(&fb).row().p(10).bgHex("#ff0000").bold().child(label(&fb, "x")).finish();
    try std.testing.expectEqual(Element.Kind.none, dead.kind);
    try std.testing.expect(fb.failed);
}
