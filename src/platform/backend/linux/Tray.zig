//! The app's icon in the desktop's tray: a StatusNotifierItem with its menu, which the bar asks
//! for over the bus.

const std = @import("std");
const desktop = @import("../../desktop.zig");
const Bus = @import("Bus.zig");

const Tray = @This();
const Body = Bus.Body;
const Message = Bus.Message;
const MenuItem = desktop.MenuItem;

const watcher = "org.kde.StatusNotifierWatcher";
const item_path = "/StatusNotifierItem";
const item_interface = "org.kde.StatusNotifierItem";
const menu_path = "/Menu";
const menu_interface = "com.canonical.dbusmenu";
const properties = "org.freedesktop.DBus.Properties";

bus: *Bus,
/// The app's, copied.
id: []const u8,
arena: std.heap.ArenaAllocator,
what: desktop.Tray = .{ .icon = null },
/// How many menus it has had: the bar asks again for one it has not seen.
revision: u32 = 0,
/// The call that has the bar show it, until it answers.
asked: ?u32 = null,
/// Whether a bar shows it.
there: bool = false,

pub fn open(alloc: std.mem.Allocator, bus: *Bus, id: []const u8) error{OutOfMemory}!Tray {
    const own = try alloc.dupe(u8, id);
    bus.hear("type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='" ++ watcher ++ "'");
    return .{ .bus = bus, .id = own, .arena = .init(alloc) };
}

pub fn deinit(self: *Tray) void {
    self.arena.child_allocator.free(self.id);
    self.arena.deinit();
}

pub fn set(self: *Tray, what: desktop.Tray) error{OutOfMemory}!void {
    const first = self.revision == 0;
    var arena: std.heap.ArenaAllocator = .init(self.arena.child_allocator);
    errdefer arena.deinit();
    const a = arena.allocator();
    const kept: desktop.Tray = .{
        .icon = if (what.icon) |p| .{ .width = p.width, .height = p.height, .rgba = try a.dupe(u8, p.rgba) } else null,
        .tooltip = try a.dupe(u8, what.tooltip),
        .items = try copy(a, what.items),
    };
    self.arena.deinit();
    self.arena = arena;
    self.what = kept;
    self.revision += 1;
    if (first) return self.register();
    self.bus.signal(item_path, item_interface, "NewIcon", "", "");
    self.bus.signal(item_path, item_interface, "NewToolTip", "", "");
    var b: Body = .{ .gpa = self.gpa() };
    defer b.deinit();
    b.u(self.revision);
    b.i(0);
    self.bus.signal(menu_path, menu_interface, "LayoutUpdated", "ui", b.done() orelse return error.OutOfMemory);
}

fn copy(a: std.mem.Allocator, items: []const MenuItem) error{OutOfMemory}![]const MenuItem {
    const out = try a.dupe(MenuItem, items);
    for (out) |*it| {
        it.text = try a.dupe(u8, it.text);
        it.items = try copy(a, it.items);
    }
    return out;
}

fn gpa(self: *const Tray) std.mem.Allocator {
    return self.arena.child_allocator;
}

fn register(self: *Tray) void {
    var b: Body = .{ .gpa = self.gpa() };
    defer b.deinit();
    b.str(self.bus.name);
    self.asked = self.bus.call(.{ .to = watcher, .path = "/StatusNotifierWatcher", .interface = watcher, .member = "RegisterStatusNotifierItem", .signature = "s", .body = b.done() orelse return });
}

/// Takes a message for the tray; whether it was one.
pub fn handle(self: *Tray, m: *const Message, told: desktop.Told) bool {
    if (m.kind == .signal) {
        // The bar went, or one came: it does not know the icon.
        if (!m.is("org.freedesktop.DBus", "NameOwnerChanged")) return false;
        var r = m.reader();
        const name = r.str() catch return false;
        _ = r.str() catch return false;
        const now = r.str() catch return false;
        if (!std.mem.eql(u8, name, watcher)) return false;
        self.there = false;
        if (now.len > 0) self.register();
        return true;
    }
    if (m.kind != .call and self.asked != null and m.reply_to == self.asked.?) {
        self.asked = null;
        self.there = m.kind == .answer;
        if (!self.there) std.log.warn("no bar shows the tray icon ({s})", .{m.failure});
        return true;
    }
    if (m.kind != .call) return false;
    const menu = std.mem.eql(u8, m.path, menu_path);
    if (!menu and !std.mem.eql(u8, m.path, item_path)) return false;
    self.serve(m, menu, told) catch self.bus.refuse(m);
    return true;
}

fn serve(self: *Tray, m: *const Message, menu: bool, told: desktop.Told) error{ Bad, Unknown }!void {
    var b: Body = .{ .gpa = self.gpa() };
    defer b.deinit();
    var r = m.reader();
    const signature: []const u8 = if (m.is(properties, "Get")) blk: {
        _ = try r.str();
        const name = try r.str();
        const names = if (menu) &menu_properties else &item_properties;
        const kind = for (names) |p| {
            if (std.mem.eql(u8, p[0], name)) break p[1];
        } else return error.Unknown;
        b.sig(kind);
        self.property(&b, name, menu);
        break :blk "v";
    } else if (m.is(properties, "GetAll")) blk: {
        const all = b.open(8);
        for (if (menu) &menu_properties else &item_properties) |p| {
            b.entry(p[0], p[1]);
            self.property(&b, p[0], menu);
        }
        b.close(all);
        break :blk "a{sv}";
    } else if (m.is("org.freedesktop.DBus.Peer", "Ping"))
        ""
    else if (menu and std.mem.eql(u8, m.interface, menu_interface))
        try self.serveMenu(m.member, &r, &b, told)
    else
        // The menu is all there is to a press on it, and the bar shows that.
        return error.Unknown;
    self.bus.answer(m, signature, b.done() orelse return error.Unknown);
}

const item_properties = [_][2][]const u8{
    .{ "Category", "s" },           .{ "Id", "s" },         .{ "Title", "s" }, .{ "Status", "s" }, .{ "IconName", "s" }, .{ "IconPixmap", "a(iiay)" },
    .{ "ToolTip", "(sa(iiay)ss)" }, .{ "ItemIsMenu", "b" }, .{ "Menu", "o" },
};
const menu_properties = [_][2][]const u8{ .{ "Version", "u" }, .{ "TextDirection", "s" }, .{ "Status", "s" }, .{ "IconThemePath", "as" } };

fn property(self: *const Tray, b: *Body, name: []const u8, menu: bool) void {
    const Name = enum { Category, Id, Title, Status, IconName, IconPixmap, ToolTip, ItemIsMenu, Menu, Version, TextDirection, IconThemePath };
    switch (std.meta.stringToEnum(Name, name).?) {
        .Category => b.str("ApplicationStatus"),
        .Id => b.str(self.id),
        .Title => b.str(if (self.what.tooltip.len > 0) self.what.tooltip else self.id),
        .Status => b.str(if (menu) "normal" else "Active"),
        .IconName => b.str(""),
        .IconPixmap => self.pixmap(b),
        .ToolTip => {
            b.pad(8);
            b.str("");
            b.close(b.open(8));
            b.str(self.what.tooltip);
            b.str("");
        },
        .ItemIsMenu => b.boolean(true),
        .Menu => b.str(menu_path),
        .Version => b.u(3),
        .TextDirection => b.str("ltr"),
        .IconThemePath => b.close(b.open(4)),
    }
}

fn pixmap(self: *const Tray, b: *Body) void {
    const all = b.open(8);
    defer b.close(all);
    const p = self.what.icon orelse return;
    b.pad(8);
    b.i(@intCast(p.width));
    b.i(@intCast(p.height));
    const bytes = b.open(1);
    var i: usize = 0;
    while (i < p.rgba.len) : (i += 4) b.raw(&.{ p.rgba[i + 3], p.rgba[i], p.rgba[i + 1], p.rgba[i + 2] });
    b.close(bytes);
}

fn serveMenu(self: *Tray, member: []const u8, r: anytype, b: *Body, told: desktop.Told) error{ Bad, Unknown }![]const u8 {
    const Method = enum { GetLayout, GetGroupProperties, GetProperty, Event, EventGroup, AboutToShow, AboutToShowGroup };
    switch (std.meta.stringToEnum(Method, member) orelse return error.Unknown) {
        .GetLayout => {
            const id = try r.i();
            const depth = try r.i();
            const at: MenuItem = if (id == 0) .{ .items = self.what.items } else self.find(id) orelse return error.Unknown;
            b.u(self.revision);
            layout(b, at, id, depth);
            return "u(ia{sv}av)";
        },
        .GetGroupProperties => {
            const end = try r.array(4);
            const all = b.open(8);
            while (r.at < end) {
                const id = try r.i();
                const it: MenuItem = if (id == 0) .{ .items = self.what.items } else self.find(id) orelse continue;
                b.pad(8);
                b.i(id);
                describe(b, it);
            }
            b.close(all);
            return "a(ia{sv})";
        },
        .GetProperty => {
            const it = self.find(try r.i()) orelse return error.Unknown;
            const name = try r.str();
            for (shown(it)) |p| if (std.mem.eql(u8, p.name, name)) {
                p.write(b);
                return "v";
            };
            return error.Unknown;
        },
        .Event => {
            try self.happened(r, told);
            return "";
        },
        .EventGroup => {
            const end = try r.array(8);
            while (r.at < end) {
                try r.pad(8);
                try self.happened(r, told);
            }
            b.close(b.open(4));
            return "ai";
        },
        .AboutToShow => {
            b.boolean(false);
            return "b";
        },
        .AboutToShowGroup => {
            b.close(b.open(4));
            b.close(b.open(4));
            return "aiai";
        },
    }
}

/// One `isvu`: an item, what happened to it, and when. What comes with it is a value the bar
/// gives no meaning; the spec has it an integer or a string.
fn happened(self: *const Tray, r: anytype, told: desktop.Told) error{Bad}!void {
    const id = try r.i();
    const what = try r.str();
    const kind = try r.sig();
    if (kind.len != 1) return error.Bad;
    switch (kind[0]) {
        's', 'o' => _ = try r.str(),
        'g' => _ = try r.sig(),
        'y' => _ = try r.byte(),
        'i', 'u', 'b' => _ = try r.u(),
        'x', 't', 'd' => {
            try r.pad(8);
            _ = try r.u();
            _ = try r.u();
        },
        else => return error.Bad,
    }
    _ = try r.u();
    const it = self.find(id) orelse return;
    if (std.mem.eql(u8, what, "clicked") and !it.disabled and it.items.len == 0) told.menu(it.id);
}

fn find(self: *const Tray, id: i32) ?MenuItem {
    return if (id > 0) within(self.what.items, @intCast(id)) else null;
}

fn within(items: []const MenuItem, id: u32) ?MenuItem {
    for (items) |it| {
        if (it.id == id) return it;
        if (within(it.items, id)) |found| return found;
    }
    return null;
}

/// `it` with its items, down to `depth` levels of them; all when below zero.
fn layout(b: *Body, it: MenuItem, id: i32, depth: i32) void {
    b.pad(8);
    b.i(id);
    describe(b, it);
    const all = b.open(1);
    if (depth != 0) for (it.items) |c| {
        b.sig("(ia{sv}av)");
        layout(b, c, @intCast(c.id), depth - 1);
    };
    b.close(all);
}

fn describe(b: *Body, it: MenuItem) void {
    const all = b.open(8);
    for (shown(it)) |p| if (p.name.len > 0) {
        b.pad(8);
        b.str(p.name);
        p.write(b);
    };
    b.close(all);
}

const Shown = struct {
    /// Empty for one it does not have.
    name: []const u8 = "",
    value: union(enum) { text: []const u8, label: []const u8, yes: bool, number: i32 } = .{ .number = 0 },

    /// Its value with its type.
    fn write(p: Shown, b: *Body) void {
        switch (p.value) {
            .text => |s| {
                b.sig("s");
                b.str(s);
            },
            .label => |s| {
                b.sig("s");
                // One underscore marks the letter that picks it.
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(b.gpa);
                for (s) |c| out.appendSlice(b.gpa, if (c == '_') "__" else &.{c}) catch {
                    b.failed = true;
                };
                b.str(out.items);
            },
            .yes => |v| {
                b.sig("b");
                b.boolean(v);
            },
            .number => |v| {
                b.sig("i");
                b.i(v);
            },
        }
    }
};

/// What sets `it` apart from an enabled item without a name.
fn shown(it: MenuItem) [5]Shown {
    var out: [5]Shown = @splat(.{});
    if (it.separator) {
        out[0] = .{ .name = "type", .value = .{ .text = "separator" } };
        return out;
    }
    if (it.id != 0) out[0] = .{ .name = "label", .value = .{ .label = it.text } };
    if (it.disabled) out[1] = .{ .name = "enabled", .value = .{ .yes = false } };
    if (it.items.len > 0) out[2] = .{ .name = "children-display", .value = .{ .text = "submenu" } };
    if (it.checked) |c| {
        out[3] = .{ .name = "toggle-type", .value = .{ .text = "checkmark" } };
        out[4] = .{ .name = "toggle-state", .value = .{ .number = @intFromBool(c) } };
    }
    return out;
}
