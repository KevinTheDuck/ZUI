//! The value of a control. It is connected with one of three options: `bind`, a pointer to a field
//! that the control writes; `signal`, a pointer to a signal that it reads and sets; or `value` with
//! `on_change`, for an app that updates the value itself. `on_change` is also called when `bind` or
//! `signal` changes.

const std = @import("std");
const reactive = @import("reactive");
const element = @import("element");
const style = @import("style");
const App = @import("app").App;

const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

/// The event passed to `on_change`, with the new value.
pub fn Change(comptime T: type) type {
    return struct { value: T };
}

pub fn State(comptime T: type) type {
    return struct {
        value: ?T = null,
        bind: ?*T = null,
        signal: ?*reactive.Signal(T) = null,
        on_change: ?element.Handler(Change(T)) = null,

        const Self = @This();

        /// Returns the state from the options of a control.
        pub fn of(opts: anytype) Self {
            return .{ .value = opts.value, .bind = opts.bind, .signal = opts.signal, .on_change = opts.on_change };
        }

        pub fn get(self: Self, cx: *RenderCx) ?T {
            if (self.value) |v| return v;
            if (self.bind) |b| return b.*;
            if (self.signal) |s| return s.get(cx);
            return null;
        }

        /// Changes the value: writes `bind` or sets `signal`, then calls `on_change`.
        pub fn write(self: Self, cx: *EventCx, to: T) void {
            if (self.bind) |b| {
                b.* = to;
                cx.notify();
            }
            if (self.signal) |s| s.set(cx, to);
            if (self.on_change) |h| {
                var e: Change(T) = .{ .value = to };
                h.call(&e);
            }
        }

        /// Returns a click handler that sets the value to `to`, or null if the control has no
        /// `bind`, `signal` or `on_change`.
        pub fn setTo(self: Self, cx: *RenderCx, to: T) ?element.Handler(element.MouseEvent) {
            if (self.bind == null and self.signal == null and self.on_change == null) return null;
            const set = cx.build.arena.create(Set) catch {
                cx.build.failed = true;
                return null;
            };
            set.* = .{ .state = self, .to = to };
            return cx.bindHandler(element.MouseEvent, @as(*const Set, set), Set.run, .{});
        }

        const Set = struct {
            state: Self,
            to: T,

            fn run(self: *const Set, cx: *EventCx) void {
                self.state.write(cx, self.to);
            }
        };
    };
}

/// `base`'s parts, then the app's `class`, for a builder, which copies them.
pub fn classes(cx: *RenderCx, base: []const *const style.Style, class: []const *const style.Style) []const *const style.Style {
    if (class.len == 0) return base;
    const out = cx.build.arena.alloc(*const style.Style, base.len + class.len) catch {
        cx.build.failed = true;
        return base;
    };
    @memcpy(out[0..base.len], base);
    @memcpy(out[base.len..], class);
    return out;
}

test "Change carries the new value" {
    const c: Change(u8) = .{ .value = 3 };
    try std.testing.expectEqual(@as(u8, 3), c.value);
}

/// Whether two values are the same by content: strings by their text, not where it lies.
pub fn same(a: anytype, b: @TypeOf(a)) bool {
    const T = @TypeOf(a);
    switch (@typeInfo(T)) {
        .pointer => |p| if (p.size == .slice) {
            if (a.len != b.len) return false;
            for (a, b) |x, y| if (!same(x, y)) return false;
            return true;
        },
        .optional => return if (a) |x| (if (b) |y| same(x, y) else false) else b == null,
        .@"struct" => |s| {
            inline for (s.field_names) |name| if (!same(@field(a, name), @field(b, name))) return false;
            return true;
        },
        .array => {
            for (a, b) |x, y| if (!same(x, y)) return false;
            return true;
        },
        else => {},
    }
    return std.meta.eql(a, b);
}
