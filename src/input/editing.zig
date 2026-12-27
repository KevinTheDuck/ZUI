//! Editing in inputs: the actions keys are bound to in the `TextInput` key context, which a
//! focused input adds to the path (and a text area `TextArea` inside it), and what each does
//! to its field. Bind a key in that context to change one: `keymap.bind("ctrl-u", .of(editing.Delete{ .by = .line, .forward = false }), editing.context)`.

const std = @import("std");
const core = @import("core");
const utf8 = core.utf8;
const text = @import("text");
const element = @import("element");
const Keymap = @import("Keymap.zig");

const Field = text.Field;
const Unit = Field.Unit;

pub const context = "TextInput";
pub const area_context = "TextArea";

/// Moves the caret, growing the selection with `select`.
pub const Move = struct { by: Unit, forward: bool, select: bool = false };
/// Moves the caret a laid-out line or a page up or down, keeping it near the same x. On one
/// line, it goes to the start or end.
pub const MoveVertically = struct { down: bool, page: bool = false, select: bool = false };
/// Deletes the selection, or from the caret.
pub const Delete = struct { by: Unit, forward: bool };
/// A line break, in a text area.
pub const Newline = struct {};
pub const SelectAll = struct {};
pub const Copy = struct {};
pub const Cut = struct {};
pub const Paste = struct {};
pub const Undo = struct {};
pub const Redo = struct {};
/// Enter: the input's `on_submit`.
pub const Submit = struct {};

/// Whether actions of type `id` are these.
pub fn isOne(id: element.ActionId) bool {
    inline for (.{ Move, MoveVertically, Delete, Newline, SelectAll, Copy, Cut, Paste, Undo, Redo, Submit }) |A| {
        if (id == element.ActionId.of(A)) return true;
    }
    return false;
}

const Binding = struct { []const u8, element.Action };

fn moves(comptime keys: []const u8, comptime by: Unit, comptime forward: bool) [2]Binding {
    return .{
        .{ keys, .of(Move{ .by = by, .forward = forward }) },
        .{ "shift-" ++ keys, .of(Move{ .by = by, .forward = forward, .select = true }) },
    };
}

fn vertical(comptime keys: []const u8, comptime down: bool, comptime page: bool) [2]Binding {
    return .{
        .{ keys, .of(MoveVertically{ .down = down, .page = page }) },
        .{ "shift-" ++ keys, .of(MoveVertically{ .down = down, .page = page, .select = true }) },
    };
}

const shared = moves("left", .char, false) ++ moves("right", .char, true) ++
    vertical("up", false, false) ++ vertical("down", true, false) ++
    moves("home", .line, false) ++ moves("end", .line, true) ++
    [_]Binding{
        .{ "backspace", .of(Delete{ .by = .char, .forward = false }) },
        .{ "shift-backspace", .of(Delete{ .by = .char, .forward = false }) },
        .{ "delete", .of(Delete{ .by = .char, .forward = true }) },
        .{ "primary-a", .of(SelectAll{}) },
        .{ "primary-c", .of(Copy{}) },
        .{ "primary-x", .of(Cut{}) },
        .{ "primary-v", .of(Paste{}) },
        .{ "primary-z", .of(Undo{}) },
        .{ "primary-shift-z", .of(Redo{}) },
        .{ "enter", .of(Submit{}) },
    };

/// Windows and Linux: Ctrl moves by words, Ctrl+Home and Ctrl+End to the ends.
const pc = moves("ctrl-left", .word, false) ++ moves("ctrl-right", .word, true) ++
    moves("ctrl-home", .all, false) ++ moves("ctrl-end", .all, true) ++
    [_]Binding{
        .{ "ctrl-backspace", .of(Delete{ .by = .word, .forward = false }) },
        .{ "ctrl-delete", .of(Delete{ .by = .word, .forward = true }) },
        .{ "ctrl-y", .of(Redo{}) },
    };

/// macOS: Option moves by words, Command to the line's ends, and the Emacs keys Cocoa has.
const mac = moves("alt-left", .word, false) ++ moves("alt-right", .word, true) ++
    moves("cmd-left", .line, false) ++ moves("cmd-right", .line, true) ++
    moves("cmd-up", .all, false) ++ moves("cmd-down", .all, true) ++
    [_]Binding{
        .{ "alt-backspace", .of(Delete{ .by = .word, .forward = false }) },
        .{ "alt-delete", .of(Delete{ .by = .word, .forward = true }) },
        .{ "cmd-backspace", .of(Delete{ .by = .line, .forward = false }) },
        .{ "ctrl-a", .of(Move{ .by = .line, .forward = false }) },
        .{ "ctrl-e", .of(Move{ .by = .line, .forward = true }) },
        .{ "ctrl-b", .of(Move{ .by = .char, .forward = false }) },
        .{ "ctrl-f", .of(Move{ .by = .char, .forward = true }) },
        .{ "ctrl-h", .of(Delete{ .by = .char, .forward = false }) },
        .{ "ctrl-d", .of(Delete{ .by = .char, .forward = true }) },
        .{ "ctrl-k", .of(Delete{ .by = .line, .forward = true }) },
        .{ "ctrl-p", .of(MoveVertically{ .down = false }) },
        .{ "ctrl-n", .of(MoveVertically{ .down = true }) },
    };

/// In a text area, after the rest: Enter breaks the line, and the primary modifier with it
/// submits.
const area = vertical("pageup", false, true) ++ vertical("pagedown", true, true) ++
    [_]Binding{
        .{ "enter", .of(Newline{}) },
        .{ "shift-enter", .of(Newline{}) },
        .{ "primary-enter", .of(Submit{}) },
    };

/// The platform's editing keys, in `context`. Bindings added later win over these.
pub fn bindDefaults(km: *Keymap) error{ InvalidKey, OutOfMemory }!void {
    const own: []const Binding = if (core.event.mac()) &mac else &pc;
    for ([_][]const Binding{ &shared, own }) |list| for (list) |b| try km.bind(b[0], b[1], context);
    for (area) |b| try km.bind(b[0], b[1], area_context);
    // Selected text outside inputs.
    try km.bind("primary-c", .of(Copy{}), element.selecting.context);
    try km.bind("primary-a", .of(SelectAll{}), element.selecting.context);
    for ([_][]const Binding{ &shared, own }) |list| for (list) |b| {
        const selects = if (b[1].as(Move)) |m| m.select else if (b[1].as(MoveVertically)) |m| m.select else false;
        if (selects) try km.bind(b[0], b[1], element.selecting.context);
    };
}

/// Reads and writes the system clipboard.
pub const Clipboard = struct {
    ctx: *anyopaque,
    get: *const fn (ctx: *anyopaque, gpa: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8,
    set: *const fn (ctx: *anyopaque, gpa: std.mem.Allocator, text: []const u8) error{ Clipboard, OutOfMemory }!void,
    /// Where the system gives its text only later, as a browser does: has it sent as a `pasted`
    /// event when `get` has none.
    ask: ?*const fn (ctx: *anyopaque) void = null,
    /// The text last selected in any app, which a middle click pastes on Linux; null on systems
    /// without it.
    get_primary: ?*const fn (ctx: *anyopaque, gpa: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8 = null,
    set_primary: ?*const fn (ctx: *anyopaque, gpa: std.mem.Allocator, text: []const u8) error{ Clipboard, OutOfMemory }!void = null,
};

pub const Outcome = struct {
    /// The action is one of these.
    handled: bool = false,
    /// The value changed.
    changed: bool = false,
    submit: bool = false,
};

/// What an input lets be done to its field.
pub const Rules = struct {
    multiline: bool = false,
    /// The caret moves, and text is selected and copied, but nothing changes.
    read_only: bool = false,
    /// In characters: what goes past it is left out.
    max_length: ?u32 = null,

    pub fn of(spec: *const element.TextInput) Rules {
        return .{ .multiline = spec.multiline, .read_only = spec.read_only, .max_length = spec.max_length };
    }
};

fn changes(action: element.Action) bool {
    inline for (.{ Delete, Cut, Paste, Undo, Redo, Newline }) |T| if (action.as(T) != null) return true;
    return false;
}

/// Applies an editing action to `f`. Moves by laid-out lines are the input's to make (see
/// `Input`).
pub fn apply(f: *Field, gpa: std.mem.Allocator, action: element.Action, clipboard: ?Clipboard, rules: Rules) error{OutOfMemory}!Outcome {
    if (rules.read_only and changes(action)) return .{};
    const before = f.version;
    var out: Outcome = .{ .handled = true };
    if (action.as(Move)) |m| {
        f.move(m.by, m.forward, m.select);
    } else if (action.as(Delete)) |d| {
        try f.delete(gpa, d.by, d.forward);
    } else if (action.as(SelectAll) != null) {
        f.selectAll();
    } else if (action.as(Copy) != null or action.as(Cut) != null) {
        // A secret field's text stays in it, as a password field's does.
        if (f.anchor == f.head or f.secret) return out;
        if (clipboard) |cb| cb.set(cb.ctx, gpa, f.selected()) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Clipboard => return out,
        };
        if (action.as(Cut) != null) try f.delete(gpa, .char, false);
    } else if (action.as(Paste) != null) {
        const cb = clipboard orelse return out;
        const got = cb.get(cb.ctx, gpa) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Clipboard => {
                if (cb.ask) |ask| ask(cb.ctx);
                return out;
            },
        };
        defer {
            f.wiped(got);
            gpa.free(got);
        }
        try insertText(f, gpa, got, .other, rules);
    } else if (action.as(Undo) != null) {
        out.changed = try f.undo(gpa);
        return out;
    } else if (action.as(Redo) != null) {
        out.changed = try f.redo(gpa);
        return out;
    } else if (action.as(Submit) != null) {
        out.submit = true;
    } else if (action.as(Newline) != null) {
        if (!rules.multiline) return .{};
        try insertText(f, gpa, "\n", .other, rules);
    } else return .{};
    out.changed = f.version != before;
    return out;
}

/// Puts `s` over the selection, ending any composition. On one line, line breaks are left
/// out, as a browser's `<input>` does; in a text area they become `\n`. `.insert` joins
/// typing into one undo step.
pub fn insertText(f: *Field, gpa: std.mem.Allocator, s: []const u8, edit: Field.Edit, rules: Rules) error{OutOfMemory}!void {
    if (rules.read_only) return;
    f.endComposition();
    var buf: std.ArrayList(u8) = .empty;
    defer {
        f.wiped(buf.items);
        buf.deinit(gpa);
    }
    const line = if (std.mem.indexOfScalar(u8, s, '\r') == null and (rules.multiline or std.mem.indexOfScalar(u8, s, '\n') == null)) s else blk: {
        try buf.ensureTotalCapacity(gpa, s.len);
        for (s, 0..) |c, i| {
            if (c == '\r' and i + 1 < s.len and s[i + 1] == '\n') continue;
            if (c == '\r' or c == '\n') {
                if (rules.multiline) try buf.append(gpa, '\n');
            } else try buf.append(gpa, c);
        }
        break :blk buf.items;
    };
    const r = f.selection();
    const fits = if (rules.max_length) |most| fitting(line, most -| (f.characters(0, r[0]) + f.characters(r[1], @intCast(f.value.items.len)))) else line;
    if (fits.len == 0 and (r[0] == r[1] or line.len > 0)) return;
    try f.replace(gpa, r[0], r[1], fits, if (r[0] == r[1]) edit else .other);
}

/// Selects up to `before` characters ahead of the selection and `after` behind it besides.
pub fn widen(f: *Field, before: u32, after: u32) void {
    if (before == 0 and after == 0) return;
    const a, const b = f.selection();
    f.select(byChars(f, a, -@as(i64, before)), byChars(f, b, after));
}

/// Where `n` characters after `from` are, or before it when negative.
pub fn byChars(f: *const Field, from: u32, n: i64) u32 {
    const s = f.value.items;
    var at = from;
    for (0..@as(u32, @intCast(@abs(n)))) |_| {
        if (at == if (n < 0) 0 else s.len) break;
        if (n < 0) at -= 1 else at += 1;
        while (at > 0 and at < s.len and s[at] & 0xc0 == 0x80) if (n < 0) {
            at -= 1;
        } else {
            at += 1;
        };
    }
    return at;
}

test "characters are counted from a place either way, no further than the text" {
    const gpa = std.testing.allocator;
    var f: Field = .{};
    defer f.deinit(gpa);
    try f.set(gpa, "a日b");
    try std.testing.expectEqual(4, byChars(&f, 1, 1));
    try std.testing.expectEqual(5, byChars(&f, 1, 9));
    try std.testing.expectEqual(1, byChars(&f, 5, -2));
    try std.testing.expectEqual(0, byChars(&f, 4, -9));
    try std.testing.expectEqual(4, byChars(&f, 4, 0));
}

/// The first `n` characters of `s`.
fn fitting(s: []const u8, n: u32) []const u8 {
    var end: u32 = 0;
    for (0..n) |_| {
        if (end >= s.len) break;
        end = text.Field.nextChar(s, end);
    }
    return s[0..end];
}

const testing = std.testing;

test "text can replace characters around the selection" {
    const gpa = testing.allocator;
    var f: Field = .{};
    defer f.deinit(gpa);
    try f.set(gpa, "né tèh s");
    f.select(4, 5);
    widen(&f, 1, 3);
    try testing.expectEqualStrings(" tèh ", f.selected());
    widen(&f, 100, 100);
    try testing.expectEqualStrings("né tèh s", f.selected());
}

test "editing actions: move, delete, select all, undo, and the clipboard" {
    const gpa = testing.allocator;
    var f: Field = .{};
    defer f.deinit(gpa);
    try f.set(gpa, "hello world");
    const Board = struct {
        held: std.ArrayList(u8) = .empty,
        fn get(ctx: *anyopaque, a: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8 {
            const b: *@This() = @ptrCast(@alignCast(ctx));
            return a.dupe(u8, b.held.items);
        }
        fn set(ctx: *anyopaque, a: std.mem.Allocator, s: []const u8) error{ Clipboard, OutOfMemory }!void {
            const b: *@This() = @ptrCast(@alignCast(ctx));
            b.held.clearRetainingCapacity();
            try b.held.appendSlice(a, s);
        }
    };
    var board: Board = .{};
    defer board.held.deinit(gpa);
    const cb: Clipboard = .{ .ctx = &board, .get = Board.get, .set = Board.set };

    _ = try apply(&f, gpa, .of(Move{ .by = .word, .forward = false, .select = true }), cb, .{});
    try testing.expectEqualStrings("world", f.selected());
    try testing.expect((try apply(&f, gpa, .of(Cut{}), cb, .{})).changed);
    try testing.expectEqualStrings("hello ", f.text());
    try testing.expectEqualStrings("world", board.held.items);
    _ = try apply(&f, gpa, .of(Move{ .by = .line, .forward = false }), cb, .{});
    try board.held.appendSlice(gpa, "\n");
    try testing.expect((try apply(&f, gpa, .of(Paste{}), cb, .{})).changed);
    try testing.expectEqualStrings("worldhello ", f.text());
    try testing.expect((try apply(&f, gpa, .of(Undo{}), cb, .{})).changed);
    try testing.expectEqualStrings("hello ", f.text());
    _ = try apply(&f, gpa, .of(SelectAll{}), cb, .{});
    try testing.expect((try apply(&f, gpa, .of(Delete{ .by = .char, .forward = true }), cb, .{})).changed);
    try testing.expectEqualStrings("", f.text());
    try testing.expect((try apply(&f, gpa, .of(Submit{}), cb, .{})).submit);
    try testing.expect(!(try apply(&f, gpa, .of(struct {}{}), cb, .{})).handled);
    try testing.expect(!(try apply(&f, gpa, .of(Newline{}), cb, .{})).handled);
    try testing.expect((try apply(&f, gpa, .of(Newline{}), cb, .{ .multiline = true })).changed);
    try insertText(&f, gpa, "a\r\nb\rc", .other, .{ .multiline = true });
    try testing.expectEqualStrings("\na\nb\nc", f.text());
    // Bytes that are no text paste as replacement characters.
    board.held.clearRetainingCapacity();
    try board.held.appendSlice(gpa, "a\xffb");
    _ = try apply(&f, gpa, .of(SelectAll{}), cb, .{});
    try testing.expect((try apply(&f, gpa, .of(Paste{}), cb, .{})).changed);
    try testing.expectEqualStrings("a\u{FFFD}b", f.text());
}

test "the default bindings parse" {
    var km: Keymap = .init(testing.allocator);
    defer km.deinit();
    try bindDefaults(&km);
    try testing.expect(km.bindings.items.len > 20);
}

test "a read-only field is moved in and copied from; a longest length cuts what is typed and pasted" {
    const gpa = testing.allocator;
    var f: Field = .{};
    defer f.deinit(gpa);
    try f.set(gpa, "hello");
    const only: Rules = .{ .multiline = true, .read_only = true };
    try testing.expect((try apply(&f, gpa, .of(SelectAll{}), null, only)).handled);
    for ([_]element.Action{ .of(Delete{ .by = .char, .forward = false }), .of(Cut{}), .of(Undo{}), .of(Newline{}) }) |a| try testing.expect(!(try apply(&f, gpa, a, null, only)).handled);
    try insertText(&f, gpa, "x", .insert, only);
    try testing.expectEqualStrings("hello", f.selected());

    const short: Rules = .{ .max_length = 6 };
    f.moveTo(5, false);
    try insertText(&f, gpa, "e\u{301}!", .insert, short);
    try testing.expectEqualStrings("helloe\u{301}", f.text());
    try insertText(&f, gpa, "?", .insert, short);
    try testing.expectEqualStrings("helloe\u{301}", f.text());
    // What is replaced makes room, and a full field keeps its selection from nothing.
    f.select(0, 2);
    try insertText(&f, gpa, "abc", .insert, short);
    try testing.expectEqualStrings("abllo" ++ "e\u{301}", f.text());
    // Set longer from code, it can only get shorter.
    try f.set(gpa, "0123456789");
    f.select(0, 1);
    try insertText(&f, gpa, "x", .insert, short);
    try testing.expectEqualStrings("0123456789", f.text());
}
