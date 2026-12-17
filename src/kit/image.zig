//! Images and avatars. An image holds its box's place while it loads, fades in when it
//! lands, and stays a muted box if it cannot load (`cx.image(src).state` tells the app, to
//! show something else). An avatar is a round picture of someone,
//! or their initials on a color their name picks when there is no picture.
//!
//!   kit.image(cx, .{ .src = .{ .path = "covers/zig.jpg" }, .alt = "Course cover", .ratio = 16.0 / 9.0 })
//!   kit.avatar(cx, .{ .name = "Ada Lovelace", .src = .{ .path = "ada.png" } })

const std = @import("std");
const style = @import("style");
const element = @import("element");
const image_mod = @import("image");
const App = @import("app").App;
const kit = @import("root.zig");
const state = @import("state.zig");

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;

pub const Options = struct {
    src: image_mod.Source,
    /// What it shows, for screen readers; without one it is decoration, which they skip.
    /// Copied.
    alt: ?[]const u8 = null,
    fit: style.ObjectFit = .cover,
    /// Width over height, which the box keeps before the image loads and after; without
    /// one it takes the image's.
    ratio: ?f32 = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// Whether it was still loading when its box first showed: then it fades in as it lands.
const Seen = struct { waited: ?bool = null };

pub fn image(cx: *RenderCx, opts: Options) *Element {
    return build(cx, opts, cx.state(Seen, opts.key));
}

fn build(cx: *RenderCx, opts: Options, seen: *Seen) *Element {
    const l = kit.look(cx);
    const entry = cx.image(opts.src);
    if (seen.waited == null) seen.waited = entry.state == .loading;
    const shown: *const style.Style = switch (entry.state) {
        .loading => &l.image_loading,
        .failed => &l.image_failed,
        .ready => if (seen.waited.?) &l.image_landed else &l.image_ready,
    };
    var own = opts.style orelse style.Style{};
    own.object_fit = opts.fit;
    const e = ui.image(cx, .{
        .key = opts.key,
        .class = state.classes(cx, &.{ &l.image, shown }, opts.class),
        .style = own,
        .a11y = if (opts.alt) |a| .{ .label = ui.fmt(cx, "{s}", .{a}) } else null,
    }, entry);
    if (e.kind == .image) if (opts.ratio) |r| {
        e.data.image.ratio = r;
    };
    return e;
}

pub const AvatarSize = enum { sm, md, lg, xl };

pub const AvatarOptions = struct {
    /// Whose it is: their initials stand in for a picture, and name it for screen readers.
    /// Copied.
    name: []const u8,
    src: ?image_mod.Source = null,
    size: AvatarSize = .md,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

pub fn avatar(cx: *RenderCx, opts: AvatarOptions) *Element {
    const l = kit.look(cx);
    const size: *const style.Style = switch (opts.size) {
        .sm => &l.avatar_sizes.sm,
        .md => &l.avatar_sizes.md,
        .lg => &l.avatar_sizes.lg,
        .xl => &l.avatar_sizes.xl,
    };
    const name = ui.fmt(cx, "{s}", .{opts.name});
    const box = ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, &.{ &l.avatar, size }, opts.class),
        .style = opts.style,
        .a11y = .{ .role = .image, .label = name },
    });
    const seen = cx.state(Seen, opts.key);
    const picture: ?*const image_mod.Entry = if (opts.src) |s| cx.image(s) else null;
    const ready = picture != null and picture.?.state == .ready;
    if (picture != null and seen.waited == null) seen.waited = picture.?.state == .loading;
    // Initials until a picture shows, and under it as it fades in.
    if (!ready or seen.waited == true) {
        var buf: [8]u8 = undefined;
        const tint = &l.avatar_tints[std.hash.Wyhash.hash(0, opts.name) % l.avatar_tints.len];
        box.add(ui.div(cx, .{ .class = &.{ &l.avatar_initials, tint } }).child(ui.fmt(cx, "{s}", .{initials(opts.name, &buf)})));
    }
    if (picture != null and picture.?.state != .failed) box.add(build(cx, .{ .src = opts.src.?, .class = &.{&l.avatar_image} }, seen));
    return box;
}

/// The first letters of the first and last words, as capitals: "Ada King Lovelace" is "AL".
pub fn initials(name: []const u8, buf: *[8]u8) []const u8 {
    var words = std.mem.tokenizeAny(u8, name, " \t-_.");
    const first = words.next() orelse return "";
    var last: ?[]const u8 = null;
    while (words.next()) |w| last = w;
    var n: usize = 0;
    for ([_]?[]const u8{ first, last }) |w| if (w) |word| {
        const len = std.unicode.utf8ByteSequenceLength(word[0]) catch 1;
        if (len > word.len or n + len > buf.len) continue;
        @memcpy(buf[n..][0..len], word[0..len]);
        if (len == 1) buf[n] = std.ascii.toUpper(buf[n]);
        n += len;
    };
    return buf[0..n];
}

test "initials are the first and last words' first letters" {
    var buf: [8]u8 = undefined;
    try std.testing.expectEqualStrings("AL", initials("Ada King Lovelace", &buf));
    try std.testing.expectEqualStrings("G", initials("  grace ", &buf));
    try std.testing.expectEqualStrings("ÉZ", initials("Émile Zola", &buf));
    try std.testing.expectEqualStrings("", initials("", &buf));
}
