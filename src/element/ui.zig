//! Element builders: `ui.div(cx, .{ .class = &.{cls.btn} }).child(ui.text(cx, .{}, "Save"))`.
//! Elements go to the frame arena. Builders never fail: when the arena is out of memory they
//! return `none`, and the frame reports it once the tree is built.

const std = @import("std");
const style = @import("style");
const Element = @import("Element.zig");

/// What builders allocate from: the frame arena, and whether an allocation failed.
pub const Build = struct {
    arena: std.mem.Allocator,
    failed: bool = false,
};

pub const Options = struct {
    key: Element.Key = .none,
    /// Shared styles, applied in order; they must outlive the frame (they are usually consts).
    class: []const style.Style = &.{},
    /// This element's own style, copied into the frame arena.
    style: ?style.Style = null,
    selected: bool = false,
    disabled: bool = false,
};

const none_element: Element = .{ .kind = .none };
/// An element that is not there: `if (open) panel else ui.none`.
pub const none: *const Element = &none_element;

/// The `Build` of a context: a `*Build`, or anything with a `build: *Build` field.
fn buildOf(cx: anytype) *Build {
    return if (@TypeOf(cx) == *Build) cx else cx.build;
}

fn make(cx: anytype, kind: Element.Kind, opts: Options) *Element {
    const b = buildOf(cx);
    const e = b.arena.create(Element) catch {
        b.failed = true;
        return @constCast(none);
    };
    const own: ?*const style.Style = if (opts.style) |s| blk: {
        const p = b.arena.create(style.Style) catch {
            b.failed = true;
            return @constCast(none);
        };
        p.* = s;
        break :blk p;
    } else null;
    e.* = .{
        .kind = kind,
        .key = opts.key,
        .class = opts.class,
        .style = own,
        .selected = opts.selected,
        .disabled = opts.disabled,
    };
    return e;
}

/// A box: a layout container with a background, border, shadow and clip.
pub fn div(cx: anytype, opts: Options) *Element {
    return make(cx, .div, opts);
}

/// A box of text. The text must live until the frame is painted.
pub fn text(cx: anytype, opts: Options, s: []const u8) *Element {
    const e = make(cx, .text, opts);
    e.text = s;
    return e;
}

/// A box of formatted text, formatted into the frame arena.
pub fn textf(cx: anytype, opts: Options, comptime fmt: []const u8, args: anytype) *Element {
    const b = buildOf(cx);
    const s = std.fmt.allocPrint(b.arena, fmt, args) catch {
        b.failed = true;
        return @constCast(none);
    };
    return text(cx, opts, s);
}

test "builders nest, skip none and survive a full arena" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var b: Build = .{ .arena = arena.allocator() };
    const root = div(&b, .{}).child(text(&b, .{}, "a")).child(none).child(textf(&b, .{}, "{d}", .{2}));
    var it = root.iterator();
    try std.testing.expectEqualStrings("a", it.next().?.text);
    try std.testing.expectEqualStrings("2", it.next().?.text);
    try std.testing.expectEqual(null, it.next());
    try std.testing.expect(!b.failed);

    var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = 0 });
    var f: Build = .{ .arena = failing.allocator() };
    const dead = div(&f, .{}).child(div(&f, .{}));
    try std.testing.expectEqual(Element.Kind.none, dead.kind);
    try std.testing.expect(f.failed);
}
