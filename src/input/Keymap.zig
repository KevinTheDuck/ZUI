//! Maps key sequences such as "ctrl-s" and "g g" to actions, optionally within a key context such
//! as "Studio > Editor". The innermost matching context takes precedence, then the most recent
//! binding.

const std = @import("std");
const core = @import("core");
const element = @import("element");
const ev = core.event;

const Keymap = @This();

gpa: std.mem.Allocator,
bindings: std.ArrayList(Binding) = .empty,

pub const max_keys = 4;

pub const Keystroke = struct {
    code: ev.KeyCode,
    mods: ev.Mods = .{},

    /// Parses a key such as "ctrl-shift-k", "primary-s", "escape" or "g". `primary` is Command on
    /// macOS and Control on other platforms.
    pub fn parse(s: []const u8) error{InvalidKey}!Keystroke {
        var ks: Keystroke = .{ .code = undefined };
        var rest = s;
        while (std.mem.indexOfScalar(u8, rest, '-')) |i| {
            // A trailing "-" is the minus key: "ctrl--".
            if (i == 0 or i + 1 == rest.len) break;
            const m = rest[0..i];
            if (eql(m, "ctrl")) ks.mods.ctrl = true else if (eql(m, "shift")) ks.mods.shift = true else if (eql(m, "alt")) ks.mods.alt = true else if (eql(m, "super") or eql(m, "cmd")) ks.mods.super = true else if (eql(m, "primary")) {
                if (@import("builtin").os.tag == .macos) ks.mods.super = true else ks.mods.ctrl = true;
            } else return error.InvalidKey;
            rest = rest[i + 1 ..];
        }
        ks.code = keyCode(rest) orelse return error.InvalidKey;
        return ks;
    }

    pub fn of(e: ev.Key) Keystroke {
        return .{ .code = e.code, .mods = .{ .shift = e.mods.shift, .ctrl = e.mods.ctrl, .alt = e.mods.alt, .super = e.mods.super } };
    }

    pub fn eqlTo(a: Keystroke, b: Keystroke) bool {
        return a.code == b.code and @as(u8, @bitCast(a.mods)) == @as(u8, @bitCast(b.mods));
    }

    /// Formats the key in the style of the platform, such as "Ctrl+Shift+P", or "⇧⌘P" on macOS. Use
    /// with `{f}`.
    pub fn format(self: Keystroke, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const mac = @import("builtin").os.tag == .macos;
        const m = self.mods;
        if (mac) {
            if (m.ctrl) try w.writeAll("⌃");
            if (m.alt) try w.writeAll("⌥");
            if (m.shift) try w.writeAll("⇧");
            if (m.super) try w.writeAll("⌘");
        } else {
            if (m.ctrl) try w.writeAll("Ctrl+");
            if (m.alt) try w.writeAll("Alt+");
            if (m.shift) try w.writeAll("Shift+");
            if (m.super) try w.writeAll(if (@import("builtin").os.tag == .windows) "Win+" else "Super+");
        }
        const named = switch (self.code) {
            .backspace => if (mac) "⌫" else "Backspace",
            .tab => if (mac) "⇥" else "Tab",
            .enter => if (mac) "↩" else "Enter",
            .escape => "Esc",
            .delete => if (mac) "⌦" else "Del",
            .home => "Home",
            .end => "End",
            .page_up => "PgUp",
            .page_down => "PgDn",
            .left => "←",
            .right => "→",
            .up => "↑",
            .down => "↓",
            .insert => "Ins",
            else => null,
        };
        if (named) |n| return w.writeAll(n);
        const k = @backingInt(self.code);
        if (k >= @backingInt(ev.KeyCode.function(1)) and k <= @backingInt(ev.KeyCode.function(12)))
            return w.print("F{d}", .{k - @backingInt(ev.KeyCode.function(1)) + 1});
        if (k == ' ') return w.writeAll("Space");
        if (k < 0x80) return w.writeByte(std.ascii.toUpper(@intCast(k)));
        var buf: [4]u8 = undefined;
        // Keys past Unicode are the platform's named keys: F13 and on, the keypad.
        const cp = std.math.cast(u21, k) orelse return w.writeAll("?");
        const n = std.unicode.utf8Encode(cp, &buf) catch return w.writeAll("?");
        try w.writeAll(buf[0..n]);
    }

    /// Returns whether the key is a modifier.
    pub fn isModifier(code: ev.KeyCode) bool {
        const k = @backingInt(code);
        return switch (k) {
            // Caps, Scroll and Num Lock, Mode (AltGr on Linux), and Level 5 Shift to right Hyper.
            0x40000039, 0x40000047, 0x40000053, 0x40000101, 0x20000002...0x20000007 => true,
            else => k >= 0x400000e0 and k <= 0x400000e7,
        };
    }
};

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn keyCode(name: []const u8) ?ev.KeyCode {
    const named = .{
        .{ "enter", ev.KeyCode.enter },         .{ "escape", ev.KeyCode.escape }, .{ "tab", ev.KeyCode.tab },
        .{ "backspace", ev.KeyCode.backspace }, .{ "delete", ev.KeyCode.delete }, .{ "space", ev.KeyCode.char(' ') },
        .{ "home", ev.KeyCode.home },           .{ "end", ev.KeyCode.end },       .{ "pageup", ev.KeyCode.page_up },
        .{ "pagedown", ev.KeyCode.page_down },  .{ "up", ev.KeyCode.up },         .{ "down", ev.KeyCode.down },
        .{ "left", ev.KeyCode.left },           .{ "right", ev.KeyCode.right },   .{ "insert", ev.KeyCode.insert },
    };
    inline for (named) |n| if (eql(name, n[0])) return n[1];
    if (name.len == 1) return @fromBackingInt(std.ascii.toLower(name[0]));
    if (name.len >= 2 and name[0] == 'f') {
        const n = std.fmt.parseInt(u8, name[1..], 10) catch return null;
        if (n >= 1 and n <= 12) return .function(n);
    }
    return null;
}

pub const Binding = struct {
    keys: [max_keys]Keystroke,
    len: u8,
    action: element.Action,
    /// Context names from outer to inner, joined by " > ", or empty for everywhere.
    context: []const u8,

    pub fn sequence(self: *const Binding) []const Keystroke {
        return self.keys[0..self.len];
    }

    /// Its keystrokes as the platform shows them, apart by spaces: "Ctrl+K Ctrl+S".
    pub fn format(self: *const Binding, w: *std.Io.Writer) std.Io.Writer.Error!void {
        for (self.sequence(), 0..) |k, i| {
            if (i > 0) try w.writeByte(' ');
            try k.format(w);
        }
    }
};

pub fn init(gpa: std.mem.Allocator) Keymap {
    return .{ .gpa = gpa };
}

pub fn deinit(self: *Keymap) void {
    self.bindings.deinit(self.gpa);
}

/// Binds a space-separated sequence of keys to an action in a context. An empty context applies
/// everywhere. The context string must outlive the keymap.
pub fn bind(self: *Keymap, keys: []const u8, action: element.Action, context: []const u8) error{ InvalidKey, OutOfMemory }!void {
    var b: Binding = .{ .keys = undefined, .len = 0, .action = action, .context = context };
    var it = std.mem.tokenizeScalar(u8, keys, ' ');
    while (it.next()) |k| {
        if (b.len == max_keys) return error.InvalidKey;
        b.keys[b.len] = try Keystroke.parse(k);
        b.len += 1;
    }
    if (b.len == 0) return error.InvalidKey;
    try self.bindings.append(self.gpa, b);
}

/// How deep in `path` (key contexts from the root down) a binding's context matches, or null
/// when it does not; a binding for everywhere matches at depth 0.
pub fn depth(context: []const u8, path: []const []const u8) ?usize {
    var names = std.mem.tokenizeAny(u8, context, "> ");
    var at: usize = 0;
    var deepest: usize = 0;
    while (names.next()) |name| {
        while (at < path.len and !eql(path[at], name)) at += 1;
        if (at == path.len) return null;
        at += 1;
        deepest = at;
    }
    return deepest;
}

pub const Match = struct {
    /// The binding for exactly these keys, if any.
    exact: ?*const Binding = null,
    /// Whether a binding continues past these keys.
    longer: bool = false,
};

pub fn match(self: *const Keymap, keys: []const Keystroke, path: []const []const u8) Match {
    var m: Match = .{};
    var best: usize = 0;
    for (self.bindings.items) |*b| {
        if (b.len < keys.len) continue;
        const d = depth(b.context, path) orelse continue;
        for (b.sequence()[0..keys.len], keys) |x, y| {
            if (!x.eqlTo(y)) break;
        } else {
            if (b.len > keys.len) {
                m.longer = true;
            } else if (m.exact == null or d >= best) {
                m.exact = b;
                best = d;
            }
        }
    }
    return m;
}

/// The binding that runs `action` from where `path` names (key contexts from the root down):
/// one its own keys would match there, not hidden by another's; the last bound of those. For
/// showing a command's shortcut.
pub fn bindingFor(self: *const Keymap, action: element.Action, path: []const []const u8) ?*const Binding {
    var i = self.bindings.items.len;
    while (i > 0) {
        i -= 1;
        const b = &self.bindings.items[i];
        if (!b.action.eql(action)) continue;
        const m = self.match(b.sequence(), path);
        if (m.exact == b) return b;
    }
    return null;
}

const testing = std.testing;

test "a command's shortcut is the binding that would run it there, shown as the platform does" {
    const Save = struct {};
    const Go = struct { n: u32 };
    var km: Keymap = .init(testing.allocator);
    defer km.deinit();
    try km.bind("ctrl-s", .of(Save{}), "");
    try km.bind("ctrl-shift-s", .of(Save{}), "Editor");
    try km.bind("ctrl-s", .of(Go{ .n = 1 }), "Editor");
    try km.bind("g 2", .of(Go{ .n = 2 }), "");

    // In the editor ctrl-s goes to Go, so Save shows its own binding there.
    try testing.expectEqual(km.bindings.items[0].action.id, km.bindingFor(.of(Save{}), &.{}).?.action.id);
    try testing.expectEqual(&km.bindings.items[1], km.bindingFor(.of(Save{}), &.{"Editor"}).?);
    try testing.expectEqual(&km.bindings.items[3], km.bindingFor(.of(Go{ .n = 2 }), &.{}).?);
    try testing.expectEqual(null, km.bindingFor(.of(Go{ .n = 1 }), &.{}));

    var buf: [64]u8 = undefined;
    const mac = @import("builtin").os.tag == .macos;
    try testing.expectEqualStrings(if (mac) "⌃⇧S" else "Ctrl+Shift+S", try std.fmt.bufPrint(&buf, "{f}", .{km.bindingFor(.of(Save{}), &.{"Editor"}).?}));
    try testing.expectEqualStrings("G 2", try std.fmt.bufPrint(&buf, "{f}", .{&km.bindings.items[3]}));
    try testing.expectEqualStrings("F5", try std.fmt.bufPrint(&buf, "{f}", .{try Keystroke.parse("f5")}));
    try testing.expectEqualStrings(if (mac) "⌘↑" else "Ctrl+↑", try std.fmt.bufPrint(&buf, "{f}", .{try Keystroke.parse("primary-up")}));
}

test "keystrokes parse with modifiers and names" {
    const k = try Keystroke.parse("ctrl-shift-K");
    try testing.expect(k.mods.ctrl and k.mods.shift and !k.mods.alt);
    try testing.expectEqual(ev.KeyCode.char('k'), k.code);
    try testing.expectEqual(ev.KeyCode.char('-'), (try Keystroke.parse("ctrl--")).code);
    try testing.expectEqual(ev.KeyCode.escape, (try Keystroke.parse("escape")).code);
    try testing.expectError(error.InvalidKey, Keystroke.parse("hyper-k"));
}

test "the deepest context wins, then the last binding" {
    const A = struct {};
    const B = struct {};
    const C = struct {};
    var km: Keymap = .init(testing.allocator);
    defer km.deinit();
    try km.bind("ctrl-s", .of(A{}), "");
    try km.bind("ctrl-s", .of(B{}), "Studio > Editor");
    try km.bind("ctrl-s", .of(C{}), "Studio");
    try km.bind("g g", .of(A{}), "Library");

    const s = [_]Keystroke{try .parse("ctrl-s")};
    try testing.expectEqual(element.ActionId.of(B), km.match(&s, &.{ "App", "Studio", "Editor" }).exact.?.action.id);
    try testing.expectEqual(element.ActionId.of(C), km.match(&s, &.{ "App", "Studio" }).exact.?.action.id);
    try testing.expectEqual(element.ActionId.of(A), km.match(&s, &.{"App"}).exact.?.action.id);
    try testing.expectEqual(null, km.match(&s, &.{ "Editor", "Studio" }).exact.?.action.as(B));

    const g = [_]Keystroke{try .parse("g")};
    try testing.expect(km.match(&g, &.{"Library"}).longer);
    try testing.expect(!km.match(&g, &.{"Studio"}).longer);
    try testing.expectEqual(null, km.match(&g, &.{"Library"}).exact);
}
