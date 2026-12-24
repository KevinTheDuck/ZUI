//! Gives ZUI damaged and random input until the time is up, and says how to see again what
//! went wrong:
//!
//!     zig build fuzz -Doptimize=ReleaseSafe -- [--seconds 30] [--seed 1] [--only markdown]
//!
//! Each target runs in a process of its own, all at once. A run is a crash, a leak, an error
//! no input should give, or a run past its time; `--only <target> --seed <seed> --at <run>`
//! does that one alone.

const std = @import("std");
const zui = @import("zui");
const damage = @import("damage.zig");
const screen = @import("screen.zig");

const Allocator = std.mem.Allocator;
const Random = std.Random;

const targets = struct {
    pub fn markdown(gpa: Allocator, r: Random) !void {
        const s = try damaged(gpa, r, damage.markdown, &damage.markdown_pieces);
        defer gpa.free(s);
        var doc = zui.markdown.parse(gpa, s, .{}) catch |e| return if (e != error.InvalidMarkdown) e;
        doc.deinit();
    }

    pub fn svg(gpa: Allocator, r: Random) !void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const s = try damage.damaged(arena.allocator(), r, damage.svg, &damage.svg_pieces);
        _ = zui.scene.svg.parseDocument(arena.allocator(), s) catch |e| return if (e != error.InvalidSvg) e;
    }

    pub fn path(gpa: Allocator, r: Random) !void {
        const s = try damaged(gpa, r, damage.path, &damage.svg_pieces);
        defer gpa.free(s);
        var p: zui.scene.Path = .{};
        defer p.deinit(gpa);
        zui.scene.svg.parse(gpa, s, &p) catch |e| return if (e == error.OutOfMemory) e;
        var lines: zui.scene.Path.Polylines = .{};
        defer lines.deinit(gpa);
        try p.flatten(gpa, .identity, 0.2, &lines);
    }

    pub fn code(gpa: Allocator, r: Random) !void {
        const languages = [_][]const u8{ "zig", "js", "ts", "tsx", "py", "rust", "go", "c", "cpp", "java", "html", "css", "json", "bash", "sql", "yaml", "toml", "lua", "ruby", "md", "kotlin", "swift", "php", "cs" };
        const s = try damaged(gpa, r, damage.code, &damage.code_pieces);
        defer gpa.free(s);
        var out: std.ArrayList(zui.syntax.Token) = .empty;
        defer out.deinit(gpa);
        try zui.syntax.tokenize(gpa, zui.syntax.languageFor(languages[r.uintLessThan(usize, languages.len)]), s, &out);
        var end: usize = 0;
        for (out.items) |t| {
            if (t.start < end or t.end < t.start or t.end > s.len) return error.TokensOutOfOrder;
            end = t.end;
        }
    }

    pub fn image(gpa: Allocator, r: Random) !void {
        const s = try damaged(gpa, r, damage.images[r.uintLessThan(usize, damage.images.len)], &damage.image_pieces);
        defer gpa.free(s);
        // What one says it is wide and high is taken at its word: keep to what memory has.
        if (pixels(s) > 16 << 20) return;
        const im = zui.Image.decode(gpa, s) catch |e| return if (e != error.InvalidImage) e;
        im.destroy(gpa);
    }

    pub fn color(gpa: Allocator, r: Random) !void {
        const c = try damaged(gpa, r, damage.colors[r.uintLessThan(usize, damage.colors.len)], &damage.color_pieces);
        defer gpa.free(c);
        _ = zui.Color.parse(c) catch {};
        const k = try damaged(gpa, r, damage.keys[r.uintLessThan(usize, damage.keys.len)], &damage.key_pieces);
        defer gpa.free(k);
        _ = zui.input.Keystroke.parse(k) catch {};
    }

    /// Edits keep valid text, with the caret between characters, and undo back to nothing.
    pub fn field(gpa: Allocator, r: Random) !void {
        var f: zui.TextField = .{};
        defer f.deinit(gpa);
        const units = std.enums.values(zui.TextField.Unit);
        for (0..80) |_| {
            const u = units[r.uintLessThan(usize, units.len)];
            const s = damage.typed[r.uintLessThan(usize, damage.typed.len)];
            switch (r.uintLessThan(u8, 9)) {
                0...2 => try f.insert(gpa, s),
                3 => try f.delete(gpa, u, r.boolean()),
                4 => f.move(u, r.boolean(), r.boolean()),
                5 => _ = try f.undo(gpa),
                6 => _ = try f.redo(gpa),
                7 => try f.compose(gpa, s, r.uintLessThan(u32, 4)),
                else => try f.commit(gpa, s),
            }
            const v = f.text();
            const sel = f.selection();
            if (!std.unicode.utf8ValidateSlice(v)) return error.InvalidTextKept;
            if (sel[0] > sel[1] or sel[1] > v.len) return error.SelectionPastText;
            for (sel) |x| if (x < v.len and v[x] & 0xc0 == 0x80) return error.CaretInsideCharacter;
        }
        const end = try gpa.dupe(u8, f.text());
        defer gpa.free(end);
        var n: usize = 0;
        while (try f.undo(gpa)) n += 1;
        if (f.text().len > 0) return error.UndoLeftText;
        // What was undone before all of it stays undone.
        for (0..n) |_| _ = try f.redo(gpa);
        if (!std.mem.eql(u8, end, f.text())) return error.RedoLostText;
    }

    pub fn use(gpa: Allocator, r: Random) !void {
        try screen.use(gpa, r, 60);
    }

    /// Memory that runs out for a while, somewhere: an error, and nothing lost.
    pub fn memory(gpa: Allocator, r: Random) !void {
        var short: Short = .{ .child = gpa, .from = r.uintLessThan(usize, 400), .count = 1 + r.uintLessThan(usize, 3) };
        const from = [_]usize{ 100, 1_000, 10_000 };
        const a = short.allocator();
        (switch (r.uintLessThan(u8, 6)) {
            0 => markdown(a, r),
            1 => svg(a, r),
            2 => path(a, r),
            3 => image(a, r),
            4 => code(a, r),
            else => blk: {
                short.from = r.uintLessThan(usize, from[r.uintLessThan(usize, from.len)]);
                break :blk screen.use(a, r, 10);
            },
        }) catch |e| if (e != error.OutOfMemory) return e;
    }
};

const names = std.meta.declarations(targets);

fn damaged(gpa: Allocator, r: Random, good: []const u8, pieces: []const []const u8) ![]u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    return gpa.dupe(u8, try damage.damaged(arena.allocator(), r, good, pieces));
}

/// The pixels a PNG, BMP, GIF or TGA says it has.
fn pixels(s: []const u8) u64 {
    if (s.len < 30) return 0;
    const int = std.mem.readInt;
    if (s[0] == 0x89) return @as(u64, int(u32, s[16..20], .big)) *| int(u32, s[20..24], .big);
    if (s[0] == 'B') return @as(u64, @abs(int(i32, s[18..22], .little))) *| @abs(int(i32, s[22..26], .little));
    if (s[0] == 0xff) return 0;
    if (s[0] == 'G') return @as(u64, int(u16, s[6..8], .little)) * int(u16, s[8..10], .little);
    return @as(u64, int(u16, s[12..14], .little)) * int(u16, s[14..16], .little);
}

/// Has no memory for `count` requests after `from` of them.
const Short = struct {
    child: Allocator,
    from: usize,
    count: usize,
    n: std.atomic.Value(usize) = .init(0),

    fn allocator(self: *Short) Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn out(self: *Short) bool {
        const n = self.n.fetchAdd(1, .monotonic);
        return n >= self.from and n < self.from + self.count;
    }

    fn alloc(ctx: *anyopaque, len: usize, al: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Short = @ptrCast(@alignCast(ctx));
        return if (self.out()) null else self.child.rawAlloc(len, al, ra);
    }

    fn resize(ctx: *anyopaque, m: []u8, al: std.mem.Alignment, len: usize, ra: usize) bool {
        const self: *Short = @ptrCast(@alignCast(ctx));
        return self.child.rawResize(m, al, len, ra);
    }

    fn remap(ctx: *anyopaque, m: []u8, al: std.mem.Alignment, len: usize, ra: usize) ?[*]u8 {
        const self: *Short = @ptrCast(@alignCast(ctx));
        return self.child.rawRemap(m, al, len, ra);
    }

    fn free(ctx: *anyopaque, m: []u8, al: std.mem.Alignment, ra: usize) void {
        const self: *Short = @ptrCast(@alignCast(ctx));
        self.child.rawFree(m, al, ra);
    }
};

const Args = struct {
    seconds: u32 = 30,
    seed: u64 = 1,
    only: ?[]const u8 = null,
    at: ?u64 = null,
    /// Where a target's process keeps the number of its run, for when it dies.
    note: ?[]const u8 = null,
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    var a: Args = .{};
    const args = try init.minimal.args.toSlice(arena);
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 2) {
        const v = args[i + 1];
        if (std.mem.eql(u8, args[i], "--seconds")) {
            a.seconds = try std.fmt.parseInt(u32, v, 10);
        } else if (std.mem.eql(u8, args[i], "--seed")) {
            a.seed = try std.fmt.parseInt(u64, v, 10);
        } else if (std.mem.eql(u8, args[i], "--only")) {
            a.only = v;
        } else if (std.mem.eql(u8, args[i], "--at")) {
            a.at = try std.fmt.parseInt(u64, v, 10);
        } else if (std.mem.eql(u8, args[i], "--note")) {
            a.note = v;
        } else return error.UnknownArgument;
    }
    if (a.at != null or a.note != null) {
        inline for (names) |n| if (std.mem.eql(u8, n, a.only orelse "")) return if (a.at != null) one(init.io, n, a, true) else one(init.io, n, a, false);
        return error.UnknownTarget;
    }

    const dir = ".zig-cache/fuzz";
    try std.Io.Dir.cwd().createDirPath(init.io, dir);
    var watches: [names.len]Watch = undefined;
    var threads: [names.len]?std.Thread = @splat(null);
    var known = false;
    for (names, &watches, &threads) |n, *w, *t| {
        if (a.only) |o| if (!std.mem.eql(u8, n, o)) continue;
        known = true;
        w.* = .{ .gpa = init.gpa, .arena = .init(init.gpa), .io = init.io, .exe = args[0], .name = n, .args = a, .note = try std.fs.path.join(arena, &.{ dir, n }) };
        t.* = try std.Thread.spawn(.{}, Watch.run, .{w});
    }
    if (!known) return error.UnknownTarget;
    var failed = false;
    for (&threads, &watches) |t, *w| {
        (t orelse continue).join();
        defer w.arena.deinit();
        std.debug.print("{s:<9} {d:>9} runs  {s}\n", .{ w.name, w.runs, w.problem orelse "ok" });
        if (w.problem != null) {
            failed = true;
            std.debug.print("{s}\nagain: zig build fuzz -- --only {s} --seed {d} --at {d}\n\n", .{ w.output, w.name, a.seed, w.runs });
        }
    }
    if (failed) std.process.exit(1);
}

/// One target's process, watched from a thread.
const Watch = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    io: std.Io,
    exe: []const u8,
    name: []const u8,
    args: Args,
    note: []const u8,
    runs: u64 = 0,
    problem: ?[]const u8 = null,
    output: []const u8 = "",

    fn run(w: *Watch) void {
        w.watch() catch |e| {
            w.problem = @errorName(e);
        };
    }

    fn watch(w: *Watch) !void {
        const arena = w.arena.allocator();
        const got = std.process.run(arena, w.io, .{
            .argv = &.{ w.exe, "--only", w.name, "--seed", try std.fmt.allocPrint(arena, "{d}", .{w.args.seed}), "--seconds", try std.fmt.allocPrint(arena, "{d}", .{w.args.seconds}), "--note", w.note },
            .timeout = .{ .duration = .{ .raw = .fromSeconds(w.args.seconds + 60), .clock = .awake } },
        });
        const text = try std.Io.Dir.cwd().readFileAlloc(w.io, w.note, arena, .limited(64));
        if (text.len == 8) w.runs = std.mem.readInt(u64, text[0..8], .little);
        const r = got catch |e| {
            w.problem = if (e == error.Timeout) "took too long" else @errorName(e);
            return;
        };
        const ok = r.term == .exited and r.term.exited == 0;
        if (ok) return;
        w.problem = if (r.term == .exited) "failed" else "crashed";
        w.output = r.stderr[0..@min(r.stderr.len, 6000)];
    }
};

/// Runs `name` until the time is up, or its run `args.at` alone; `traced` says where what
/// leaks was allocated.
fn one(io: std.Io, comptime name: []const u8, args: Args, comptime traced: bool) !void {
    var debug: std.heap.DebugAllocator(.{ .enable_memory_limit = true, .stack_trace_frames = if (traced) 12 else 0 }) = .init;
    debug.requested_memory_limit = 1 << 30;
    const gpa = debug.allocator();
    const f = @field(targets, name);
    const note = if (args.note) |n| try std.Io.Dir.cwd().createFile(io, n, .{}) else null;
    defer if (note) |n| n.close(io);
    const start = std.Io.Clock.awake.now(io).nanoseconds;
    const end = start + @as(i96, args.seconds) * std.time.ns_per_s;
    var at = args.at orelse 0;
    while (args.at != null or std.Io.Clock.awake.now(io).nanoseconds < end) : (at += 1) {
        if (note) |n| {
            var bytes: [8]u8 = undefined;
            std.mem.writeInt(u64, &bytes, at, .little);
            try n.writePositionalAll(io, &bytes, 0);
        }
        var prng: Random.DefaultPrng = .init(std.hash.Wyhash.hash(args.seed, std.mem.asBytes(&at)));
        try f(gpa, prng.random());
        if (debug.total_requested_bytes != 0) {
            std.debug.print("{d} bytes leaked\n", .{debug.total_requested_bytes});
            _ = debug.detectLeaks();
            return error.Leaked;
        }
        if (args.at != null) return;
    }
}
