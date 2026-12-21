//! Editing in inputs: the actions keys are bound to in the `TextInput` key context, which a
//! focused input adds to the path (and a text area `TextArea` inside it), and what each does
//! to its field. Bind a key in that context to change one: `keymap.bind("ctrl-u", .of(editing.Delete{ .by = .line, .forward = false }), editing.context)`.

const std = @import("std");
const builtin = @import("builtin");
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
    const own = if (builtin.os.tag == .macos) &mac else &pc;
    for (shared ++ own.*) |b| try km.bind(b[0], b[1], context);
    for (area) |b| try km.bind(b[0], b[1], area_context);
    // Selected text outside inputs.
    try km.bind("primary-c", .of(Copy{}), element.selecting.context);
    try km.bind("primary-a", .of(SelectAll{}), element.selecting.context);
}

/// Reads and writes the system clipboard.
pub const Clipboard = struct {
    ctx: *anyopaque,
    get: *const fn (ctx: *anyopaque, gpa: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8,
    set: *const fn (ctx: *anyopaque, gpa: std.mem.Allocator, text: []const u8) error{ Clipboard, OutOfMemory }!void,
};

pub const Outcome = struct {
    /// The action is one of these.
    handled: bool = false,
    /// The value changed.
    changed: bool = false,
    submit: bool = false,
};

/// Applies an editing action to `f`, a text area's when `multiline`. Moves by laid-out
/// lines are the input's to make (see `Input`).
pub fn apply(f: *Field, gpa: std.mem.Allocator, action: element.Action, clipboard: ?Clipboard, multiline: bool) error{OutOfMemory}!Outcome {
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
            error.Clipboard => return out,
        };
        defer {
            f.wiped(got);
            gpa.free(got);
        }
        // Another program's text: what is not UTF-8 in it reads as replacement characters.
        const valid = std.unicode.utf8ValidateSlice(got);
        const s = if (valid) got else try std.fmt.allocPrint(gpa, "{f}", .{std.unicode.fmtUtf8(got)});
        defer if (!valid) {
            f.wiped(s);
            gpa.free(s);
        };
        try insertText(f, gpa, s, .other, multiline);
    } else if (action.as(Undo) != null) {
        out.changed = try f.undo(gpa);
        return out;
    } else if (action.as(Redo) != null) {
        out.changed = try f.redo(gpa);
        return out;
    } else if (action.as(Submit) != null) {
        out.submit = true;
    } else if (action.as(Newline) != null) {
        if (!multiline) return .{};
        try insertText(f, gpa, "\n", .other, true);
    } else return .{};
    out.changed = f.version != before;
    return out;
}

/// Puts `s` over the selection, ending any composition. On one line, line breaks are left
/// out, as a browser's `<input>` does; in a text area they become `\n`. `.insert` joins
/// typing into one undo step.
pub fn insertText(f: *Field, gpa: std.mem.Allocator, s: []const u8, edit: Field.Edit, multiline: bool) error{OutOfMemory}!void {
    f.endComposition();
    var buf: std.ArrayList(u8) = .empty;
    defer {
        f.wiped(buf.items);
        buf.deinit(gpa);
    }
    const line = if (std.mem.indexOfScalar(u8, s, '\r') == null and (multiline or std.mem.indexOfScalar(u8, s, '\n') == null)) s else blk: {
        try buf.ensureTotalCapacity(gpa, s.len);
        for (s, 0..) |c, i| {
            if (c == '\r' and i + 1 < s.len and s[i + 1] == '\n') continue;
            if (c == '\r' or c == '\n') {
                if (multiline) try buf.append(gpa, '\n');
            } else try buf.append(gpa, c);
        }
        break :blk buf.items;
    };
    const r = f.selection();
    if (line.len == 0 and r[0] == r[1]) return;
    try f.replace(gpa, r[0], r[1], line, if (r[0] == r[1]) edit else .other);
}

const testing = std.testing;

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

    _ = try apply(&f, gpa, .of(Move{ .by = .word, .forward = false, .select = true }), cb, false);
    try testing.expectEqualStrings("world", f.selected());
    try testing.expect((try apply(&f, gpa, .of(Cut{}), cb, false)).changed);
    try testing.expectEqualStrings("hello ", f.text());
    try testing.expectEqualStrings("world", board.held.items);
    _ = try apply(&f, gpa, .of(Move{ .by = .line, .forward = false }), cb, false);
    try board.held.appendSlice(gpa, "\n");
    try testing.expect((try apply(&f, gpa, .of(Paste{}), cb, false)).changed);
    try testing.expectEqualStrings("worldhello ", f.text());
    try testing.expect((try apply(&f, gpa, .of(Undo{}), cb, false)).changed);
    try testing.expectEqualStrings("hello ", f.text());
    _ = try apply(&f, gpa, .of(SelectAll{}), cb, false);
    try testing.expect((try apply(&f, gpa, .of(Delete{ .by = .char, .forward = true }), cb, false)).changed);
    try testing.expectEqualStrings("", f.text());
    try testing.expect((try apply(&f, gpa, .of(Submit{}), cb, false)).submit);
    try testing.expect(!(try apply(&f, gpa, .of(struct {}{}), cb, false)).handled);
    try testing.expect(!(try apply(&f, gpa, .of(Newline{}), cb, false)).handled);
    try testing.expect((try apply(&f, gpa, .of(Newline{}), cb, true)).changed);
    try insertText(&f, gpa, "a\r\nb\rc", .other, true);
    try testing.expectEqualStrings("\na\nb\nc", f.text());
    // Bytes that are no text paste as replacement characters.
    board.held.clearRetainingCapacity();
    try board.held.appendSlice(gpa, "a\xffb");
    _ = try apply(&f, gpa, .of(SelectAll{}), cb, false);
    try testing.expect((try apply(&f, gpa, .of(Paste{}), cb, false)).changed);
    try testing.expectEqualStrings("a\u{FFFD}b", f.text());
}

test "the default bindings parse" {
    var km: Keymap = .init(testing.allocator);
    defer km.deinit();
    try bindDefaults(&km);
    try testing.expect(km.bindings.items.len > 20);
}
