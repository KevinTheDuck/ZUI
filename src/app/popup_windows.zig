//! Shows the overlays that left a window, each in a popup window of the system's. The GPU
//! draws them offscreen: SDL gives it no transparent windows.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const platform = @import("platform");
const render = @import("render");
const element = @import("element");
const Window = @import("Window.zig");
const Popup = element.Popups.Popup;

pub const PopupWindows = struct {
    /// Each after the one it belongs to.
    open: std.ArrayList(Shown) = .empty,
    /// Edges of the screen told by where the system put popups, while an overlay is open that
    /// they keep where it is, in the window or out.
    learned: ?scene.Bounds = null,
    /// The system shows no popups: overlays stay in the window.
    unavailable: bool = false,

    const Shown = struct {
        gid: u64,
        pw: platform.Window,
        renderer: render.Renderer,
        parent: ?u64,
        takes_pointer: bool,
        bounds: scene.Bounds,
        /// What it shows, by hash; 0 when it is to be shown again.
        content: u64 = 0,

        fn close(s: *Shown) void {
            s.renderer.deinit();
            s.pw.close();
        }
    };

    /// Before the window, whose children they are.
    pub fn deinit(self: *PopupWindows, gpa: std.mem.Allocator) void {
        self.closeFrom(0);
        self.open.deinit(gpa);
    }

    pub fn closeFrom(self: *PopupWindows, n: usize) void {
        while (self.open.items.len > n) {
            var s = self.open.pop().?;
            s.close();
        }
    }

    pub fn find(self: *PopupWindows, id: core.event.WindowId) ?*Shown {
        for (self.open.items) |*s| if (s.pw.id() == id) return s;
        return null;
    }

    /// Tells `w` what is around it, before it draws.
    pub fn look(self: *PopupWindows, w: *Window, pw: platform.Window) void {
        if (!mayLeave(&w.frame)) self.learned = null;
        const s = (if (self.unavailable) null else pw.screen()) orelse {
            w.screen = null;
            return;
        };
        const a = s.area;
        const area = self.learned orelse if (s.known) scene.Bounds{ .x = a.x, .y = a.y, .w = a.w, .h = a.h } else
            // It may be anywhere: as far as if the window were at the screen's other end.
            scene.Bounds{ .x = -a.w, .y = -a.h, .w = w.size[0] + 2 * a.w, .h = w.size[1] + 2 * a.h };
        w.screen = .{ .area = area, .size = .{ a.w, a.h } };
    }

    /// Shows the popups of the frame `w` just drew. When the system put one elsewhere than
    /// asked, `w` draws again, knowing where the screen ends.
    pub fn show(self: *PopupWindows, w: *Window, main: platform.Window, device: *render.Device) !void {
        self.sync(w, main, device) catch |err| switch (err) {
            error.WindowCreate => {
                std.log.warn("the system shows no popup windows: menus stay in the window", .{});
                self.closeFrom(0);
                self.unavailable = true;
                w.dirty = true;
            },
            else => return err,
        };
    }

    fn sync(self: *PopupWindows, w: *Window, main: platform.Window, device: *render.Device) !void {
        const popups = w.frame.popups.shown();
        // The first that is no longer there, and all after: they may be its children.
        for (self.open.items, 0..) |*s, i| {
            if (i < popups.len and popups[i].gid == s.gid and popups[i].takes_pointer == s.takes_pointer and parentOf(popups, popups[i]) == s.parent) continue;
            self.closeFrom(i);
            break;
        }
        for (popups, 0..) |*p, i| {
            const parent = if (p.parent) |n| self.open.items[n].pw else main;
            const from: [2]f32 = if (p.parent) |n| .{ popups[n].bounds.x, popups[n].bounds.y } else .{ 0, 0 };
            const at: platform.Window.Rect = .{ .x = p.bounds.x - from[0], .y = p.bounds.y - from[1], .w = p.bounds.w, .h = p.bounds.h };
            const fresh = i == self.open.items.len;
            if (fresh) {
                try self.open.ensureUnusedCapacity(w.app.gpa, 1);
                const pw = try parent.openPopup(at, p.takes_pointer);
                errdefer pw.close();
                self.open.appendAssumeCapacity(.{ .gid = p.gid, .pw = pw, .renderer = try .initShared(device, null), .parent = parentOf(popups, p.*), .takes_pointer = p.takes_pointer, .bounds = p.bounds });
            }
            const s = &self.open.items[i];
            const placed = fresh or !std.meta.eql(s.bounds, p.bounds);
            if (!fresh and placed) {
                parent.placePopup(s.pw, at);
                s.bounds = p.bounds;
                s.content = 0;
            }
            if (placed and self.learn(w, p.bounds, parent.popupShift(s.pw, at))) return;
            const content = hashOf(&p.scene);
            if (content == s.content) continue;
            const size: [2]u32 = .{ @intFromFloat(@round(p.bounds.w * w.scale)), @intFromFloat(@round(p.bounds.h * w.scale)) };
            const pixels = try s.renderer.read(w.app.gpa, &p.scene, size, .transparent);
            defer w.app.gpa.free(pixels);
            try s.pw.present(pixels, size);
            s.content = content;
        }
    }

    /// The system moved a popup by `shift` to keep it on the screen, which ends where it did.
    fn learn(self: *PopupWindows, w: *Window, asked: scene.Bounds, shift: [2]f32) bool {
        if (@abs(shift[0]) < 1 and @abs(shift[1]) < 1) return false;
        const a = (w.screen orelse return false).area;
        const known = ended(a, asked, shift);
        if (std.meta.eql(known, a)) return false;
        self.learned = known;
        w.dirty = true;
        return true;
    }
};

/// Whether an overlay that may leave the window is open.
fn mayLeave(frame: *const element.Frame) bool {
    for (frame.overlay_hits.items) |i| if (frame.hits.items[i].el.overlay.?.past_window) return true;
    return false;
}

/// `area` without what is past the edges a box at `asked` was moved in from.
fn ended(area: scene.Bounds, asked: scene.Bounds, shift: [2]f32) scene.Bounds {
    var lo: [2]f32 = .{ area.x, area.y };
    var hi: [2]f32 = .{ area.x + area.w, area.y + area.h };
    const from: [2]f32 = .{ asked.x, asked.y };
    const to: [2]f32 = .{ asked.x + asked.w, asked.y + asked.h };
    for (0..2) |i| {
        if (shift[i] <= -1) hi[i] = @min(hi[i], to[i] + shift[i]);
        if (shift[i] >= 1) lo[i] = @max(lo[i], from[i] + shift[i]);
    }
    return .{ .x = lo[0], .y = lo[1], .w = @max(0, hi[0] - lo[0]), .h = @max(0, hi[1] - lo[1]) };
}

fn parentOf(popups: []const Popup, p: Popup) ?u64 {
    return if (p.parent) |n| popups[n].gid else null;
}

/// Never 0.
fn hashOf(s: *const scene.Scene) u64 {
    var h = std.hash.Wyhash.init(0);
    inline for (.{ "quads", "shadows", "mono_sprites", "poly_sprites", "stops", "transforms", "clips" }) |list|
        h.update(std.mem.sliceAsBytes(@field(s, list).items));
    for (s.batches.items) |b| h.update(std.mem.asBytes(&b));
    for (s.layers.items) |l| h.update(std.mem.asBytes(&l));
    return h.final() | 1;
}

test "where the system moved a popup from tells where the screen ends" {
    const area: scene.Bounds = .{ .x = -1000, .y = -1000, .w = 3000, .h = 3000 };
    const asked: scene.Bounds = .{ .x = 700, .y = 500, .w = 100, .h = 200 };
    try std.testing.expectEqual(scene.Bounds{ .x = -1000, .y = -1000, .w = 3000, .h = 1650 }, ended(area, asked, .{ 0, -50 }));
    try std.testing.expectEqual(scene.Bounds{ .x = 720, .y = -1000, .w = 1280, .h = 3000 }, ended(area, asked, .{ 20, 0 }));
    try std.testing.expectEqual(area, ended(area, asked, .{ 0.3, -0.3 }));
}
