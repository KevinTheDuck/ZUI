//! An editable string: its UTF-8 value, the selection, text an IME is composing, and undo
//! history. `ui.input` shows one and edits it; the app keeps it in its view:
//! `name: zui.TextField = .{}`, read with `name.text()`, freed with `name.deinit(gpa)`.

const std = @import("std");
const boundaries = @import("boundaries.zig");

const Field = @This();

value: std.ArrayList(u8) = .empty,
/// Where the selection started, and where it ends: the caret. Byte offsets in `value` on
/// character boundaries, equal when nothing is selected.
anchor: u32 = 0,
head: u32 = 0,
/// Text an IME is composing at the caret, not part of `value` until committed, and its
/// cursor within it.
composing: std.ArrayList(u8) = .empty,
composing_cursor: u32 = 0,
undos: std.ArrayList(Snapshot) = .empty,
redos: std.ArrayList(Snapshot) = .empty,
/// The last edit, which typing or deleting on from where it ended joins into one undo step.
last: Edit = .none,
last_end: u32 = 0,
/// Changes whenever what shows does: the value or the composition.
version: u32 = 0,
/// Shows each character as a bullet, as a password field does; copying and cutting take
/// nothing. `display` and the index mappings go through the mask.
secret: bool = false,
/// How it was last shown, kept as it paints.
view: View = .{},

pub const View = struct {
    /// How far the text is scrolled in its box.
    scroll: [2]f32 = .{ 0, 0 },
    /// The text's top-left in window coordinates, scrolled: for the pointer and the IME.
    origin: [2]f32 = .{ 0, 0 },
    /// The text's size and the box it shows in, for scrolling.
    extent: [2]f32 = .{ 0, 0 },
    size: [2]f32 = .{ 0, 0 },
    /// The caret moved or the text changed: the next paint scrolls the caret into view.
    reveal: bool = false,
    /// Where Up and Down keep the caret across lines, from where a run of them started.
    goal_x: ?f32 = null,
    /// The version its box was last measured at, for one sized by its content.
    measured: u32 = 0,
};

fn moved(self: *Field) void {
    self.view.reveal = true;
    self.view.goal_x = null;
}

const Snapshot = struct { value: []u8, anchor: u32, head: u32 };
/// What an edit was, for joining typing or deleting runs into one undo step.
pub const Edit = enum { none, insert, delete, other };
const max_undos = 200;

/// How far a caret moves or a deletion reaches.
pub const Unit = enum {
    char,
    word,
    /// To the start or end of the line.
    line,
    /// To the start or end of the text.
    all,
};

pub fn deinit(self: *Field, gpa: std.mem.Allocator) void {
    if (self.secret) std.crypto.secureZero(u8, self.value.items);
    self.value.deinit(gpa);
    self.composing.deinit(gpa);
    self.clearHistory(gpa);
    self.undos.deinit(gpa);
    self.redos.deinit(gpa);
    self.* = .{};
}

pub fn text(self: *const Field) []const u8 {
    return self.value.items;
}

/// Replaces the value from code, with the caret at its end. Undo history is cleared, as a
/// browser does when a script sets an input's value.
pub fn set(self: *Field, gpa: std.mem.Allocator, s: []const u8) error{OutOfMemory}!void {
    if (self.secret) std.crypto.secureZero(u8, self.value.items);
    try self.value.resize(gpa, s.len);
    @memcpy(self.value.items, s);
    self.anchor = @intCast(s.len);
    self.head = self.anchor;
    self.composing.clearRetainingCapacity();
    self.clearHistory(gpa);
    self.version +%= 1;
    self.moved();
}

fn clearHistory(self: *Field, gpa: std.mem.Allocator) void {
    // A secret's old values are wiped, not only let go.
    for (self.undos.items) |s| {
        if (self.secret) std.crypto.secureZero(u8, s.value);
        gpa.free(s.value);
    }
    for (self.redos.items) |s| {
        if (self.secret) std.crypto.secureZero(u8, s.value);
        gpa.free(s.value);
    }
    self.undos.clearRetainingCapacity();
    self.redos.clearRetainingCapacity();
    self.last = .none;
}

/// The selection, start before end.
pub fn selection(self: *const Field) [2]u32 {
    return .{ @min(self.anchor, self.head), @max(self.anchor, self.head) };
}

pub fn selected(self: *const Field) []const u8 {
    const r = self.selection();
    return self.value.items[r[0]..r[1]];
}

/// Selects `[a, b)`, the caret at `b`.
pub fn select(self: *Field, a: u32, b: u32) void {
    const len: u32 = @intCast(self.value.items.len);
    self.anchor = @min(a, len);
    self.head = @min(b, len);
    self.last = .none;
    self.moved();
}

/// The word, run of spaces or punctuation mark around byte `index`.
pub fn wordAt(self: *const Field, index: u32) [2]u32 {
    return boundaries.wordAt(self.value.items, index);
}

pub fn selectAll(self: *Field) void {
    self.select(0, @intCast(self.value.items.len));
}

/// Puts the caret at `index`, keeping the anchor when `extend` grows the selection.
pub fn moveTo(self: *Field, index: u32, extend: bool) void {
    self.head = @min(index, @as(u32, @intCast(self.value.items.len)));
    if (!extend) self.anchor = self.head;
    self.last = .none;
    self.moved();
}

/// Where the caret goes moving `by` from `from`, back or forward.
pub fn step(self: *const Field, from: u32, by: Unit, forward: bool) u32 {
    const s = self.value.items;
    return switch (by) {
        .char => if (forward) boundaries.nextChar(s, from) else boundaries.prevChar(s, from),
        .word => if (forward) boundaries.nextWordEnd(s, from) else boundaries.prevWordStart(s, from),
        .line => if (forward)
            @intCast(std.mem.indexOfScalarPos(u8, s, from, '\n') orelse s.len)
        else if (from == 0) 0 else @intCast(if (std.mem.lastIndexOfScalar(u8, s[0..from], '\n')) |nl| nl + 1 else 0),
        .all => if (forward) @intCast(s.len) else 0,
    };
}

/// Moves the caret by `by`. Without `extend`, a selection collapses to the side moved
/// toward first, as browsers do for a character step.
pub fn move(self: *Field, by: Unit, forward: bool, extend: bool) void {
    if (!extend and self.anchor != self.head and by == .char) {
        const r = self.selection();
        return self.moveTo(if (forward) r[1] else r[0], false);
    }
    self.moveTo(self.step(self.head, by, forward), extend);
}

/// Types `s` over the selection.
pub fn insert(self: *Field, gpa: std.mem.Allocator, s: []const u8) error{OutOfMemory}!void {
    const r = self.selection();
    try self.replace(gpa, r[0], r[1], s, if (r[0] == r[1]) .insert else .other);
}

/// Deletes the selection, or from the caret by `by`.
pub fn delete(self: *Field, gpa: std.mem.Allocator, by: Unit, forward: bool) error{OutOfMemory}!void {
    var r = self.selection();
    if (r[0] == r[1]) {
        const to = self.step(self.head, by, forward);
        r = if (forward) .{ self.head, to } else .{ to, self.head };
        if (r[0] == r[1]) return;
    }
    try self.replace(gpa, r[0], r[1], "", .delete);
}

/// Deletes the selection, or from the caret to `index`.
pub fn deleteTo(self: *Field, gpa: std.mem.Allocator, index: u32) error{OutOfMemory}!void {
    var r = self.selection();
    if (r[0] == r[1]) r = .{ @min(self.head, index), @max(self.head, index) };
    if (r[0] == r[1]) return;
    try self.replace(gpa, r[0], r[1], "", .delete);
}

/// Replaces `[a, b)` with `s`, the caret after it, as one undo step unless it goes on
/// typing or deleting from where the last edit ended.
pub fn replace(self: *Field, gpa: std.mem.Allocator, a: u32, b: u32, s: []const u8, edit: Edit) error{OutOfMemory}!void {
    const joins = edit != .other and edit == self.last and (if (edit == .insert) a == self.last_end else b == self.last_end);
    if (!joins) try self.remember(gpa);
    try self.value.replaceRange(gpa, a, b - a, s);
    self.head = a + @as(u32, @intCast(s.len));
    self.anchor = self.head;
    self.last = edit;
    self.last_end = if (edit == .delete) a else self.head;
    self.clearRedos(gpa);
    self.version +%= 1;
    self.moved();
}

fn remember(self: *Field, gpa: std.mem.Allocator) error{OutOfMemory}!void {
    const copy = try gpa.dupe(u8, self.value.items);
    errdefer gpa.free(copy);
    if (self.undos.items.len == max_undos) gpa.free(self.undos.orderedRemove(0).value);
    try self.undos.append(gpa, .{ .value = copy, .anchor = self.anchor, .head = self.head });
}

fn clearRedos(self: *Field, gpa: std.mem.Allocator) void {
    for (self.redos.items) |s| gpa.free(s.value);
    self.redos.clearRetainingCapacity();
}

/// Goes back to before the last edit; false when there is none.
pub fn undo(self: *Field, gpa: std.mem.Allocator) error{OutOfMemory}!bool {
    return self.swapWith(gpa, &self.undos, &self.redos);
}

pub fn redo(self: *Field, gpa: std.mem.Allocator) error{OutOfMemory}!bool {
    return self.swapWith(gpa, &self.redos, &self.undos);
}

fn swapWith(self: *Field, gpa: std.mem.Allocator, from: *std.ArrayList(Snapshot), to: *std.ArrayList(Snapshot)) error{OutOfMemory}!bool {
    if (from.items.len == 0) return false;
    try to.ensureUnusedCapacity(gpa, 1);
    const now = try self.value.toOwnedSlice(gpa);
    to.appendAssumeCapacity(.{ .value = now, .anchor = self.anchor, .head = self.head });
    const snap = from.pop().?;
    self.value = .fromOwnedSlice(snap.value);
    self.anchor = snap.anchor;
    self.head = snap.head;
    self.last = .none;
    self.version +%= 1;
    self.moved();
    return true;
}

/// Shows `s` as being composed at the caret, replacing the selection when composing
/// starts; empty ends it.
pub fn compose(self: *Field, gpa: std.mem.Allocator, s: []const u8, cursor: u32) error{OutOfMemory}!void {
    if (s.len > 0 and self.composing.items.len == 0 and self.anchor != self.head) try self.delete(gpa, .char, false);
    try self.composing.resize(gpa, s.len);
    @memcpy(self.composing.items, s);
    self.composing_cursor = @min(cursor, @as(u32, @intCast(s.len)));
    self.version +%= 1;
    self.moved();
}

/// Commits `s`, which the IME or the keyboard typed, ending any composition.
pub fn commit(self: *Field, gpa: std.mem.Allocator, s: []const u8) error{OutOfMemory}!void {
    self.composing.clearRetainingCapacity();
    try self.insert(gpa, s);
}

/// A secret field's character, as browsers show them.
pub const bullet = "\u{2022}";

/// What shows: the value with the composition at the caret, masked when `secret`.
pub fn display(self: *const Field, arena: std.mem.Allocator) error{OutOfMemory}![]const u8 {
    const plain = if (self.composing.items.len == 0)
        self.value.items
    else
        try std.mem.concat(arena, u8, &.{ self.value.items[0..self.head], self.composing.items, self.value.items[self.head..] });
    if (!self.secret) return plain;
    const n = chars(plain);
    const out = try arena.alloc(u8, n * bullet.len);
    for (0..n) |i| @memcpy(out[i * bullet.len ..][0..bullet.len], bullet);
    return out;
}

/// Where byte `index` of the value is in `display`.
pub fn displayIndex(self: *const Field, index: u32) u32 {
    const plain = if (index > self.head) index + @as(u32, @intCast(self.composing.items.len)) else index;
    return self.masked(plain);
}

/// The caret's byte in `display`: within the composition while there is one.
pub fn displayCaret(self: *const Field) u32 {
    return self.masked(self.head + if (self.composing.items.len > 0) self.composing_cursor else 0);
}

/// Where byte `index` of `display` is in the value; inside the composition counts as the caret.
pub fn valueIndex(self: *const Field, index: u32) u32 {
    const plain = if (self.secret) self.unmasked(index / bullet.len) else index;
    const n: u32 = @intCast(self.composing.items.len);
    if (plain <= self.head) return plain;
    return if (plain < self.head + n) self.head else plain - n;
}

/// The byte in `display` of byte `plain` of the unmasked display: three per character
/// before it, when secret.
pub fn masked(self: *const Field, plain: u32) u32 {
    if (!self.secret) return plain;
    var n: usize = 0;
    var at: u32 = 0;
    const parts = [_][]const u8{ self.value.items[0..self.head], self.composing.items, self.value.items[self.head..] };
    for (parts) |part| {
        const take = @min(part.len, plain - at);
        n += chars(part[0..take]);
        at += @intCast(take);
        if (at >= plain) break;
    }
    return @intCast(n * bullet.len);
}

/// The byte of the unmasked display where its character `char` starts.
fn unmasked(self: *const Field, char: usize) u32 {
    var left = char;
    var at: u32 = 0;
    const parts = [_][]const u8{ self.value.items[0..self.head], self.composing.items, self.value.items[self.head..] };
    for (parts) |part| {
        var i: usize = 0;
        while (i < part.len) {
            if (left == 0) return at + @as(u32, @intCast(i));
            i += std.unicode.utf8ByteSequenceLength(part[i]) catch 1;
            left -= 1;
        }
        at += @intCast(part.len);
    }
    return at;
}

fn chars(s: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) i += std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
    return n;
}

const testing = std.testing;

test "a secret field shows a bullet a character, and maps carets through them" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var f: Field = .{ .secret = true };
    defer f.deinit(gpa);
    try f.insert(gpa, "a\u{e9}b");
    try testing.expectEqualStrings("\u{2022}\u{2022}\u{2022}", try f.display(arena.allocator()));
    try testing.expectEqual(@as(u32, 9), f.displayCaret());
    // After "a\u{e9}", three bytes in, is two bullets in.
    try testing.expectEqual(@as(u32, 6), f.displayIndex(3));
    try testing.expectEqual(@as(u32, 3), f.valueIndex(6));
    try testing.expectEqual(@as(u32, 1), f.valueIndex(3));
    try testing.expectEqual(@as(u32, 0), f.valueIndex(0));
}

test "typing joins into one undo step, a move starts the next" {
    const gpa = testing.allocator;
    var f: Field = .{};
    defer f.deinit(gpa);
    for ("hello") |c| try f.insert(gpa, &.{c});
    try f.insert(gpa, " ");
    f.move(.char, false, false);
    f.move(.char, true, false);
    try f.insert(gpa, "world");
    try testing.expectEqualStrings("hello world", f.text());
    try testing.expect(try f.undo(gpa));
    try testing.expectEqualStrings("hello ", f.text());
    try testing.expect(try f.undo(gpa));
    try testing.expectEqualStrings("", f.text());
    try testing.expect(!try f.undo(gpa));
    try testing.expect(try f.redo(gpa));
    try testing.expect(try f.redo(gpa));
    try testing.expectEqualStrings("hello world", f.text());
    try testing.expectEqual(@as(u32, 11), f.head);
}

test "deleting by character, word and line, and over a selection" {
    const gpa = testing.allocator;
    var f: Field = .{};
    defer f.deinit(gpa);
    try f.set(gpa, "one two thr\u{1F468}\u{200D}\u{1F469}");
    try f.delete(gpa, .char, false);
    try testing.expectEqualStrings("one two thr", f.text());
    try f.delete(gpa, .word, false);
    try testing.expectEqualStrings("one two ", f.text());
    f.moveTo(0, false);
    try f.delete(gpa, .word, true);
    try testing.expectEqualStrings(" two ", f.text());
    f.select(1, 4);
    try testing.expectEqualStrings("two", f.selected());
    try f.insert(gpa, "2");
    try testing.expectEqualStrings(" 2 ", f.text());
    try f.delete(gpa, .line, false);
    try testing.expectEqualStrings(" ", f.text());
    // Backspacing on joins into one step.
    try f.set(gpa, "abc");
    try f.delete(gpa, .char, false);
    try f.delete(gpa, .char, false);
    try testing.expect(try f.undo(gpa));
    try testing.expectEqualStrings("abc", f.text());
}

test "a step collapses a selection to its side; extending keeps the anchor" {
    var f: Field = .{};
    defer f.deinit(testing.allocator);
    try f.set(testing.allocator, "abcdef");
    f.select(1, 4);
    f.move(.char, false, false);
    try testing.expectEqual([2]u32{ 1, 1 }, f.selection());
    f.move(.word, true, true);
    try testing.expectEqual([2]u32{ 1, 6 }, f.selection());
    f.move(.all, false, true);
    try testing.expectEqual(@as(u32, 1), f.anchor);
    try testing.expectEqual(@as(u32, 0), f.head);
}

test "composition shows at the caret and commits as typed text" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var f: Field = .{};
    defer f.deinit(gpa);
    try f.set(gpa, "ab");
    f.moveTo(1, false);
    try f.compose(gpa, "ni", 2);
    try testing.expectEqualStrings("anib", try f.display(arena.allocator()));
    try testing.expectEqual(@as(u32, 3), f.displayCaret());
    try testing.expectEqual(@as(u32, 1), f.valueIndex(2));
    try testing.expectEqual(@as(u32, 2), f.valueIndex(4));
    try testing.expectEqual(@as(u32, 4), f.displayIndex(2));
    try f.commit(gpa, "\u{65E5}");
    try testing.expectEqualStrings("a\u{65E5}b", f.text());
    try testing.expectEqual(@as(u32, 4), f.head);
}
