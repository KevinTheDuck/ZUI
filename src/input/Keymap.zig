//! Key bindings: keystroke sequences ("ctrl-s", "g g") bound to actions, optionally only
//! inside a key context ("Studio > Editor"). The binding in the deepest matching context wins;
//! among equals, the one bound last.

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

    /// "ctrl-shift-k", "primary-s" (Command on macOS, Control elsewhere), "escape", "g".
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

    /// Whether the key is a modifier on its own, which never starts or ends a binding.
    pub fn isModifier(code: ev.KeyCode) bool {
        const k = @backingInt(code);
        return k >= 0x400000e0 and k <= 0x400000e7;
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
        .{ "left", ev.KeyCode.left },           .{ "right", ev.KeyCode.right },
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
};

pub fn init(gpa: std.mem.Allocator) Keymap {
    return .{ .gpa = gpa };
}

pub fn deinit(self: *Keymap) void {
    self.bindings.deinit(self.gpa);
}

/// Binds keystrokes separated by spaces to an action, in a context ("" for everywhere). The
/// context string must outlive the keymap.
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

const testing = std.testing;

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
