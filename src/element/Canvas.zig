//! The drawing context of `ui.canvas`. Coordinates are logical pixels relative to the top left
//! corner of the content box. Drawing is clipped to the padding box. Drawing functions do not
//! return errors. Content that cannot be allocated is omitted.
//!
//! ```zig
//! fn draw(self: *const Chart, c: *zui.Canvas) void {
//!     var line = c.path();
//!     for (self.values, 0..) |v, i| line.lineTo(c.width * at(i), c.height * (1 - v));
//!     c.stroke(&line, .{ .color = .tok(tokens.accent), .width = 2 });
//! }
//! ```

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const text_mod = @import("text");
const style = @import("style");
const image_mod = @import("image");
const Element = @import("Element.zig");
const Frame = @import("Frame.zig");
const image_boxes = @import("image_boxes.zig");
const paint_box = @import("paint.zig");
const paint_tree = @import("paint_tree.zig");
const text_boxes = @import("text_boxes.zig");

const Canvas = @This();
const Bounds = scene.Bounds;
const ColorRef = style.ColorRef;

/// The content box's size.
width: f32,
height: f32,
/// The frame's time, for drawing that moves: see `animate`.
now_ms: i64,
/// The user asked for less motion: draw where it ends.
reduced_motion: bool,
/// Device pixels per CSS pixel.
scale: f32,
arena: std.mem.Allocator,

frame: *Frame,
el: *const Element,
env: *const Frame.Env,
sc: *scene.Scene,
atlas: scene.Atlas,
/// From the canvas's coordinates to those of the box's hit entry, under `translate` and the
/// like.
to_box: scene.Transform,
pushed: std.ArrayList(Pushed) = .empty,
saved: std.ArrayList(usize) = .empty,
failed: bool = false,

const Pushed = union(enum) { transform: scene.Transform, clip, opacity };

/// A path under construction.
pub const Path = struct {
    path: scene.Path = .{},
    canvas: *Canvas,

    pub fn moveTo(p: *Path, x: f32, y: f32) void {
        p.canvas.check(p.path.moveTo(p.canvas.arena, x, y));
    }

    /// Adds a line from the current point. If the path is empty, starts it at this point.
    pub fn lineTo(p: *Path, x: f32, y: f32) void {
        if (p.path.verbs.items.len == 0) return p.moveTo(x, y);
        p.canvas.check(p.path.lineTo(p.canvas.arena, x, y));
    }

    pub fn quadTo(p: *Path, cx: f32, cy: f32, x: f32, y: f32) void {
        if (p.path.verbs.items.len == 0) p.moveTo(cx, cy);
        p.canvas.check(p.path.quadTo(p.canvas.arena, cx, cy, x, y));
    }

    pub fn cubicTo(p: *Path, c1x: f32, c1y: f32, c2x: f32, c2y: f32, x: f32, y: f32) void {
        if (p.path.verbs.items.len == 0) p.moveTo(c1x, c1y);
        p.canvas.check(p.path.cubicTo(p.canvas.arena, c1x, c1y, c2x, c2y, x, y));
    }

    /// Adds an arc around (cx, cy), connected to the current point. Angles are in radians,
    /// clockwise from the positive x axis.
    pub fn arc(p: *Path, cx: f32, cy: f32, r: f32, from: f32, to: f32) void {
        p.canvas.check(p.path.arc(p.canvas.arena, cx, cy, r, from, to));
    }

    pub fn circle(p: *Path, cx: f32, cy: f32, r: f32) void {
        p.canvas.check(p.path.circle(p.canvas.arena, cx, cy, r));
    }

    pub fn rect(p: *Path, b: Bounds) void {
        p.canvas.check(p.path.rect(p.canvas.arena, b));
    }

    /// Adds SVG path data. Invalid data is ignored.
    pub fn svg(p: *Path, d: []const u8) void {
        var more: scene.Path = .{};
        scene.svg.parse(p.canvas.arena, d, &more) catch |err| return switch (err) {
            error.OutOfMemory => p.canvas.check(error.OutOfMemory),
            error.InvalidPath => {},
        };
        p.canvas.check(p.path.points.appendSlice(p.canvas.arena, more.points.items));
        p.canvas.check(p.path.verbs.appendSlice(p.canvas.arena, more.verbs.items));
    }

    /// Returns an independent copy of the path.
    pub fn copy(p: *const Path) Path {
        var out: Path = .{ .canvas = p.canvas };
        p.canvas.check(out.path.points.appendSlice(p.canvas.arena, p.path.points.items));
        p.canvas.check(out.path.verbs.appendSlice(p.canvas.arena, p.path.verbs.items));
        return out;
    }

    pub fn close(p: *Path) void {
        p.canvas.check(p.path.close(p.canvas.arena));
    }
};

pub const Stop = struct { ColorRef, f32 };

/// A gradient in canvas coordinates.
pub const Gradient = union(enum) {
    linear: struct { from: [2]f32, to: [2]f32, stops: []const Stop },
    radial: struct { center: [2]f32, radius: f32, stops: []const Stop },

    /// Creates a vertical gradient: `.gradient = .down(0, c.height, &.{ .{ .hex("#6db5ff"), 0 }, .{
    /// .transparent, 1 } })`.
    pub fn down(from: f32, to: f32, stops: []const Stop) Gradient {
        return .{ .linear = .{ .from = .{ 0, from }, .to = .{ 0, to }, .stops = stops } };
    }

    pub fn across(from: f32, to: f32, stops: []const Stop) Gradient {
        return .{ .linear = .{ .from = .{ from, 0 }, .to = .{ to, 0 }, .stops = stops } };
    }
};

pub const Fill = struct {
    /// Defaults to the text color of the element.
    color: ColorRef = .current,
    /// Overrides `color`.
    gradient: ?Gradient = null,
    rule: scene.Path.FillRule = .nonzero,
};

pub const Stroke = struct {
    color: ColorRef = .current,
    gradient: ?Gradient = null,
    width: f32 = 1,
    cap: scene.stroke.Cap = .butt,
    join: scene.stroke.Join = .miter,
    /// Alternating lengths of dashes and gaps.
    dash: []const f32 = &.{},
    dash_offset: f32 = 0,
};

pub const Rect = struct {
    color: ColorRef = .transparent,
    gradient: ?Gradient = null,
    radius: f32 = 0,
    /// A separate radius for each corner. Overrides `radius`.
    corners: ?scene.Corners = null,
    border: f32 = 0,
    border_color: ColorRef = .current,
};

/// Text options. Null fields use the style of the element.
pub const Text = struct {
    size: ?f32 = null,
    weight: ?u16 = null,
    color: ColorRef = .current,
    font: ?style.FontRef = null,
    /// The horizontal alignment relative to the given point.
    x: enum { start, center, end } = .start,
    /// The vertical alignment relative to the given point.
    y: enum { top, center, bottom, baseline } = .top,
    /// The maximum line width. Text wraps when it is exceeded.
    width: ?f32 = null,
};

pub const Image = struct {
    fit: style.ObjectFit = .fill,
    radius: f32 = 0,
    opacity: f32 = 1,
};

/// Creates an empty path: `var p = c.path();`.
pub fn path(c: *Canvas) Path {
    return .{ .canvas = c };
}

pub fn fill(c: *Canvas, p: *const Path, opts: Fill) void {
    const ink = c.inkOf(opts.color, opts.gradient);
    c.checkMask(c.sc.fillPath(c.env.gpa, c.atlas, &p.path, .{ .ink = ink, .rule = opts.rule }));
}

pub fn stroke(c: *Canvas, p: *const Path, opts: Stroke) void {
    const ink = c.inkOf(opts.color, opts.gradient);
    c.checkMask(c.sc.strokePath(c.env.gpa, c.atlas, &p.path, .{ .ink = ink, .style = .{
        .width = opts.width,
        .cap = opts.cap,
        .join = opts.join,
        .dash = opts.dash,
        .dash_offset = opts.dash_offset,
    } }));
}

/// Draws a line. Horizontal and vertical lines are aligned to device pixels.
pub fn line(c: *Canvas, from: [2]f32, to: [2]f32, opts: Stroke) void {
    const flat = from[1] == to[1];
    const upright = from[0] == to[0];
    if ((flat or upright) and opts.cap == .butt and opts.dash.len == 0 and opts.gradient == null) {
        if (opts.width <= 0) return;
        const wide = @max(1, @floor(opts.width * c.scale + 0.01)) / c.scale;
        const h = wide / 2;
        var b: Bounds = if (flat)
            .{ .x = @min(from[0], to[0]), .y = from[1] - h, .w = @abs(to[0] - from[0]), .h = wide }
        else
            .{ .x = from[0] - h, .y = @min(from[1], to[1]), .w = wide, .h = @abs(to[1] - from[1]) };
        if (b.w <= 0 or b.h <= 0) return;
        b = c.snap(b);
        if (flat) b.h = wide else b.w = wide;
        return c.rect(b, .{ .color = opts.color });
    }
    var p = c.path();
    p.moveTo(from[0], from[1]);
    p.lineTo(to[0], to[1]);
    c.stroke(&p, opts);
}

pub fn rect(c: *Canvas, b: Bounds, opts: Rect) void {
    if (b.w <= 0 or b.h <= 0) return;
    c.check(c.sc.addQuad(c.env.gpa, b, .{
        .background = c.color(opts.color),
        .gradient = if (opts.gradient) |g| c.gradientOf(g, .{ b.x + opts.border, b.y + opts.border }) else null,
        .corner_radii = opts.corners orelse .all(opts.radius),
        .border_widths = .all(opts.border),
        .border_color = c.color(opts.border_color),
    }));
}

pub fn circle(c: *Canvas, center: [2]f32, r: f32, opts: Rect) void {
    var o = opts;
    o.radius = r;
    c.rect(.{ .x = center[0] - r, .y = center[1] - r, .w = 2 * r, .h = 2 * r }, o);
}

pub fn text(c: *Canvas, s: []const u8, at: [2]f32, opts: Text) void {
    const lines = c.linesOf(s, opts) orelse return;
    const w = opts.width orelse lines.width;
    const share: f32 = switch (opts.x) {
        .start => 0,
        .center => 0.5,
        .end => 1,
    };
    const y = switch (opts.y) {
        .top => at[1],
        .center => at[1] - lines.height / 2,
        .bottom => at[1] - lines.height,
        .baseline => at[1] - if (lines.lines.items.len > 0) lines.lines.items[0].baseline else 0,
    };
    lines.drawAligned(c.env.fonts, c.sc, c.env.gpa, c.atlas, .{ at[0] - w * share, y }, c.color(opts.color), w, switch (opts.x) {
        .start => .left,
        .center => .center,
        .end => .right,
    }) catch |err| {
        c.failed = c.failed or err == error.OutOfMemory;
    };
}

/// Returns the size of `s` when drawn with `text`.
pub fn measure(c: *Canvas, s: []const u8, opts: Text) [2]f32 {
    const lines = c.linesOf(s, opts) orelse return .{ 0, 0 };
    return .{ lines.width, lines.height };
}

/// Formats a string that is valid during the drawing: `c.text(c.fmt("{d}%", .{pct}), at, .{})`.
pub fn fmt(c: *Canvas, comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(c.arena, f, args) catch {
        c.failed = true;
        return "";
    };
}

/// Draws an image returned by `cx.image`. Draws nothing until it is loaded.
pub fn image(c: *Canvas, entry: *const image_mod.Entry, b: Bounds, opts: Image) void {
    entry.touch(c.now_ms);
    const n = entry.size() orelse return;
    const middle: style.Length = .{ .pct = 50, .rel = true };
    const at = image_boxes.placed(n, b, opts.fit, .{ middle, middle });
    if (at.w <= 0 or at.h <= 0) return;
    const tile = image_boxes.tileOf(entry, .{ at.w, at.h }, c.env, &c.frame.wake_ms, c.atlas) catch {
        c.failed = true;
        return;
    } orelse return;
    const cut = at.w > b.w + 0.01 or at.h > b.h + 0.01;
    if (cut) c.check(c.sc.pushClip(c.env.gpa, b, .all(opts.radius)));
    defer if (cut) c.sc.popClip();
    c.check(c.sc.addPolySprite(c.env.gpa, at, tile, .{ .corner_radii = .all(if (cut) 0 else opts.radius), .opacity = opts.opacity }));
}

pub fn icon(c: *Canvas, what: *const scene.Icon, b: Bounds, ref: ColorRef) void {
    c.checkMask(c.sc.addIcon(c.env.gpa, c.atlas, what, b, c.color(ref)));
}

pub fn svg(c: *Canvas, doc: *const scene.Svg, b: Bounds) void {
    c.checkMask(c.sc.addSvg(c.env.gpa, c.atlas, doc, b));
}

/// Associates a shape with an id. Mouse events inside the shape report the id as `region`. If
/// shapes overlap, the last one is reported.
pub fn region(c: *Canvas, id: usize, shape: union(enum) {
    rect: Bounds,
    path: *const Path,
    /// Along a line, within half `width` of it.
    line: struct { path: *const Path, width: f32 },
}) void {
    if (c.frame.ghosting) return;
    const gpa = c.frame.gpa;
    const lines = &c.frame.region_lines;
    const tolerance = 0.25;
    const first = lines.contours.items.len;
    switch (shape) {
        .rect => |b| {
            var p = c.path();
            p.rect(b);
            c.check(p.path.flatten(gpa, c.to_box, tolerance, lines));
        },
        .path => |p| c.check(p.path.flatten(gpa, c.to_box, tolerance, lines)),
        .line => |l| {
            var center: scene.Path.Polylines = .{};
            c.check(l.path.path.flatten(c.arena, .identity, tolerance, &center));
            const from = lines.points.items.len;
            c.check(scene.stroke.stroke(gpa, &center, .{ .width = l.width, .join = .bevel, .cap = .round }, tolerance, lines));
            for (lines.points.items[from..]) |*q| q.* = c.to_box.apply(q[0], q[1]);
        },
    }
    const count = lines.contours.items.len - first;
    if (count == 0) return;
    c.check(c.frame.regions.append(gpa, .{ .el = c.el, .id = id, .first = @intCast(first), .count = @intCast(count) }));
}

/// Saves the state set by `translate`, `scaleBy`, `rotate`, `clip` and `opacity`. Restore it with
/// `restore`: `c.save(); defer c.restore();`.
pub fn save(c: *Canvas) void {
    c.check(c.saved.append(c.arena, c.pushed.items.len));
}

pub fn restore(c: *Canvas) void {
    c.popTo(c.saved.pop() orelse return);
}

pub fn translate(c: *Canvas, x: f32, y: f32) void {
    c.transform(.translate(x, y));
}

pub fn scaleBy(c: *Canvas, x: f32, y: f32) void {
    c.transform(.scale(x, y));
}

/// Rotates subsequent drawing clockwise around the origin.
pub fn rotate(c: *Canvas, radians: f32) void {
    c.transform(.rotate(radians));
}

pub fn transform(c: *Canvas, t: scene.Transform) void {
    c.push(.{ .transform = c.to_box }, c.sc.pushTransform(c.env.gpa, t));
    c.to_box = c.to_box.mul(t);
}

/// Clips subsequent drawing to a rectangle with an optional corner radius.
pub fn clip(c: *Canvas, b: Bounds, radius: f32) void {
    c.push(.clip, c.sc.pushClip(c.env.gpa, b, .all(radius)));
}

/// Multiplies the opacity of subsequent drawing by `v`.
pub fn opacity(c: *Canvas, v: f32) void {
    c.push(.opacity, c.sc.pushOpacity(c.env.gpa, v));
}

/// Requests another frame. Call it while the drawing is animated with `now_ms`. No frames are
/// requested while the canvas is out of view.
pub fn animate(c: *Canvas) void {
    if (!c.sc.visibleArea().isEmpty()) c.frame.animating = true;
}

/// Resolves a color reference with the current theme.
pub fn color(c: *const Canvas, ref: ColorRef) core.Color {
    return style.Computed.resolveColor(ref, c.el.computed.color, c.env.theme);
}

/// Returns `b` with its edges aligned to device pixels.
pub fn snap(c: *const Canvas, b: Bounds) Bounds {
    const at = c.sc.deviceOrigin() orelse return b;
    const s = c.scale;
    const x0 = (paint_box.nearest(b.x * s + at[0]) - at[0]) / s;
    const y0 = (paint_box.nearest(b.y * s + at[1]) - at[1]) / s;
    const x1 = (paint_box.nearest((b.x + b.w) * s + at[0]) - at[0]) / s;
    const y1 = (paint_box.nearest((b.y + b.h) * s + at[1]) - at[1]) / s;
    return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
}

fn push(c: *Canvas, what: Pushed, done: error{OutOfMemory}!void) void {
    done catch {
        c.failed = true;
        return;
    };
    c.pushed.append(c.arena, what) catch {
        c.pop(what);
        c.failed = true;
    };
}

fn pop(c: *Canvas, what: Pushed) void {
    switch (what) {
        .transform => |before| {
            c.sc.popTransform();
            c.to_box = before;
        },
        .clip => c.sc.popClip(),
        .opacity => c.sc.popLayer(c.env.gpa) catch {
            c.failed = true;
        },
    }
}

fn popTo(c: *Canvas, len: usize) void {
    while (c.pushed.items.len > len) c.pop(c.pushed.pop().?);
}

fn check(c: *Canvas, done: error{OutOfMemory}!void) void {
    done catch {
        c.failed = true;
    };
}

fn checkMask(c: *Canvas, done: scene.Scene.MaskError!void) void {
    done catch |err| {
        c.failed = c.failed or err == error.OutOfMemory;
    };
}

fn inkOf(c: *Canvas, ref: ColorRef, gradient: ?Gradient) scene.Scene.Ink {
    if (gradient) |g| if (c.gradientOf(g, .{ 0, 0 })) |made| return .{ .gradient = made };
    return .{ .color = c.color(ref) };
}

/// `g` for the scene, from `origin`.
fn gradientOf(c: *Canvas, g: Gradient, origin: [2]f32) ?scene.Scene.Gradient {
    const stops_in = switch (g) {
        inline else => |v| v.stops,
    };
    const stops = c.arena.alloc(scene.Scene.ColorStop, stops_in.len) catch {
        c.failed = true;
        return null;
    };
    for (stops, stops_in) |*to, from| to.* = .{ .color = c.color(from[0]), .offset = from[1] };
    return switch (g) {
        .linear => |l| .{ .paint = .linear, .stops = stops, .geometry = .{ l.from[0] - origin[0], l.from[1] - origin[1], l.to[0] - origin[0], l.to[1] - origin[1] } },
        .radial => |r| .{ .paint = .radial, .stops = stops, .geometry = .{ r.center[0] - origin[0], r.center[1] - origin[1], r.radius, r.radius } },
    };
}

fn linesOf(c: *Canvas, s: []const u8, opts: Text) ?*const text_mod.Layout {
    return c.layout(s, opts) catch |err| {
        c.failed = c.failed or err == error.OutOfMemory;
        return null;
    };
}

fn layout(c: *Canvas, s: []const u8, opts: Text) Frame.Error!*const text_mod.Layout {
    var how = try text_boxes.styleOf(c.el, c.env, if (opts.width == null) .pre else .pre_wrap);
    const own = c.el.computed;
    if (opts.size) |px| how.size = px;
    if (opts.weight != null or opts.font != null) {
        const weight = opts.weight orelse own.font_weight;
        const stack = if (opts.font) |f| switch (f) {
            .token => |t| c.env.theme.font(t),
            .stack => |names| names,
        } else own.font;
        const fam = try c.env.fonts.resolveFamily(stack, weight, c.env.default_family);
        how.font = try c.env.fonts.fontStyled(fam, weight, own.font_style);
    }
    return c.env.texts.get(c.env.gpa, c.env.fonts, s, how, .{ .width = opts.width, .scale = c.scale });
}

/// Runs the drawing of canvas `el`, painted at `b`.
pub fn paint(frame: *Frame, el: *const Element, b: Bounds, cb_width: f32, env: *const Frame.Env, sc: *scene.Scene, atlas: scene.Atlas) Frame.Error!void {
    const cp = el.computed;
    const border = paint_box.borderWidths(cp);
    const content = paint_box.contentBox(cp, b, cb_width);
    if (content.w <= 0 or content.h <= 0) return;
    const inside: Bounds = .{ .x = b.x + border.left, .y = b.y + border.top, .w = b.w - border.left - border.right, .h = b.h - border.top - border.bottom };
    try sc.pushClip(env.gpa, inside, paint_box.radii(cp, b.w, b.h).fit(b.w, b.h).inner(border));
    defer sc.popClip();
    try paintIn(frame, el, content, env, sc, atlas, el.data.canvas);
}

/// Runs `draw` on a canvas over `part` of `el`.
pub fn paintIn(frame: *Frame, el: *const Element, part: Bounds, env: *const Frame.Env, sc: *scene.Scene, atlas: scene.Atlas, draw: anytype) Frame.Error!void {
    const to_box: scene.Transform = .translate(part.x, part.y);
    try sc.pushTransform(env.gpa, to_box);
    defer sc.popTransform();
    var c: Canvas = .{
        .width = part.w,
        .height = part.h,
        .now_ms = env.now_ms,
        .reduced_motion = env.reduced_motion,
        .scale = env.scale,
        .arena = env.arena,
        .frame = frame,
        .el = el,
        .env = env,
        .sc = sc,
        .atlas = atlas,
        .to_box = to_box,
    };
    draw.call(&c);
    c.popTo(0);
    if (c.failed) return error.OutOfMemory;
}

/// A numbered part of a canvas: contours of `Frame.region_lines`, in the box's coordinates.
pub const Region = struct {
    el: *const Element,
    id: usize,
    first: u32,
    count: u32,
};

/// The region of the box at hit `i` that the window's point (x, y) is on.
pub fn regionAt(frame: *const Frame, i: u32, x: f32, y: f32) ?usize {
    const h = frame.hits.items[i];
    if (h.el.kind != .canvas and h.el.kind != .input) return null;
    const p = h.local(x, y);
    var k = frame.regions.items.len;
    while (k > 0) {
        k -= 1;
        const r = frame.regions.items[k];
        if (r.el != h.el) continue;
        const lines = &frame.region_lines;
        if (lines.containsIn(lines.contours.items[r.first..][0..r.count], p[0], p[1], .nonzero)) return r.id;
    }
    return null;
}
