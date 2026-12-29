//! A number input with buttons to change the value by a step. Up and Down change the value by one
//! step, and Page Up, Page Down or Shift by ten. A typed value is applied when it is a number
//! within the range. Invalid text is reset when the field loses focus.
//!
//!   kit.numberField(cx, u16, .{ .label = "Port", .bind = &self.port, .min = 1 })
//!   kit.numberField(cx, f32, .{ .label = "Opacity", .bind = &self.opacity, .min = 0, .max = 1, .step = 0.05 })

const std = @import("std");
const reactive = @import("reactive");
const style = @import("style");
const text = @import("text");
const element = @import("element");
const App = @import("app").App;
const Look = @import("Look.zig");
const kit = @import("root.zig");
const field_mod = @import("field.zig");
const state = @import("state.zig");

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub fn Options(comptime T: type) type {
    return struct {
        value: ?T = null,
        bind: ?*T = null,
        signal: ?*reactive.Signal(T) = null,
        /// Called when the value changes, including while typing.
        on_change: ?element.Handler(state.Change(T)) = null,
        /// The minimum value. Defaults to the minimum of the type.
        min: ?T = null,
        /// The maximum value. Defaults to the maximum of the type.
        max: ?T = null,
        step: T = 1,
        /// The number of decimal places. When null, displays as many as necessary.
        decimals: ?u8 = null,
        /// A unit displayed after the number, such as "px" or "%".
        unit: []const u8 = "",
        /// Whether to display the step buttons.
        buttons: bool = true,
        label: ?[]const u8 = null,
        placeholder: []const u8 = "",
        description: ?[]const u8 = null,
        error_text: ?[]const u8 = null,
        size: Look.Size = .md,
        disabled: bool = false,
        focus: Element.Key = .none,
        key: Element.Key = .none,
        class: []const *const style.Style = &.{},
        style: ?style.Style = null,
    };
}

fn Kept(comptime T: type) type {
    return struct {
        field: text.Field = .{},
        /// What the text was last written from or read as.
        shown: ?T = null,
        /// The decimal separator it was written with.
        point: u8 = 0,

        pub fn deinit(self: *@This(), app: *App) void {
            self.field.deinit(app);
        }
    };
}

fn Number(comptime T: type) type {
    return struct {
        kept: *Kept(T),
        input: Element.Key,
        state: state.State(T),
        min: T,
        max: T,
        step: T,
        decimals: ?u8,

        const Self = @This();
        const float = @typeInfo(T) == .float;

        fn set(self: *const Self, cx: *EventCx, to: T) void {
            if (self.kept.shown) |s| if (s == to) return;
            self.kept.shown = to;
            self.state.write(cx, to);
        }

        fn write(self: *const Self, app: *App, v: T) void {
            var buf: [400]u8 = undefined;
            self.kept.shown = v;
            self.kept.point = app.locale.decimal;
            self.kept.field.set(app, print(&buf, v, self.decimals, app.locale.decimal)) catch {};
        }

        fn by(self: *const Self, cx: *EventCx, n: i32) void {
            const from = self.typed(cx.app) orelse self.kept.shown orelse self.min;
            const to = std.math.clamp(plus(from, self.step, n), self.min, self.max);
            self.set(cx, to);
            self.write(cx.app, to);
            self.kept.field.selectAll();
            cx.notify();
        }

        /// The number the text is, in the range or not.
        fn typed(self: *const Self, app: *const App) ?T {
            return parse(T, self.kept.field.text(), app.locale.decimal);
        }

        fn changed(self: *const Self, cx: *EventCx) void {
            const v = self.typed(cx.app) orelse return;
            // Not yet: 5 on the way to 50, where 10 is the least.
            if (v < self.min or v > self.max) return;
            self.set(cx, v);
        }

        fn settle(self: *const Self, cx: *EventCx) void {
            const old = self.kept.shown orelse return;
            const v = std.math.clamp(self.typed(cx.app) orelse old, self.min, self.max);
            self.set(cx, v);
            self.write(cx.app, v);
            cx.notify();
        }

        fn keys(self: *const Self, cx: *EventCx, e: *element.KeyEvent) void {
            const mods: u8 = @bitCast(e.mods);
            const shift: u8 = @bitCast(@TypeOf(e.mods){ .shift = true });
            if (mods & ~shift != 0) return;
            const n: i32 = if (mods != 0) 10 else 1;
            switch (e.code) {
                .up => self.by(cx, n),
                .down => self.by(cx, -n),
                .page_up => self.by(cx, 10),
                .page_down => self.by(cx, -10),
                else => return,
            }
            e.stop();
        }

        /// The button leaves focus in the field.
        fn pressed(self: *const Self, cx: *EventCx, e: *element.MouseEvent) void {
            e.stop();
            cx.refocus(self.input);
        }

        fn plus(v: T, step: T, n: i32) T {
            if (float) {
                const x = v + step * @as(T, @floatFromInt(n));
                // 0.1 and 0.2 make 0.3, not 0.30000000000000004.
                const fine: T = if (T == f32) 1e6 else 1e9;
                return if (@abs(x) < 1e6 and @abs(step) * fine >= 1) @round(x * fine) / fine else x;
            }
            const x = @as(i256, v) + @as(i256, step) * n;
            return @intCast(std.math.clamp(x, std.math.minInt(T), std.math.maxInt(T)));
        }
    };
}

fn print(buf: []u8, v: anytype, decimals: ?u8, point: u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    if (@typeInfo(@TypeOf(v)) == .float) {
        (if (decimals) |d| w.printFloat(v, .{ .mode = .decimal, .precision = d }) else w.print("{d}", .{v})) catch {};
    } else w.print("{d}", .{v}) catch {};
    if (point != '.') if (std.mem.findScalar(u8, w.buffered(), '.')) |i| {
        buf[i] = point;
    };
    return w.buffered();
}

/// The number `s` is, with the decimal mark `point` or a dot.
fn parse(comptime T: type, s: []const u8, point: u8) ?T {
    var buf: [64]u8 = undefined;
    const t = std.mem.trim(u8, s, " \t");
    if (t.len == 0 or t.len > buf.len) return null;
    var digits = false;
    for (t, 0..) |c, i| {
        buf[i] = if (c == point) '.' else c;
        switch (buf[i]) {
            '0'...'9' => digits = true,
            '-', '+' => if (i != 0) return null,
            '.' => if (@typeInfo(T) != .float) return null,
            else => return null,
        }
    }
    if (!digits) return null;
    if (@typeInfo(T) == .float) {
        const v = std.fmt.parseFloat(T, buf[0..t.len]) catch return null;
        return if (std.math.isFinite(v)) v else null;
    }
    return std.fmt.parseInt(T, buf[0..t.len], 10) catch null;
}

pub fn numberField(cx: *RenderCx, comptime T: type, opts: Options(T)) *Element {
    const float = @typeInfo(T) == .float;
    const l = kit.look(cx);
    const k = cx.state(Kept(T), opts.key);
    const n = cx.build.arena.create(Number(T)) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    const min = opts.min orelse if (float) -std.math.floatMax(T) else std.math.minInt(T);
    n.* = .{
        .kept = k,
        .input = if (opts.focus != .none) opts.focus else field_mod.inputKey(k),
        .state = .of(opts),
        .min = min,
        .max = @max(min, opts.max orelse if (float) std.math.floatMax(T) else std.math.maxInt(T)),
        .step = opts.step,
        .decimals = opts.decimals,
    };
    const now = n.state.get(cx) orelse k.shown orelse std.math.clamp(@as(T, 0), n.min, n.max);
    if (k.shown == null or k.shown.? != now or k.point != cx.app.locale.decimal) n.write(cx.app, now);

    const steps = if (!opts.buttons) null else ui.div(cx, .{ .class = &.{&l.forms.steps} }).children(.{
        stepButton(cx, T, n, 1, opts.disabled or now >= n.max),
        stepButton(cx, T, n, -1, opts.disabled or now <= n.min),
    });
    return field_mod.build(cx, .{
        .label = opts.label,
        .placeholder = opts.placeholder,
        .description = opts.description,
        .error_text = opts.error_text,
        .size = opts.size,
        .disabled = opts.disabled,
        // Phones' number keys have no minus.
        .keyboard = if (n.min < 0) .text else if (@typeInfo(T) == .float) .decimal else .digits,
        .focus = n.input,
        .key = opts.key,
        .class = opts.class,
        .style = opts.style,
        .end = if (opts.unit.len == 0) steps else ui.div(cx, .{ .class = &.{&end} }).children(.{ ui.text(cx, .{}, opts.unit), steps }),
        .on_change = .on(cx, @as(*const Number(T), n), Number(T).changed, .{}),
        .on_submit = .on(cx, @as(*const Number(T), n), Number(T).settle, .{}),
        .on_blur = .on(cx, @as(*const Number(T), n), Number(T).settle, .{}),
        .on_key_down = .on(cx, @as(*const Number(T), n), Number(T).keys, .{}),
    }, &k.field, .{ .a11y = .{
        .role = .spin_button,
        .range = .{ .value = toF32(now), .min = toF32(n.min), .max = toF32(n.max), .step = toF32(opts.step) },
    } });
}

const end: style.Style = .{ .display = .flex, .align_items = .center, .gap = .px(8), .align_self = .stretch };

fn toF32(v: anytype) f32 {
    return if (@typeInfo(@TypeOf(v)) == .float) @floatCast(v) else @floatFromInt(v);
}

fn stepButton(cx: *RenderCx, comptime T: type, n: *const Number(T), by: i32, disabled: bool) *Element {
    const l = kit.look(cx);
    return ui.div(cx, .{
        .class = &.{&l.forms.step},
        .disabled = disabled,
        // Not a Tab stop: the field's keys step it.
        .a11y = .{ .role = .button, .label = if (by > 0) "Increase" else "Decrease", .focusable = false },
        .on_mouse_down_capture = .on(cx, n, Number(T).pressed, .{}),
        .on_click = .on(cx, n, Number(T).by, .{by}),
    }).child(ui.icon(cx, .{}, if (by > 0) l.up_icon else l.down_icon, .px(12)));
}

test "numbers print and read back, in either decimal mark" {
    const testing = std.testing;
    var buf: [400]u8 = undefined;
    try testing.expectEqualStrings("0,25", print(&buf, @as(f32, 0.25), null, ','));
    try testing.expectEqualStrings("1.50", print(&buf, @as(f64, 1.5), 2, '.'));
    try testing.expectEqualStrings("-7", print(&buf, @as(i8, -7), null, ','));
    try testing.expectEqual(@as(?f32, 0.25), parse(f32, " 0,25 ", ','));
    try testing.expectEqual(@as(?f32, 0.25), parse(f32, "0.25", ','));
    try testing.expectEqual(@as(?u8, 12), parse(u8, "+12", '.'));
    for ([_][]const u8{ "", "-", "1e5", "inf", "nan", "0x1", "1-2", "1 2", "1..2", "." }) |bad| try testing.expectEqual(null, parse(f64, bad, '.'));
    for ([_][]const u8{ "256", "-1", "1.0" }) |bad| try testing.expectEqual(null, parse(u8, bad, '.'));
    const F = Number(f64);
    var v: f64 = 0;
    for (0..10) |_| v = F.plus(v, 0.1, 1);
    try testing.expectEqual(@as(f64, 1), v);
    try testing.expectEqual(@as(u8, 255), Number(u8).plus(250, 1, 10));
    try testing.expectEqual(@as(u64, std.math.maxInt(u64)), Number(u64).plus(std.math.maxInt(u64), 1, 1));
}
