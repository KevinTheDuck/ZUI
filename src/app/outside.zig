//! Shows the app's tray icon, menus and notifications by the system, as `Menus` has them.

const std = @import("std");
const platform = @import("platform");
const image = @import("image");
const element = @import("element");
const App = @import("App.zig");
const Menu = @import("Menus.zig").Menu;

const Allocator = std.mem.Allocator;
const MenuItem = platform.MenuItem;

pub const Outside = struct {
    /// The versions shown.
    bar: u32 = 0,
    tray: u32 = 0,
    /// The tray icon last decoded, for the bytes it is of.
    icon: ?struct { of: []const u8, width: u32, height: u32, rgba: []u8 } = null,

    pub fn deinit(self: *Outside, gpa: Allocator) void {
        if (self.icon) |i| gpa.free(i.rgba);
    }

    /// Shows what changed since the last time.
    pub fn sync(self: *Outside, app: *App, p: *platform.Platform) error{OutOfMemory}!void {
        const m = &app.menus;
        if (self.bar == m.bar_version and self.tray == m.tray_version and m.notices.items.len == 0) return;
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        if (self.bar != m.bar_version) {
            var id = m.bar_first;
            const menus = try a.alloc(MenuItem, m.bar.len);
            for (m.bar, menus) |menu, *o| o.* = .{ .text = menu.text, .items = try items(app, a, menu.items, &id) };
            p.desktop.setMenus(menus);
            self.bar = m.bar_version;
        }
        if (self.tray != m.tray_version) {
            var id = m.tray_first;
            const shown = p.desktop.setTray(if (m.tray) |t| .{
                .icon = try self.picture(app.gpa, t.icon),
                .tooltip = t.tooltip,
                .items = try items(app, a, t.menu, &id),
            } else null);
            if (!shown) std.log.warn("the system shows no tray icon", .{});
            self.tray = m.tray_version;
        }
        while (m.takeNotice()) |n| {
            defer m.freeNotice(n);
            if (!p.desktop.notify(.{ .id = n.id, .title = n.what.title, .body = n.what.body, .clickable = n.what.action != null }))
                std.log.warn("the system shows no notifications for the app", .{});
        }
    }

    fn picture(self: *Outside, gpa: Allocator, bytes: []const u8) error{OutOfMemory}!?platform.Picture {
        if (self.icon == null or self.icon.?.of.ptr != bytes.ptr or self.icon.?.of.len != bytes.len) {
            const im = image.Image.decode(gpa, bytes) catch |err| {
                std.log.warn("the tray icon cannot be shown ({s})", .{@errorName(err)});
                return null;
            };
            defer im.destroy(gpa);
            const level = im.levels[0];
            const rgba = try straight(gpa, level.pixels);
            if (self.icon) |i| gpa.free(i.rgba);
            self.icon = .{ .of = bytes, .width = level.width, .height = level.height, .rgba = rgba };
        }
        const i = self.icon.?;
        return .{ .width = i.width, .height = i.height, .rgba = i.rgba };
    }
};

/// `list` as the system takes it, numbered as `Menus` counts them.
fn items(app: *App, a: Allocator, list: []const Menu.Item, id: *u32) error{OutOfMemory}![]MenuItem {
    const out = try a.alloc(MenuItem, list.len);
    const first = id.*;
    id.* += @intCast(list.len);
    for (list, out, 0..) |it, *o, i| o.* = .{
        .id = first + @as(u32, @intCast(i)),
        .text = it.text,
        .separator = it.kind == .separator,
        .checked = it.checked,
        .disabled = it.disabled,
        .keys = if (it.action) |action| keysOf(app, action) else null,
        .items = try items(app, a, it.submenu, id),
    };
    return out;
}

/// The keys that run `action` anywhere, or in an input: a menu shows one keystroke.
fn keysOf(app: *App, action: element.Action) ?MenuItem.Keys {
    const b = app.keymap.bindingFor(action, &.{}) orelse app.keymap.bindingFor(action, &.{@import("input").editing.context}) orelse return null;
    const keys = b.sequence();
    return if (keys.len == 1) .{ .code = keys[0].code, .mods = keys[0].mods } else null;
}

/// A picture's pixels, not multiplied by their alpha as the renderer has them.
pub fn straight(gpa: Allocator, pixels: []const u8) error{OutOfMemory}![]u8 {
    const out = try gpa.dupe(u8, pixels);
    var i: usize = 0;
    while (i < out.len) : (i += 4) {
        const alpha: u32 = out[i + 3];
        if (alpha > 0) for (out[i..][0..3]) |*v| {
            v.* = @intCast(@min(255, (@as(u32, v.*) * 255 + alpha / 2) / alpha));
        };
    }
    return out;
}
