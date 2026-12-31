//! Text inputs that filter a list of options. `comboBox` selects one value and `multiSelect`
//! selects several, which are displayed as chips. Up and Down move through the options, Enter
//! selects and Escape restores the previous text. Backspace in an empty multi-select removes the
//! last chip.
//!
//!   kit.comboBox(cx, Country, .{ .label = "Country", .bind = &self.country, .options = &countries })
//!   kit.multiSelect(cx, Tag, .{ .label = "Tags", .bind = &self.tags })   // tags: std.ArrayList(Tag)

const std = @import("std");
const reactive = @import("reactive");
const style = @import("style");
const text = @import("text");
const element = @import("element");
const App = @import("app").App;
const Look = @import("Look.zig");
const kit = @import("root.zig");
const field_mod = @import("field.zig");
const form_mod = @import("form.zig");
const choice = @import("choice.zig");
const fuzzy = @import("fuzzy.zig");
const state = @import("state.zig");

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

/// Sent when the user requests to add text that matches no option. The app adds and selects the new
/// option. The text is valid during the call.
pub const Add = struct { text: []const u8 };

/// Sent when an option of a multi-select is selected or deselected.
pub fn Toggle(comptime T: type) type {
    return struct { value: T, on: bool };
}

pub fn Options(comptime T: type) type {
    return struct {
        /// The options in display order. For an enum, null uses its fields, and for an optional one "None" and its fields.
        options: ?[]const choice.Option(T) = null,
        value: ?T = null,
        bind: ?*T = null,
        signal: ?*reactive.Signal(T) = null,
        on_change: ?Handler(state.Change(T)) = null,
        /// Offers to add the entered text if it matches no option.
        on_add: ?Handler(Add) = null,
        label: ?[]const u8 = null,
        placeholder: []const u8 = "Select",
        description: ?[]const u8 = null,
        error_text: ?[]const u8 = null,
        /// See `TextFieldOptions.check`.
        check: ?[]const u8 = null,
        form: ?*form_mod.Form = null,
        /// The text displayed when nothing matches.
        empty: []const u8 = "Nothing found",
        size: Look.Size = .md,
        disabled: bool = false,
        focus: Element.Key = .none,
        key: Element.Key = .none,
        class: []const *const style.Style = &.{},
        style: ?style.Style = null,
    };
}

pub fn MultiOptions(comptime T: type) type {
    return struct {
        /// The options in display order. For an enum, null uses its fields, and for an optional one "None" and its fields.
        options: ?[]const choice.Option(T) = null,
        /// The selected values in the order of selection. Modified in place with `app.gpa`. Use
        /// `value` and `on_change` to store them in another way.
        bind: ?*std.ArrayList(T) = null,
        value: []const T = &.{},
        on_change: ?Handler(Toggle(T)) = null,
        /// Offers to add the entered text if it matches no option.
        on_add: ?Handler(Add) = null,
        label: ?[]const u8 = null,
        placeholder: []const u8 = "Select",
        description: ?[]const u8 = null,
        error_text: ?[]const u8 = null,
        /// See `TextFieldOptions.check`.
        check: ?[]const u8 = null,
        form: ?*form_mod.Form = null,
        /// The text displayed when nothing matches.
        empty: []const u8 = "Nothing found",
        disabled: bool = false,
        focus: Element.Key = .none,
        key: Element.Key = .none,
        class: []const *const style.Style = &.{},
        style: ?style.Style = null,
    };
}

/// Rows built at most: past them, typing narrows.
const max_rows = 200;

const Kept = struct {
    query: text.Field = .{},
    open: bool = false,
    /// The text is what the user looks for, not the picked option's.
    typed: bool = false,
    /// The lit row; null for the picked option's.
    active: ?usize = null,

    pub fn deinit(self: *Kept, app: *App) void {
        self.query.deinit(app);
    }

    fn key(self: *const Kept, i: usize) Element.Key {
        var h = std.hash.Wyhash.init(0x6b69742d636d62);
        h.update(std.mem.asBytes(&@intFromPtr(self)));
        h.update(std.mem.asBytes(&i));
        return @fromBackingInt(h.final() & ~@as(u64, 1) | 2);
    }

    fn show(self: *Kept, cx: *EventCx) void {
        if (self.open) return;
        self.open = true;
        self.active = null;
        cx.notify();
    }

    /// Closes the list and puts the picked option's text back.
    fn reset(self: *Kept, cx: *EventCx) void {
        self.open = false;
        self.typed = false;
        self.active = null;
        cx.notify();
    }
};

fn Pick(comptime T: type) type {
    return union(enum) {
        one: state.State(T),
        many: struct { items: []const T, bind: ?*std.ArrayList(T), on_change: ?Handler(Toggle(T)) },
    };
}

/// What the handlers of a render need, in its arena.
fn Core(comptime T: type) type {
    return struct {
        k: *Kept,
        pick: Pick(T),
        /// The rows shown, then one that adds what was typed if `adds`.
        rows: []const Row = &.{},
        on_add: ?Handler(Add),
        adds: bool = false,
        active: usize = 0,

        const Self = @This();
        const Row = struct { option: choice.Option(T), score: i32, order: usize };

        fn count(self: *const Self) usize {
            return self.rows.len + @intFromBool(self.adds);
        }

        fn picks(self: *const Self, v: T) bool {
            return switch (self.pick) {
                .one => false,
                .many => |m| indexOf(m.items, v) != null,
            };
        }

        fn indexOf(items: []const T, v: T) ?usize {
            for (items, 0..) |x, i| if (state.same(x, v)) return i;
            return null;
        }

        fn toggle(self: *const Self, cx: *EventCx, v: T, on: bool) void {
            const m = self.pick.many;
            if (m.bind) |b| {
                if (on) b.append(cx.app.gpa, v) catch return else if (indexOf(b.items, v)) |i| _ = b.orderedRemove(i);
                cx.notify();
            }
            var e: Toggle(T) = .{ .value = v, .on = on };
            if (m.on_change) |h| h.call(&e);
        }

        fn take(self: *const Self, cx: *EventCx, i: usize) void {
            if (i >= self.count()) return;
            if (i == self.rows.len) {
                var e: Add = .{ .text = self.typedText() };
                self.on_add.?.call(&e);
            } else {
                const o = self.rows[i].option;
                if (o.disabled) return;
                switch (self.pick) {
                    .one => |s| s.write(cx, o.value),
                    .many => self.toggle(cx, o.value, !self.picks(o.value)),
                }
            }
            if (self.pick == .one) return self.k.reset(cx);
            // Several are picked in a row: the list stays, with all of them again.
            const typed = self.k.typed;
            self.k.typed = false;
            self.k.query.set(cx, "") catch {};
            self.k.active = if (typed) null else i;
            cx.notify();
        }

        fn typedText(self: *const Self) []const u8 {
            return std.mem.trim(u8, self.k.query.text(), &std.ascii.whitespace);
        }

        fn move(self: *const Self, cx: *EventCx, to: usize, down: bool) void {
            const n = self.count();
            for (0..n) |step| {
                const i = if (down) (to + step) % n else (to + n - step) % n;
                if (i < self.rows.len and self.rows[i].option.disabled) continue;
                self.k.active = i;
                cx.scrollTo(self.k.key(i));
                return cx.notify();
            }
        }

        fn keys(self: *const Self, cx: *EventCx, e: *element.KeyEvent) void {
            const mods: u8 = @bitCast(e.mods);
            const alt: u8 = @bitCast(@TypeOf(e.mods){ .alt = true });
            const n = self.count();
            // Keys that come before the next render go on from the last one's row.
            const at = self.k.active orelse self.active;
            switch (e.code) {
                .down, .up => {
                    if (mods & ~alt != 0) return;
                    if (!self.k.open) self.k.show(cx) else if (n > 0) {
                        if (e.code == .down) self.move(cx, (at + 1) % n, true) else self.move(cx, (at + n - 1) % n, false);
                    }
                },
                .enter => {
                    if (mods != 0 or !self.k.open) return;
                    self.take(cx, at);
                },
                .backspace => {
                    if (mods != 0 or self.pick != .many or self.k.query.text().len > 0) return;
                    const items = self.pick.many.items;
                    if (items.len == 0) return;
                    self.toggle(cx, items[items.len - 1], false);
                },
                else => return,
            }
            e.stop();
        }

        fn changed(self: *const Self, cx: *EventCx) void {
            self.k.open = true;
            self.k.typed = true;
            self.k.active = 0;
            cx.scrollTo(self.k.key(0));
        }

        fn focused(self: *const Self) void {
            if (self.pick == .one) self.k.query.selectAll();
        }

        fn blurred(self: *const Self, cx: *EventCx) void {
            if (self.k.open or self.k.typed) self.k.reset(cx);
        }

        fn pressed(self: *const Self, cx: *EventCx) void {
            self.k.show(cx);
        }

        fn dismissed(self: *const Self, cx: *EventCx) void {
            self.k.reset(cx);
        }

        fn openerPressed(self: *const Self, cx: *EventCx, e: *element.MouseEvent) void {
            if (e.button != .left or !self.k.open) return;
            e.stop();
            self.k.reset(cx);
        }

        fn clicked(self: *const Self, cx: *EventCx, e: *element.MouseEvent, i: usize) void {
            e.stop();
            self.take(cx, i);
        }

        fn hovered(self: *const Self, cx: *EventCx, i: usize) void {
            if (self.active == i and self.k.active != null) return;
            self.k.active = i;
            cx.notify();
        }

        fn remove(self: *const Self, cx: *EventCx, e: *element.MouseEvent, i: usize) void {
            e.stop();
            self.toggle(cx, self.pick.many.items[i], false);
        }

        /// A press in the list leaves focus in the input.
        fn keepFocus(_: *const Self, e: *element.MouseEvent) void {
            e.stop();
        }
    };
}

pub fn comboBox(cx: *RenderCx, comptime T: type, opts: Options(T)) *Element {
    return build(cx, T, opts, .{ .one = .of(opts) }) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
}

pub fn multiSelect(cx: *RenderCx, comptime T: type, opts: MultiOptions(T)) *Element {
    return build(cx, T, opts, .{ .many = .{
        .items = if (opts.bind) |b| b.items else opts.value,
        .bind = opts.bind,
        .on_change = opts.on_change,
    } }) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
}

fn build(cx: *RenderCx, comptime T: type, opts: anytype, pick: Pick(T)) error{OutOfMemory}!*Element {
    const C = Core(T);
    const all = kit.look(cx);
    const l = &all.forms;
    const arena = cx.build.arena;
    const k = cx.state(Kept, opts.key);
    const options = choice.optionsOf(T, opts.options);
    const c = try arena.create(C);
    c.* = .{ .k = k, .pick = pick, .on_add = opts.on_add };

    const picked: ?T = if (pick == .one) pick.one.get(cx) else null;
    if (pick == .one and !k.typed) {
        const now = if (picked) |v| textOf(T, options, v) orelse "" else "";
        if (!std.mem.eql(u8, k.query.text(), now)) try k.query.set(cx, now);
    }
    if (opts.disabled) k.open = false;
    const popup = if (k.open) try list(cx, T, opts, c, options, picked) else null;

    const chips = if (pick == .many) blk: {
        const row = ui.div(cx, .{ .class = if (pick.many.items.len > 0) &.{ &l.chips, &l.chips_some } else &.{&l.chips} });
        for (pick.many.items, 0..) |v, i| {
            const name = textOf(T, options, v) orelse continue;
            row.add(ui.div(cx, .{ .key = .of(i), .class = &.{&l.chip} }).children(.{
                ui.text(cx, .{ .style = .{ .overflow_x = .hidden, .text_overflow = .ellipsis } }, name),
                if (opts.disabled) null else ui.div(cx, .{
                    .class = &.{&l.chip_close},
                    // Not a Tab stop: Backspace takes the last one away.
                    .a11y = .{ .role = .button, .label = try std.fmt.allocPrint(arena, "Remove {s}", .{name}), .focusable = false },
                    .on_mouse_down_capture = .on(cx, @as(*const C, c), C.keepFocus, .{}),
                    .on_click = .on(cx, @as(*const C, c), C.remove, .{i}),
                }).child(ui.icon(cx, .{}, all.close_icon, .px(12))),
            }));
        }
        break :blk row;
    } else null;

    const h: *const C = c;
    return field_mod.build(cx, .{
        .label = opts.label,
        .placeholder = if (pick == .many and pick.many.items.len > 0) "" else opts.placeholder,
        .description = opts.description,
        .error_text = opts.error_text,
        .check = opts.check,
        .form = opts.form,
        .size = if (@hasField(@TypeOf(opts), "size")) opts.size else .md,
        .disabled = opts.disabled,
        .focus = opts.focus,
        .key = opts.key,
        .class = opts.class,
        .style = opts.style,
        .on_change = .on(cx, h, C.changed, .{}),
        .on_focus = .on(cx, h, C.focused, .{}),
        .on_blur = .on(cx, h, C.blurred, .{}),
        .on_key_down = .on(cx, h, C.keys, .{}),
        .end = ui.div(cx, .{ .on_mouse_down_capture = .on(cx, h, C.openerPressed, .{}) }).child(ui.icon(cx, .{}, all.down_icon, .px(16))),
    }, &k.query, .{
        .a11y = .{ .role = .combo_box, .expanded = k.open },
        .around = chips,
        .popup = popup,
        .box = if (pick == .many) &l.chips_box else null,
        .on_press = .on(cx, h, C.pressed, .{}),
    });
}

fn textOf(comptime T: type, options: []const choice.Option(T), v: T) ?[]const u8 {
    for (options) |o| if (state.same(o.value, v)) return o.text;
    return null;
}

fn list(cx: *RenderCx, comptime T: type, opts: anytype, c: *Core(T), options: []const choice.Option(T), picked: ?T) error{OutOfMemory}!*Element {
    const C = Core(T);
    const all = kit.look(cx);
    const l = &all.forms;
    const arena = cx.build.arena;
    const k = c.k;
    const query = if (k.typed) c.typedText() else "";
    var rows: std.ArrayList(C.Row) = .empty;
    var at: [fuzzy.max_query]u16 = undefined;
    var exact = false;
    for (options, 0..) |o, i| {
        exact = exact or std.ascii.eqlIgnoreCase(o.text, query);
        const score = if (query.len == 0) 0 else (fuzzy.match(query, o.text, &at) orelse continue).score;
        try rows.append(arena, .{ .option = o, .score = score, .order = i });
    }
    std.sort.pdq(C.Row, rows.items, {}, struct {
        fn before(_: void, a: C.Row, b: C.Row) bool {
            return if (a.score != b.score) a.score > b.score else a.order < b.order;
        }
    }.before);
    // The picked option shows, wherever it is among them.
    var start: usize = 0;
    var first: usize = 0;
    if (query.len == 0) if (picked) |v| for (rows.items, 0..) |r, i| if (state.same(r.option.value, v)) {
        if (i >= max_rows) first = i - max_rows / 2;
        start = i - first;
        break;
    };
    const left = rows.items.len - first;
    c.rows = rows.items[first..][0..@min(left, max_rows)];
    c.adds = opts.on_add != null and query.len > 0 and !exact;
    const n = c.count();
    c.active = @min(k.active orelse start, n -| 1);
    if (c.active < c.rows.len and c.rows[c.active].option.disabled) {
        for (c.rows, 0..) |r, i| if (!r.option.disabled) {
            c.active = i;
            break;
        };
    }

    const h: *const C = c;
    const box = ui.div(cx, .{
        .overlay = .{ .gap = .px(5), .margin = .px(8), .past_window = true },
        .class = &.{ &all.menu, &all.select_list },
        .a11y = .{ .role = .list_box, .label = opts.label },
        .on_dismiss = .on(cx, h, C.dismissed, .{}),
        .on_mouse_down_capture = .on(cx, h, C.keepFocus, .{}),
        .on_click = .on(cx, h, C.keepFocus, .{}),
    });
    for (c.rows, 0..) |r, i| {
        const on = if (picked) |v| state.same(r.option.value, v) else c.picks(r.option.value);
        box.add(ui.div(cx, .{
            .key = k.key(i),
            .class = if (r.option.description == null) &.{&l.option} else &.{ &l.option, &all.option_described },
            .selected = i == c.active,
            .disabled = r.option.disabled,
            .a11y = .{ .role = .option, .label = r.option.text, .description = r.option.description, .toggled = if (on) .on else .off, .active = i == c.active, .focusable = false },
            .on_click = .on(cx, h, C.clicked, .{i}),
            .on_mouse_move = .on(cx, h, C.hovered, .{i}),
        }).children(.{
            ui.div(cx, .{ .class = if (r.option.description == null) &.{&all.menu_lead} else &.{ &all.menu_lead, &choice.on_first_line } }).child(if (on) ui.icon(cx, .{}, all.check_icon, .px(14)) else null),
            choice.words(cx, r.option),
        }));
    }
    if (c.adds) {
        const i = c.rows.len;
        box.add(ui.div(cx, .{
            .key = k.key(i),
            .class = &.{&l.option},
            .selected = i == c.active,
            .a11y = .{ .role = .option, .focusable = false },
            .on_click = .on(cx, h, C.clicked, .{i}),
            .on_mouse_move = .on(cx, h, C.hovered, .{i}),
        }).children(.{
            ui.div(cx, .{ .class = &.{&all.menu_lead} }).child(ui.icon(cx, .{}, all.zoom_in_icon, .px(14))),
            try std.fmt.allocPrint(arena, "Add “{s}”", .{query}),
        }));
    }
    if (n == 0) box.add(ui.div(cx, .{ .class = &.{&l.option_empty}, .a11y = .{ .role = .status, .live = .polite } }).child(opts.empty));
    if (left > max_rows) box.add(ui.div(cx, .{ .class = &.{&l.option_empty} }).child(try std.fmt.allocPrint(arena, "{d} more: type to find them", .{left - max_rows})));
    return box;
}
