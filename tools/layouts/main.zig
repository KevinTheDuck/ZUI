//! Lays out random boxes with ZUI and with a browser, and shows where the two differ:
//!
//!     zig build layouts -- [--count 600] [--seed 1] [--show 6] [--browser chromium]
//!
//! Each difference shown is cut down to the smallest layout that still has it.
//!
//! What ZUI does not do as Chromium does, of which only the first is common enough to be left
//! out unless `--all 1` asks for it:
//!
//! - A grid sizes its columns once: an item whose width comes from its height by its aspect
//!   ratio does not widen them after the rows are sized.
//! - `align-content` and `justify-self` do nothing in a block.
//! - A negative margin takes from the widest an inline block's line can be.
//! - `stretch` is `normal`: it leaves an item with an aspect ratio its own.
//! - A row that wraps, sized by its content, is as wide as its items' `flex-basis`, where
//!   Chromium takes their content when that is wider.
//! - In a column that wraps, items with an aspect ratio, percentage widths and margins of their
//!   own may come out another size, and its lines with them. So may a row in one that wraps
//!   too: its items break into lines where Chromium keeps them on one.
//!
//! The last two are rare: of 1,800 layouts, about 15 differ, by these and negative margins.

const std = @import("std");
const zui = @import("zui");
const Box = @import("Box.zig");
const random = @import("random.zig");

const view = [2]f32{ 400, 300 };
/// What rounding to a 64th of a pixel, as Chromium does, adds up to.
const slack = 0.6;

const Run = struct {
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    io: std.Io,
    browser: []const u8 = "chromium",
    dir: []const u8 = ".zig-cache/layouts",

    /// Whether each of `boxes` comes out the same, with both sides' places for `places`.
    fn compare(r: *Run, boxes: []const Box, places: ?*[2][]const []const u8) ![]bool {
        const ours = try r.zuiPlaces(boxes);
        const theirs = try r.browserPlaces(boxes);
        if (ours.len != theirs.len) return error.BrowserFailed;
        const same = try r.arena.alloc(bool, boxes.len);
        for (same, ours, theirs) |*s, a, b| s.* = alike(a, b);
        if (places) |p| p.* = .{ ours, theirs };
        return same;
    }

    fn zuiPlaces(r: *Run, boxes: []const Box) ![]const []const u8 {
        const app: *zui.App = try .create(r.gpa, .{});
        defer app.destroy();
        var h: zui.app.Headless = .init(app, try app.view(Page, .{ .boxes = boxes }), .{ 1000, 800 });
        defer h.deinit();
        try h.settle();
        const out = try r.arena.alloc([]const u8, boxes.len);
        var it = (try app.rootOf(h.window.root)).?.iterator();
        for (out) |*o| {
            var w: std.Io.Writer.Allocating = .init(r.arena);
            var kids = it.next().?.iterator();
            try writePlaces(kids.next().?, &w.writer);
            o.* = w.written();
        }
        return out;
    }

    fn browserPlaces(r: *Run, boxes: []const Box) ![]const []const u8 {
        var w: std.Io.Writer.Allocating = .init(r.arena);
        try w.writer.writeAll("<!doctype html><style>*{box-sizing:border-box;margin:0}div{border:0 solid}section{position:absolute;left:0;top:0;width:400px;height:300px;font-size:0;line-height:0}</style><body>");
        for (boxes) |b| {
            try w.writer.writeAll("<section>");
            try b.writeHtml(&w.writer);
            try w.writer.writeAll("</section>\n");
        }
        try w.writer.writeAll("<script>const o=[];for(const s of document.querySelectorAll('section'))o.push([...s.querySelectorAll('div')].map(d=>{const r=d.getBoundingClientRect();return[r.x,r.y,r.width,r.height].map(v=>v.toFixed(2)).join(' ')}).join(', '));document.body.innerHTML='<pre>'+o.join('\\n')+'</pre>'</script>");
        const cwd = std.Io.Dir.cwd();
        try cwd.createDirPath(r.io, r.dir);
        const page = try std.fs.path.join(r.arena, &.{ try cwd.realPathFileAlloc(r.io, r.dir, r.arena), "page.html" });
        try cwd.writeFile(r.io, .{ .sub_path = page, .data = w.written() });
        const got = try std.process.run(r.arena, r.io, .{ .argv = &.{
            r.browser,                                                                                      "--headless", "--disable-gpu",                                        "--window-size=1000,800",
            try std.fmt.allocPrint(r.arena, "--user-data-dir={s}/profile", .{std.fs.path.dirname(page).?}), "--dump-dom", try std.fmt.allocPrint(r.arena, "file://{s}", .{page}),
        } });
        const start = (std.mem.indexOf(u8, got.stdout, "<pre>") orelse return error.BrowserFailed) + 5;
        const end = std.mem.indexOfPos(u8, got.stdout, start, "</pre>") orelse return error.BrowserFailed;
        var list: std.ArrayList([]const u8) = .empty;
        var lines = std.mem.splitScalar(u8, got.stdout[start..end], '\n');
        while (lines.next()) |l| try list.append(r.arena, l);
        return list.items;
    }

    /// `boxes`, each as simple as it gets while the two sides still differ on it. All step
    /// together, for one page a step.
    fn reduce(r: *Run, boxes: []Box) !void {
        const done = try r.arena.alloc(bool, boxes.len);
        @memset(done, false);
        for (0..200) |_| {
            var tries: std.ArrayList(Box) = .empty;
            const ends = try r.arena.alloc(usize, boxes.len);
            for (boxes, done, ends) |b, d, *e| {
                if (!d) try b.simpler(r.arena, &tries);
                e.* = tries.items.len;
            }
            if (tries.items.len == 0) return;
            const same = try r.compare(tries.items, null);
            var at: usize = 0;
            for (boxes, done, ends) |*b, *d, end| {
                defer at = end;
                if (d.*) continue;
                var best: ?Box = null;
                for (tries.items[at..end], same[at..end]) |t, s| {
                    if (!s and (best == null or t.weight() < best.?.weight())) best = t;
                }
                if (best) |t| b.* = t else d.* = true;
            }
        }
    }
};

const Page = struct {
    boxes: []const Box,

    pub fn render(self: *Page, cx: *zui.RenderCx) *zui.Element {
        const root = zui.ui.div(cx, .{});
        for (self.boxes) |b| root.add(zui.ui.div(cx, .{ .style = .{
            .position = .absolute,
            .inset = .{ .left = .px(0), .top = .px(0) },
            .width = .px(view[0]),
            .height = .px(view[1]),
            .font_size = .px(0),
            .line_height = .{ .len = .px(0) },
        } }).child(b.element(cx)));
        return root;
    }
};

fn writePlaces(e: *const zui.Element, w: *std.Io.Writer) !void {
    try w.print("{d:.2} {d:.2} {d:.2} {d:.2}", .{ e.bounds.x, e.bounds.y, e.bounds.w, e.bounds.h });
    var it = e.iterator();
    while (it.next()) |c| {
        try w.writeAll(", ");
        try writePlaces(c, w);
    }
}

fn alike(a: []const u8, b: []const u8) bool {
    var x = std.mem.tokenizeAny(u8, a, ", ");
    var y = std.mem.tokenizeAny(u8, b, ", ");
    while (x.next()) |p| {
        const q = y.next() orelse return false;
        const d = (std.fmt.parseFloat(f32, p) catch return false) - (std.fmt.parseFloat(f32, q) catch return false);
        if (!(@abs(d) <= slack)) return false;
    }
    return y.next() == null;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    var r: Run = .{ .gpa = init.gpa, .arena = arena, .io = init.io };
    var count: usize = 600;
    var seed: u64 = 1;
    var show: usize = 6;
    var all = false;
    const args = try init.minimal.args.toSlice(arena);
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 2) {
        const v = args[i + 1];
        if (std.mem.eql(u8, args[i], "--count")) {
            count = try std.fmt.parseInt(usize, v, 10);
        } else if (std.mem.eql(u8, args[i], "--seed")) {
            seed = try std.fmt.parseInt(u64, v, 10);
        } else if (std.mem.eql(u8, args[i], "--show")) {
            show = try std.fmt.parseInt(usize, v, 10);
        } else if (std.mem.eql(u8, args[i], "--all")) {
            all = !std.mem.eql(u8, v, "0");
        } else if (std.mem.eql(u8, args[i], "--browser")) {
            r.browser = v;
        } else return error.UnknownArgument;
    }

    const kinds = std.enums.values(random.Kind);
    const boxes = try arena.alloc(Box, count);
    for (boxes, 0..) |*b, n| b.* = try random.box(arena, kinds[n % kinds.len], seed * 1_000_003 + n, all);
    const same = try r.compare(boxes, null);

    var buf: [4096]u8 = undefined;
    var file = std.Io.File.stdout().writer(r.io, &buf);
    const out = &file.interface;
    var different: std.ArrayList(Box) = .empty;
    var by_kind: std.enums.EnumArray(random.Kind, usize) = .initFill(0);
    for (boxes, same, 0..) |b, s, n| if (!s) {
        by_kind.getPtr(kinds[n % kinds.len]).* += 1;
        try different.append(arena, b);
    };
    try out.print("{d} of {d} layouts differ:", .{ different.items.len, count });
    for (kinds) |k| try out.print(" {s} {d}", .{ @tagName(k), by_kind.get(k) });
    try out.writeAll("\n");
    std.sort.block(Box, different.items, {}, struct {
        fn lt(_: void, a: Box, b: Box) bool {
            return a.weight() < b.weight();
        }
    }.lt);
    const shown = different.items[0..@min(show, different.items.len)];
    try r.reduce(shown);
    var places: [2][]const []const u8 = undefined;
    if (shown.len > 0) _ = try r.compare(shown, &places);
    for (shown, 0..) |b, n| {
        try out.writeAll("\n");
        try b.writeHtml(out);
        try out.print("\n  zui     {s}\n  browser {s}\n", .{ places[0][n], places[1][n] });
    }
    try out.flush();
    if (different.items.len > 0) std.process.exit(1);
}
