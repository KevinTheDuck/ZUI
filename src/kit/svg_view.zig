//! An SVG image to look into: fitted to its width at first, zoomed with Ctrl and the wheel
//! around the pointer or with its buttons, and dragged to pan once larger than its box. A
//! diagram's view.
//!
//!   kit.svgView(cx, .{ .doc = &lesson.diagram, .label = "Ownership diagram" })

const std = @import("std");
const style = @import("style");
const scene = @import("scene");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");
const state = @import("state.zig");
const button = @import("button.zig").button;

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub const Options = struct {
    doc: *const scene.Svg,
    /// The zoom limits, 1 being the image's own size.
    min_zoom: f32 = 0.25,
    max_zoom: f32 = 4,
    /// Buttons over its corner to zoom out, fit and zoom in.
    controls: bool = true,
    /// What it shows, for screen readers. Copied.
    label: ?[]const u8 = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// Fitted until zoomed; then its zoom, and the height it had fitted, which it keeps.
const View = struct {
    doc: ?*const scene.Svg = null,
    zoom: ?f32 = null,
    height: f32 = 0,
    scroll: element.Scroll = .{},
    drag: ?Drag = null,
    size: [2]f32 = .{ 0, 0 },
    min: f32 = 0.25,
    max: f32 = 4,

    const Drag = struct { at: [2]f32, from: [2]f32 };

    /// The zoom that fits its width, no larger than the image.
    fn fit(v: *const View) f32 {
        if (!(v.size[0] > 0) or !(v.scroll.client[0] > 0)) return 1;
        return @min(1, v.scroll.client[0] / v.size[0]);
    }

    fn current(v: *const View) f32 {
        return v.zoom orelse v.fit();
    }

    /// Zooms to `to` keeping the point `at` (in the box) where it is.
    fn zoomTo(v: *View, to_raw: f32, at: [2]f32) void {
        const from = v.current();
        const to = std.math.clamp(to_raw, v.min, v.max);
        if (v.zoom == null) v.height = v.scroll.client[1];
        v.zoom = to;
        const k = to / from;
        const size = [2]f32{ v.size[0] * to, v.size[1] * to };
        // The image is centered while smaller than the box: points move with it.
        var off: [2]f32 = undefined;
        for (0..2) |i| {
            const pad_from = @max(0, (v.scroll.client[i] - v.size[i] * from) / 2);
            const pad_to = @max(0, (v.scroll.client[i] - size[i]) / 2);
            off[i] = (v.scroll.offset[i] + at[i] - pad_from) * k + pad_to - at[i];
            v.scroll.max[i] = @max(0, size[i] - v.scroll.client[i]);
        }
        v.scroll.to(off[0], off[1]);
    }

    fn wheel(v: *View, cx: *EventCx, e: *element.WheelEvent) void {
        if (!e.mods.primary()) return;
        e.preventScroll();
        e.stop();
        v.zoomTo(v.current() * std.math.pow(f32, 1.0015, -e.dy), e.local);
        cx.notify();
    }

    fn down(v: *View, _: *EventCx, e: *element.MouseEvent) void {
        if (e.button != .left or v.zoom == null) return;
        e.keepSelection();
        v.drag = .{ .at = .{ e.x, e.y }, .from = v.scroll.offset };
    }

    fn move(v: *View, cx: *EventCx, e: *element.MouseEvent) void {
        const d = v.drag orelse return;
        if (e.held != .left) {
            v.drag = null;
            return;
        }
        v.scroll.to(d.from[0] - (e.x - d.at[0]), d.from[1] - (e.y - d.at[1]));
        cx.notify();
    }

    fn up(v: *View, cx: *EventCx, _: *element.MouseEvent) void {
        v.drag = null;
        cx.notify();
    }

    fn middle(v: *const View) [2]f32 {
        return .{ v.scroll.client[0] / 2, v.scroll.client[1] / 2 };
    }

    fn zoomIn(v: *View, cx: *EventCx, _: *element.MouseEvent) void {
        v.zoomTo(v.current() * 1.25, v.middle());
        cx.notify();
    }

    fn zoomOut(v: *View, cx: *EventCx, _: *element.MouseEvent) void {
        v.zoomTo(v.current() / 1.25, v.middle());
        cx.notify();
    }

    fn reset(v: *View, cx: *EventCx, _: *element.MouseEvent) void {
        v.zoom = null;
        v.scroll.to(0, 0);
        cx.notify();
    }
};

pub fn svgView(cx: *RenderCx, opts: Options) *Element {
    const l = kit.look(cx);
    const v = cx.state(View, opts.key);
    // Another image starts fitted.
    if (v.doc != opts.doc) {
        v.zoom = null;
        v.drag = null;
        v.scroll.to(0, 0);
    }
    v.doc = opts.doc;
    v.size = opts.doc.size;
    v.min = @max(opts.min_zoom, 0.01);
    v.max = @max(opts.max_zoom, v.min);
    const doc = opts.doc;
    const fills = cx.build.arena.dupe(style.Paint, &.{.{ .svg = doc }}) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    const canvas: style.Style = if (v.zoom) |z| .{
        .width = .px(doc.size[0] * z),
        .height = .px(doc.size[1] * z),
        .background = fills,
    } else .{
        .width = .pct(100),
        .max_width = .px(doc.size[0]),
        .aspect_ratio = if (doc.size[1] > 0) doc.size[0] / doc.size[1] else 1,
        .background = fills,
    };
    const pan = ui.div(cx, .{
        .scroll = &v.scroll,
        .class = ui.classes(cx, .{ &l.svg_view.pan, .{ v.zoom != null, &l.svg_view.pan_zoomed }, .{ v.drag != null, &l.svg_view.pan_dragging } }),
        .style = if (v.zoom != null) .{ .height = .px(v.height) } else null,
        .on_wheel = .on(cx, v, View.wheel, .{}),
        .on_mouse_down = .on(cx, v, View.down, .{}),
        .on_mouse_move = .on(cx, v, View.move, .{}),
        .on_mouse_up = .on(cx, v, View.up, .{}),
    }).child(ui.div(cx, .{ .class = &.{&l.svg_view.canvas}, .style = canvas }));
    const box = ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, &.{&l.svg_view.root}, opts.class),
        .style = opts.style,
        .a11y = .{ .role = .image, .label = if (opts.label) |s| ui.fmt(cx, "{s}", .{s}) else null },
    }).child(pan);
    if (opts.controls) box.add(ui.div(cx, .{ .class = &.{&l.svg_view.controls} }).children(.{
        button(cx, .{ .icon = l.zoom_out_icon, .label = "Zoom out", .variant = .ghost, .size = .sm, .disabled = v.current() <= v.min + 1e-3, .on_click = .on(cx, v, View.zoomOut, .{}) }),
        button(cx, .{ .text = ui.fmt(cx, "{d:.0}%", .{v.current() * 100}), .label = "Fit", .variant = .ghost, .size = .sm, .class = &.{&l.svg_view.percent}, .on_click = .on(cx, v, View.reset, .{}) }),
        button(cx, .{ .icon = l.zoom_in_icon, .label = "Zoom in", .variant = .ghost, .size = .sm, .disabled = v.current() >= v.max - 1e-3, .on_click = .on(cx, v, View.zoomIn, .{}) }),
    }));
    return box;
}
