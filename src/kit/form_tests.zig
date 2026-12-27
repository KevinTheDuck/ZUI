//! Forms in windows: fields by keyboard and pointer, and a submit that waits.

const std = @import("std");
const app_mod = @import("app");
const core = @import("core");
const element = @import("element");
const text = @import("text");
const kit = @import("root.zig");

const App = app_mod.App;
const Headless = app_mod.Headless;
const ui = element.ui;
const testing = std.testing;

const Plan = enum { free, team, company };
const Fruit = enum { apple, apricot, banana, blackberry, cherry };

fn weekdaysOnly(d: core.Date) bool {
    return d.weekday() != .saturday and d.weekday() != .sunday;
}

const Page = struct {
    form: kit.Form = .{},
    email: text.Field = .{},
    plan: ?Plan = null,
    seats: u8 = 5,
    share: f32 = 0.5,
    fruit: Fruit = .banana,
    picks: std.ArrayList(Fruit) = .empty,
    due: ?core.Date = null,
    at: ?core.Time = null,
    created: u32 = 0,
    added: [16]u8 = undefined,
    added_len: usize = 0,

    pub fn deinit(self: *Page, app: *App) void {
        self.email.deinit(app.gpa);
        self.picks.deinit(app.gpa);
    }

    fn create(self: *Page) void {
        self.created += 1;
    }
    fn choose(self: *Page, cx: *App.EventCx, e: *kit.Change(Plan)) void {
        self.plan = e.value;
        cx.notify();
    }
    fn add(self: *Page, e: *kit.AddOption) void {
        self.added_len = e.text.len;
        @memcpy(self.added[0..e.text.len], e.text);
    }

    pub fn render(self: *Page, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{ .style = .{ .display = .flex, .flex_direction = .column, .gap = .px(8), .width = .px(300) } }).children(.{
            kit.textField(cx, .{ .label = "Email", .form = &self.form, .rules = &.{ .required, .email } }, &self.email),
            kit.select(cx, Plan, .{ .label = "Plans", .description = "Billed monthly", .form = &self.form, .check = if (self.plan == null) "Pick a plan" else null, .value = self.plan, .on_change = .on(cx, self, choose, .{}) }),
            kit.button(cx, .{ .text = "Create", .label = "Create", .on_click = self.form.submit(cx, .on0(cx, self, create)) }),
            kit.numberField(cx, u8, .{ .label = "Seats", .bind = &self.seats, .min = 2, .max = 40, .unit = "seats" }),
            kit.numberField(cx, f32, .{ .label = "Share", .bind = &self.share, .min = 0, .max = 1, .step = 0.1 }),
            kit.comboBox(cx, Fruit, .{ .label = "Fruit", .bind = &self.fruit, .on_add = .on(cx, self, add, .{}) }),
            kit.multiSelect(cx, Fruit, .{ .label = "Basket", .bind = &self.picks }),
            kit.dateField(cx, .{ .label = "Due", .bind = &self.due, .min = .{ .year = 2025, .month = 12, .day = 3 }, .allowed = weekdaysOnly }),
            kit.timeField(cx, .{ .label = "At", .bind = &self.at }),
        });
    }
};

const Bench = struct {
    app: *App,
    view: App.View(Page),
    h: Headless,

    fn init() !Bench {
        const app: *App = try .create(testing.allocator, .{});
        const v = try app.view(Page, .{});
        var b: Bench = .{ .app = app, .view = v, .h = .init(app, v, .{ 500, 1000 }) };
        try b.h.settle();
        return b;
    }
    fn deinit(b: *Bench) void {
        b.h.deinit();
        b.app.destroy();
    }
    fn page(b: *Bench) *Page {
        return b.view.get(b.app).?;
    }
    fn has(b: *Bench, needle: []const u8) !bool {
        const out = try b.h.dumpAlloc(testing.allocator);
        defer testing.allocator.free(out);
        return std.mem.indexOf(u8, out, needle) != null;
    }
    /// The middle of the control named `name`, the last painted of them: groups come before.
    fn at(b: *Bench, name: []const u8) ![2]f32 {
        var found: ?[2]f32 = null;
        for (b.h.window.frame.hits.items) |x| if (x.el.a11y) |a| if (a.role != .group and a.role != .list_box) if (a.label) |l| if (std.mem.eql(u8, l, name)) {
            found = .{ x.bounds.x + x.bounds.w / 2, x.bounds.y + x.bounds.h / 2 };
        };
        return found orelse error.NotThere;
    }
    fn click(b: *Bench, name: []const u8) !void {
        const p = try b.at(name);
        try b.h.click(p[0], p[1]);
    }
    fn focused(b: *Bench) []const u8 {
        const key = b.h.window.input.focused;
        for (b.h.window.frame.hits.items) |x| if (key != .none and x.el.focusKey() == key) if (x.el.a11y) |a| return a.label orelse "";
        return "";
    }
    /// What the input named `name` holds.
    fn textIn(b: *Bench, name: []const u8) []const u8 {
        for (b.h.window.frame.hits.items) |x| if (x.el.kind == .input) if (std.mem.eql(u8, x.el.a11y.?.label.?, name)) return x.el.data.input.field.text();
        return "?";
    }
};

test "a form says what is wrong once a field is left changed, or submitted" {
    var b: Bench = try .init();
    defer b.deinit();
    // Not for passing through, nor while typing.
    try b.h.press("tab tab");
    try testing.expect(!try b.has("Fill this in"));
    try b.click("Email");
    try b.h.textInput("ann");
    try testing.expect(!try b.has("Not an email"));
    try b.h.press("tab");
    try testing.expect(try b.has("Not an email"));
    // Fixed as it is typed.
    try b.click("Email");
    try b.h.press("end");
    try b.h.textInput("@ex.org");
    try testing.expect(!try b.has("Not an email"));

    // Enter submits: the plan is the first thing wrong, and takes focus.
    try b.h.press("enter");
    try testing.expectEqual(@as(u32, 0), b.page().created);
    try testing.expect(try b.has("Pick a plan"));
    try testing.expectEqualStrings("Plans", b.focused());
    // Its label focuses it.
    try b.h.press("tab");
    const plans = try b.at("Plans");
    try b.h.click(plans[0], plans[1] - 30);
    try testing.expectEqualStrings("Plans", b.focused());
    try b.h.press("enter down enter");
    try testing.expectEqual(@as(?Plan, .team), b.page().plan);
    try testing.expect(!try b.has("Pick a plan") and try b.has("Billed monthly"));
    try b.click("Create");
    try testing.expectEqual(@as(u32, 1), b.page().created);

    // Cleared for the next one, it says nothing until it is tried.
    try b.page().email.set(b.app.gpa, "");
    b.view.notify(b.app);
    try b.h.settle();
    try testing.expect(!try b.has("Fill this in"));
    try b.click("Create");
    try testing.expect(try b.has("Fill this in"));
    try testing.expectEqualStrings("Email", b.focused());
    try testing.expectEqual(@as(u32, 1), b.page().created);
}

test "opening a select in a form does not say yet that nothing is picked" {
    var b: Bench = try .init();
    defer b.deinit();
    try b.click("Plans");
    try testing.expect(!try b.has("Pick a plan") and try b.has("Billed monthly"));
    try b.h.press("escape");
    try testing.expect(!try b.has("Pick a plan") and try b.has("Billed monthly"));
    try b.h.press("tab");
    try testing.expect(try b.has("Pick a plan"));
}

test "a number is typed, stepped, kept in its range, and put back when it is none" {
    var b: Bench = try .init();
    defer b.deinit();
    const p = b.page();
    try b.click("Seats");
    try b.h.press("up up shift-up down");
    try testing.expectEqual(@as(u8, 16), p.seats);
    try testing.expectEqualStrings("16", b.textIn("Seats"));
    try b.h.press("primary-a");
    // 1 on the way to 12 is under the least, and does not count.
    try b.h.textInput("1");
    try testing.expectEqual(@as(u8, 16), p.seats);
    try b.h.textInput("2");
    try testing.expectEqual(@as(u8, 12), p.seats);
    try b.h.textInput("0");
    try testing.expectEqual(@as(u8, 12), p.seats);
    try b.h.press("tab");
    try testing.expectEqual(@as(u8, 40), p.seats);
    try testing.expectEqualStrings("40", b.textIn("Seats"));
    try b.click("Seats");
    try b.h.press("primary-a");
    try b.h.textInput("lots");
    try b.h.press("tab");
    try testing.expectEqual(@as(u8, 40), p.seats);
    try testing.expectEqualStrings("40", b.textIn("Seats"));
    // Its buttons, with focus where it was; the app's own change shows.
    try b.h.press("pageup");
    try testing.expectEqual(@as(f32, 1), p.share);
    try b.click("Decrease");
    try testing.expectEqual(@as(f32, 0.9), p.share);
    try testing.expectEqualStrings("Share", b.focused());
    p.share = 0.25;
    b.view.notify(b.app);
    try b.h.settle();
    try testing.expectEqualStrings("0.25", b.textIn("Share"));
}

test "a combo box narrows as it is typed in, picks, puts back, and offers to add" {
    var b: Bench = try .init();
    defer b.deinit();
    const p = b.page();
    try testing.expectEqualStrings("Banana", b.textIn("Fruit"));
    try b.click("Fruit");
    try testing.expect(try b.has("[option \"Cherry\" off]") and try b.has("[option \"Banana\" on active]"));
    try b.h.press("primary-a");
    try b.h.textInput("ap");
    try testing.expect(!try b.has("Cherry") and try b.has("Apricot"));
    try b.h.press("down enter");
    try testing.expectEqual(Fruit.apricot, p.fruit);
    try testing.expectEqualStrings("Apricot", b.textIn("Fruit"));
    try testing.expect(!try b.has("list_box"));
    // Escape and leaving it put the picked one back.
    try b.h.press("primary-a");
    try b.h.textInput("che");
    try b.h.press("escape");
    try testing.expectEqualStrings("Apricot", b.textIn("Fruit"));
    try testing.expectEqualStrings("Fruit", b.focused());
    try b.h.textInput("x");
    try b.h.press("tab");
    try testing.expectEqualStrings("Apricot", b.textIn("Fruit"));
    try testing.expectEqual(Fruit.apricot, p.fruit);
    try testing.expect(!try b.has("list_box"));
    // Up from the first goes to the last; a click picks and keeps focus.
    try b.click("Fruit");
    try b.click("Cherry");
    try testing.expectEqual(Fruit.cherry, p.fruit);
    try testing.expectEqualStrings("Fruit", b.focused());
    try b.h.press("primary-a");
    try b.h.textInput("quince ");
    try b.h.press("enter");
    try testing.expectEqualStrings("quince", p.added[0..p.added_len]);
}

test "a multi-select picks several and takes them away" {
    var b: Bench = try .init();
    defer b.deinit();
    const p = b.page();
    try b.click("Basket");
    try b.h.press("enter down down enter");
    try testing.expectEqualSlices(Fruit, &.{ .apple, .banana }, p.picks.items);
    try b.h.textInput("che");
    try b.h.press("enter");
    try testing.expectEqualSlices(Fruit, &.{ .apple, .banana, .cherry }, p.picks.items);
    try testing.expectEqualStrings("", b.textIn("Basket"));
    try b.click("Remove Banana");
    try testing.expectEqualSlices(Fruit, &.{ .apple, .cherry }, p.picks.items);
    try testing.expectEqualStrings("Basket", b.focused());
    try b.h.press("backspace");
    try testing.expectEqualSlices(Fruit, &.{.apple}, p.picks.items);
    try b.h.press("tab");
    try testing.expect(!try b.has("list_box"));
}

test "a date is typed, or picked from a calendar by keys and by pointer" {
    var b: Bench = try .init();
    defer b.deinit();
    const p = b.page();
    try b.click("Due");
    try b.h.textInput("2026-1-2");
    try testing.expectEqual(core.Date{ .year = 2026, .month = 1, .day = 2 }, p.due.?);
    // Left, it is written as the others are; one that cannot be is told, and does not count.
    try b.h.press("tab");
    try testing.expectEqualStrings("2026-01-02", b.textIn("Due"));
    try b.click("Due");
    try b.h.press("primary-a");
    try b.h.textInput("2026-01-03");
    try b.h.press("tab");
    try testing.expect(try b.has("Not a date"));
    try testing.expectEqual(core.Date{ .year = 2026, .month = 1, .day = 2 }, p.due.?);

    // Down opens the calendar on it: a week on, a month back, then the month after's first day.
    try b.click("Due");
    try b.h.press("down");
    try testing.expect(try b.has("[grid \"January 2026\"]"));
    try b.h.press("down pageup enter");
    try testing.expectEqual(core.Date{ .year = 2025, .month = 12, .day = 9 }, p.due.?);
    try testing.expectEqualStrings("2025-12-09", b.textIn("Due"));
    try testing.expect(!try b.has("[grid") and !try b.has("Not a date"));
    try testing.expectEqualStrings("Due", b.focused());
    // Not a Saturday, nor before the least; the pointer picks across months.
    try b.click("Open calendar");
    try b.click("Saturday 13 December 2025");
    try b.click("Tuesday 2 December 2025");
    try testing.expectEqual(core.Date{ .year = 2025, .month = 12, .day = 9 }, p.due.?);
    try b.click("Friday 2 January 2026");
    try testing.expectEqual(core.Date{ .year = 2026, .month = 1, .day = 2 }, p.due.?);
    // By month: the title shows the year's.
    try b.click("Open calendar");
    try b.click("Next month");
    try testing.expect(try b.has("[grid \"February 2026\"]"));
    try b.h.press("escape");
    try testing.expect(!try b.has("[grid"));
    try testing.expectEqualStrings("Due", b.focused());
    // Emptied, there is none.
    try b.h.press("primary-a backspace");
    try testing.expectEqual(null, p.due);
}

test "a time is typed, stepped, or picked from its list" {
    var b: Bench = try .init();
    defer b.deinit();
    const p = b.page();
    p.at = .{ .hour = 15 };
    b.view.notify(b.app);
    try b.h.settle();
    // Opened at once, its list starts on the value.
    try b.click("Open times");
    try b.h.press("down enter");
    try testing.expectEqual(core.Time{ .hour = 15, .minute = 30 }, p.at.?);
    try b.h.press("primary-a backspace");
    try testing.expectEqual(null, p.at);
    try b.click("At");
    try b.h.textInput("9:10");
    try testing.expectEqual(core.Time{ .hour = 9, .minute = 10 }, p.at.?);
    try b.h.press("up");
    try testing.expectEqual(core.Time{ .hour = 9, .minute = 30 }, p.at.?);
    try b.h.press("down down");
    try testing.expectEqual(core.Time{ .hour = 8, .minute = 30 }, p.at.?);
    try testing.expectEqualStrings("08:30", b.textIn("At"));
    b.app.locale.hour24 = false;
    try b.h.press("alt-down down enter");
    try testing.expectEqual(core.Time{ .hour = 9 }, p.at.?);
    try testing.expectEqualStrings("9:00 AM", b.textIn("At"));
    try testing.expectEqualStrings("At", b.focused());
}

test "a field's own buttons leave an on-screen keyboard away until the field is tapped" {
    var b: Bench = try .init();
    defer b.deinit();
    const input = &b.h.window.input;
    const tap = struct {
        fn f(bench: *Bench, at: [2]f32) !void {
            try bench.h.tap(at[0], at[1]);
        }
    }.f;
    const seats = try b.at("Seats");

    try tap(&b, try b.at("Decrease"));
    try testing.expectEqualStrings("Share", b.focused());
    try testing.expectEqual(input.focused, input.keyboard_away);
    try tap(&b, seats);
    try testing.expectEqualStrings("Seats", b.focused());
    try testing.expectEqual(.none, input.keyboard_away);
    // It is not put away either.
    for (b.h.window.frame.hits.items) |x| if (x.el.a11y) |a| if (a.label) |l| if (std.mem.eql(u8, l, "Increase")) {
        try tap(&b, .{ x.bounds.x + x.bounds.w / 2, x.bounds.y + x.bounds.h / 2 });
        break;
    };
    try testing.expectEqual(6, b.page().seats);
    try testing.expectEqual(.none, input.keyboard_away);

    try tap(&b, try b.at("Open times"));
    try b.h.press("escape");
    try testing.expectEqualStrings("At", b.focused());
    try testing.expectEqual(input.focused, input.keyboard_away);
}
