//! A calendar, and fields for dates and times. Values are formatted and parsed according to
//! `app.locale`.
//!
//!   kit.dateField(cx, .{ .label = "Due", .bind = &self.due })            // due: ?zui.Date
//!   kit.timeField(cx, .{ .label = "At", .bind = &self.at, .step = 15 })  // at: ?zui.Time
//!   kit.calendar(cx, .{ .bind = &self.day, .min = today })

const std = @import("std");
const core = @import("core");
const reactive = @import("reactive");
const style = @import("style");
const text = @import("text");
const element = @import("element");
const App = @import("app").App;
const Look = @import("Look.zig");
const kit = @import("root.zig");
const field_mod = @import("field.zig");
const form_mod = @import("form.zig");
const popup_mod = @import("popup.zig");
const state = @import("state.zig");

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;
const Date = core.Date;
const Time = core.Time;
const Popup = popup_mod.Popup;

pub const CalendarOptions = struct {
    value: ??Date = null,
    bind: ?*?Date = null,
    signal: ?*reactive.Signal(?Date) = null,
    on_change: ?Handler(state.Change(?Date)) = null,
    /// The first date that can be selected.
    min: ?Date = null,
    /// The last date that can be selected.
    max: ?Date = null,
    /// Returns whether a date can be selected, for example to exclude weekends.
    allowed: ?*const fn (Date) bool = null,
    /// The accessible name. Copied.
    label: ?[]const u8 = null,
    disabled: bool = false,
    /// The focus key of the calendar. Generated if not set.
    focus: Element.Key = .none,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// The day keys are on, whose month shows, and whether the year's months show instead.
const Shown = struct {
    at: ?Date = null,
    /// The value as last seen: another brings its month into view.
    value: ?Date = null,
    months: bool = false,

    fn key(self: *const Shown) Element.Key {
        return @fromBackingInt(std.hash.Wyhash.hash(0x6b69742d63616c, std.mem.asBytes(&@intFromPtr(self))) & ~@as(u64, 1) | 2);
    }
};

const Calendar = struct {
    shown: *Shown,
    state: state.State(?Date),
    min: ?Date,
    max: ?Date,
    allowed: ?*const fn (Date) bool,
    grid: Element.Key,

    fn can(self: *const Calendar, d: Date) bool {
        if (!d.within(self.min, self.max).eql(d)) return false;
        return if (self.allowed) |f| f(d) else true;
    }

    fn go(self: *const Calendar, cx: *EventCx, to: Date) void {
        self.shown.at = to.within(self.min, self.max);
        cx.notify();
    }

    fn pick(self: *const Calendar, cx: *EventCx, d: Date) void {
        if (!self.can(d)) return;
        self.shown.at = d;
        self.shown.value = d;
        cx.notify();
        self.state.write(cx, d);
    }

    fn turn(self: *const Calendar, cx: *EventCx, by: i32) void {
        self.go(cx, self.shown.at.?.plusMonths(if (self.shown.months) by * 12 else by));
    }

    fn flip(self: *const Calendar, cx: *EventCx) void {
        self.shown.months = !self.shown.months;
        cx.notify();
    }

    fn pickMonth(self: *const Calendar, cx: *EventCx, to: i32) void {
        const at = self.shown.at.?;
        self.shown.months = false;
        self.go(cx, at.plusMonths(to - at.month));
        cx.focus(self.grid);
    }

    fn keys(self: *const Calendar, cx: *EventCx, e: *element.KeyEvent) void {
        const mods: u8 = @bitCast(e.mods);
        const shift = mods == @as(u8, @bitCast(@TypeOf(e.mods){ .shift = true }));
        if (mods != 0 and !shift) return;
        const at = self.shown.at.?;
        const into = daysInto(at, &cx.app.locale);
        switch (e.code) {
            .left => self.go(cx, at.plusDays(-1)),
            .right => self.go(cx, at.plusDays(1)),
            .up => self.go(cx, at.plusDays(-7)),
            .down => self.go(cx, at.plusDays(7)),
            .home => self.go(cx, at.plusDays(-into)),
            .end => self.go(cx, at.plusDays(6 - into)),
            .page_up => self.go(cx, at.plusMonths(if (shift) -12 else -1)),
            .page_down => self.go(cx, at.plusMonths(if (shift) 12 else 1)),
            .enter => self.pick(cx, at),
            else => if (e.code == core.event.KeyCode.char(' ')) self.pick(cx, at) else return,
        }
        e.stop();
    }
};

pub fn calendar(cx: *RenderCx, opts: CalendarOptions) *Element {
    return month(cx, opts, &.{}) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
}

/// How far into its week `d` is.
fn daysInto(d: Date, l: *const core.Locale) i64 {
    return @mod(@as(i64, @backingInt(d.weekday())) - @backingInt(l.first_weekday), 7);
}

fn month(cx: *RenderCx, opts: CalendarOptions, extra: []const *const style.Style) error{OutOfMemory}!*Element {
    const all = kit.look(cx);
    const l = &all.forms;
    const arena = cx.build.arena;
    const locale = &cx.app.locale;
    const today = cx.app.now().date;
    const shown = cx.state(Shown, opts.key);
    const c = try arena.create(Calendar);
    c.* = .{
        .shown = shown,
        .state = .of(opts),
        .min = opts.min,
        .max = opts.max,
        .allowed = opts.allowed,
        .grid = if (opts.focus != .none) opts.focus else shown.key(),
    };
    const h: *const Calendar = c;
    const value: ?Date = c.state.get(cx) orelse null;
    if (shown.at == null or !std.meta.eql(value, shown.value)) {
        shown.at = (value orelse (shown.at orelse today)).within(opts.min, opts.max);
        shown.value = value;
    }
    const at = shown.at.?;

    const title = if (shown.months)
        try std.fmt.allocPrint(arena, "{d}", .{at.year})
    else
        try std.fmt.allocPrint(arena, "{s} {d}", .{ locale.months[at.month - 1], at.year });
    const root = ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, if (extra.len > 0) &.{ &l.calendar, extra[0] } else &.{&l.calendar}, opts.class),
        .style = opts.style,
        .disabled = opts.disabled,
        .a11y = .{ .role = .group, .label = opts.label },
    }).child(ui.div(cx, .{ .class = &.{&l.calendar_head} }).children(.{
        kit.button(cx, .{ .icon = all.left_icon, .label = if (shown.months) "Previous year" else "Previous month", .variant = .ghost, .size = .sm, .disabled = opts.disabled, .on_click = .on(cx, h, Calendar.turn, .{-1}) }),
        kit.button(cx, .{ .text = title, .variant = .ghost, .size = .sm, .class = &.{&l.calendar_title}, .expanded = shown.months, .disabled = opts.disabled, .on_click = .on(cx, h, Calendar.flip, .{}) }),
        kit.button(cx, .{ .icon = all.right_icon, .label = if (shown.months) "Next year" else "Next month", .variant = .ghost, .size = .sm, .disabled = opts.disabled, .on_click = .on(cx, h, Calendar.turn, .{1}) }),
    }));

    if (shown.months) {
        const months = ui.div(cx, .{ .key = .of("months"), .class = &.{&l.months} });
        for (locale.months, 1..) |name, i| {
            const m: u8 = @intCast(i);
            const start: Date = .{ .year = at.year, .month = m, .day = 1 };
            const end: Date = .{ .year = at.year, .month = m, .day = Date.daysIn(at.year, m) };
            const out = (if (opts.min) |x| end.order(x) == .lt else false) or (if (opts.max) |x| start.order(x) == .gt else false);
            months.add(ui.button(cx, .{
                .class = &.{&l.month},
                .selected = at.month == m,
                .disabled = opts.disabled or out,
                .a11y = .{ .role = .button },
                .on_click = .on(cx, h, Calendar.pickMonth, .{@as(i32, m)}),
            }).child(name));
        }
        return root.child(months);
    }

    const first: usize = @backingInt(locale.first_weekday);
    const head = ui.div(cx, .{ .class = &.{&l.calendar_week}, .a11y = .{ .role = .row } });
    for (0..7) |i| {
        const w = (first + i) % 7;
        head.add(ui.div(cx, .{ .class = &.{&l.calendar_weekday}, .a11y = .{ .role = .column_header, .label = locale.weekdays[w] } }).child(locale.weekdays_short[w]));
    }
    const grid = ui.div(cx, .{
        .key = .of("days"),
        .focus = c.grid,
        .class = &.{&l.calendar_grid},
        .disabled = opts.disabled,
        .a11y = .{ .role = .grid, .label = title },
        .on_key_down = .on(cx, h, Calendar.keys, .{}),
    }).child(head);
    const start: Date = .{ .year = at.year, .month = at.month, .day = 1 };
    var d = start.plusDays(-daysInto(start, locale));
    const focused = if (cx.app.active_window) |w| w.input.focused == c.grid else false;
    // Always six weeks, so it keeps its height from month to month.
    for (0..6) |_| {
        const week = ui.div(cx, .{ .class = &.{&l.calendar_week}, .a11y = .{ .role = .row } });
        for (0..7) |_| {
            const on = if (value) |v| v.eql(d) else false;
            var parts: [4]*const style.Style = .{ &l.day, undefined, undefined, undefined };
            var n: usize = 1;
            for ([_]?*const style.Style{
                if (d.month != at.month) &l.day_other else null,
                if (d.eql(today)) &l.day_today else null,
                if (focused and d.eql(at)) &l.day_active else null,
            }) |x| if (x) |s| {
                parts[n] = s;
                n += 1;
            };
            week.add(ui.div(cx, .{
                .class = parts[0..n],
                .selected = on,
                .disabled = opts.disabled or !c.can(d),
                .a11y = .{
                    .role = .cell,
                    .label = try std.fmt.allocPrint(arena, "{s} {d} {s} {d}", .{ locale.weekdays[@backingInt(d.weekday())], d.day, locale.months[d.month - 1], d.year }),
                    .toggled = if (on) .on else .off,
                },
                .on_click = .on(cx, h, Calendar.pick, .{d}),
            }).child(try std.fmt.allocPrint(arena, "{d}", .{d.day})));
            d = d.plusDays(1);
        }
        grid.add(week);
    }
    return root.child(grid);
}

/// What `dateField` and `timeField` take.
fn FieldOptions(comptime T: type) type {
    return struct {
        value: ??T = null,
        bind: ?*?T = null,
        signal: ?*reactive.Signal(?T) = null,
        /// Called when the value changes, including while typing. The value is null when the text
        /// is empty.
        on_change: ?Handler(state.Change(?T)) = null,
        /// The first and last that can be picked or typed.
        min: ?T = null,
        max: ?T = null,
        label: ?[]const u8 = null,
        description: ?[]const u8 = null,
        error_text: ?[]const u8 = null,
        /// See `TextFieldOptions.check`.
        check: ?[]const u8 = null,
        form: ?*form_mod.Form = null,
        /// How it is written, when null.
        placeholder: ?[]const u8 = null,
        size: Look.Size = .md,
        disabled: bool = false,
        focus: Element.Key = .none,
        key: Element.Key = .none,
        class: []const *const style.Style = &.{},
        style: ?style.Style = null,
        /// Which dates between `min` and `max` can be picked.
        allowed: if (T == Date) ?*const fn (Date) bool else void = if (T == Date) null else {},
        /// Minutes between the times its list has, and that Up and Down go.
        step: if (T == Time) u16 else void = if (T == Time) 30 else {},
        /// Said of a text that is no date or time, or not one that can be picked.
        wrong: []const u8 = if (T == Date) "Not a date that can be picked" else "Not a time that can be picked",
    };
}
pub const DateOptions = FieldOptions(Date);
pub const TimeOptions = FieldOptions(Time);

fn Kept(comptime T: type) type {
    return struct {
        field: text.Field = .{},
        popup: Popup = .{},
        /// What the text was last written from or read as.
        shown: ?T = null,
        /// The text is not one of them.
        bad: bool = false,
        /// How the text was last written.
        format: Format = undefined,

        const Format = if (T == Date) struct { @FieldType(core.Locale, "order"), u8 } else bool;

        fn formatOf(l: *const core.Locale) Format {
            return if (T == Date) .{ l.order, l.separator } else l.hour24;
        }

        pub fn deinit(self: *@This(), app: *App) void {
            self.field.deinit(app);
        }

        fn write(self: *@This(), app: *App, v: ?T) void {
            var buf: [64]u8 = undefined;
            var w: std.Io.Writer = .fixed(&buf);
            if (v) |x| (if (T == Date) app.locale.writeDate(&w, x) else app.locale.writeTime(&w, x, x.second != 0)) catch {};
            self.field.set(app, w.buffered()) catch {};
            self.shown = v;
            self.bad = false;
            self.format = formatOf(&app.locale);
        }
    };
}

fn Typed(comptime T: type) type {
    return struct {
        k: *Kept(T),
        state: state.State(?T),
        min: ?T,
        max: ?T,
        allowed: if (T == Date) ?*const fn (Date) bool else void,
        step: i32,
        /// What opening it puts focus on.
        first: Element.Key,

        const Self = @This();

        fn set(self: *const Self, cx: *EventCx, v: ?T) void {
            self.k.bad = false;
            if (std.meta.eql(v, self.k.shown)) return;
            self.k.shown = v;
            self.state.write(cx, v);
        }

        fn can(self: *const Self, v: T) bool {
            if (self.min) |m| if (v.order(m) == .lt) return false;
            if (self.max) |m| if (v.order(m) == .gt) return false;
            if (T == Date) if (self.allowed) |f| return f(v);
            return true;
        }

        fn parse(self: *const Self, app: *const App) ?T {
            const s = self.k.field.text();
            const v = (if (T == Date) app.locale.parseDate(s, app.now().date) else app.locale.parseTime(s)) orelse return null;
            return if (self.can(v)) v else null;
        }

        fn changed(self: *const Self, cx: *EventCx) void {
            if (std.mem.trim(u8, self.k.field.text(), " ").len == 0) return self.set(cx, null);
            if (self.parse(cx.app)) |v| self.set(cx, v);
        }

        /// Writes what was typed as the others are, or says it is no date.
        fn settle(self: *const Self, cx: *EventCx) void {
            const s = std.mem.trim(u8, self.k.field.text(), " ");
            if (s.len == 0) self.k.bad = false else if (self.parse(cx.app)) |v| {
                self.set(cx, v);
                self.k.write(cx.app, v);
            } else self.k.bad = true;
            cx.notify();
        }

        fn show(self: *const Self, cx: *EventCx) void {
            self.k.popup.open = true;
            cx.focus(self.first);
            cx.notify();
        }

        fn toggle(self: *const Self, cx: *EventCx) void {
            if (self.k.popup.open) self.k.popup.close(cx, true) else self.show(cx);
        }

        fn keys(self: *const Self, cx: *EventCx, e: *element.KeyEvent) void {
            if (self.k.popup.open) return;
            const mods: u8 = @bitCast(e.mods);
            const alt: u8 = @bitCast(@TypeOf(e.mods){ .alt = true });
            if (mods & ~alt != 0 or (e.code != .down and e.code != .up)) return;
            e.stop();
            if (T == Date or mods == alt) return self.show(cx);
            // Up and Down on a time go from one of its steps to the next.
            const now = self.k.shown orelse cx.app.now().time;
            const m = now.minutes();
            const to = if (e.code == .up) (@divFloor(m, self.step) + 1) * self.step else (@divFloor(m + self.step - 1, self.step) - 1) * self.step;
            const v = (Time{ .hour = 0 }).plusMinutes(to);
            if (!self.can(v)) return;
            self.set(cx, v);
            self.k.write(cx.app, v);
            cx.notify();
        }

        fn picked(self: *const Self, cx: *EventCx, e: *state.Change(?T)) void {
            self.take(cx, e.value.?);
        }

        fn clicked(self: *const Self, cx: *EventCx, e: *element.MouseEvent, v: T) void {
            e.stop();
            self.take(cx, v);
        }

        fn take(self: *const Self, cx: *EventCx, v: T) void {
            self.set(cx, v);
            self.k.write(cx.app, v);
            self.k.popup.close(cx, true);
        }

        fn stop(_: *const Self, e: *element.MouseEvent) void {
            e.stop();
        }
    };
}

pub fn dateField(cx: *RenderCx, opts: DateOptions) *Element {
    return typed(cx, Date, opts) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
}

pub fn timeField(cx: *RenderCx, opts: TimeOptions) *Element {
    return typed(cx, Time, opts) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
}

fn typed(cx: *RenderCx, comptime T: type, opts: FieldOptions(T)) error{OutOfMemory}!*Element {
    const all = kit.look(cx);
    const l = &all.forms;
    const arena = cx.build.arena;
    const k = cx.state(Kept(T), opts.key);
    const p = &k.popup;
    p.button = if (opts.focus != .none) opts.focus else p.buttonKey();
    if (opts.disabled) p.open = false;
    const t = try arena.create(Typed(T));
    t.* = .{
        .k = k,
        .state = .of(opts),
        .min = opts.min,
        .max = opts.max,
        .allowed = opts.allowed,
        .step = if (T == Time) @max(1, opts.step) else 1,
        .first = .none,
    };
    const h: *const Typed(T) = t;
    const value: ?T = t.state.get(cx) orelse null;
    // Not while a text on its way to one shows: the value is still the one before it.
    if (!std.meta.eql(value, k.shown) or value != null and !k.bad and !std.meta.eql(k.format, Kept(T).formatOf(&cx.app.locale))) k.write(cx.app, value);
    t.first = p.itemKey(0, if (T == Time) nearest(t, cx.app) else 0);
    const popup = if (!p.open) null else if (T == Date) try month(cx, .{
        .key = .of("calendar"),
        .value = value,
        .on_change = .on(cx, h, Typed(T).picked, .{}),
        .min = opts.min,
        .max = opts.max,
        .allowed = opts.allowed,
        .label = opts.label,
        .focus = t.first,
    }, &.{&l.calendar_popup}) else try times(cx, t, opts);

    return field_mod.build(cx, .{
        .label = opts.label,
        .placeholder = opts.placeholder orelse try pattern(T, arena, &cx.app.locale),
        .description = opts.description,
        .error_text = opts.error_text orelse if (k.bad) opts.wrong else null,
        .check = opts.check orelse if (k.bad) opts.wrong else null,
        .form = opts.form,
        .size = opts.size,
        .disabled = opts.disabled,
        .focus = p.button,
        .key = opts.key,
        .class = opts.class,
        .style = opts.style,
        .on_change = .on(cx, h, Typed(T).changed, .{}),
        .on_blur = .on(cx, h, Typed(T).settle, .{}),
        .on_key_down = .on(cx, h, Typed(T).keys, .{}),
        .end = kit.button(cx, .{
            .icon = if (T == Date) all.calendar_icon else all.clock_icon,
            .label = if (T == Date) "Open calendar" else "Open times",
            .variant = .ghost,
            .size = .sm,
            .disabled = opts.disabled,
            .expanded = p.open,
            .class = &.{&l.opener},
            .on_click = .on(cx, h, Typed(T).toggle, .{}),
        }),
    }, &k.field, .{ .popup = if (popup) |x| ui.div(cx, .{
        .key = .of("popup"),
        .overlay = .{ .gap = .px(5), .margin = .px(8), .past_window = true },
        .on_dismiss = .on(cx, p, popup_mod.dismissed, .{@as(u8, 0)}),
        .on_mouse_down = .on(cx, h, Typed(T).stop, .{}),
        .on_click = .on(cx, h, Typed(T).stop, .{}),
        .on_key_down = if (T == Time) .on(cx, p, popup_mod.tabOut, .{}) else null,
    }).child(x) else null });
}

/// Which of a time field's list is the picked one, or now, or the last before it.
fn nearest(t: *const Typed(Time), app: *const App) usize {
    const from = (t.k.shown orelse app.now().time).minutes();
    var n: usize = 0;
    var m: i32 = 0;
    while (m <= from) : (m += t.step) if (t.can((Time{ .hour = 0 }).plusMinutes(m))) {
        n += 1;
    };
    return n -| 1;
}

fn times(cx: *RenderCx, t: *const Typed(Time), opts: TimeOptions) error{OutOfMemory}!*Element {
    const all = kit.look(cx);
    const box = ui.div(cx, .{ .class = &.{ &all.menu, &all.forms.times }, .a11y = .{ .role = .list_box, .label = opts.label } });
    var i: usize = 0;
    var m: i32 = 0;
    while (m < 24 * 60) : (m += t.step) {
        const v = (Time{ .hour = 0 }).plusMinutes(m);
        if (!t.can(v)) continue;
        var buf: [32]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        cx.app.locale.writeTime(&w, v, false) catch {};
        const on = if (t.k.shown) |s| s.eql(v) else false;
        box.add(ui.div(cx, .{
            .focus = t.k.popup.itemKey(0, i),
            .class = &.{&all.menu_item},
            .a11y = .{ .role = .option, .toggled = if (on) .on else .off },
            .on_click = .on(cx, t, Typed(Time).clicked, .{v}),
        }).children(.{
            ui.div(cx, .{ .class = &.{&all.menu_lead} }).child(if (on) ui.icon(cx, .{}, all.check_icon, .px(14)) else null),
            w.buffered(),
        }));
        i += 1;
    }
    return box;
}

/// How a date or time is written, as a placeholder: "DD/MM/YYYY".
fn pattern(comptime T: type, arena: std.mem.Allocator, l: *const core.Locale) error{OutOfMemory}![]const u8 {
    if (T == Time) return if (l.hour24) "HH:MM" else "H:MM AM";
    const s = [_]u8{l.separator};
    const parts: [3][]const u8 = switch (l.order) {
        .ymd => .{ "YYYY", "MM", "DD" },
        .dmy => .{ "DD", "MM", "YYYY" },
        .mdy => .{ "MM", "DD", "YYYY" },
    };
    return std.mem.join(arena, &s, &parts);
}
