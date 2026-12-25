//! The app's icon in the tray on Windows, and in the menu bar on macOS.

const std = @import("std");
const builtin = @import("builtin");
const c = @import("sdl3");
const desktop = @import("../../desktop.zig");

const Tray = @This();
const MenuItem = desktop.MenuItem;

handle: *c.SDL_Tray,
menu: *c.SDL_TrayMenu,

/// Told the picks of whichever tray: SDL calls back on the main thread.
var told: ?desktop.Told = null;

pub fn open(what: desktop.Tray, tell: desktop.Told) ?Tray {
    const icon = surface(what.icon);
    defer if (icon) |s| c.SDL_DestroySurface(s);
    // SDL reads the tooltip on Windows even when there is none.
    const handle = c.SDL_CreateTray(icon, "") orelse return null;
    const menu = c.SDL_CreateTrayMenu(handle) orelse {
        c.SDL_DestroyTray(handle);
        return null;
    };
    told = tell;
    var self: Tray = .{ .handle = handle, .menu = menu };
    self.fill(what);
    return self;
}

pub fn close(self: Tray) void {
    c.SDL_DestroyTray(self.handle);
}

pub fn set(self: *Tray, what: desktop.Tray) void {
    const icon = surface(what.icon);
    defer if (icon) |s| c.SDL_DestroySurface(s);
    c.SDL_SetTrayIcon(self.handle, icon);
    self.fill(what);
}

fn fill(self: *Tray, what: desktop.Tray) void {
    var buf: [256]u8 = undefined;
    c.SDL_SetTrayTooltip(self.handle, if (what.tooltip.len > 0) cut(&buf, what.tooltip) else null);
    while (true) {
        var n: c_int = 0;
        const had = c.SDL_GetTrayEntries(self.menu, &n);
        if (had == null or n == 0) break;
        c.SDL_RemoveTrayEntry(@constCast(had[0]));
    }
    insert(self.menu, what.items);
}

fn insert(menu: *c.SDL_TrayMenu, items: []const MenuItem) void {
    var buf: [256]u8 = undefined;
    for (items) |it| {
        if (it.separator) {
            _ = c.SDL_InsertTrayEntryAt(menu, -1, null, 0);
            continue;
        }
        var flags: c.SDL_TrayEntryFlags = if (it.items.len > 0) c.SDL_TRAYENTRY_SUBMENU else if (it.checked != null) c.SDL_TRAYENTRY_CHECKBOX else c.SDL_TRAYENTRY_BUTTON;
        if (it.disabled) flags |= c.SDL_TRAYENTRY_DISABLED;
        if (it.checked orelse false) flags |= c.SDL_TRAYENTRY_CHECKED;
        const entry = c.SDL_InsertTrayEntryAt(menu, -1, cut(&buf, it.text), flags) orelse continue;
        if (it.items.len > 0) {
            if (c.SDL_CreateTraySubmenu(entry)) |sub| insert(sub, it.items);
        } else c.SDL_SetTrayEntryCallback(entry, picked, @ptrFromInt(it.id));
    }
}

fn picked(userdata: ?*anyopaque, entry: ?*c.SDL_TrayEntry) callconv(.c) void {
    // SDL checks and unchecks it itself; the app says what it is.
    if (c.SDL_GetTrayEntryChecked(entry)) c.SDL_SetTrayEntryChecked(entry, false) else c.SDL_SetTrayEntryChecked(entry, true);
    if (told) |t| t.menu(@intCast(@intFromPtr(userdata)));
}

fn surface(p: ?desktop.Picture) ?*c.SDL_Surface {
    const pic = p orelse return null;
    const s = c.SDL_CreateSurfaceFrom(@intCast(pic.width), @intCast(pic.height), c.SDL_PIXELFORMAT_RGBA32, @constCast(pic.rgba.ptr), @intCast(pic.width * 4)) orelse return null;
    // One of its own, as the caller's pixels last only the call.
    defer c.SDL_DestroySurface(s);
    return c.SDL_DuplicateSurface(s);
}

/// `s` ending with a zero, whole characters of it when it is long.
fn cut(buf: *[256]u8, s: []const u8) [*:0]const u8 {
    var n = @min(s.len, buf.len - 1);
    while (n < s.len and n > 0 and s[n] & 0xc0 == 0x80) n -= 1;
    @memcpy(buf[0..n], s[0..n]);
    buf[n] = 0;
    return buf[0..n :0];
}

test cut {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("Öffnen", std.mem.span(cut(&buf, "Öffnen")));
    const long: [200]u8 = @splat('a');
    try std.testing.expectEqualStrings(&(@as([254]u8, @splat('b'))), std.mem.span(cut(&buf, (@as([254]u8, @splat('b'))) ++ "ü")));
    try std.testing.expectEqualStrings(&long, std.mem.span(cut(&buf, &long)));
}

test "a tray opens with a menu and takes another" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const quiet: desktop.Told = undefined;
    var tray = open(.{ .icon = null, .items = &.{
        .{ .id = 1, .text = "Show" },
        .{ .separator = true },
        .{ .text = "More", .items = &.{.{ .id = 2, .text = "Quit" }} },
    } }, quiet) orelse return error.NoTray;
    defer tray.close();
    var n: c_int = 0;
    _ = c.SDL_GetTrayEntries(tray.menu, &n);
    try std.testing.expectEqual(3, n);
    tray.set(.{ .icon = null, .tooltip = "Reminder", .items = &.{.{ .id = 1, .text = "Show" }} });
    _ = c.SDL_GetTrayEntries(tray.menu, &n);
    try std.testing.expectEqual(1, n);
}
