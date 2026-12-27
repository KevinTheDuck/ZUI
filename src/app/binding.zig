//! How a handler takes what it is given: `(ptr, [*EventCx,] [event,] arguments...)`.

const std = @import("std");
const core = @import("core");
const element = @import("element");
const App = @import("App.zig");
const EventCx = @import("EventCx.zig");

/// Takes what a handler returned: nothing, or an error, which goes to `on_error` and the app
/// goes on.
pub fn heed(app: *App, result: anytype) void {
    if (@typeInfo(@TypeOf(result)) != .error_union) return result;
    result catch |err| if (app.on_error) |f| f(app, err) else std.log.err("a handler failed ({s})", .{@errorName(err)});
}

/// How `f` takes what a handler gives it: `(ptr, [*EventCx,] [event,] args...)`, the event
/// as `P` (`*MouseEvent`, `*const Save`).
pub fn Binding(comptime f: anytype, comptime P: type, comptime Args: type) type {
    const F = @TypeOf(f);
    const pt = @typeInfo(F).@"fn".param_types;
    const args_len = @typeInfo(Args).@"struct".field_names.len;
    const with_cx = pt.len > 1 and pt[1] == *EventCx;
    const at: usize = if (with_cx) 2 else 1;
    if (pt.len < at + args_len or pt.len > at + args_len + 1) @compileError(std.fmt.comptimePrint(
        "handler {s} does not match its {d} bound argument(s): a handler takes (self, [*EventCx,] [event,] arguments...), and .on(cx, self, handler, .{{ arguments }}) binds them",
        .{ @typeName(F), args_len },
    ));
    const with_event = pt.len == at + args_len + 1;
    if (with_event and pt[at] != P) @compileError(if (@typeInfo(pt[at].?) == .pointer)
        "handler " ++ @typeName(F) ++ " takes " ++ @typeName(pt[at].?) ++ ", but this event gives it " ++ @typeName(P)
    else
        "handler " ++ @typeName(F) ++ " takes a " ++ @typeName(pt[at].?) ++ " that is not bound: give its value in .on(cx, self, handler, .{value})");
    return struct {
        pub fn Bound(comptime Ptr: type) type {
            return struct {
                ptr: Ptr,
                app: *App,
                view: core.Id,
                args: Args,

                pub fn call(self: *const @This(), e: P) void {
                    // A handler kept past its render may outlive its view.
                    if (self.app.views.get(self.view) == null) return;
                    if (with_cx) {
                        var evcx: EventCx = .{ .app = self.app, .graph = &self.app.graph, .window = self.app.active_window, .view = self.view };
                        heed(self.app, if (with_event) @call(.auto, f, .{ self.ptr, &evcx, e } ++ self.args) else @call(.auto, f, .{ self.ptr, &evcx } ++ self.args));
                    } else heed(self.app, if (with_event) @call(.auto, f, .{ self.ptr, e } ++ self.args) else @call(.auto, f, .{self.ptr} ++ self.args));
                }
            };
        }
    };
}

/// A handler that calls `f` on `ptr` for the view `of`, with `args` copied into `arena`.
pub fn bind(app: *App, of: core.Id, arena: std.mem.Allocator, comptime E: type, ptr: anytype, comptime f: anytype, args: anytype) error{OutOfMemory}!element.Handler(E) {
    const Bound = Binding(f, *E, @TypeOf(args)).Bound(@TypeOf(ptr));
    comptime std.debug.assert(@alignOf(Bound) <= element.Handler(E).max_align);
    const b = try arena.create(Bound);
    b.* = .{ .ptr = ptr, .app = app, .view = of, .args = args };
    return .{ .ctx = b, .bound = @sizeOf(Bound), .f = struct {
        fn call(ctx: *anyopaque, e: *E) void {
            Bound.call(@ptrCast(@alignCast(ctx)), e);
        }
    }.call };
}

/// The action type a handler takes: its `*const T` parameter.
pub fn ActionOf(comptime f: anytype) type {
    return Given(f) orelse @compileError("action handler " ++ @typeName(@TypeOf(f)) ++ " takes no `*const Action` after (ptr, [*EventCx])");
}

pub fn DropOf(comptime f: anytype) type {
    const D = Given(f) orelse void;
    if (D == void or @typeInfo(D) != .@"struct" or !@hasDecl(D, "Item")) @compileError("drop handler " ++ @typeName(@TypeOf(f)) ++ " takes no `*const Drop(T)` after (ptr, [*EventCx])");
    return D;
}

/// What the `*const` parameter of `f` after (ptr, [*EventCx]) points to.
fn Given(comptime f: anytype) ?type {
    const pt = @typeInfo(@TypeOf(f)).@"fn".param_types;
    const at: usize = if (pt.len > 1 and pt[1] == *EventCx) 2 else 1;
    if (pt.len > at) switch (@typeInfo(pt[at].?)) {
        .pointer => |p| if (p.size == .one and p.attrs.@"const") return p.child,
        else => {},
    };
    return null;
}
