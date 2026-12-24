//! Element builders: `ui.div(cx, .{ .class = &.{&cls.btn} }).child("Save")`.
//! Elements go to the frame arena. Builders never fail: when the arena is out of memory they
//! return `none`, and the frame reports it once the tree is built.
//!
//! What the tree points to and how long it must live:
//! - `.style` and strings (text, `ui.fmt`) are copied: build them anywhere.
//! - `.class` and `.leave` styles are not: make them `const`s at file scope, fields of
//!   something that outlives the view, or `ui.keep(cx, style)` for one made in `render`. Debug builds stop with a message when one is on
//!   `render`'s stack.
//! - Handlers' arguments are copied; the pointer they are bound to (`.on(cx, self, ...)`) must
//!   outlive the view, as a view's own `self` does.
//! - Icons, SVG documents and `.scroll` positions are not copied: keep them in consts or in
//!   the view.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const style = @import("style");
const scene = @import("scene");
const Element = @import("Element.zig");
const events = @import("events.zig");
const dragging = @import("dragging.zig");
const Scroll = @import("Scroll.zig");
const Overlay = @import("Overlay.zig");
const TextInput = @import("TextInput.zig");
const Gutter = @import("Gutter.zig");
const A11y = @import("A11y.zig");
const rich_text = @import("rich_text.zig");
pub const Span = rich_text.Span;
const text_mod = @import("text");
const image_mod = @import("image");
const Canvas = @import("Canvas.zig");

/// What builders allocate from: the frame arena, and whether an allocation failed.
pub const Build = struct {
    arena: std.mem.Allocator,
    failed: bool = false,
    /// In debug builds, a frame address above `render`'s: memory between it and a builder's
    /// own frame is `render`'s stack, gone once it returns.
    stack_top: usize = 0,
};

pub const Options = struct {
    key: Element.Key = .none,
    /// Single shared class shorthand (applied before `.class`); must outlive the frame.
    cls: ?*const style.Style = null,
    /// Shared styles, applied in order; each pointed Style must outlive the frame (usually consts).
    class: []const *const style.Style = &.{},
    /// This element's own style, copied into the view's arena with everything it points to
    /// (backgrounds, transitions, keyframes, state variants...), so it may be built on the
    /// stack. SVG documents it draws are not copied and must outlive the view.
    style: ?style.Style = null,
    selected: bool = false,
    /// While it is hovered, the `group_hover` styles of the boxes in it apply.
    group: bool = false,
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
    /// Puts the element in the window's top layer, beside its parent by default:
    /// `.overlay = .{ .gap = 4 }`. Copied.
    overlay: ?Overlay = null,
    // Handlers, as `Element.Handlers` describes them.
    key_context: ?[]const u8 = null,
    on_click: ?events.Handler(events.MouseEvent) = null,
    on_context_menu: ?events.Handler(events.MouseEvent) = null,
    on_mouse_down: ?events.Handler(events.MouseEvent) = null,
    on_mouse_up: ?events.Handler(events.MouseEvent) = null,
    on_mouse_move: ?events.Handler(events.MouseEvent) = null,
    on_mouse_enter: ?events.Handler(events.MouseEvent) = null,
    on_mouse_leave: ?events.Handler(events.MouseEvent) = null,
    on_wheel: ?events.Handler(events.WheelEvent) = null,
    on_long_press: ?events.Handler(events.MouseEvent) = null,
    on_pan: ?events.Handler(events.PanEvent) = null,
    on_pinch: ?events.Handler(events.PinchEvent) = null,
    on_scroll: ?events.Handler(events.ScrollEvent) = null,
    on_resize: ?events.Handler(events.ResizeEvent) = null,
    on_focus: ?events.Handler(events.FocusEvent) = null,
    on_blur: ?events.Handler(events.FocusEvent) = null,
    on_focus_in: ?events.Handler(events.FocusEvent) = null,
    on_focus_out: ?events.Handler(events.FocusEvent) = null,
    on_transition_end: ?events.Handler(events.MotionEvent) = null,
    on_animation_end: ?events.Handler(events.MotionEvent) = null,
    on_key_down: ?events.Handler(events.KeyEvent) = null,
    on_key_up: ?events.Handler(events.KeyEvent) = null,
    on_text_input: ?events.Handler(events.TextInputEvent) = null,
    on_text_editing: ?events.Handler(events.TextEditingEvent) = null,
    /// What it carries when dragged, copied: `.drag = .of(cx, CardRef{ .id = id })`.
    drag: ?dragging.Item = null,
    /// What other apps get when it is dragged out of the window, with `.drag` or without:
    /// `.drag_out = .{ .files = &.{path} }`. Not on Windows and macOS yet.
    drag_out: ?core.event.DragOut = null,
    /// While it is dragged, a translucent copy of it follows the pointer.
    drag_ghost: bool = true,
    /// What may be dropped on it, by type: `.drops = &.{.on(cx, self, Board.place, .{column})}`.
    drops: []const dragging.DropHandler = &.{},
    on_drag_over: ?events.Handler(dragging.DragEvent) = null,
    on_drag_leave: ?events.Handler(dragging.DragEvent) = null,
    on_drag_end: ?events.Handler(dragging.DragEndEvent) = null,
    on_dismiss: ?events.Handler(events.DismissEvent) = null,
    on_change: ?events.Handler(events.ChangeEvent) = null,
    on_submit: ?events.Handler(events.SubmitEvent) = null,
    on_caret: ?events.Handler(events.CaretEvent) = null,
    /// A click on a link span of rich text inside it.
    on_link: ?events.Handler(events.LinkEvent) = null,
    /// A text selection started in it ended or was cleared.
    on_select: ?events.Handler(events.SelectEvent) = null,
    /// For `ui.input`: shown while it is empty. Copied.
    placeholder: []const u8 = "",
    /// For an input: shows bullets for its text and keeps it from being copied (sets the
    /// field's `secret`), as a password field.
    secret: bool = false,
    /// For an input: its text is selected and copied but not changed.
    read_only: bool = false,
    /// For an input: how many characters it takes; what is typed or pasted past them is left out.
    max_length: ?u32 = null,
    /// For a text area: line numbers beside the text, or what the app draws there.
    gutter: ?Gutter = null,
    /// For a text area: behind the line the caret is on.
    current_line: ?style.ColorRef = null,
    /// Its role, name and state for assistive technology, which also give controls their
    /// keyboard behavior: `.a11y = .{ .role = .checkbox, .toggled = .on }`. Copied.
    a11y: ?A11y = null,
    on_key_down_capture: ?events.Handler(events.KeyEvent) = null,
    on_mouse_down_capture: ?events.Handler(events.MouseEvent) = null,
    /// Copied into the frame arena.
    actions: []const events.ActionHandler = &.{},
};

const none_element: Element = .{ .kind = .none };
/// An element that is not there: `if (open) panel else ui.none`.
pub const none: *const Element = &none_element;

/// The `Build` of a context: a `*Build`, or anything with a `build: *Build` field.
pub fn buildOf(cx: anytype) *Build {
    return if (@TypeOf(cx) == *Build) cx else cx.build;
}

fn hasHandlers(opts: Options) bool {
    inline for (@typeInfo(Element.Handlers).@"struct".field_names) |name| {
        const v = @field(opts, name);
        const set = switch (@TypeOf(v)) {
            []const events.ActionHandler, []const dragging.DropHandler => v.len > 0,
            else => v != null,
        };
        if (set) return true;
    }
    return false;
}

fn makeWithBase(cx: anytype, kind: Element.Kind, base_class: ?*const style.Style, opts: Options) *Element {
    const b = buildOf(cx);
    if (builtin.mode == .debug and b.stack_top != 0) {
        if (opts.cls) |cl| if (onRenderStack(b, cl)) stackPanic("a `.cls` style");
        for (opts.class) |cl| if (onRenderStack(b, cl)) stackPanic("a class");
        if (opts.leave) |l| if (onRenderStack(b, l)) stackPanic("a `.leave` style");
    }
    const e = b.arena.create(Element) catch {
        b.failed = true;
        return @constCast(none);
    };
    const overlay_class: ?*const style.Style = if (opts.overlay) |o| (if (o.anchor == .pointer) &Overlay.at_pointer else &Overlay.base) else null;
    const extra_count: usize = @as(usize, @intFromBool(overlay_class != null)) + @as(usize, @intFromBool(base_class != null)) + @as(usize, @intFromBool(opts.cls != null));
    const class: []const *const style.Style = if (extra_count == 0 and opts.class.len == 0)
        &.{}
    else if (extra_count == 0)
        b.arena.dupe(*const style.Style, opts.class) catch {
            b.failed = true;
            return @constCast(none);
        }
    else blk: {
        const buf = b.arena.alloc(*const style.Style, extra_count + opts.class.len) catch {
            b.failed = true;
            return @constCast(none);
        };
        var idx: usize = 0;
        if (overlay_class) |o| {
            buf[idx] = o;
            idx += 1;
        }
        if (base_class) |base| {
            buf[idx] = base;
            idx += 1;
        }
        if (opts.cls) |single| {
            buf[idx] = single;
            idx += 1;
        }
        if (opts.class.len > 0) @memcpy(buf[idx..], opts.class);
        break :blk buf;
    };
    const own: ?*const style.Style = if (opts.style) |s| blk: {
        const p = b.arena.create(style.Style) catch {
            b.failed = true;
            return @constCast(none);
        };
        // Deep: the lists it points to may be on `render`'s stack, and the tree outlives it.
        p.* = style.deep_copy.copy(b.arena, s) catch {
            b.failed = true;
            return @constCast(none);
        };
        break :blk p;
    } else null;
    const a11y: ?*const A11y = if (opts.a11y) |a| blk: {
        const p = b.arena.create(A11y) catch {
            b.failed = true;
            return @constCast(none);
        };
        p.* = a;
        inline for (.{ "label", "description" }) |f| if (@field(a, f)) |s| {
            @field(p, f) = b.arena.dupe(u8, s) catch {
                b.failed = true;
                return @constCast(none);
            };
        };
        break :blk p;
    } else null;
    const overlay: ?*const Overlay = if (opts.overlay) |o| blk: {
        const p = b.arena.create(Overlay) catch {
            b.failed = true;
            return @constCast(none);
        };
        p.* = o;
        break :blk p;
    } else null;
    const handlers: ?*const Element.Handlers = if (hasHandlers(opts)) blk: {
        const actions: []const events.ActionHandler = if (opts.actions.len > 0) b.arena.dupe(events.ActionHandler, opts.actions) catch {
            b.failed = true;
            return @constCast(none);
        } else &.{};
        const drops: []const dragging.DropHandler = if (opts.drops.len > 0) b.arena.dupe(dragging.DropHandler, opts.drops) catch {
            b.failed = true;
            return @constCast(none);
        } else &.{};
        const h = b.arena.create(Element.Handlers) catch {
            b.failed = true;
            return @constCast(none);
        };
        inline for (@typeInfo(Element.Handlers).@"struct".field_names) |name| @field(h, name) = @field(opts, name);
        h.actions = actions;
        h.drops = drops;
        if (opts.drag_out) |out| h.drag_out = .{ .text = out.text, .files = b.arena.dupe([]const u8, out.files) catch {
            b.failed = true;
            return @constCast(none);
        } };
        break :blk h;
    } else null;
    e.* = .{
        .kind = kind,
        .key = opts.key,
        .class = class,
        .style = own,
        .selected = opts.selected,
        .group = opts.group,
        .disabled = opts.disabled,
        .focus = opts.focus,
        .drag_ghost = opts.drag_ghost,
        .scroll = opts.scroll,
        .window_region = opts.window_region,
        .leave = opts.leave,
        .presence = opts.presence,
        .overlay = overlay,
        .a11y = a11y,
        .handlers = handlers,
        .build = b,
    };
    return e;
}

/// Whether `ptr` is on the stack of the `render` that `b` builds for. Its own frame is below
/// every frame of `render`, as it is never inlined.
noinline fn onRenderStack(b: *const Build, ptr: *const anyopaque) bool {
    const at = @intFromPtr(ptr);
    return at > @frameAddress() and at < b.stack_top;
}

// Its name is not told: the style may be gone already, made by a function `render` called.
fn stackPanic(comptime what: []const u8) noreturn {
    @panic(what ++ " is on `render`'s stack, and the tree outlives it: make it a `const` at file scope, or give its fields in `.style`, which is copied");
}

/// Classes for `.class`, some of them only when a condition holds, as Vue's `:class` object:
/// `ui.classes(cx, .{ &cls.tab, .{ open, &cls.tab_open }, .{ i == active, &cls.tab_on } })`.
/// Entries are a class, an optional class, a `.{ condition, class }` pair, or a slice of
/// classes, as a component's `class` option is; order is kept.
pub fn classes(cx: anytype, list: anytype) []const *const style.Style {
    const b = buildOf(cx);
    var most: usize = 0;
    inline for (list) |item| most += if (@TypeOf(item) == []const *const style.Style) item.len else 1;
    const buf = b.arena.alloc(*const style.Style, most) catch {
        b.failed = true;
        return &.{};
    };
    var n: usize = 0;
    inline for (list) |item| {
        const T = @TypeOf(item);
        switch (@typeInfo(T)) {
            .@"struct" => if (item[0]) {
                buf[n] = item[1];
                n += 1;
            },
            .optional => if (item) |cl| {
                buf[n] = cl;
                n += 1;
            },
            .pointer => if (T == []const *const style.Style) {
                @memcpy(buf[n..][0..item.len], item);
                n += item.len;
            } else {
                buf[n] = item;
                n += 1;
            },
            else => @compileError("ui.classes takes classes, optional classes, slices of them and .{ condition, class } pairs, not " ++ @typeName(T)),
        }
    }
    return buf[0..n];
}

/// A style made in `render`, kept with the tree, for `.class` and `.leave`, which are not
/// copied: `.leave = ui.keep(cx, fadeTo(side))`.
pub fn keep(cx: anytype, s: style.Style) *const style.Style {
    const b = buildOf(cx);
    const p = b.arena.create(style.Style) catch {
        b.failed = true;
        return &no_style;
    };
    p.* = style.deep_copy.copy(b.arena, s) catch {
        b.failed = true;
        return &no_style;
    };
    return p;
}

const no_style: style.Style = .{};

/// A string formatted into the view's arena, for a text child: `.child(ui.fmt(cx, "{d} items", .{n}))`.
pub fn fmt(cx: anytype, comptime f: []const u8, args: anytype) []const u8 {
    const b = buildOf(cx);
    return std.fmt.allocPrint(b.arena, f, args) catch {
        b.failed = true;
        return "";
    };
}

fn make(cx: anytype, kind: Element.Kind, opts: Options) *Element {
    return makeWithBase(cx, kind, null, opts);
}

/// `opts` with `role` unless it gives one.
fn withRole(opts: Options, role: A11y.Role) Options {
    var o = opts;
    var a = o.a11y orelse A11y{};
    if (a.role == .generic) a.role = role;
    o.a11y = a;
    return o;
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

/// Centered inline-flex container with a pointer cursor, and a button to assistive technology
/// and the keyboard: it takes focus, and Enter or Space clicks it.
pub fn button(cx: anytype, opts: Options) *Element {
    return makeWithBase(cx, .div, &semantic_button, withRole(opts, .button));
}

/// Vertical scroll container (`overflow-y: auto`).
pub fn scroll(cx: anytype, opts: Options) *Element {
    return makeWithBase(cx, .div, &semantic_scroll, opts);
}

fn makeText(cx: anytype, opts: Options, s: []const u8) *Element {
    const e = make(cx, .text, opts);
    if (e.kind != .none) e.data = .{ .text = s };
    return e;
}

/// A box of text with options; plain text is a string child: `.child("Save")`. Non-empty
/// strings are copied into the frame arena.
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

/// A paragraph of styled spans, wrapped together: bold or code inside a sentence, links.
/// The spans and their text are copied into the frame arena.
pub fn rich(cx: anytype, opts: Options, spans: []const rich_text.Span) *Element {
    const b = buildOf(cx);
    const copy = copySpans(b.arena, spans) catch {
        b.failed = true;
        return @constCast(none);
    };
    const e = make(cx, .rich, opts);
    if (e.kind != .none) e.data = .{ .rich = copy };
    return e;
}

fn copySpans(arena: std.mem.Allocator, spans: []const rich_text.Span) error{OutOfMemory}!*rich_text.Rich {
    const out = try arena.dupe(rich_text.Span, spans);
    for (out) |*sp| sp.* = try style.deep_copy.copy(arena, sp.*);
    const r = try arena.create(rich_text.Rich);
    r.* = .{ .spans = out };
    return r;
}

/// An icon `size` px square unless its classes size it, drawn in the text color.
pub fn icon(cx: anytype, opts: Options, what: *const scene.Icon, size: f32) *Element {
    const e = make(cx, .icon, opts);
    if (e.kind != .none) e.data = .{ .icon = .{ .what = what, .size = size } };
    return e;
}

/// An image, as the app has it: `ui.image(cx, .{ .style = .{ .width = .px(64) } },
/// cx.image(.{ .path = "cover.jpg" }))`. Without a size of its own it takes the image's, and
/// with one side it keeps the aspect; it is empty until the image loads. Given a label
/// (`.a11y = .{ .label = "Cover" }`) it is an image to screen readers; without, decoration.
pub fn image(cx: anytype, opts: Options, entry: *const image_mod.Entry) *Element {
    const labeled = if (opts.a11y) |a| a.label != null else false;
    const e = make(cx, .image, if (labeled) withRole(opts, .image) else opts);
    if (e.kind != .none) e.data = .{ .image = .{ .entry = entry } };
    return e;
}

/// A box the app draws in itself: `ui.canvas(cx, .{ .style = chart }, .on(cx, self,
/// Chart.draw, .{}))`, where `fn draw(self: *const Chart, c: *zui.Canvas) void`. It is a `div`
/// otherwise: sized by its style, with children over the drawing. `draw` runs each time the
/// window paints, so signals it shows are read in `render` and given as args.
pub fn canvas(cx: anytype, opts: Options, draw: events.Handler(Canvas)) *Element {
    const e = make(cx, .canvas, opts);
    if (e.kind == .none) return e;
    const b = buildOf(cx);
    const kept = b.arena.create(events.Handler(Canvas)) catch {
        b.failed = true;
        return @constCast(none);
    };
    kept.* = draw;
    e.data = .{ .canvas = kept };
    return e;
}

/// A texture the app fills: `ui.surface(cx, opts, .{ .pixels = &self.frame })` for pixels it
/// writes, as a video's, or `.{ .gpu = .on0(cx, self, draw) }` for what it draws with the GPU,
/// `fn draw(self: *Scene, gpu: *zui.Gpu) void`. Sized by its style, with children over it.
pub fn surface(cx: anytype, opts: Options, source: Element.Surface) *Element {
    const e = make(cx, .surface, opts);
    if (e.kind == .none) return e;
    const b = buildOf(cx);
    const kept = b.arena.create(Element.Surface) catch {
        b.failed = true;
        return @constCast(none);
    };
    kept.* = source;
    e.data = .{ .surface = kept };
    return e;
}

/// A line of text the user edits, kept in `field`, which must outlive the view (make it a
/// field of the view): `ui.input(cx, .{ .placeholder = "Name" }, &self.name)`. It takes
/// focus by itself, and edits with the keys bound in the `TextInput` key context.
pub fn input(cx: anytype, opts: Options, field: *text_mod.Field) *Element {
    return makeInput(cx, opts, field, false);
}

/// Lines of text the user edits, as `input`: they wrap, Enter starts a new one (Ctrl+Enter,
/// Command+Enter on macOS, submits), and the box scrolls as any with `overflow = .auto` does.
/// With `white_space = .pre` lines do not wrap and it scrolls sideways too. Two lines tall unless
/// styled, or fitting its text with `field_sizing = .content`. A long text is laid out as it comes
/// into view. For an editor: `.gutter`, `.current_line`, `.read_only`, `.on_caret`, and colors and
/// underlines over ranges with the field's `setMarks`.
pub fn textArea(cx: anytype, opts: Options, field: *text_mod.Field) *Element {
    return makeInput(cx, opts, field, true);
}

fn makeInput(cx: anytype, opts: Options, field: *text_mod.Field, multiline: bool) *Element {
    var own = withRole(opts, if (multiline) .multiline_text_input else .text_input);
    if (opts.read_only) own.a11y.?.read_only = true;
    const e = makeWithBase(cx, .input, if (multiline) &TextInput.area_base else &TextInput.base, own);
    if (e.kind == .none) return e;
    const b = buildOf(cx);
    const spec = b.arena.create(TextInput) catch {
        b.failed = true;
        return @constCast(none);
    };
    field.secret = opts.secret;
    if (opts.secret) field.wipe = true;
    spec.* = .{
        .field = field,
        .multiline = multiline,
        .read_only = opts.read_only,
        .max_length = opts.max_length,
        .gutter = if (multiline) opts.gutter else null,
        .current_line = if (multiline) opts.current_line else null,
        .placeholder = b.arena.dupe(u8, opts.placeholder) catch {
            b.failed = true;
            return @constCast(none);
        },
    };
    e.data = .{ .input = spec };
    return e;
}

/// Where view `id`'s tree goes. Apps use their view handles' builder rather than this.
pub fn viewElement(cx: anytype, key: Element.Key, id: u64) *Element {
    const e = make(cx, .view, .{ .key = key });
    if (e.kind != .none) e.data = .{ .view = .{ .id = id } };
    return e;
}

/// A box of formatted text with options, formatted into the frame arena.
pub fn textf(cx: anytype, opts: Options, comptime f: []const u8, args: anytype) *Element {
    const b = buildOf(cx);
    const s = std.fmt.allocPrint(b.arena, f, args) catch {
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
    try std.testing.expectEqualStrings("a", it.next().?.data.text);
    try std.testing.expectEqualStrings("2", it.next().?.data.text);
    try std.testing.expectEqual(null, it.next());
    try std.testing.expect(!b.failed);

    var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = 0 });
    var f: Build = .{ .arena = failing.allocator() };
    const dead = div(&f, .{}).child(div(&f, .{}));
    try std.testing.expectEqual(Element.Kind.none, dead.kind);
    try std.testing.expect(f.failed);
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
    try std.testing.expectEqualStrings("hello", el.data.text);
}

test "optional child, add, children and semantic builders compose cleanly and survive OOM" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b: Build = .{ .arena = arena.allocator() };

    const show_mid = false;
    const custom: style.Style = .{ .gap = .px(16) };
    const root = row(&b, .{ .class = &.{&custom} })
        .child(if (show_mid) div(&b, .{}) else null)
        .child(col(&b, .{ .style = .{ .padding = .all(.px(8)) } }).child(text(&b, .{ .style = .{ .font_style = .italic } }, "Title")))
        .children(.{
        spacer(&b),
        button(&b, .{}).child(textf(&b, .{}, "#{d}", .{7})),
        @as(?*Element, null),
    });
    root.add(scroll(&b, .{}));

    try std.testing.expect(!b.failed);
    try std.testing.expectEqual(@as(usize, 2), root.class.len);
    try std.testing.expectEqual(style.Display.flex, root.class[0].display.?);
    try std.testing.expectEqual(@as(f32, 16), root.class[1].gap.?.calc.px);

    var it = root.iterator();
    const card = it.next().?;
    try std.testing.expectEqual(style.FlexDirection.column, card.class[0].flex_direction.?);
    try std.testing.expectEqual(@as(f32, 8), card.style.?.padding.left.?.calc.px);
    try std.testing.expect(card.first.?.style.?.font_style.? == .italic);

    const sp = it.next().?;
    try std.testing.expectEqual(@as(f32, 1), sp.class[0].flex_grow.?);
    const btn = it.next().?;
    try std.testing.expectEqual(style.Cursor.pointer, btn.class[0].cursor.?);
    try std.testing.expectEqualStrings("#7", btn.first.?.data.text);
    const sc = it.next().?;
    try std.testing.expectEqual(style.Overflow.auto, sc.class[0].overflow_y.?);
    try std.testing.expectEqual(@as(?*Element, null), it.next());
}

test "an element's own style is copied with what it points to, so it may be built on the stack" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b: Build = .{ .arena = arena.allocator() };
    var paints = [_]style.Paint{.color(.hex("#123456"))};
    var hover: style.Style = .{ .opacity = 0.5 };
    const el = div(&b, .{ .style = .{ .background = &paints, .hover = &hover } });
    // What the stack held changes once `render` returns.
    paints[0] = .color(.hex("#000000"));
    hover.opacity = 1;
    try std.testing.expect(el.style.?.background.?[0].solid.color.eql8(.hex("#123456")));
    try std.testing.expectEqual(@as(?f32, 0.5), el.style.?.hover.?.opacity);
}

test "strings are text children; ui.fmt formats one" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b: Build = .{ .arena = arena.allocator() };
    var buf: [8]u8 = undefined;
    const runtime = std.fmt.bufPrint(&buf, "n={d}", .{3}) catch unreachable;
    const maybe: ?[]const u8 = null;
    const root = row(&b, .{}).children(.{ "Save", fmt(&b, "{d} items", .{12}), runtime, maybe });
    @memset(&buf, 'x');
    var it = root.iterator();
    try std.testing.expectEqualStrings("Save", it.next().?.data.text);
    try std.testing.expectEqualStrings("12 items", it.next().?.data.text);
    // Copied: the buffer it came from changed since.
    try std.testing.expectEqualStrings("n=3", it.next().?.data.text);
    try std.testing.expectEqual(null, it.next());
}

test "ui.classes keeps the classes whose conditions hold, in order" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b: Build = .{ .arena = arena.allocator() };
    const tab: style.Style = .{ .name = "tab" };
    const open: style.Style = .{ .name = "open" };
    const on: style.Style = .{ .name = "on" };
    const extra: ?*const style.Style = null;
    var is_open = true;
    _ = &is_open;
    const list = classes(&b, .{ &tab, .{ is_open, &open }, .{ !is_open, &on }, extra, &on });
    try std.testing.expectEqual(@as(usize, 3), list.len);
    try std.testing.expectEqualStrings("tab", list[0].name.?);
    try std.testing.expectEqualStrings("open", list[1].name.?);
    try std.testing.expectEqualStrings("on", list[2].name.?);
}

const file_class: style.Style = .{ .name = "file" };

noinline fn localClassOnStack(b: *const Build) bool {
    var local: style.Style = .{ .name = "local" };
    _ = &local;
    return onRenderStack(b, &local);
}

test "debug builds tell classes on render's stack from ones that outlive it" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const b: Build = .{ .arena = arena.allocator(), .stack_top = @frameAddress() };
    try std.testing.expect(localClassOnStack(&b));
    try std.testing.expect(!onRenderStack(&b, &file_class));
    const heap = try arena.allocator().create(style.Style);
    try std.testing.expect(!onRenderStack(&b, heap));
}

test "ui.Options.cls provides a single-class shorthand compatible with semantic builders and .class" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b: Build = .{ .arena = arena.allocator() };
    const card: style.Style = .{ .name = "card" };
    const extra: style.Style = .{ .name = "extra" };

    const a = div(&b, .{ .cls = &card });
    try std.testing.expectEqual(@as(usize, 1), a.class.len);
    try std.testing.expectEqual(&card, a.class[0]);

    const r = row(&b, .{ .cls = &card, .class = &.{&extra} });
    try std.testing.expectEqual(@as(usize, 3), r.class.len);
    try std.testing.expectEqualStrings("row", r.class[0].name.?);
    try std.testing.expectEqual(&card, r.class[1]);
    try std.testing.expectEqual(&extra, r.class[2]);
}

test "classes from a slice, a kept style, and content that is one item or many" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b: Build = .{ .arena = arena.allocator() };
    const one: style.Style = .{ .width = .px(1) };
    const two: style.Style = .{ .width = .px(2) };
    const given: []const *const style.Style = &.{ &two, &one };
    const got = classes(&b, .{ &one, .{ false, &two }, given, @as(?*const style.Style, null) });
    try std.testing.expectEqualSlices(*const style.Style, &.{ &one, &two, &one }, got);

    var width: f32 = 3;
    const kept = keep(&b, .{ .width = .px(width) });
    width = 4;
    try std.testing.expectEqual(@as(f32, 3), kept.width.?.calc.px);

    const gone: ?*Element = null;
    const box = div(&b, .{}).children("text").children(div(&b, .{})).children(gone).children(none).children(.{ "a", "b" });
    var n: usize = 0;
    var it = box.first;
    while (it) |c| : (it = c.next) n += 1;
    try std.testing.expectEqual(@as(usize, 4), n);
}
