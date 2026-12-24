//! Work off the UI thread: started, followed, cancelled.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

// [job]
/// Runs on a worker. What it holds is handed back to the view when it is done.
const Count = struct {
    to: u32,
    primes: u32 = 0,

    pub fn run(self: *Count, _: std.Io, progress: zui.Progress) void {
        for (2..self.to) |n| {
            if (n % 1024 == 0) {
                if (progress.cancelled()) return;
                progress.report(@as(f32, @floatFromInt(n)) / @as(f32, @floatFromInt(self.to)));
            }
            var d: usize = 2;
            while (d * d <= n) : (d += 1) if (n % d == 0) break;
            if (d * d > n) self.primes += 1;
        }
    }
};
// [/job]

pub const Primes = struct {
    // [view]
    counting: zui.Job = .{},
    found: ?u32 = null,

    fn start(self: *Primes, cx: *zui.EventCx) !void {
        self.found = null;
        try self.counting.start(cx, self, Count{ .to = 3_000_000 }, counted);
    }

    fn counted(self: *Primes, cx: *zui.EventCx, job: *Count) void {
        self.found = job.primes;
        cx.notify();
    }

    fn stop(self: *Primes, cx: *zui.EventCx) void {
        self.counting.cancel(cx);
        cx.notify();
    }

    pub fn render(self: *Primes, cx: *zui.RenderCx) *zui.Element {
        const busy = self.counting.running(cx);
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16), .align_items = .start } }).children(.{
            kit.button(cx, .{ .text = if (busy) "Stop" else "Count primes", .on_click = if (busy) .on0(cx, self, stop) else .on0(cx, self, start) }),
            if (busy) kit.progress(cx, .{ .value = self.counting.progress(cx), .label = "Counting" }) else null,
            if (self.found) |n| ui.fmt(cx, "Found {d} primes.", .{n}) else null,
        });
    }
    // [/view]
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Primes, .{}), .{ .title = "Jobs", .size = .{ 360, 160 } });
}

test "the job lands in the view" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Primes, .{});
    var h: zui.app.Headless = .init(app, view, .{ 360, 160 });
    defer h.deinit();
    try h.settle();
    try h.clickOn(.button, "Count primes");
    try h.finishTasks();
    try std.testing.expectEqual(216_816, view.get(app).?.found.?);
}
