//! What the window's last frames changed. Its images take turns, so the one drawn next shows an older
//! frame: this tells what of that is no longer so.

const std = @import("std");
const scene_mod = @import("scene");
const Changes = scene_mod.Changes;
const Scene = scene_mod.Scene;

const Shown = @This();

/// Of the frames before the last, the newest first.
earlier: [longest]Changes = @splat(.everything),
/// How many pages the atlas had given up by the last frame.
given_up: u32 = 0,

const longest = 6;

/// What differs between `scene` and the frame before by `age`, 0 for one not known, when `changes`
/// are from the last frame. The frame drawn with this is the last from then on.
pub fn since(self: *Shown, age: u32, size: [2]u32, given_up: u32, scene: *const Scene, changes: *const Changes) Changes {
    // Another tile may be where one was, and looks like it to the scene.
    const now: Changes = if (given_up == self.given_up and std.meta.eql(changes.size, size)) changes.* else .everything;
    self.given_up = given_up;
    var all = now;
    if (age == 0 or age > longest) all = .everything;
    if (!all.everywhere) for (self.earlier[0 .. age - 1]) |*older| all.join(older, scene);
    std.mem.copyBackwards(Changes, self.earlier[1..], self.earlier[0 .. longest - 1]);
    self.earlier[0] = now;
    return all;
}

/// The last frame may not have been drawn as told.
pub fn forget(self: *Shown) void {
    self.earlier[0] = .everything;
}

const testing = std.testing;

fn at(x: u32) Changes {
    var c: Changes = .{ .size = .{ 900, 900 }, .len = 1 };
    c.rects[0] = .{ .x0 = x, .y0 = 0, .x1 = x + 32, .y1 = 32 };
    return c;
}

test "an image is brought up to date from the frame it shows" {
    var scene: Scene = .{};
    defer scene.deinit(testing.allocator);
    var shown: Shown = .{};
    const size = [2]u32{ 900, 900 };
    // One that holds nothing, then the last frame's own.
    try testing.expect(shown.since(0, size, 0, &scene, &at(0)).everywhere);
    try testing.expectEqual(@as(usize, 1), shown.since(1, size, 0, &scene, &at(200)).len);
    // From two frames ago: what both changed. From before the scene was known: all.
    try testing.expectEqual(@as(usize, 2), shown.since(2, size, 0, &scene, &at(400)).len);
    try testing.expectEqual(@as(usize, 3), shown.since(3, size, 0, &scene, &at(600)).len);
    try testing.expect(shown.since(longest + 1, size, 0, &scene, &at(0)).everywhere);
    // A frame that failed, another size and an atlas that gave up tiles leave nothing to go by.
    shown.forget();
    try testing.expect(shown.since(2, size, 0, &scene, &at(0)).everywhere);
    try testing.expect(shown.since(1, .{ 900, 899 }, 0, &scene, &at(0)).everywhere);
    try testing.expect(!shown.since(1, size, 0, &scene, &at(0)).everywhere);
    try testing.expect(shown.since(1, size, 1, &scene, &at(0)).everywhere);
}
