//! Text, files and a setting that is kept: an app for `steps.zig` and `drive.mjs`. It says what it
//! has on the console, a line for each change.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const Typed = struct {
    name: zui.TextField = .{},
    notes: zui.TextField = .{},
    pin: zui.TextField = .{},

    fn say(comptime fmt: []const u8, args: anytype) void {
        var buf: [4096]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
        std.Io.File.stdout().writeStreamingAll(io orelse return, line) catch {};
    }

    fn changed(_: *Typed, e: *zui.ChangeEvent, what: []const u8) void {
        say("{s}: {f}", .{ what, std.json.fmt(e.text, .{}) });
    }

    fn open(self: *Typed, cx: *zui.EventCx) !void {
        try cx.chooseFiles(self, .{ .filters = &.{.{ .name = "Text", .extensions = "txt;md" }}, .many = true }, opened);
    }

    fn opened(_: *Typed, cx: *zui.EventCx, paths: []const []const u8) void {
        if (paths.len == 0) say("opened nothing", .{});
        for (paths) |p| tell(cx, "opened", p);
    }

    fn dropped(_: *Typed, cx: *zui.EventCx, drop: *const zui.Drop(zui.Files)) void {
        for (drop.item.paths) |p| tell(cx, "dropped", p);
    }

    fn tell(cx: *zui.EventCx, what: []const u8, path: []const u8) void {
        const gpa = cx.app.gpa;
        const data = std.Io.Dir.cwd().readFileAlloc(io orelse return, path, gpa, .limited(1 << 20)) catch |err| return say("{s} {t}", .{ what, err });
        defer gpa.free(data);
        say("{s} {s}: {f}", .{ what, std.fs.path.basename(path), std.json.fmt(data, .{}) });
    }

    fn save(self: *Typed, cx: *zui.EventCx) !void {
        try cx.chooseFiles(self, .{ .kind = .save, .default = "folder/notes.txt" }, saved);
    }

    fn saved(self: *Typed, _: *zui.EventCx, paths: []const []const u8) void {
        std.Io.Dir.cwd().writeFile(io orelse return, .{ .sub_path = paths[0], .data = self.notes.text() }) catch |err| say("save: {t}", .{err});
    }

    /// Counts how often it was pressed, on every visit.
    fn count(_: *Typed, cx: *zui.EventCx) !void {
        const gpa = cx.app.gpa;
        const dir = try cx.app.dataDir(gpa) orelse return;
        defer gpa.free(dir);
        const path = try std.mem.concat(gpa, u8, &.{ dir, "count.txt" });
        defer gpa.free(path);
        const cwd = std.Io.Dir.cwd();
        var buf: [20]u8 = undefined;
        const before = cwd.readFile(io orelse return, path, &buf) catch "0";
        const now = try std.fmt.parseInt(u32, before, 10) + 1;
        try cwd.writeFile(io.?, .{ .sub_path = path, .data = try std.fmt.bufPrint(&buf, "{d}", .{now}) });
        say("count {d}", .{now});
    }

    /// Does what apps do with files.
    fn tryFiles(cx_app: *zui.App) !void {
        const gpa = cx_app.gpa;
        const i = io.?;
        const cwd = std.Io.Dir.cwd();
        try cwd.createDirPath(i, "work/deep");
        var dir = try cwd.openDir(i, "work", .{ .iterate = true });
        defer dir.close(i);
        try dir.writeFile(i, .{ .sub_path = "a", .data = "one" });
        try dir.writeFile(i, .{ .sub_path = "deep/b", .data = "two" });
        try std.testing.expectError(error.FileNotFound, dir.writeFile(i, .{ .sub_path = "none/c", .data = "" }));
        try dir.rename("a", dir, "deep/a", i);
        try std.testing.expectError(error.FileNotFound, dir.access(i, "a", .{}));
        {
            var f = try dir.openFile(i, "deep/a", .{ .mode = .read_write });
            defer f.close(i);
            try f.writePositionalAll(i, "ONCE", 2);
            try std.testing.expectEqual(6, (try f.stat(i)).size);
        }
        var walker = try dir.walk(gpa);
        defer walker.deinit();
        var names: std.ArrayList(u8) = .empty;
        defer names.deinit(gpa);
        while (try walker.next(i)) |e| try names.print(gpa, "{s} {t}, ", .{ e.path, e.kind });
        try std.testing.expectEqualStrings("deep directory, deep/b file, deep/a file, ", names.items);
        var buf: [16]u8 = undefined;
        try std.testing.expectEqualStrings("onONCE", try cwd.readFile(i, "/work/deep/../deep/a", &buf));
        try dir.deleteFile(i, "deep/a");
        try dir.deleteFile(i, "deep/b");
        try dir.deleteDir(i, "deep");

        // The browser keeps only so much.
        const home = (try cx_app.dataDir(gpa)).?;
        defer gpa.free(home);
        const large = try std.mem.concat(gpa, u8, &.{ home, "large" });
        defer gpa.free(large);
        const bytes = try gpa.alloc(u8, 16 << 20);
        defer gpa.free(bytes);
        @memset(bytes, 200);
        try std.testing.expectError(error.NoSpaceLeft, cwd.writeFile(i, .{ .sub_path = large, .data = bytes }));
        try cwd.deleteFile(i, large);

        const fam = try cx_app.fonts.addFamilyFile("Given", "given/font.ttf", 0);
        const id = try cx_app.fonts.font(fam, 700);
        try std.testing.expect(cx_app.fonts.has(id, 'A'));
    }

    pub fn render(self: *Typed, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{
            .style = .{ .height = .pct(100), .padding = .px(16), .gap = .px(12) },
            .drops = &.{.on(cx, self, dropped, .{})},
        }).children(.{
            kit.textField(cx, .{ .label = "Name", .focus = .of("name"), .on_change = .on(cx, self, changed, .{"name"}) }, &self.name),
            kit.textField(cx, .{ .label = "Notes", .multiline = true, .focus = .of("notes"), .on_change = .on(cx, self, changed, .{"notes"}) }, &self.notes),
            kit.textField(cx, .{ .label = "Pin", .secret = true, .keyboard = .digits, .focus = .of("pin"), .on_change = .on(cx, self, changed, .{"pin"}) }, &self.pin),
            ui.row(cx, .{ .style = .{ .gap = .px(8) } }).children(.{
                kit.button(cx, .{ .text = "Open", .on_click = .on0(cx, self, open) }),
                kit.button(cx, .{ .text = "Save", .on_click = .on0(cx, self, save) }),
                kit.button(cx, .{ .text = "Count", .on_click = .on0(cx, self, count) }),
            }),
            ui.text(cx, .{ .style = .{ .font_size = .px(22) } }, "日本語 한국어 中文 مرحبا नमस्ते 👍🏽 👩‍👩‍👧 ☎"),
        });
    }
};

var io: ?std.Io = null;

/// Pastes with no paste event of the browser's.
pub fn setUp(app: *zui.App) !void {
    try app.keymap.bind("f6", .of(zui.editing.Paste{}), "TextInput");
}

pub fn main(init: std.process.Init) !void {
    io = init.io;
    const app = try zui.App.create(init.gpa, .{ .io = init.io, .id = "com.example.typed" });
    defer app.destroy();
    try setUp(app);
    var buf: [64]u8 = undefined;
    if (std.Io.Dir.cwd().readFile(init.io, "given/hello.txt", &buf)) |s| Typed.say("given {s}", .{s}) else |err| Typed.say("given {t}", .{err});
    if (Typed.tryFiles(app)) Typed.say("files work", .{}) else |err| Typed.say("files: {t}", .{err});
    try app.run(try app.view(Typed, .{}), .{ .title = "Typed", .size = .{ 480, 420 } });
}
