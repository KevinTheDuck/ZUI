//! Image boxes: sized by the image's own size and aspect, painted by `object-fit` from the
//! copy of it nearest the size it draws at.

const std = @import("std");
const scene = @import("scene");
const style = @import("style");
const layout = @import("layout");
const Element = @import("Element.zig");
const paint_box = @import("paint.zig");
const Frame = @import("Frame.zig");

pub fn measureOf(el: *Element) layout.Measure {
    return .{ .ctx = el, .f = measure };
}

/// Its own size; with one side set, the other keeps the aspect, the box's if it has one,
/// else the image's; nothing it does not know until the image loads.
fn measure(ctx: *anyopaque, _: ?*const anyopaque, known: [2]?f32, avail: [2]layout.Avail) layout.Tree.Error![2]f32 {
    const el: *Element = @ptrCast(@alignCast(ctx));
    const d = el.data.image;
    var n = d.entry.size() orelse .{ 0, 0 };
    // Sized by a percentage, it gives way to the room it is in: its least width is none, as
    // CSS has for replaced boxes.
    const c = el.computed;
    if (known[0] == null and avail[0] == .min_content and (c.width.rel or c.max_width.rel)) n = .{ 0, 0 };
    const r: f32 = if (d.ratio > 0) d.ratio else if (n[1] > 0) n[0] / n[1] else 0;
    if (known[0]) |w| if (known[1]) |h| return .{ w, h };
    if (known[0]) |w| return .{ w, if (r > 0) w / r else 0 };
    if (known[1]) |h| return .{ h * r, h };
    return if (d.ratio > 0 and n[0] > 0) .{ n[0], n[0] / d.ratio } else n;
}

/// Where an image `n` lands in `box` by `fit`, `pos` placing what is left over.
pub fn placed(n: [2]f32, box: scene.Bounds, fit: style.ObjectFit, pos: [2]style.Length) scene.Bounds {
    if (fit == .fill or n[0] <= 0 or n[1] <= 0) return box;
    const contain = @min(box.w / n[0], box.h / n[1]);
    const k: f32 = switch (fit) {
        .fill => unreachable,
        .contain => contain,
        .cover => @max(box.w / n[0], box.h / n[1]),
        .none => 1,
        .scale_down => @min(1, contain),
    };
    const w = n[0] * k;
    const h = n[1] * k;
    return .{ .x = box.x + pos[0].of(box.w - w), .y = box.y + pos[1].of(box.h - h), .w = w, .h = h };
}

/// Paints `el`'s image in its content box, cut to the box's corners where it reaches them.
/// An animation shows the frame for `now_ms`, or its first under reduced motion, and asks
/// `wake` for a frame when the next is due.
pub fn paint(el: *const Element, b: scene.Bounds, cb_width: f32, env: *const Frame.Env, wake: *?i64, sc: *scene.Scene, atlas: scene.Atlas) error{OutOfMemory}!void {
    const entry = el.data.image.entry;
    entry.touch(env.now_ms);
    const n = entry.size() orelse return;
    const gpa = env.gpa;
    const c = el.computed;
    const content = paint_box.contentBox(c, b, cb_width, env.scale);
    if (content.w <= 0 or content.h <= 0) return;
    const at = placed(n, content, c.object_fit, c.object_position);
    if (at.w <= 0 or at.h <= 0) return;
    const tile = try tileOf(entry, .{ at.w, at.h }, env, wake, atlas) orelse return;
    if (fills(content, at)) |whole| {
        // Rounded with the box where it fills it; a letterboxed image keeps square corners.
        return sc.addPolySprite(gpa, at, tile, .{ .corner_radii = if (whole) paint_box.contentRadii(c, b, content) else .{} });
    }
    try sc.pushClip(gpa, content, paint_box.contentRadii(c, b, content));
    defer sc.popClip();
    try sc.addPolySprite(gpa, at, tile, .{});
}

/// Paints surface `el` in its content box.
pub fn paintSurface(frame: *Frame, el: *const Element, b: scene.Bounds, cb_width: f32, env: *const Frame.Env, sc: *scene.Scene) error{OutOfMemory}!void {
    const from = el.data.surface;
    const c = el.computed;
    const content = paint_box.contentBox(c, b, cb_width, env.scale);
    if (content.w <= 0 or content.h <= 0) return;
    var at = content;
    var s: scene.Surface = .{ .id = el.gid, .size = undefined, .source = undefined, .smooth = from.smooth };
    if (from.pixels) |px| {
        if (px.width == 0 or px.height == 0) return;
        std.debug.assert(px.rgba.len == @as(usize, px.width) * px.height * 4);
        at = placed(.{ @floatFromInt(px.width), @floatFromInt(px.height) }, content, c.object_fit, c.object_position);
        s.size = .{ px.width, px.height };
        s.source = .{ .pixels = px.* };
    } else if (from.shader) |shader| {
        std.debug.assert(from.params.len <= scene.Shader.max_params);
        s.size = pixelsOf(content, env.scale);
        s.source = .{ .shader = .{ .shader = shader, .params = @splat(0), .now_ms = env.now_ms } };
        @memcpy(s.source.shader.params[0..from.params.len], from.params);
    } else if (from.gpu) |draw| {
        s.size = pixelsOf(content, env.scale);
        s.source = .{ .draw = .{ .ctx = draw.ctx, .f = draw.f, .now_ms = env.now_ms } };
    } else return;
    const radii = paint_box.contentRadii(c, b, content);
    const whole = fills(content, at);
    if (whole == null) try sc.pushClip(env.gpa, content, radii);
    defer if (whole == null) sc.popClip();
    const shows = try sc.addSurface(env.gpa, at, s, .{ .corner_radii = if (whole orelse false) radii else .{} });
    if (shows and from.animate) frame.animating = true;
}

fn pixelsOf(content: scene.Bounds, scale: f32) [2]u32 {
    return .{ @intFromFloat(@max(1, @round(content.w * scale))), @intFromFloat(@max(1, @round(content.h * scale))) };
}

/// Whether something at `at` fills `content`; null when it reaches past it.
fn fills(content: scene.Bounds, at: scene.Bounds) ?bool {
    if (at.x < content.x - 0.01 or at.y < content.y - 0.01 or at.x + at.w > content.x + content.w + 0.01 or at.y + at.h > content.y + content.h + 0.01) return null;
    return at.w >= content.w - 0.01 and at.h >= content.h - 0.01;
}

/// The copy of a loaded image nearest `size`, at its frame for now; null when the image is not
/// there or the atlas cannot take it.
pub fn tileOf(entry: *const @import("image").Entry, size: [2]f32, env: *const Frame.Env, wake: *?i64, atlas: scene.Atlas) error{OutOfMemory}!?scene.Atlas.Tile {
    if (entry.state != .ready) return null;
    const im = entry.image orelse return null;
    var level = im.levelFor(size[0] * env.scale, size[1] * env.scale);
    var l = im.levels[level];
    if (im.frames.len > 1 and !env.reduced_motion) {
        const f = im.frameAt(env.now_ms - (entry.started_ms orelse env.now_ms));
        level = 0x10000 + f.index;
        l = .{ .width = im.width, .height = im.height, .pixels = im.frames[f.index].pixels };
        if (f.left_ms) |left| {
            const next = env.now_ms +| left;
            wake.* = if (wake.*) |w| @min(w, next) else next;
        }
    }
    const key: scene.Atlas.Key = .{ .kind = .poly, .id = im.tileId(level) };
    // An image the atlas cannot take is left out, as text glyphs are.
    return atlas.get(key) orelse atlas.insert(key, .{ .width = l.width, .height = l.height, .pixels = l.pixels }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
}

test "object-fit places an image as CSS does" {
    const box: scene.Bounds = .{ .x = 10, .y = 20, .w = 200, .h = 100 };
    const mid: [2]style.Length = .{ .{ .pct = 50, .rel = true }, .{ .pct = 50, .rel = true } };
    const n: [2]f32 = .{ 400, 400 };
    try std.testing.expectEqual(box, placed(n, box, .fill, mid));
    try std.testing.expectEqual(scene.Bounds{ .x = 60, .y = 20, .w = 100, .h = 100 }, placed(n, box, .contain, mid));
    try std.testing.expectEqual(scene.Bounds{ .x = 10, .y = -30, .w = 200, .h = 200 }, placed(n, box, .cover, mid));
    try std.testing.expectEqual(scene.Bounds{ .x = -90, .y = -130, .w = 400, .h = 400 }, placed(n, box, .none, mid));
    try std.testing.expectEqual(scene.Bounds{ .x = 85, .y = 45, .w = 50, .h = 50 }, placed(.{ 50, 50 }, box, .scale_down, mid));
    // A position at the start puts the image's start at the box's.
    try std.testing.expectEqual(scene.Bounds{ .x = 10, .y = 20, .w = 100, .h = 100 }, placed(n, box, .contain, .{ .{}, .{} }));
}
