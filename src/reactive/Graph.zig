//! Signals, derived values and the observers that read them (views, effects), as Vue tracks
//! them: reading records an edge from the reader to the value, a write dirties the readers, and
//! a reader's edges are rebuilt each time it runs, so a branch that stops reading a value stops
//! depending on it. Derived values are pulled: a write marks what depends on them as needing a
//! check, and a check recomputes them, rerunning a reader only if a value it read changed
//! (Reactively's clean/check/dirty colouring).
//!
//! Reads never fail: a node or edge that cannot be allocated is reported by `end`, which leaves
//! its reader dirty.

const std = @import("std");
const core = @import("core");
const Id = core.Id;

const Graph = @This();

gpa: std.mem.Allocator,
nodes: core.SlotMap(Node) = .empty,
/// Each "reader read value" edge, in its reader's `deps` and in its value's list of readers.
edges: std.ArrayList(Edge) = .empty,
/// Edges free for reuse, linked through `next`.
free_edges: u32 = no_edge,
/// The reader whose reads are being recorded.
current: Id = .none,
pending_head: Id = .none,
pending_tail: Id = .none,
/// Counts the outermost flushes, and how deep the one under way is.
flush_id: u32 = 0,
flushing: u32 = 0,

const State = enum(u2) { clean, check, dirty };
const Kind = enum { source, derived, observer };

/// An observer's reaction once a value it read changed.
pub const Run = *const fn (ctx: *anyopaque, graph: *Graph, id: Id) error{OutOfMemory}!void;
/// Computes a derived value in place and says whether it changed.
const Recompute = *const fn (ctx: *anyopaque, graph: *Graph) bool;

const Node = struct {
    kind: Kind,
    state: State,
    /// The edges of what it read, in order.
    deps: std.ArrayList(u32) = .empty,
    /// The first and last edge of its readers, so dropping one costs the same with many.
    subs_head: u32 = no_edge,
    subs_tail: u32 = no_edge,
    /// The reader and run that last read it, so a value read again in a run adds no edge.
    read_by: Id = .none,
    read_run: u32 = 0,
    /// Times it began recording reads.
    runs: u32 = 0,
    ctx: ?*anyopaque = null,
    recompute: ?Recompute = null,
    run: ?Run = null,
    queued: bool = false,
    visiting: bool = false,
    /// A read of this run could not be recorded.
    failed: bool = false,
    /// The flush that last ran it, and how often it did.
    flushed: u32 = 0,
    flush_runs: u32 = 0,
    prev: Id = .none,
    next: Id = .none,
};

const Edge = struct {
    /// `.none` once the value is removed; the reader drops the edge when it runs again.
    dep: Id,
    sub: Id,
    /// Neighbours in the value's list of readers.
    prev: u32 = no_edge,
    next: u32 = no_edge,
};

const no_edge = std.math.maxInt(u32);

pub fn init(gpa: std.mem.Allocator) Graph {
    return .{ .gpa = gpa };
}

pub fn deinit(g: *Graph) void {
    // Removed nodes keep empty lists, so every slot can be freed.
    for (g.nodes.slots.items) |*slot| slot.value.deps.deinit(g.gpa);
    g.nodes.deinit(g.gpa);
    g.edges.deinit(g.gpa);
}

/// A reader that `run` is called for, from `flush`, once a value it read changed. It starts
/// dirty, so the first `flush` runs it.
pub fn observer(g: *Graph, ctx: *anyopaque, run: Run) error{OutOfMemory}!Id {
    const id = try g.nodes.insert(g.gpa, .{ .kind = .observer, .state = .dirty, .ctx = ctx, .run = run });
    g.enqueue(id);
    return id;
}

/// An observer that reruns `f` whenever a value it read changed (Vue's `watchEffect`).
pub fn effect(g: *Graph, comptime Ctx: type, ctx: *Ctx, comptime f: fn (*Ctx, *Graph) void) error{OutOfMemory}!Id {
    const run = struct {
        fn run(p: *anyopaque, graph: *Graph, id: Id) error{OutOfMemory}!void {
            const prev = graph.begin(id);
            f(@ptrCast(@alignCast(p)), graph);
            try graph.end(prev);
        }
    }.run;
    return g.observer(ctx, run);
}

/// Drops a node and its edges; its readers become dirty.
pub fn remove(g: *Graph, id: Id) void {
    const n = g.nodes.get(id) orelse return;
    for (n.deps.items) |e| g.dropEdge(e);
    // Its readers keep their edges to it, marked gone, until they run again.
    var e = n.subs_head;
    while (e != no_edge) {
        const edge = &g.edges.items[e];
        e = edge.next;
        edge.dep = .none;
        edge.prev = no_edge;
        edge.next = no_edge;
        g.mark(edge.sub, .dirty);
    }
    if (n.queued) g.unlink(id);
    n.deps.deinit(g.gpa);
    n.deps = .empty;
    n.subs_head = no_edge;
    n.subs_tail = no_edge;
    _ = g.nodes.remove(id);
}

/// Starts recording `id`'s reads, replacing the edges it had; returns the reader to restore.
pub fn begin(g: *Graph, id: Id) Id {
    if (g.nodes.get(id)) |n| {
        for (n.deps.items) |e| g.dropEdge(e);
        n.deps.clearRetainingCapacity();
        n.runs +%= 1;
        n.failed = false;
    }
    const prev = g.current;
    g.current = id;
    return prev;
}

/// Ends the reads `begin` started. If one could not be recorded, the reader stays dirty, and
/// an observer runs again with the next `flush`.
pub fn end(g: *Graph, prev: Id) error{OutOfMemory}!void {
    const id = g.current;
    g.current = prev;
    const n = g.nodes.get(id) orelse return;
    if (n.failed) {
        n.failed = false;
        n.state = .dirty;
        if (n.kind == .observer) g.enqueue(id);
        return error.OutOfMemory;
    }
    n.state = .clean;
    if (n.queued) g.unlink(id);
}

/// Whether observer `id` must run: some value it read changed, after recomputing the derived
/// values between them.
pub fn stale(g: *Graph, id: Id) bool {
    g.fresh(id);
    const n = g.nodes.get(id) orelse return false;
    return n.state == .dirty;
}

/// How often one observer runs in a flush before it is taken to change what it reads.
const max_flush_runs = 100;

/// Runs the observers whose values changed, until none is left. One that keeps changing what
/// it reads is stopped, and logged. Out of memory, those not run yet run with the next flush.
pub fn flush(g: *Graph) error{OutOfMemory}!void {
    if (g.flushing == 0) g.flush_id +%= 1;
    g.flushing += 1;
    defer g.flushing -= 1;
    while (g.pop()) |id| {
        if (!g.stale(id)) continue;
        const n = g.nodes.get(id) orelse continue;
        if (n.flushed != g.flush_id) n.flush_runs = 0;
        n.flushed = g.flush_id;
        n.flush_runs += 1;
        if (n.flush_runs > max_flush_runs) {
            std.log.warn("an observer changed what it reads {d} times in a row: stopped", .{max_flush_runs});
            n.state = .clean;
            continue;
        }
        n.run.?(n.ctx.?, g, id) catch |err| {
            if (g.nodes.get(id)) |again| if (again.state == .dirty) g.enqueue(id);
            return err;
        };
    }
}

fn create(g: *Graph, node: Node) Id {
    return g.nodes.insert(g.gpa, node) catch {
        g.fail();
        return .none;
    };
}

/// Notes that a read of the current reader was not recorded.
fn fail(g: *Graph) void {
    if (g.nodes.get(g.current)) |n| n.failed = true;
}

/// Records that the current reader read `dep`.
fn read(g: *Graph, dep: Id) void {
    const reader = g.nodes.get(g.current) orelse return;
    const d = g.nodes.get(dep) orelse return;
    // A reader in between (a derived value it pulled) may read it too; then it gets a second
    // edge, which costs nothing but its memory.
    if (d.read_by == g.current and d.read_run == reader.runs) return;
    const e = g.newEdge(dep, g.current) catch {
        g.fail();
        return;
    };
    reader.deps.append(g.gpa, e) catch {
        g.freeEdge(e);
        g.fail();
        return;
    };
    const edge = &g.edges.items[e];
    edge.prev = d.subs_tail;
    if (d.subs_tail != no_edge) g.edges.items[d.subs_tail].next = e else d.subs_head = e;
    d.subs_tail = e;
    d.read_by = g.current;
    d.read_run = reader.runs;
}

fn newEdge(g: *Graph, dep: Id, sub: Id) error{OutOfMemory}!u32 {
    const e = if (g.free_edges != no_edge) blk: {
        const e = g.free_edges;
        g.free_edges = g.edges.items[e].next;
        break :blk e;
    } else blk: {
        if (g.edges.items.len == no_edge) return error.OutOfMemory;
        try g.edges.append(g.gpa, undefined);
        break :blk @as(u32, @intCast(g.edges.items.len - 1));
    };
    g.edges.items[e] = .{ .dep = dep, .sub = sub };
    return e;
}

fn freeEdge(g: *Graph, e: u32) void {
    g.edges.items[e] = .{ .dep = .none, .sub = .none, .next = g.free_edges };
    g.free_edges = e;
}

/// Takes edge `e` out of its value's list of readers and frees it.
fn dropEdge(g: *Graph, e: u32) void {
    const edge = g.edges.items[e];
    if (g.nodes.get(edge.dep)) |d| {
        if (edge.prev != no_edge) g.edges.items[edge.prev].next = edge.next else d.subs_head = edge.next;
        if (edge.next != no_edge) g.edges.items[edge.next].prev = edge.prev else d.subs_tail = edge.prev;
    }
    g.freeEdge(e);
}

/// The readers of a node, first to last.
const Readers = struct {
    edges: []const Edge,
    at: u32,

    fn next(it: *Readers) ?Id {
        if (it.at == no_edge) return null;
        const e = it.edges[it.at];
        it.at = e.next;
        return e.sub;
    }
};

fn readers(g: *const Graph, n: *const Node) Readers {
    return .{ .edges = g.edges.items, .at = n.subs_head };
}

fn changed(g: *Graph, id: Id) void {
    const n = g.nodes.get(id) orelse return;
    var it = g.readers(n);
    while (it.next()) |sub| g.mark(sub, .dirty);
}

fn mark(g: *Graph, id: Id, state: State) void {
    const n = g.nodes.get(id) orelse return;
    if (@backingInt(n.state) >= @backingInt(state)) return;
    if (n.state == .clean and n.kind == .observer) g.enqueue(id);
    n.state = state;
    var it = g.readers(n);
    while (it.next()) |sub| g.mark(sub, .check);
}

/// Brings `id` up to date: recomputes the derived values it read, then itself if derived and
/// one of them changed.
fn fresh(g: *Graph, id: Id) void {
    var n = g.nodes.get(id) orelse return;
    if (n.visiting) return;
    n.visiting = true;
    defer if (g.nodes.get(id)) |cur| {
        cur.visiting = false;
    };
    if (n.state == .check) {
        var i: usize = 0;
        while (i < n.deps.items.len) : (i += 1) {
            g.fresh(g.edges.items[n.deps.items[i]].dep);
            // Recomputing can create nodes, which moves them.
            n = g.nodes.get(id) orelse return;
            if (n.state == .dirty) break;
        }
        if (n.state == .check) n.state = .clean;
    }
    if (n.state != .dirty or n.kind != .derived) return;
    const prev = g.begin(id);
    const differs = n.recompute.?(n.ctx.?, g);
    g.end(prev) catch g.fail();
    if (!differs) return;
    const after = g.nodes.get(id) orelse return;
    var it = g.readers(after);
    while (it.next()) |sub| {
        if (g.nodes.get(sub)) |s| {
            if (s.state == .clean and s.kind == .observer) g.enqueue(sub);
            s.state = .dirty;
        }
    }
}

fn enqueue(g: *Graph, id: Id) void {
    const n = g.nodes.get(id).?;
    if (n.queued) return;
    n.queued = true;
    n.prev = g.pending_tail;
    n.next = .none;
    if (g.nodes.get(g.pending_tail)) |tail| tail.next = id else g.pending_head = id;
    g.pending_tail = id;
}

fn pop(g: *Graph) ?Id {
    const id = g.pending_head;
    if (g.nodes.get(id) == null) return null;
    g.unlink(id);
    return id;
}

fn unlink(g: *Graph, id: Id) void {
    const n = g.nodes.get(id) orelse return;
    if (!n.queued) return;
    if (g.nodes.get(n.prev)) |p| p.next = n.next else g.pending_head = n.next;
    if (g.nodes.get(n.next)) |x| x.prev = n.prev else g.pending_tail = n.prev;
    n.queued = false;
    n.prev = .none;
    n.next = .none;
}

/// The graph of a context: a `*Graph`, a pointer with `graph: Graph` or `graph: *Graph`,
/// or a pointer with `app: *App` (such as `*EventCx`).
/// The graph to change signals in.
fn writeTo(cx: anytype) *Graph {
    if (@typeInfo(@TypeOf(cx)) == .pointer and @hasDecl(@typeInfo(@TypeOf(cx)).pointer.child, "only_reads"))
        @compileError("signals change in event handlers, not in render: a view that changes what it reads would render forever");
    return graphOf(cx);
}

fn graphOf(cx: anytype) *Graph {
    if (@TypeOf(cx) == *Graph) return cx;
    const Child = @typeInfo(@TypeOf(cx)).pointer.child;
    if (@hasField(Child, "graph")) return if (@TypeOf(cx.graph) == *Graph) cx.graph else &cx.graph;
    if (@hasField(Child, "app")) return &cx.app.graph;
    @compileError("expected *Graph, context with .graph, or context with .app, got " ++ @typeName(@TypeOf(cx)));
}

/// Whether a write of `b` over `a` changes nothing: `eql` where the type has it, content
/// equality for slices, optionals, arrays, tagged unions, and structs, else plain equality.
pub fn same(comptime T: type, a: T, b: T) bool {
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            if (@hasDecl(T, "eql")) return a.eql(b);
            if (info.layout == .@"packed") return a == b;
            inline for (info.field_names) |fname| {
                if (!same(@FieldType(T, fname), @field(a, fname), @field(b, fname))) return false;
            }
            return true;
        },
        .@"union" => |info| {
            if (@hasDecl(T, "eql")) return a.eql(b);
            if (info.tag_type == null) return std.meta.eql(a, b);
            const tag_a = std.meta.activeTag(a);
            if (tag_a != std.meta.activeTag(b)) return false;
            switch (a) {
                inline else => |va, tag| {
                    const F = @FieldType(T, @tagName(tag));
                    return if (F == void) true else same(F, va, @field(b, @tagName(tag)));
                },
            }
        },
        .@"enum" => {
            if (@hasDecl(T, "eql")) return a.eql(b);
            return a == b;
        },
        .pointer => |info| {
            if (info.size != .slice) return a == b;
            if (a.len != b.len) return false;
            if (a.ptr == b.ptr) return true;
            if (info.child == u8) return std.mem.eql(u8, a, b);
            for (a, b) |x, y| if (!same(info.child, x, y)) return false;
            return true;
        },
        .optional => |info| {
            if (a) |av| {
                if (b) |bv| return same(info.child, av, bv);
                return false;
            }
            return b == null;
        },
        .array => |info| {
            for (a, b) |x, y| if (!same(info.child, x, y)) return false;
            return true;
        },
        else => return std.meta.eql(a, b),
    }
}

/// An observable value. Views that read it with `get` render again when it changes. Can be declared
/// as a field with an initial value: `count: Signal(u32) = .init(0)`.
pub fn Signal(comptime T: type) type {
    return struct {
        const Self = @This();
        pub const reactive_node = {};

        value: T,
        node: Id = .none,

        pub fn init(value: T) Self {
            return .{ .value = value };
        }

        /// Returns the value and subscribes the view being rendered.
        pub fn get(self: *Self, cx: anytype) T {
            const g = graphOf(cx);
            if (g.current == .none) return self.value;
            if (self.node == .none) self.node = g.create(.{ .kind = .source, .state = .clean });
            g.read(self.node);
            return self.value;
        }

        /// Returns the value without subscribing.
        pub fn peek(self: *const Self) T {
            return self.value;
        }

        pub fn set(self: *Self, cx: anytype, value: T) void {
            if (same(T, self.value, value)) return;
            self.value = value;
            writeTo(cx).changed(self.node);
        }

        /// Notifies subscribers unconditionally. Use it after modifying the value in place.
        pub fn notify(self: *Self, cx: anytype) void {
            writeTo(cx).changed(self.node);
        }

        /// Sets the value to `f(value)`.
        pub fn update(self: *Self, cx: anytype, comptime f: fn (T) T) void {
            self.set(cx, f(self.value));
        }

        /// Sets the value to `f(value, arg)`.
        pub fn updateWith(self: *Self, cx: anytype, arg: anytype, comptime f: fn (T, @TypeOf(arg)) T) void {
            self.set(cx, f(self.value, arg));
        }

        /// Calls `f` with a pointer to the value, then notifies subscribers.
        pub fn mutate(self: *Self, cx: anytype, comptime f: fn (*T) void) void {
            f(&self.value);
            self.notify(cx);
        }

        /// Calls `f` with a pointer to the value and `arg`, then notifies subscribers.
        pub fn mutateWith(self: *Self, cx: anytype, arg: anytype, comptime f: fn (*T, @TypeOf(arg)) void) void {
            f(&self.value, arg);
            self.notify(cx);
        }

        /// Inverts a boolean value and notifies subscribers.
        pub fn toggle(self: *Self, cx: anytype) void {
            comptime if (T != bool) @compileError("Signal.toggle requires Signal(bool)");
            self.set(cx, !self.value);
        }

        pub fn deinit(self: *Self, g: *Graph) void {
            g.remove(self.node);
            self.node = .none;
        }
    };
}

/// A value computed from signals. It is cached and computed again on the first read after a
/// dependency changes. Declared as a field of the struct its function takes: `total: Derived(u32) =
/// .of(Cart, "total", Cart.sum)`.
pub fn Derived(comptime T: type) type {
    return struct {
        const Self = @This();
        pub const reactive_node = {};

        compute: *const fn (*Self, *Graph) T,
        value: T = undefined,
        valid: bool = false,
        /// Being computed without a node, for want of memory.
        bare: bool = false,
        node: Id = .none,

        pub fn of(comptime Owner: type, comptime field: []const u8, comptime f: fn (*Owner, *Graph) T) Self {
            const compute = struct {
                fn compute(d: *Self, g: *Graph) T {
                    const owner: *Owner = @alignCast(@fieldParentPtr(field, d));
                    return f(owner, g);
                }
            }.compute;
            return .{ .compute = compute };
        }

        /// Returns the value, computing it if a dependency changed. A value that depends on itself
        /// returns its previous result and logs a warning.
        pub fn get(self: *Self, cx: anytype) T {
            const g = graphOf(cx);
            if (self.node == .none) {
                self.node = g.create(.{ .kind = .derived, .state = .dirty, .ctx = self, .recompute = recompute });
                // Without a node, compute under the reader so it still sees the sources.
                if (self.node == .none) {
                    if (self.bare) return cyclic(T);
                    self.bare = true;
                    defer self.bare = false;
                    return self.compute(self, g);
                }
            }
            g.fresh(self.node);
            if (!self.valid) return cyclic(T);
            g.read(self.node);
            return self.value;
        }

        pub fn deinit(self: *Self, g: *Graph) void {
            g.remove(self.node);
            self.node = .none;
            self.valid = false;
        }

        fn recompute(ctx: *anyopaque, g: *Graph) bool {
            const self: *Self = @ptrCast(@alignCast(ctx));
            const value = self.compute(self, g);
            const differs = !self.valid or !same(T, self.value, value);
            self.value = value;
            self.valid = true;
            return differs;
        }
    };
}

/// What a derived value that reads itself before it has one gets.
fn cyclic(comptime T: type) T {
    if (comptime !hasEmpty(T)) std.debug.panic("a derived " ++ @typeName(T) ++ " reads itself before it has a value", .{});
    std.log.warn("a derived {s} reads itself before it has a value", .{@typeName(T)});
    return emptyOf(T);
}

fn hasEmpty(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int, .float, .bool, .optional, .void => true,
        .@"enum" => |e| e.field_names.len > 0,
        .pointer => |p| p.size == .slice,
        .array => |a| hasEmpty(a.child),
        .@"struct" => |s| for (s.field_types) |F| {
            if (!hasEmpty(F)) break false;
        } else true,
        else => false,
    };
}

fn emptyOf(comptime T: type) T {
    switch (@typeInfo(T)) {
        .int, .float => return 0,
        .bool => return false,
        .optional => return null,
        .void => return {},
        .@"enum" => |e| return @field(T, e.field_names[0]),
        .pointer => return &.{},
        .array => |a| return @splat(emptyOf(a.child)),
        .@"struct" => |s| {
            var out: T = undefined;
            inline for (s.field_names) |name| @field(out, name) = emptyOf(@FieldType(T, name));
            return out;
        },
        else => comptime unreachable,
    }
}

/// Releases the nodes of every `Signal` and `Derived` in `owner`: its fields, and those of the
/// structs, arrays and optionals in it, but nothing behind a pointer.
pub fn release(g: *Graph, owner: anytype) void {
    const Owner = @TypeOf(owner.*);
    @setEvalBranchQuota(1_000_000);
    if (comptime !holdsNodes(Owner)) return;
    switch (@typeInfo(Owner)) {
        .@"struct" => |s| {
            if (@hasDecl(Owner, "reactive_node")) return owner.deinit(g);
            inline for (s.field_names) |name| {
                if (comptime holdsNodes(@FieldType(Owner, name))) release(g, &@field(owner, name));
            }
        },
        .array => for (owner) |*x| release(g, x),
        .optional => if (owner.*) |*x| release(g, x),
        else => comptime unreachable,
    }
}

/// Whether a `T` has signals of its own, however deep.
fn holdsNodes(comptime T: type) bool {
    // Views are large: a branch for each field of all they hold.
    @setEvalBranchQuota(1_000_000);
    return switch (@typeInfo(T)) {
        .@"struct" => |s| blk: {
            if (@hasDecl(T, "reactive_node")) break :blk true;
            if (s.layout == .@"packed") break :blk false;
            for (s.field_names) |name| if (holdsNodes(@FieldType(T, name))) break :blk true;
            break :blk false;
        },
        .array => |a| holdsNodes(a.child),
        .optional => |o| holdsNodes(o.child),
        else => false,
    };
}

const testing = std.testing;

const Counter = struct {
    count: Signal(i32) = .init(0),
    step: Signal(i32) = .init(1),
    doubled: Derived(i32) = .of(Counter, "doubled", double),
    parity: Derived(bool) = .of(Counter, "parity", even),
    computed: u32 = 0,

    fn double(c: *Counter, g: *Graph) i32 {
        c.computed += 1;
        return c.count.get(g) * 2;
    }

    fn even(c: *Counter, g: *Graph) bool {
        return @rem(c.doubled.get(g), 4) == 0;
    }
};

const Probe = struct {
    counter: *Counter,
    runs: u32 = 0,
    seen: i32 = 0,
    use_step: bool = true,

    fn readCount(p: *Probe, g: *Graph) void {
        p.runs += 1;
        p.seen = p.counter.count.get(g);
        if (p.use_step) p.seen += p.counter.step.get(g);
    }

    fn readParity(p: *Probe, g: *Graph) void {
        p.runs += 1;
        p.seen = @intFromBool(p.counter.parity.get(g));
    }
};

test "an effect reruns when a value it read changes, not when it is written unchanged" {
    var g: Graph = .init(testing.allocator);
    defer g.deinit();
    var c: Counter = .{};
    defer release(&g, &c);
    var p: Probe = .{ .counter = &c };
    _ = try g.effect(Probe, &p, Probe.readCount);
    try g.flush();
    try testing.expectEqual(1, p.runs);
    c.count.set(&g, 5);
    try g.flush();
    try testing.expectEqual(2, p.runs);
    try testing.expectEqual(6, p.seen);
    c.count.set(&g, 5);
    try g.flush();
    try testing.expectEqual(2, p.runs);
}

test "a branch that stops reading a signal stops depending on it" {
    var g: Graph = .init(testing.allocator);
    defer g.deinit();
    var c: Counter = .{};
    defer release(&g, &c);
    var p: Probe = .{ .counter = &c };
    _ = try g.effect(Probe, &p, Probe.readCount);
    try g.flush();
    p.use_step = false;
    c.count.set(&g, 1);
    try g.flush();
    try testing.expectEqual(2, p.runs);
    c.step.set(&g, 7);
    try g.flush();
    try testing.expectEqual(2, p.runs);
}

test "derived values are lazy, memoized, and rerun readers only when they change" {
    var g: Graph = .init(testing.allocator);
    defer g.deinit();
    var c: Counter = .{};
    defer release(&g, &c);
    try testing.expectEqual(0, c.computed);
    var p: Probe = .{ .counter = &c };
    _ = try g.effect(Probe, &p, Probe.readParity);
    try g.flush();
    try testing.expectEqual(1, p.runs);
    try testing.expectEqual(1, c.computed);
    try testing.expectEqual(0, c.doubled.get(&g));
    try testing.expectEqual(1, c.computed);
    // 0 → 2: doubled 0 → 4, still divisible by 4, so the reader of parity does not rerun.
    c.count.set(&g, 2);
    try g.flush();
    try testing.expectEqual(2, c.computed);
    try testing.expectEqual(1, p.runs);
    c.count.set(&g, 3);
    try g.flush();
    try testing.expectEqual(2, p.runs);
    try testing.expectEqual(0, p.seen);
}

test "removing a signal dirties its readers and leaves no stale edges" {
    var g: Graph = .init(testing.allocator);
    defer g.deinit();
    var c: Counter = .{};
    var p: Probe = .{ .counter = &c };
    const e = try g.effect(Probe, &p, Probe.readCount);
    try g.flush();
    release(&g, &c);
    try testing.expect(g.stale(e));
    g.remove(e);
    try testing.expectEqual(0, g.nodes.len);
    try testing.expectEqual(null, g.pop());
}

test "reads outside a reader are not tracked and make no nodes" {
    var g: Graph = .init(testing.allocator);
    defer g.deinit();
    var c: Counter = .{};
    try testing.expectEqual(0, c.count.get(&g));
    c.count.set(&g, 3);
    try testing.expectEqual(3, c.count.peek());
    try testing.expectEqual(0, g.nodes.len);
}

test "a failed allocation while reading leaves the reader dirty and is reported" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var g: Graph = .init(failing.allocator());
    defer g.deinit();
    var c: Counter = .{};
    defer release(&g, &c);
    var p: Probe = .{ .counter = &c };
    const e = try g.effect(Probe, &p, Probe.readCount);
    failing.fail_index = failing.alloc_index;
    try testing.expectError(error.OutOfMemory, g.flush());
    try testing.expect(g.stale(e));
}

test "eagerly cleaned observer does not form a queue cycle on subsequent write" {
    var g: Graph = .init(testing.allocator);
    defer g.deinit();
    var c: Counter = .{};
    defer release(&g, &c);
    var p: Probe = .{ .counter = &c };
    const obs = try g.observer(&p, struct {
        fn run(ctx: *anyopaque, graph: *Graph, id: Id) error{OutOfMemory}!void {
            const pr: *Probe = @ptrCast(@alignCast(ctx));
            const prev = graph.begin(id);
            Probe.readCount(pr, graph);
            try graph.end(prev);
        }
    }.run);
    const prev = g.begin(obs);
    Probe.readCount(&p, &g);
    try g.end(prev);
    try testing.expectEqual(@as(u32, 1), p.runs);
    c.count.set(&g, 42);
    try g.flush();
    try testing.expectEqual(@as(u32, 2), p.runs);
    try testing.expectEqual(@as(i32, 43), p.seen);
}

test "cyclic derived values terminate without stack overflow" {
    const Cycle = struct {
        const Self = @This();
        a: Derived(i32) = .of(Self, "a", getA),
        b: Derived(i32) = .of(Self, "b", getB),

        fn getA(self: *Self, g: *Graph) i32 {
            return self.b.get(g) + 1;
        }
        fn getB(self: *Self, g: *Graph) i32 {
            return self.a.get(g) + 1;
        }
    };
    var g: Graph = .init(testing.allocator);
    defer g.deinit();
    var cyc: Cycle = .{};
    defer release(&g, &cyc);
    _ = cyc.a.get(&g);
    try g.flush();
}

test "same compares slices, optionals, and props structs by content" {
    const a_buf = try testing.allocator.dupe(u8, "hello");
    defer testing.allocator.free(a_buf);
    const b_buf = try testing.allocator.dupe(u8, "hello");
    defer testing.allocator.free(b_buf);
    const c_buf = try testing.allocator.dupe(u8, "world");
    defer testing.allocator.free(c_buf);

    try testing.expect(same([]const u8, a_buf, b_buf));
    try testing.expect(!same([]const u8, a_buf, c_buf));
    try testing.expect(same(?[]const u8, a_buf, b_buf));
    try testing.expect(!same(?[]const u8, a_buf, null));

    const Props = struct {
        title: []const u8,
        tags: []const u32,
        note: ?[]const u8 = null,
    };
    const p1: Props = .{ .title = a_buf, .tags = &.{ 1, 2 }, .note = a_buf };
    const p2: Props = .{ .title = b_buf, .tags = &.{ 1, 2 }, .note = b_buf };
    const p3: Props = .{ .title = b_buf, .tags = &.{ 1, 3 }, .note = b_buf };
    try testing.expect(same(Props, p1, p2));
    try testing.expect(!same(Props, p1, p3));
}

test "Signal update, mutate, and notify trigger observers cleanly" {
    const TestState = struct {
        const Self = @This();
        items: std.ArrayList(u32) = .empty,
        count: Signal(u32) = .init(1),
        hits: u32 = 0,

        fn inc(v: u32) u32 {
            return v + 10;
        }
        fn pushItem(list: *std.ArrayList(u32)) void {
            list.appendAssumeCapacity(99);
        }
        fn read(self: *Self, g: *Graph) void {
            _ = self.count.get(g);
            self.hits += 1;
        }
    };
    var g: Graph = .init(testing.allocator);
    defer g.deinit();
    var s: TestState = .{};
    defer {
        s.items.deinit(testing.allocator);
        release(&g, &s);
    }
    try s.items.ensureTotalCapacity(testing.allocator, 1);
    var items_sig: Signal(std.ArrayList(u32)) = .init(s.items);
    defer items_sig.deinit(&g);

    const eff = try g.effect(TestState, &s, struct {
        fn run(st: *TestState, graph: *Graph) void {
            st.read(graph);
        }
    }.run);
    defer g.remove(eff);

    const app_like = struct { graph: *Graph };
    var cx: app_like = .{ .graph = &g };

    try g.flush();
    try testing.expectEqual(@as(u32, 1), s.hits);

    s.count.update(&cx, TestState.inc);
    try g.flush();
    try testing.expectEqual(@as(u32, 11), s.count.peek());
    try testing.expectEqual(@as(u32, 2), s.hits);

    const obs_ctx = struct {
        sig: *Signal(std.ArrayList(u32)),
        seen: usize = 0,
        fn run(ctx: *anyopaque, graph: *Graph, id: Id) error{OutOfMemory}!void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            const prev = graph.begin(id);
            self.seen = self.sig.get(graph).items.len;
            try graph.end(prev);
        }
    };
    var oc: obs_ctx = .{ .sig = &items_sig };
    const obs = try g.observer(&oc, obs_ctx.run);
    defer g.remove(obs);
    try g.flush();
    try testing.expectEqual(@as(usize, 0), oc.seen);

    items_sig.mutate(&cx, TestState.pushItem);
    try g.flush();
    try testing.expectEqual(@as(usize, 1), oc.seen);
    items_sig.value.deinit(testing.allocator);
    items_sig.value = .empty;
    s.items = .empty;

    s.count.notify(&cx);
    try g.flush();
    try testing.expectEqual(@as(u32, 3), s.hits);
}

test "many readers of one signal and many reads by one reader keep one edge each, reused" {
    var g: Graph = .init(testing.allocator);
    defer g.deinit();
    const Wide = struct {
        signals: *[64]Signal(u32),
        runs: u32 = 0,
        fn read(w: *@This(), graph: *Graph) void {
            w.runs += 1;
            // Each signal read twice: the second adds nothing.
            for (w.signals) |*s| _ = s.get(graph) + s.get(graph);
        }
    };
    var signals: [64]Signal(u32) = @splat(.init(0));
    var wides: [200]Wide = @splat(.{ .signals = undefined });
    var ids: [200]Id = undefined;
    for (&wides, &ids) |*w, *id| {
        w.signals = &signals;
        id.* = try g.effect(Wide, w, Wide.read);
    }
    try g.flush();
    try testing.expectEqual(@as(usize, 64 * 200), g.edges.items.len);
    for (0..3) |round| {
        signals[round].set(&g, @intCast(round + 1));
        try g.flush();
    }
    // Readers that ran again reuse the edges they dropped.
    try testing.expectEqual(@as(usize, 64 * 200), g.edges.items.len);
    for (wides) |w| try testing.expectEqual(@as(u32, 4), w.runs);

    // Removing readers in the middle leaves the others in the lists.
    for (ids[50..150]) |id| g.remove(id);
    signals[10].set(&g, 9);
    try g.flush();
    for (wides[0..50]) |w| try testing.expectEqual(@as(u32, 5), w.runs);
    for (wides[50..150]) |w| try testing.expectEqual(@as(u32, 4), w.runs);
    for (wides[150..]) |w| try testing.expectEqual(@as(u32, 5), w.runs);
    for (&signals) |*s| g.remove(s.node);
    for (ids[0..50] ++ ids[150..]) |id| g.remove(id);
    try testing.expectEqual(0, g.nodes.len);
}

test "Signal updateWith, mutateWith, and toggle update readers with runtime arguments" {
    var g: Graph = .init(testing.allocator);
    defer g.deinit();

    const ToggleProbe = struct {
        count: Signal(i32) = .init(10),
        open: Signal(bool) = .init(false),
        sum: i32 = 0,
        last_open: bool = false,

        fn observe(s: *@This(), graph: *Graph) void {
            s.sum = s.count.get(graph);
            s.last_open = s.open.get(graph);
        }
        fn addN(cur: i32, delta: i32) i32 {
            return cur + delta;
        }
        fn scalePtr(cur: *i32, factor: i32) void {
            cur.* *= factor;
        }
    };

    var st: ToggleProbe = .{};
    const obs = try g.effect(ToggleProbe, &st, ToggleProbe.observe);
    defer {
        g.remove(obs);
        st.count.deinit(&g);
        st.open.deinit(&g);
    }
    try g.flush();
    try testing.expectEqual(@as(i32, 10), st.sum);
    try testing.expect(!st.last_open);

    const delta: i32 = 5;
    st.count.updateWith(&g, delta, ToggleProbe.addN);
    st.open.toggle(&g);
    try g.flush();
    try testing.expectEqual(@as(i32, 15), st.sum);
    try testing.expect(st.last_open);

    const factor: i32 = 3;
    st.count.mutateWith(&g, factor, ToggleProbe.scalePtr);
    try g.flush();
    try testing.expectEqual(@as(i32, 45), st.sum);
}

test "release reaches signals in nested structs, arrays and optionals" {
    var g: Graph = .init(testing.allocator);
    defer g.deinit();
    const Owner = struct {
        rows: [2]struct { on: Signal(bool) = .init(false) } = .{ .{}, .{} },
        extra: ?Counter = null,
        plain: u32 = 0,

        fn read(o: *@This(), gr: *Graph) void {
            for (&o.rows) |*r| _ = r.on.get(gr);
            if (o.extra) |*c| _ = c.parity.get(gr);
        }
    };
    var o: Owner = .{ .extra = .{} };
    const e = try g.effect(Owner, &o, Owner.read);
    try g.flush();
    // The effect, two rows, and the counter's count, doubled and parity.
    try testing.expectEqual(@as(u32, 6), g.nodes.len);
    release(&g, &o);
    g.remove(e);
    try testing.expectEqual(@as(u32, 0), g.nodes.len);
}

test "an observer that ran out of memory runs again with the next flush" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var g: Graph = .init(failing.allocator());
    defer g.deinit();
    var c: Counter = .{};
    defer release(&g, &c);
    var p: Probe = .{ .counter = &c };
    _ = try g.effect(Probe, &p, Probe.readCount);
    failing.fail_index = failing.alloc_index;
    try testing.expectError(error.OutOfMemory, g.flush());
    failing.fail_index = std.math.maxInt(usize);
    c.count.set(&g, 99);
    try g.flush();
    try testing.expectEqual(@as(i32, 100), p.seen);
}

test "an effect that writes what it reads is stopped" {
    var g: Graph = .init(testing.allocator);
    defer g.deinit();
    const Loop = struct {
        n: Signal(u32) = .init(0),
        fn run(l: *@This(), gr: *Graph) void {
            const v = l.n.get(gr);
            l.n.set(gr, v + 1);
        }
    };
    var l: Loop = .{};
    defer release(&g, &l);
    const e = try g.effect(Loop, &l, Loop.run);
    defer g.remove(e);
    try g.flush();
    try testing.expect(l.n.peek() <= max_flush_runs);
}

test "release takes an owner of any size" {
    var g: Graph = .init(testing.allocator);
    defer g.deinit();
    const Wide = struct { a: [4]?[2]struct { u32, []const u8, f32, ?bool } = @splat(null), b: struct { x: u8 = 0, y: u8 = 0, z: u8 = 0 } = .{} };
    const Big = @Tuple(&@as([400]type, @splat(Wide)) ++ .{Signal(u32)});
    const big = try testing.allocator.create(Big);
    defer testing.allocator.destroy(big);
    big[400] = .init(1);
    release(&g, big);
}
