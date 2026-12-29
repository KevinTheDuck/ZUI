//! Preferences kept in the app's folder.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

// [file]
const Preferences = struct {
    size: f32 = 16,
    wrap: bool = true,

    const file = "preferences.json";

    /// The defaults if nothing was saved, or if the file cannot be read.
    fn load(app: *zui.App, io: std.Io) !Preferences {
        const gpa = app.gpa;
        const folder = try app.dataDir(gpa) orelse return .{};
        defer gpa.free(folder);
        const path = try std.fs.path.join(gpa, &.{ folder, file });
        defer gpa.free(path);
        const text = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 << 10)) catch return .{};
        defer gpa.free(text);
        const parsed = std.json.parseFromSlice(Preferences, gpa, text, .{ .ignore_unknown_fields = true }) catch return .{};
        defer parsed.deinit();
        return parsed.value;
    }

    fn save(self: Preferences, app: *zui.App, io: std.Io) !void {
        const gpa = app.gpa;
        const folder = try app.dataDir(gpa) orelse return error.NoDataFolder;
        defer gpa.free(folder);
        const path = try std.fs.path.join(gpa, &.{ folder, file });
        defer gpa.free(path);
        const text = try std.json.Stringify.valueAlloc(gpa, self, .{ .whitespace = .indent_2 });
        defer gpa.free(text);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text });
    }
};
// [/file]

// [view]
pub const Reader = struct {
    io: std.Io,
    preferences: Preferences = .{},

    pub fn mounted(self: *Reader, cx: *zui.EventCx) !void {
        self.preferences = try .load(cx.app, self.io);
    }

    fn changed(self: *Reader, cx: *zui.EventCx) !void {
        try self.preferences.save(cx.app, self.io);
    }

    pub fn render(self: *Reader, cx: *zui.RenderCx) *zui.Element {
        const p = &self.preferences;
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16) } }).children(.{
            ui.row(cx, .{ .style = .{ .gap = .px(16), .align_items = .center } }).children(.{
                "Text size",
                kit.slider(cx, .{ .label = "Text size", .bind = &p.size, .min = 12, .max = 28, .step = 1, .on_change = .on0(cx, self, changed), .style = .{ .flex_grow = 1 } }),
            }),
            kit.checkbox(cx, .{ .text = "Wrap lines", .bind = &p.wrap, .on_change = .on0(cx, self, changed) }),
            ui.text(cx, .{ .style = .{ .font_size = .px(p.size), .white_space = if (p.wrap) .normal else .nowrap, .overflow = .hidden } }, "The settings above are still here the next time this example runs."),
        });
    }
};
// [/view]

// [main]
pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io, .id = "com.example.reader" });
    defer app.destroy();
    try app.run(try app.view(Reader, .{ .io = init.io }), .{ .title = "Reader", .size = .{ 480, 200 }, .remember = "main" });
}
// [/main]

test "it starts with the defaults where the app has no folder" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Reader, .{ .io = std.testing.io });
    var h: zui.app.Headless = .init(app, view, .{ 480, 200 });
    defer h.deinit();
    try h.settle();
    try std.testing.expectEqual(16, view.get(app).?.preferences.size);
}
