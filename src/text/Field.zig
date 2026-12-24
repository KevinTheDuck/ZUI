//! An editable string: its UTF-8 value, the selection, text an IME is composing, and undo
//! history. `ui.input` shows one and edits it; the app keeps it in its view:
//! `name: zui.TextField = .{}`, read with `name.text()`, freed with `name.deinit(gpa)`.

const std = @import("std");
const utf8 = @import("core").utf8;
const boundaries = @import("boundaries.zig");
const Paragraphs = @import("Paragraphs.zig");
const Marks = @import("Marks.zig");
const Bounds = @import("scene").Bounds;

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
undos: std.ArrayList(Step) = .empty,
redos: std.ArrayList(Step) = .empty,
/// The last edit, which typing or deleting on from where it ended joins into one undo step.
last: Edit = .none,
last_end: u32 = 0,
/// Changes whenever what shows does: the value or the composition.
version: u32 = 0,
/// Shows each character as a bullet, as a password field does; copying and cutting take
/// nothing. `display` and the index mappings go through the mask.
secret: bool = false,
/// It was secret once, as a password field that can show its text: its memory is wiped before
/// it is let go. `ui.input` sets it.
wipe: bool = false,
/// Colors, highlights and underlines on ranges of it: see `setMarks`.
marks: Marks = .{},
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
    /// Its text laid out: as it shows, and for a box sized by its content, on lines as long as
    /// they come and as short as they go.
    lines: std.EnumArray(Fit, Paragraphs) = .initFill(.{}),
    /// Which of them it last painted; null while it is empty.
    painted: ?Fit = null,
    /// How wide a text area's lines may be; null when they do not wrap.
    wrap: ?f32 = null,
    /// How wide its gutter is.
    gutter: f32 = 0,
    /// How many lines the value has, at version `counted`.
    count: u32 = 1,
    counted: u32 = 0,
    /// The version its scroll bars were last settled for; null when its text turned out to be
    /// another size than taken.
    settled: ?u32 = null,
    /// The caret's box in the window, as last painted.
    caret: ?Bounds = null,
    /// The anchor, head and version `on_caret` last heard of.
    told: ?[3]u32 = null,

    pub const Fit = enum { box, widest, narrowest };
};

fn moved(self: *Field) void {
    self.view.reveal = true;
    self.view.goal_x = null;
}

/// An edit as undo and redo play it: at `at`, `added` took the place of `removed`.
const Step = struct {
    at: u32,
    removed: std.ArrayList(u8) = .empty,
    added: std.ArrayList(u8) = .empty,
    /// The selection before the edit.
    anchor: u32,
    head: u32,
};
/// What an edit was, for joining typing or deleting runs into one undo step.
pub const Edit = enum { none, insert, delete, other };
const max_undos = 1000;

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
    self.wiped(self.value.allocatedSlice());
    self.value.deinit(gpa);
    self.wiped(self.composing.allocatedSlice());
    self.composing.deinit(gpa);
    self.clearHistory(gpa);
    self.undos.deinit(gpa);
    self.redos.deinit(gpa);
    self.marks.deinit(gpa);
    for (&self.view.lines.values) |*l| {
        self.wiped(l.text.allocatedSlice());
        l.deinit();
    }
    self.* = .{};
}

pub fn text(self: *const Field) []const u8 {
    return self.value.items;
}

/// Replaces the value from code, with the caret at its end. Undo history is cleared, as a
/// browser does when a script sets an input's value.
pub fn set(self: *Field, gpa: std.mem.Allocator, value: []const u8) error{OutOfMemory}!void {
    var held: ?[]u8 = null;
    const s = try clean(gpa, value, &held);
    defer self.release(gpa, held);
    try self.room(gpa, &self.value, s.len);
    self.wiped(self.value.allocatedSlice());
    self.value.items.len = s.len;
    @memcpy(self.value.items, s);
    self.anchor = @intCast(s.len);
    self.head = self.anchor;
    self.endComposition();
    self.clearHistory(gpa);
    self.marks.clear();
    self.version +%= 1;
    self.moved();
}

/// Draws `marks`, in any order, on the text: colors, highlights and underlines over ranges of
/// bytes. They replace the ones set before under the same name; names set later draw over
/// earlier ones: `field.setMarks(gpa, "problems", &.{.{ .start = 4, .end = 9, .underline = .{ .shape
/// = .wavy, .color = .hex("#e5534b") } }})`. Edits move them with the text they are on, and
/// `set` clears them.
pub fn setMarks(self: *Field, gpa: std.mem.Allocator, name: []const u8, marks: []const Marks.Mark) error{OutOfMemory}!void {
    try self.marks.set(gpa, name, marks, @intCast(self.value.items.len));
}

fn clearHistory(self: *Field, gpa: std.mem.Allocator) void {
    for (self.undos.items) |*s| self.dropStep(gpa, s);
    self.undos.clearRetainingCapacity();
    self.clearRedos(gpa);
    self.last = .none;
}

/// Zeroes `mem` if it may hold a secret.
pub fn wiped(self: *const Field, mem: []u8) void {
    if (self.secret or self.wipe) std.crypto.secureZero(u8, mem);
}

fn dropStep(self: *const Field, gpa: std.mem.Allocator, s: *Step) void {
    for ([_]*std.ArrayList(u8){ &s.removed, &s.added }) |list| {
        self.wiped(list.allocatedSlice());
        list.deinit(gpa);
    }
}

/// `s` as valid text: what is not UTF-8 in it reads as replacement characters. `held` keeps
/// the copy that takes, for `release`.
fn clean(gpa: std.mem.Allocator, s: []const u8, held: *?[]u8) error{OutOfMemory}![]const u8 {
    held.* = try utf8.repaired(gpa, s);
    return held.* orelse s;
}

fn release(self: *const Field, gpa: std.mem.Allocator, held: ?[]u8) void {
    const mem = held orelse return;
    self.wiped(mem);
    gpa.free(mem);
}

/// `index` within the value, at the start of a character.
fn within(self: *const Field, index: u32) u32 {
    return @intCast(utf8.floor(self.value.items, index));
}

/// Makes room in `list` for `n` bytes, leaving no copy of a secret where it was.
fn room(self: *const Field, gpa: std.mem.Allocator, list: *std.ArrayList(u8), n: usize) error{OutOfMemory}!void {
    if (list.capacity >= n) return;
    if (!self.secret and !self.wipe) return list.ensureTotalCapacity(gpa, n);
    var next: std.ArrayList(u8) = .empty;
    try next.ensureTotalCapacity(gpa, @max(n, 64, list.capacity *| 2));
    next.appendSliceAssumeCapacity(list.items);
    self.wiped(list.allocatedSlice());
    list.deinit(gpa);
    list.* = next;
}

/// Drops what an IME is composing, as when the caret goes elsewhere.
pub fn endComposition(self: *Field) void {
    if (self.composing.items.len == 0) return;
    self.wiped(self.composing.items);
    self.composing.clearRetainingCapacity();
    self.composing_cursor = 0;
    self.version +%= 1;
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
    self.endComposition();
    self.anchor = self.within(a);
    self.head = self.within(b);
    self.last = .none;
    self.moved();
}

/// The word, run of spaces or punctuation mark around byte `index`.
pub fn wordAt(self: *const Field, index: u32) [2]u32 {
    return boundaries.wordAt(self.value.items, index);
}

/// The line around byte `index`, its newline too.
pub fn lineAt(self: *const Field, index: u32) [2]u32 {
    const end = self.step(index, .line, true);
    return .{ self.step(index, .line, false), @min(end + 1, @as(u32, @intCast(self.value.items.len))) };
}

/// The caret's line and column, from 1, in characters.
pub fn place(self: *Field) struct { line: u32, column: u32 } {
    const start = self.step(self.head, .line, false);
    const before = self.value.items[0..start];
    return .{
        .line = 1 + @as(u32, @intCast(std.mem.countScalar(u8, before, '\n'))),
        .column = 1 + self.characters(start, self.head),
    };
}

/// How many characters `[from, to)` has, as the caret steps over them.
pub fn characters(self: *const Field, from: u32, to: u32) u32 {
    var n: u32 = 0;
    var i = from;
    while (i < to) : (n += 1) i = boundaries.nextChar(self.value.items, i);
    return n;
}

/// How many lines the value has.
pub fn lineCount(self: *Field) u32 {
    const v = &self.view;
    if (v.counted != self.version) {
        v.count = 1 + @as(u32, @intCast(std.mem.countScalar(u8, self.value.items, '\n')));
        v.counted = self.version;
    }
    return v.count;
}

pub fn selectAll(self: *Field) void {
    self.select(0, @intCast(self.value.items.len));
}

/// Puts the caret at `index`, keeping the anchor when `extend` grows the selection.
pub fn moveTo(self: *Field, index: u32, extend: bool) void {
    self.endComposition();
    self.head = self.within(index);
    if (!extend) self.anchor = self.head;
    self.last = .none;
    self.moved();
}

pub const nextChar = boundaries.nextChar;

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

/// Replaces `[from, to)` with `new`, the caret after it, as one undo step unless it goes on
/// typing or deleting from where the last edit ended.
pub fn replace(self: *Field, gpa: std.mem.Allocator, from: u32, to: u32, new: []const u8, edit: Edit) error{OutOfMemory}!void {
    const a = self.within(from);
    const b = @max(a, self.within(to));
    var held: ?[]u8 = null;
    const s = try clean(gpa, new, &held);
    defer self.release(gpa, held);
    const joins = edit != .other and edit == self.last and self.undos.items.len > 0 and
        (a == self.last_end or (edit == .delete and b == self.last_end));

    // All the memory first: an edit that fails leaves everything as it was.
    try self.room(gpa, &self.value, self.value.items.len - (b - a) + s.len);
    const old = self.value.items[a..b];
    if (joins) {
        const st = &self.undos.items[self.undos.items.len - 1];
        try self.room(gpa, &st.removed, st.removed.items.len + old.len);
        try self.room(gpa, &st.added, st.added.items.len + s.len);
        if (a < st.at) {
            st.removed.insertSliceAssumeCapacity(0, old);
            st.at = a;
        } else st.removed.appendSliceAssumeCapacity(old);
        st.added.appendSliceAssumeCapacity(s);
    } else {
        try self.undos.ensureTotalCapacity(gpa, @min(max_undos, self.undos.items.len + 1));
        var st: Step = .{ .at = a, .anchor = self.anchor, .head = self.head };
        errdefer self.dropStep(gpa, &st);
        try st.removed.appendSlice(gpa, old);
        try st.added.appendSlice(gpa, s);
        if (self.undos.items.len == max_undos) {
            var first = self.undos.orderedRemove(0);
            self.dropStep(gpa, &first);
        }
        self.undos.appendAssumeCapacity(st);
    }
    self.put(a, b, s);
    self.anchor = self.head;
    self.last = edit;
    self.last_end = if (edit == .delete) a else self.head;
    self.clearRedos(gpa);
}

/// Changes the value, which has room for it, and nothing in the history.
fn put(self: *Field, a: u32, b: u32, s: []const u8) void {
    self.value.replaceRangeAssumeCapacity(a, b - a, s);
    self.wiped(self.value.unusedCapacitySlice());
    self.marks.edited(a, b - a, @intCast(s.len));
    self.head = a + @as(u32, @intCast(s.len));
    self.version +%= 1;
    self.moved();
}

fn clearRedos(self: *Field, gpa: std.mem.Allocator) void {
    for (self.redos.items) |*s| self.dropStep(gpa, s);
    self.redos.clearRetainingCapacity();
}

/// Goes back to before the last edit; false when there is none.
pub fn undo(self: *Field, gpa: std.mem.Allocator) error{OutOfMemory}!bool {
    const s = try self.play(gpa, &self.undos, &self.redos) orelse return false;
    self.put(s.at, s.at + @as(u32, @intCast(s.added.items.len)), s.removed.items);
    self.anchor = s.anchor;
    self.head = s.head;
    return true;
}

/// Does again the last edit undone; false when there is none.
pub fn redo(self: *Field, gpa: std.mem.Allocator) error{OutOfMemory}!bool {
    const s = try self.play(gpa, &self.redos, &self.undos) orelse return false;
    self.put(s.at, s.at + @as(u32, @intCast(s.removed.items.len)), s.added.items);
    self.anchor = self.head;
    return true;
}

/// Moves the last step of `from` to `to`, with room in the value for either of its sides.
fn play(self: *Field, gpa: std.mem.Allocator, from: *std.ArrayList(Step), to: *std.ArrayList(Step)) error{OutOfMemory}!?Step {
    if (from.items.len == 0) return null;
    const s = from.items[from.items.len - 1];
    try to.ensureUnusedCapacity(gpa, 1);
    try self.room(gpa, &self.value, self.value.items.len + @max(s.removed.items.len, s.added.items.len));
    self.endComposition();
    self.last = .none;
    to.appendAssumeCapacity(from.pop().?);
    return s;
}

/// Shows `s` as being composed at the caret, replacing the selection when composing
/// starts; empty ends it.
pub fn compose(self: *Field, gpa: std.mem.Allocator, composed: []const u8, cursor: u32) error{OutOfMemory}!void {
    var held: ?[]u8 = null;
    const s = try clean(gpa, composed, &held);
    defer self.release(gpa, held);
    if (s.len > 0 and self.composing.items.len == 0 and self.anchor != self.head) try self.delete(gpa, .char, false);
    try self.room(gpa, &self.composing, s.len);
    self.wiped(self.composing.allocatedSlice());
    self.composing.items.len = s.len;
    @memcpy(self.composing.items, s);
    self.composing_cursor = @intCast(utf8.floor(s, cursor));
    self.version +%= 1;
    self.moved();
}

/// Commits `s`, which the IME or the keyboard typed, ending any composition.
pub fn commit(self: *Field, gpa: std.mem.Allocator, s: []const u8) error{OutOfMemory}!void {
    self.endComposition();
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
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < plain.len) : (i += utf8.at(plain, i).len) try out.appendSlice(arena, bullet);
    return out.items;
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

/// Where byte `index` of `display` is in the value; inside the composition counts as the
/// caret.
pub fn valueIndex(self: *const Field, index: u32) u32 {
    const plain = self.unmasked(index);
    const n: u32 = @intCast(self.composing.items.len);
    if (plain <= self.head) return plain;
    return if (plain < self.head + n) self.head else plain - n;
}

/// The byte in `display` of byte `plain` of the unmasked display.
pub fn masked(self: *const Field, plain: u32) u32 {
    if (!self.secret) return plain;
    var at: u32 = 0;
    var shown: u32 = 0;
    while (at < plain) : (shown += bullet.len) at += self.lenAt(at) orelse break;
    return shown;
}

/// The byte of the unmasked display that byte `index` of `display` shows.
fn unmasked(self: *const Field, index: u32) u32 {
    if (!self.secret) return index;
    var at: u32 = 0;
    var shown: u32 = 0;
    while (shown + bullet.len <= index) : (shown += bullet.len) at += self.lenAt(at) orelse break;
    return at;
}

/// How long the character at byte `at` of the unmasked display is; null at its end.
fn lenAt(self: *const Field, at: u32) ?u32 {
    const composed: u32 = @intCast(self.composing.items.len);
    const rest = if (at < self.head)
        self.value.items[at..self.head]
    else if (at < self.head + composed)
        self.composing.items[at - self.head ..]
    else
        self.value.items[at - composed ..];
    return if (rest.len == 0) null else utf8.at(rest, 0).len;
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

test "deleting forward joins into one undo step" {
    const gpa = testing.allocator;
    var f: Field = .{};
    defer f.deinit(gpa);
    try f.set(gpa, "abcdef");
    f.moveTo(2, false);
    for (0..3) |_| try f.delete(gpa, .char, true);
    try testing.expectEqualStrings("abf", f.text());
    try testing.expect(try f.undo(gpa));
    try testing.expectEqualStrings("abcdef", f.text());
}

test "no freed memory keeps what a secret field held, once shown or not" {
    const Watch = struct {
        fn alloc(_: *anyopaque, len: usize, a: std.mem.Alignment, ra: usize) ?[*]u8 {
            return testing.allocator.rawAlloc(len, a, ra);
        }
        fn free(ctx: *anyopaque, mem: []u8, a: std.mem.Alignment, ra: usize) void {
            const leaked: *bool = @ptrCast(@alignCast(ctx));
            if (std.mem.indexOf(u8, mem, "hunter") != null) leaked.* = true;
            testing.allocator.rawFree(mem, a, ra);
        }
    };
    var leaked = false;
    const gpa: std.mem.Allocator = .{ .ptr = &leaked, .vtable = &.{ .alloc = Watch.alloc, .resize = std.mem.Allocator.noResize, .remap = std.mem.Allocator.noRemap, .free = Watch.free } };
    {
        var f: Field = .{ .secret = true, .wipe = true };
        defer f.deinit(gpa);
        for (0..60) |_| try f.insert(gpa, "hunter2 ");
        for (0..max_undos + 5) |_| try f.replace(gpa, 0, 0, "hunter2", .other);
        _ = try f.undo(gpa);
        _ = try f.redo(gpa);
        _ = try f.undo(gpa);
        // Shown for a moment, as with a password's eye button.
        f.secret = false;
        try f.compose(gpa, "hunter3", 0);
        try f.insert(gpa, "x");
        f.selectAll();
        try f.delete(gpa, .char, true);
        try testing.expect(std.mem.indexOf(u8, f.value.allocatedSlice(), "hunter") == null);
    }
    try testing.expect(!leaked);
}

test "damaged text comes in as replacement characters, and carets stay between characters" {
    const gpa = testing.allocator;
    var f: Field = .{};
    defer f.deinit(gpa);
    try f.set(gpa, "日本語"[0..8]);
    try testing.expectEqualStrings("日本\u{FFFD}\u{FFFD}", f.text());
    f.moveTo(4, false);
    try testing.expectEqual(@as(u32, 3), f.head);
    try f.insert(gpa, "\xff");
    try testing.expectEqualStrings("日\u{FFFD}本\u{FFFD}\u{FFFD}", f.text());
    try f.compose(gpa, "é\xc3", 1);
    try testing.expectEqual(@as(u32, 0), f.composing_cursor);
    try f.commit(gpa, "é");
    try f.replace(gpa, 1, 5, "x", .other);
    try testing.expectEqualStrings("x\u{FFFD}é本\u{FFFD}\u{FFFD}", f.text());
}

test "undo and redo play any run of edits back and forth, holding only what they changed" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(7);
    const r = prng.random();
    for (0..40) |_| {
        var f: Field = .{};
        defer f.deinit(gpa);
        try f.set(gpa, "start of a longer text");
        var states: std.ArrayList([]u8) = .empty;
        defer {
            for (states.items) |s| gpa.free(s);
            states.deinit(gpa);
        }
        for (0..60) |_| {
            const steps = f.undos.items.len;
            const before = try gpa.dupe(u8, f.text());
            switch (r.uintLessThan(u8, 6)) {
                0, 1 => try f.insert(gpa, "ab"),
                2 => try f.delete(gpa, .char, r.boolean()),
                3 => try f.delete(gpa, .word, r.boolean()),
                4 => f.move(.word, r.boolean(), r.boolean()),
                else => f.moveTo(r.uintAtMost(u32, @intCast(f.text().len)), r.boolean()),
            }
            if (f.undos.items.len > steps) try states.append(gpa, before) else gpa.free(before);
        }
        const end = try gpa.dupe(u8, f.text());
        defer gpa.free(end);
        var i = states.items.len;
        while (try f.undo(gpa)) {
            i -= 1;
            try testing.expectEqualStrings(states.items[i], f.text());
        }
        try testing.expectEqual(@as(usize, 0), i);
        while (try f.redo(gpa)) {}
        try testing.expectEqualStrings(end, f.text());
    }

    var f: Field = .{};
    defer f.deinit(gpa);
    const long = try gpa.alloc(u8, 100_000);
    defer gpa.free(long);
    @memset(long, 'a');
    try f.set(gpa, long);
    for (0..50) |i| {
        try f.insert(gpa, "x");
        f.moveTo(@intCast(i), false);
    }
    var held: usize = 0;
    for (f.undos.items) |s| held += s.removed.capacity + s.added.capacity;
    try testing.expect(held < 10_000);
}
