//! Bounded, collision-safe LRU cache of shaped paragraph layouts. Entries stay alive while
//! used in the last two frames, and the most recently used of the rest up to `idle_entries`, so
//! a page shown again finds its text shaped (never exceeding `max_entries` beyond active-frame
//! residents).

const std = @import("std");
const Fonts = @import("Fonts.zig");
const Layout = @import("Layout.zig");
const Color = @import("core").Color;

const Cache = @This();

pub const default_max_entries: usize = 4096;
pub const default_idle_entries: usize = 1024;

entries: std.HashMapUnmanaged(*Entry, void, EntryContext, std.hash_map.default_max_load_percentage) = .empty,
max_entries: usize = default_max_entries,
/// Layouts kept beyond those used in the last two frames.
idle_entries: usize = default_idle_entries,
lru_head: ?*Entry = null,
lru_tail: ?*Entry = null,
frame: u64 = 0,
/// The window laying out now, as a bit: windows share the cache, and one not drawn for a
/// while still points at the layouts it last drew with, which stay (`Entry.windows`).
window_bit: u64 = 0,
/// The open windows by their bits, 0 for a free one. Past `own_bits` of them, the rest share
/// the last bit, whose layouts stay until all of those are closed.
window_ids: [own_bits]u64 = @splat(0),
/// The frame each window's bit last laid out in: what it used then is not older.
window_frames: [64]u64 = @splat(0),
sharing: std.ArrayList(u64) = .empty,

const own_bits = 63;
const shared_bit: u64 = 1 << own_bits;

const StoredSpan = struct {
    len: u32,
    font: ?Fonts.FontId,
    size: ?f32,
    line_height: ?Layout.LineHeight,
    letter_spacing: ?f32,
    color: ?Color,
    room: [2]f32,
};

const Entry = struct {
    hash: u64,
    style: Layout.Style,
    opts: Layout.Options,
    key_text: []u8,
    key_spans: []StoredSpan,
    layout: Layout = .{},
    used: u64,
    /// The windows (by `windowBit`) that used it in their latest frame.
    windows: u64 = 0,
    prev: ?*Entry = null,
    next: ?*Entry = null,
};

const LookupKey = struct {
    hash: u64,
    style: Layout.Style,
    opts: Layout.Options,
    spans: []const Layout.Span,
};

const EntryContext = struct {
    pub fn hash(_: @This(), k: *Entry) u64 {
        return k.hash;
    }

    pub fn eql(_: @This(), a: *Entry, b: *Entry) bool {
        if (a == b) return true;
        if (a.hash != b.hash) return false;
        if (!styleEql(a.style, b.style) or !optsEql(a.opts, b.opts)) return false;
        if (a.key_spans.len != b.key_spans.len) return false;
        if (!std.mem.eql(u8, a.key_text, b.key_text)) return false;
        for (a.key_spans, b.key_spans) |sa, sb| {
            if (!storedSpanEql(sa, sb)) return false;
        }
        return true;
    }
};

const LookupContext = struct {
    pub fn hash(_: @This(), k: LookupKey) u64 {
        return k.hash;
    }

    pub fn eql(_: @This(), k: LookupKey, e: *Entry) bool {
        if (k.hash != e.hash) return false;
        if (!styleEql(k.style, e.style) or !optsEql(k.opts, e.opts)) return false;
        if (e.key_spans.len == 0) {
            if (k.spans.len != 1) return false;
            const sp = normalizeSpan(k.spans[0]);
            if (sp.font != null or sp.size != null or sp.line_height != null or sp.letter_spacing != null or sp.color != null or sp.room[0] != 0 or sp.room[1] != 0) return false;
            return std.mem.eql(u8, sp.text, e.key_text);
        }
        if (k.spans.len != e.key_spans.len) return false;
        var pos: usize = 0;
        for (k.spans, e.key_spans) |raw_sp, stored| {
            const sp = normalizeSpan(raw_sp);
            if (sp.text.len != stored.len) return false;
            if (!std.mem.eql(u8, sp.text, e.key_text[pos..][0..stored.len])) return false;
            pos += stored.len;
            if (sp.font != stored.font) return false;
            if (!optF32Eql(sp.size, stored.size)) return false;
            if (!optLineHeightEql(sp.line_height, stored.line_height)) return false;
            if (!optF32Eql(sp.letter_spacing, stored.letter_spacing)) return false;
            if (!optColorEql(sp.color, stored.color)) return false;
            if (sp.room[0] != stored.room[0] or sp.room[1] != stored.room[1]) return false;
        }
        return pos == e.key_text.len;
    }
};

pub fn deinit(self: *Cache, gpa: std.mem.Allocator) void {
    var cur = self.lru_head;
    while (cur) |e| {
        const next = e.next;
        destroyEntry(gpa, e);
        cur = next;
    }
    self.entries.deinit(gpa);
    self.sharing.deinit(gpa);
    self.lru_head = null;
    self.lru_tail = null;
}

fn destroyEntry(gpa: std.mem.Allocator, entry: *Entry) void {
    entry.layout.deinit(gpa);
    if (entry.key_text.len > 0) gpa.free(entry.key_text);
    if (entry.key_spans.len > 0) gpa.free(entry.key_spans);
    gpa.destroy(entry);
}

fn linkFront(self: *Cache, e: *Entry) void {
    e.prev = null;
    e.next = self.lru_head;
    if (self.lru_head) |h| h.prev = e else self.lru_tail = e;
    self.lru_head = e;
}

fn unlink(self: *Cache, e: *Entry) void {
    if (e.prev) |p| p.next = e.next else self.lru_head = e.next;
    if (e.next) |n| n.prev = e.prev else self.lru_tail = e.prev;
    e.prev = null;
    e.next = null;
}

fn touch(self: *Cache, e: *Entry) void {
    e.used = self.frame;
    e.windows |= self.window_bit;
    if (self.lru_head == e) return;
    self.unlink(e);
    self.linkFront(e);
}

fn evictEntry(self: *Cache, gpa: std.mem.Allocator, e: *Entry) void {
    _ = self.entries.remove(e);
    self.unlink(e);
    destroyEntry(gpa, e);
}

/// The layout of `text`, built on a miss. Valid until the second `endFrame` without using it.
pub fn get(self: *Cache, gpa: std.mem.Allocator, fonts: *Fonts, text: []const u8, style: Layout.Style, opts: Layout.Options) !*const Layout {
    return self.getSpans(gpa, fonts, &.{.{ .text = text }}, style, opts);
}

/// The layout of a paragraph of spans, as `get`.
pub fn getSpans(self: *Cache, gpa: std.mem.Allocator, fonts: *Fonts, spans: []const Layout.Span, style: Layout.Style, opts: Layout.Options) !*const Layout {
    const norm_style = normalizeStyle(style);
    const norm_opts = normalizeOpts(opts, style);
    const key: LookupKey = .{
        .hash = hashKey(norm_style, norm_opts, spans),
        .style = norm_style,
        .opts = norm_opts,
        .spans = spans,
    };
    if (self.entries.getKeyAdapted(key, LookupContext{})) |entry| {
        self.touch(entry);
        return &entry.layout;
    }

    var total_text: usize = 0;
    var simple_single = spans.len == 1;
    for (spans) |raw_sp| {
        total_text += raw_sp.text.len;
        if (simple_single) {
            if (raw_sp.font != null or raw_sp.size != null or raw_sp.line_height != null or raw_sp.letter_spacing != null or raw_sp.color != null) {
                simple_single = false;
            }
        }
    }

    const entry = try gpa.create(Entry);
    errdefer gpa.destroy(entry);
    entry.* = .{
        .hash = key.hash,
        .style = norm_style,
        .opts = norm_opts,
        .key_text = &.{},
        .key_spans = &.{},
        .used = self.frame,
        .windows = self.window_bit,
    };
    errdefer if (entry.key_text.len > 0) gpa.free(entry.key_text);
    errdefer if (entry.key_spans.len > 0) gpa.free(entry.key_spans);

    if (total_text > 0) {
        entry.key_text = try gpa.alloc(u8, total_text);
        var pos: usize = 0;
        for (spans) |sp| {
            @memcpy(entry.key_text[pos..][0..sp.text.len], sp.text);
            pos += sp.text.len;
        }
    }
    if (!simple_single and spans.len > 0) {
        entry.key_spans = try gpa.alloc(StoredSpan, spans.len);
        for (spans, entry.key_spans) |raw_sp, *out| {
            const sp = normalizeSpan(raw_sp);
            out.* = .{
                .len = @intCast(sp.text.len),
                .font = sp.font,
                .size = sp.size,
                .line_height = sp.line_height,
                .letter_spacing = sp.letter_spacing,
                .color = sp.color,
                .room = sp.room,
            };
        }
    }

    errdefer entry.layout.deinit(gpa);
    try entry.layout.buildSpans(gpa, fonts, spans, norm_style, norm_opts);
    try self.entries.put(gpa, entry, {});
    self.linkFront(entry);

    // Respect `max_entries` without invalidating layouts already borrowed by the active frame.
    self.trim(gpa);
    return &entry.layout;
}

fn normF32(v: f32) f32 {
    return if (v == 0) 0 else v;
}

fn normalizeLineHeight(lh: Layout.LineHeight) Layout.LineHeight {
    return switch (lh) {
        .normal => .normal,
        .px => |v| .{ .px = normF32(v) },
        .factor => |v| .{ .factor = normF32(v) },
    };
}

fn normalizeColor(c: Color) Color {
    return .{ .r = normF32(c.r), .g = normF32(c.g), .b = normF32(c.b), .a = normF32(c.a) };
}

fn normalizeStyle(s: Layout.Style) Layout.Style {
    return .{
        .font = s.font,
        .size = normF32(s.size),
        .line_height = normalizeLineHeight(s.line_height),
        .letter_spacing = normF32(s.letter_spacing),
        .tab_size = normF32(s.tab_size),
        .white_space = s.white_space,
        .features = s.features,
        .direction = s.direction,
    };
}

/// Text that neither wraps nor ends in an ellipsis lays out the same at any width: a box that
/// grows or shrinks around it, as in a layout transition, keeps its layout.
fn normalizeOpts(o: Layout.Options, style: Layout.Style) Layout.Options {
    const wraps = style.white_space.wraps();
    return .{
        .width = if (o.width) |w| (if (wraps or o.ellipsis) normF32(w) else null) else null,
        .max_lines = o.max_lines,
        .ellipsis = o.ellipsis,
        .scale = normF32(o.scale),
    };
}

fn normalizeSpan(sp: Layout.Span) Layout.Span {
    return .{
        .text = sp.text,
        .font = sp.font,
        .size = if (sp.size) |s| normF32(s) else null,
        .line_height = if (sp.line_height) |lh| normalizeLineHeight(lh) else null,
        .letter_spacing = if (sp.letter_spacing) |ls| normF32(ls) else null,
        .color = if (sp.color) |c| normalizeColor(c) else null,
        .room = .{ normF32(sp.room[0]), normF32(sp.room[1]) },
    };
}

fn optF32Eql(a: ?f32, b: ?f32) bool {
    if (a == null or b == null) return a == null and b == null;
    return a.? == b.?;
}

fn lineHeightEql(a: Layout.LineHeight, b: Layout.LineHeight) bool {
    if (@backingInt(a) != @backingInt(b)) return false;
    return switch (a) {
        .normal => true,
        .px => |v| v == b.px,
        .factor => |v| v == b.factor,
    };
}

fn optLineHeightEql(a: ?Layout.LineHeight, b: ?Layout.LineHeight) bool {
    if (a == null or b == null) return a == null and b == null;
    return lineHeightEql(a.?, b.?);
}

fn optColorEql(a: ?Color, b: ?Color) bool {
    if (a == null or b == null) return a == null and b == null;
    return a.?.r == b.?.r and a.?.g == b.?.g and a.?.b == b.?.b and a.?.a == b.?.a;
}

pub fn styleEql(a: Layout.Style, b: Layout.Style) bool {
    return a.font == b.font and a.size == b.size and a.letter_spacing == b.letter_spacing and a.tab_size == b.tab_size and
        a.white_space == b.white_space and lineHeightEql(a.line_height, b.line_height) and a.features.eql(b.features) and a.direction == b.direction;
}

fn optsEql(a: Layout.Options, b: Layout.Options) bool {
    return optF32Eql(a.width, b.width) and a.max_lines == b.max_lines and a.ellipsis == b.ellipsis and a.scale == b.scale;
}

fn storedSpanEql(a: StoredSpan, b: StoredSpan) bool {
    return a.len == b.len and a.font == b.font and optF32Eql(a.size, b.size) and
        optLineHeightEql(a.line_height, b.line_height) and optF32Eql(a.letter_spacing, b.letter_spacing) and
        optColorEql(a.color, b.color) and a.room[0] == b.room[0] and a.room[1] == b.room[1];
}

fn hashKey(style: Layout.Style, opts: Layout.Options, spans: []const Layout.Span) u64 {
    const base = styleWords(style.font, style.size, style.line_height, style.letter_spacing) ++ [_]u32{
        @bitCast(opts.width orelse -1),
        @bitCast(opts.scale),
        @bitCast(style.tab_size),
        @backingInt(style.white_space),
        @backingInt(style.direction),
        opts.max_lines,
        @intFromBool(opts.ellipsis),
        @intCast(spans.len),
    };
    var h = std.hash.Wyhash.hash(0x7e47, std.mem.asBytes(&base));
    for (style.features.slice()) |f| h = std.hash.Wyhash.hash(h, std.mem.asBytes(&[_]u32{ std.mem.readInt(u32, &f.tag, .big), f.value }));
    for (spans) |raw_sp| {
        const sp = normalizeSpan(raw_sp);
        h = std.hash.Wyhash.hash(h, sp.text);
        if (sp.font == null and sp.size == null and sp.line_height == null and sp.letter_spacing == null and sp.color == null and sp.room[0] == 0 and sp.room[1] == 0) continue;
        const c = sp.color orelse Color{ .r = -1, .g = -1, .b = -1, .a = -1 };
        const own = styleWords(sp.font orelse style.font, sp.size orelse style.size, sp.line_height orelse style.line_height, sp.letter_spacing orelse style.letter_spacing) ++
            [_]u32{ @bitCast(c.r), @bitCast(c.g), @bitCast(c.b), @bitCast(c.a), @bitCast(sp.room[0]), @bitCast(sp.room[1]) };
        h = std.hash.Wyhash.hash(h, std.mem.asBytes(&own));
    }
    return h;
}

fn styleWords(font: Fonts.FontId, size: f32, line_height: Layout.LineHeight, letter_spacing: f32) [5]u32 {
    const kind: u32, const lh: f32 = switch (line_height) {
        .normal => .{ 0, 0 },
        .px => |v| .{ 1, v },
        .factor => |v| .{ 2, v },
    };
    return .{ @backingInt(font), @bitCast(size), kind, @bitCast(lh), @bitCast(letter_spacing) };
}

fn windowBit(self: *Cache, gpa: std.mem.Allocator, id: u64) error{OutOfMemory}!u64 {
    if (std.mem.indexOfScalar(u64, &self.window_ids, id)) |i| return @as(u64, 1) << @intCast(i);
    if (std.mem.indexOfScalar(u64, self.sharing.items, id) != null) return shared_bit;
    if (std.mem.indexOfScalar(u64, &self.window_ids, 0)) |i| {
        self.window_ids[i] = id;
        return @as(u64, 1) << @intCast(i);
    }
    try self.sharing.append(gpa, id);
    return shared_bit;
}

fn unpin(self: *Cache, bit: u64) void {
    const since = self.window_frames[@ctz(bit)];
    var it = self.lru_head;
    while (it) |e| : (it = e.next) {
        if (e.used < since) break;
        e.windows &= ~bit;
    }
}

/// Window `id` (not 0) starts laying out: the layouts it used last frame are its no more,
/// until it uses them again.
pub fn beginWindow(self: *Cache, gpa: std.mem.Allocator, id: u64) error{OutOfMemory}!void {
    self.window_bit = try self.windowBit(gpa, id);
    // Windows that share a bit keep all they used.
    if (self.window_bit == shared_bit) return;
    self.unpin(self.window_bit);
    self.window_frames[@ctz(self.window_bit)] = self.frame;
}

/// Forgets window `id`, closed.
pub fn forget(self: *Cache, id: u64) void {
    if (std.mem.indexOfScalar(u64, &self.window_ids, id)) |i| {
        self.window_ids[i] = 0;
        const bit = @as(u64, 1) << @intCast(i);
        self.unpin(bit);
        if (self.window_bit == bit) self.window_bit = 0;
    } else if (std.mem.indexOfScalar(u64, self.sharing.items, id)) |i| {
        _ = self.sharing.swapRemove(i);
        if (self.sharing.items.len == 0) self.unpin(shared_bit);
    }
}

/// Evicts the least recently used layouts above `max_entries`, but none used this frame or
/// that a window still shows.
fn trim(self: *Cache, gpa: std.mem.Allocator) void {
    var over = self.entries.count() -| self.max_entries;
    var at = self.lru_tail;
    while (over > 0) {
        const e = at orelse break;
        at = e.prev;
        if (e.used >= self.frame) break;
        if (e.windows != 0) continue;
        self.evictEntry(gpa, e);
        over -= 1;
    }
}

/// Drops the least recently used layouts not used this frame or the last beyond
/// `idle_entries`, and trims excess entries above `max_entries`. Layouts any window used in
/// its last frame stay, however long ago it drew.
pub fn endFrame(self: *Cache, gpa: std.mem.Allocator) void {
    // The idle ones are at the tail, least recently used first; one a window still shows is
    // skipped, not evicted.
    var idle: usize = 0;
    var at = self.lru_tail;
    while (at) |e| : (at = e.prev) {
        if (e.used + 1 >= self.frame) break;
        if (e.windows == 0) idle += 1;
    }
    at = self.lru_tail;
    while (idle > self.idle_entries) {
        const e = at orelse break;
        at = e.prev;
        if (e.windows != 0) continue;
        self.evictEntry(gpa, e);
        idle -= 1;
    }
    self.trim(gpa);
    self.frame += 1;
}

test "a window not drawn keeps the layouts it last drew with" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var cache: Cache = .{ .idle_entries = 0 };
    defer cache.deinit(gpa);
    // Window 1 draws "idle" once; window 2 then draws "busy", and once "other", frame after
    // frame.
    try cache.beginWindow(gpa, 1);
    _ = try cache.get(gpa, &fonts, "idle", .{ .font = font }, .{});
    cache.endFrame(gpa);
    for (0..4) |i| {
        try cache.beginWindow(gpa, 2);
        _ = try cache.get(gpa, &fonts, "busy", .{ .font = font }, .{});
        if (i == 0) _ = try cache.get(gpa, &fonts, "other", .{ .font = font }, .{});
        cache.endFrame(gpa);
    }
    // "other" went; "idle" stays while window 1 shows it.
    try std.testing.expectEqual(@as(u32, 2), cache.entries.count());
    cache.forget(1);
    try cache.beginWindow(gpa, 2);
    _ = try cache.get(gpa, &fonts, "busy", .{ .font = font }, .{});
    cache.endFrame(gpa);
    try std.testing.expectEqual(@as(u32, 1), cache.entries.count());
}

test "a full cache evicts nothing another window shows, however many windows came before" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var cache: Cache = .{ .idle_entries = 0, .max_entries = 1 };
    defer cache.deinit(gpa);
    try cache.beginWindow(gpa, 1);
    const shown = try cache.get(gpa, &fonts, "idle", .{ .font = font }, .{});
    cache.endFrame(gpa);
    // Window 65 would share window 1's bit if ids were taken as bits.
    try cache.beginWindow(gpa, 65);
    for ([_][]const u8{ "a", "b", "c" }) |t| _ = try cache.get(gpa, &fonts, t, .{ .font = font }, .{});
    cache.endFrame(gpa);
    try std.testing.expectEqualStrings("idle", shown.text.items);
    try std.testing.expectEqual(shown, try cache.get(gpa, &fonts, "idle", .{ .font = font }, .{}));

    // More windows than there are bits: the ones that share keep theirs until all close.
    for (100..100 + own_bits) |id| {
        try cache.beginWindow(gpa, id);
        _ = try cache.get(gpa, &fonts, "many", .{ .font = font }, .{});
        cache.endFrame(gpa);
    }
    try std.testing.expectEqual(@as(usize, 2), cache.sharing.items.len);
    for (100..100 + own_bits) |id| cache.forget(id);
    try std.testing.expectEqual(@as(usize, 0), cache.sharing.items.len);
}

test "layouts survive one unused frame and then go" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var cache: Cache = .{ .idle_entries = 0 };
    defer cache.deinit(gpa);
    const a = try cache.get(gpa, &fonts, "hello", .{ .font = font }, .{});
    try std.testing.expectEqual(a, try cache.get(gpa, &fonts, "hello", .{ .font = font }, .{}));
    cache.endFrame(gpa);
    cache.endFrame(gpa);
    try std.testing.expectEqual(@as(u32, 1), cache.entries.count());
    cache.endFrame(gpa);
    try std.testing.expectEqual(@as(u32, 0), cache.entries.count());
}

test "idle layouts are kept up to a budget, the least recently used going first" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var cache: Cache = .{ .idle_entries = 2 };
    defer cache.deinit(gpa);
    const one = try cache.get(gpa, &fonts, "one", .{ .font = font }, .{});
    cache.endFrame(gpa);
    _ = try cache.get(gpa, &fonts, "two", .{ .font = font }, .{});
    cache.endFrame(gpa);
    _ = try cache.get(gpa, &fonts, "three", .{ .font = font }, .{});
    for (0..10) |_| cache.endFrame(gpa);
    // Long unused, two stay: "one", the oldest, went.
    try std.testing.expectEqual(@as(u32, 2), cache.entries.count());
    _ = try cache.get(gpa, &fonts, "two", .{ .font = font }, .{});
    try std.testing.expectEqual(@as(u32, 2), cache.entries.count());
    _ = one;
}

test "different texts, styles, or options never collide and key equality is enforced" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var cache: Cache = .{};
    defer cache.deinit(gpa);

    const a = try cache.get(gpa, &fonts, "hello world", .{ .font = font, .white_space = .normal }, .{});
    const b = try cache.get(gpa, &fonts, "hello  world", .{ .font = font, .white_space = .normal }, .{});
    try std.testing.expect(a != b);

    // Even if two entries shared the exact same 64-bit hash, LookupContext.eql rejects mismatches.
    const head = cache.lru_head.?;
    const fake_match: LookupKey = .{
        .hash = head.hash,
        .style = head.style,
        .opts = head.opts,
        .spans = &.{.{ .text = "different text" }},
    };
    try std.testing.expect(!(LookupContext{}).eql(fake_match, head));

    // Span-level overrides produce distinct entries vs concatenated single span.
    const s1 = try cache.getSpans(gpa, &fonts, &.{ .{ .text = "ab" }, .{ .text = "cd", .color = .white } }, .{ .font = font }, .{});
    const s2 = try cache.getSpans(gpa, &fonts, &.{ .{ .text = "ab" }, .{ .text = "cd", .color = .black } }, .{ .font = font }, .{});
    try std.testing.expect(s1 != s2);
    try std.testing.expectEqual(s1, try cache.getSpans(gpa, &fonts, &.{ .{ .text = "ab" }, .{ .text = "cd", .color = .white } }, .{ .font = font }, .{}));
}

test "cache enforces max_entries via LRU eviction without evicting active-frame entries" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var cache: Cache = .{ .max_entries = 2 };
    defer cache.deinit(gpa);

    _ = try cache.get(gpa, &fonts, "one", .{ .font = font }, .{});
    _ = try cache.get(gpa, &fonts, "two", .{ .font = font }, .{});
    cache.endFrame(gpa);

    // Touch "one" so "two" becomes the LRU tail, then add "three" -> evicts "two".
    const one = try cache.get(gpa, &fonts, "one", .{ .font = font }, .{});
    const three = try cache.get(gpa, &fonts, "three", .{ .font = font }, .{});
    try std.testing.expect(one != three);
    try std.testing.expectEqual(@as(u32, 2), cache.entries.count());

    // Adding another entry within the same active frame must not evict "one" or "three" (both used == frame).
    const four = try cache.get(gpa, &fonts, "four", .{ .font = font }, .{});
    try std.testing.expectEqual(@as(u32, 3), cache.entries.count());
    try std.testing.expectEqualStrings("one", one.text.items);
    try std.testing.expectEqualStrings("four", four.text.items);

    cache.endFrame(gpa);
    // All 3 remain live immediately after Frame 1 because `Frame` holds their pointers until Frame 2.
    try std.testing.expectEqual(@as(u32, 3), cache.entries.count());

    // In Frame 2, touching "one" and calling endFrame trims down to `max_entries` (evicting "three").
    _ = try cache.get(gpa, &fonts, "one", .{ .font = font }, .{});
    cache.endFrame(gpa);
    try std.testing.expectEqual(@as(u32, 2), cache.entries.count());
}

test "text that cannot wrap keeps one layout at any width; wrapping text does not" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var cache: Cache = .{};
    defer cache.deinit(gpa);
    const nowrap: Layout.Style = .{ .font = font, .white_space = .nowrap };
    const a = try cache.get(gpa, &fonts, "one two three", nowrap, .{ .width = 40 });
    try std.testing.expectEqual(a, try cache.get(gpa, &fonts, "one two three", nowrap, .{ .width = 90 }));
    try std.testing.expectEqual(@as(usize, 1), a.lines.items.len);
    // An ellipsis depends on the width.
    const cut = try cache.get(gpa, &fonts, "one two three", nowrap, .{ .width = 40, .ellipsis = true });
    try std.testing.expect(cut != try cache.get(gpa, &fonts, "one two three", nowrap, .{ .width = 90, .ellipsis = true }));
    const wrap: Layout.Style = .{ .font = font };
    const w = try cache.get(gpa, &fonts, "one two three", wrap, .{ .width = 40 });
    try std.testing.expect(w != try cache.get(gpa, &fonts, "one two three", wrap, .{ .width = 90 }));
}

test "a text keeps the direction it is given" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var cache: Cache = .{};
    defer cache.deinit(gpa);
    const ltr = try cache.get(gpa, &fonts, "ab.", .{ .font = font, .size = 16 }, .{});
    const rtl = try cache.get(gpa, &fonts, "ab.", .{ .font = font, .size = 16, .direction = .rtl }, .{});
    // The full stop ends the line: on its right, or on its left.
    try std.testing.expect(stopAt(ltr) > 0);
    try std.testing.expectEqual(@as(f32, 0), stopAt(rtl));
}

fn stopAt(layout: *const Layout) f32 {
    for (layout.glyphs.items) |g| if (g.cluster == 2) return g.x;
    unreachable;
}
