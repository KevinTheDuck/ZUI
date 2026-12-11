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
/// The reader whose reads are being recorded.
current: Id = .none,
pending_head: Id = .none,
pending_tail: Id = .none,
failed: bool = false,

const State = enum(u2) { clean, check, dirty };
const Kind = enum { source, derived, observer };

/// An observer's reaction once a value it read changed.
pub const Run = *const fn (ctx: *anyopaque, graph: *Graph, id: Id) error{OutOfMemory}!void;
/// Computes a derived value in place and says whether it changed.
const Recompute = *const fn (ctx: *anyopaque, graph: *Graph) bool;

const Node = struct {
    kind: Kind,
    state: State,
    deps: std.ArrayList(Id) = .empty,
    subs: std.ArrayList(Id) = .empty,
    ctx: ?*anyopaque = null,
    recompute: ?Recompute = null,
    run: ?Run = null,
    queued: bool = false,
    next: Id = .none,
};

pub fn init(gpa: std.mem.Allocator) Graph {
    return .{ .gpa = gpa };
}

pub fn deinit(g: *Graph) void {
    // Removed nodes keep empty lists, so every slot can be freed.
    for (g.nodes.slots.items) |*slot| {
        slot.value.deps.deinit(g.gpa);
        slot.value.subs.deinit(g.gpa);
    }
    g.nodes.deinit(g.gpa);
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
    for (n.deps.items) |dep| if (g.nodes.get(dep)) |d| removeId(&d.subs, id);
    for (n.subs.items) |sub| {
        if (g.nodes.get(sub)) |s| removeId(&s.deps, id);
        g.mark(sub, .dirty);
    }
    if (n.queued) g.unlink(id);
    n.deps.deinit(g.gpa);
    n.subs.deinit(g.gpa);
    n.deps = .empty;
    n.subs = .empty;
    _ = g.nodes.remove(id);
}

/// Starts recording `id`'s reads, replacing the edges it had; returns the reader to restore.
pub fn begin(g: *Graph, id: Id) Id {
    if (g.nodes.get(id)) |n| {
        for (n.deps.items) |dep| if (g.nodes.get(dep)) |d| removeId(&d.subs, id);
        n.deps.clearRetainingCapacity();
    }
    const prev = g.current;
    g.current = id;
    return prev;
}

/// Ends the reads `begin` started. If one could not be recorded, the reader stays dirty.
pub fn end(g: *Graph, prev: Id) error{OutOfMemory}!void {
    const id = g.current;
    g.current = prev;
    const n = g.nodes.get(id) orelse return;
    if (g.failed) {
        g.failed = false;
        n.state = .dirty;
        return error.OutOfMemory;
    }
    n.state = .clean;
}

/// Whether observer `id` must run: some value it read changed, after recomputing the derived
/// values between them.
pub fn stale(g: *Graph, id: Id) bool {
    g.fresh(id);
    const n = g.nodes.get(id) orelse return false;
    return n.state == .dirty;
}

/// Runs the observers whose values changed, until none is left.
pub fn flush(g: *Graph) error{OutOfMemory}!void {
    while (g.pop()) |id| {
        if (!g.stale(id)) continue;
        const n = g.nodes.get(id) orelse continue;
        try n.run.?(n.ctx.?, g, id);
    }
}

fn create(g: *Graph, node: Node) Id {
    return g.nodes.insert(g.gpa, node) catch {
        g.failed = true;
        return .none;
    };
}

/// Records that the current reader read `dep`.
fn read(g: *Graph, dep: Id) void {
    const reader = g.nodes.get(g.current) orelse return;
    for (reader.deps.items) |d| if (d == dep) return;
    const d = g.nodes.get(dep) orelse return;
    reader.deps.append(g.gpa, dep) catch {
        g.failed = true;
        return;
    };
    d.subs.append(g.gpa, g.current) catch {
        _ = reader.deps.pop();
        g.failed = true;
    };
}

fn changed(g: *Graph, id: Id) void {
    const n = g.nodes.get(id) orelse return;
    for (n.subs.items) |sub| g.mark(sub, .dirty);
}

fn mark(g: *Graph, id: Id, state: State) void {
    const n = g.nodes.get(id) orelse return;
    if (@backingInt(n.state) >= @backingInt(state)) return;
    if (n.state == .clean and n.kind == .observer) g.enqueue(id);
    n.state = state;
    for (n.subs.items) |sub| g.mark(sub, .check);
}

/// Brings `id` up to date: recomputes the derived values it read, then itself if derived and
/// one of them changed.
fn fresh(g: *Graph, id: Id) void {
    var n = g.nodes.get(id) orelse return;
    if (n.state == .check) {
        var i: usize = 0;
        while (i < n.deps.items.len) : (i += 1) {
            g.fresh(n.deps.items[i]);
            // Recomputing can create nodes, which moves them.
            n = g.nodes.get(id) orelse return;
            if (n.state == .dirty) break;
        }
        if (n.state == .check) n.state = .clean;
    }
    if (n.state != .dirty or n.kind != .derived) return;
    const prev = g.begin(id);
    const differs = n.recompute.?(n.ctx.?, g);
    g.end(prev) catch {
        g.failed = true;
    };
    if (!differs) return;
    const after = g.nodes.get(id) orelse return;
    for (after.subs.items) |sub| {
        if (g.nodes.get(sub)) |s| s.state = .dirty;
    }
}

fn enqueue(g: *Graph, id: Id) void {
    const n = g.nodes.get(id).?;
    n.queued = true;
    n.next = .none;
    if (g.nodes.get(g.pending_tail)) |tail| tail.next = id else g.pending_head = id;
    g.pending_tail = id;
}

fn pop(g: *Graph) ?Id {
    const id = g.pending_head;
    const n = g.nodes.get(id) orelse return null;
    g.pending_head = n.next;
    if (g.pending_head == .none) g.pending_tail = .none;
    n.queued = false;
    return id;
}

fn unlink(g: *Graph, id: Id) void {
    var prev: Id = .none;
    var at = g.pending_head;
    while (g.nodes.get(at)) |n| : ({
        prev = at;
        at = n.next;
    }) {
        if (at != id) continue;
        if (g.nodes.get(prev)) |p| p.next = n.next else g.pending_head = n.next;
        if (g.pending_tail == id) g.pending_tail = prev;
        n.queued = false;
        return;
    }
}

fn removeId(list: *std.ArrayList(Id), id: Id) void {
    for (list.items, 0..) |x, i| if (x == id) {
        _ = list.swapRemove(i);
        return;
    };
}

/// The graph of a context: a `*Graph`, or a pointer to anything with a `graph` field holding
/// a `Graph` or a `*Graph`.
fn graphOf(cx: anytype) *Graph {
    if (@TypeOf(cx) == *Graph) return cx;
    return if (@TypeOf(cx.graph) == *Graph) cx.graph else &cx.graph;
}

/// Whether a write of `b` over `a` changes nothing: `eql` where the type has it, else plain
/// equality (slices and pointers by address).
pub fn same(comptime T: type, a: T, b: T) bool {
    switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum" => if (@hasDecl(T, "eql")) return a.eql(b),
        else => {},
    }
    return std.meta.eql(a, b);
}

/// A value that tracks its readers. Its node is made by the first tracked read, so a signal is
/// a plain field: `count: Signal(u32) = .init(0)`.
pub fn Signal(comptime T: type) type {
    return struct {
        const Self = @This();
        pub const reactive_node = {};

        value: T,
        node: Id = .none,

        pub fn init(value: T) Self {
            return .{ .value = value };
        }

        /// The value; read while a view renders, it re-renders the view when the value changes.
        pub fn get(self: *Self, cx: anytype) T {
            const g = graphOf(cx);
            if (g.current == .none) return self.value;
            if (self.node == .none) self.node = g.create(.{ .kind = .source, .state = .clean });
            g.read(self.node);
            return self.value;
        }

        /// The value, without becoming a reader of it.
        pub fn peek(self: *const Self) T {
            return self.value;
        }

        pub fn set(self: *Self, cx: anytype, value: T) void {
            if (same(T, self.value, value)) return;
            self.value = value;
            graphOf(cx).changed(self.node);
        }

        pub fn deinit(self: *Self, g: *Graph) void {
            g.remove(self.node);
            self.node = .none;
        }
    };
}

/// A memoized function of other signals (Vue's `computed`), recomputed on the first read after
/// one of them changed. Declared as a field of the struct its function takes:
/// `total: Derived(u32) = .of(Cart, "total", Cart.sum)`.
pub fn Derived(comptime T: type) type {
    return struct {
        const Self = @This();
        pub const reactive_node = {};

        compute: *const fn (*Self, *Graph) T,
        value: T = undefined,
        valid: bool = false,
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

        pub fn get(self: *Self, cx: anytype) T {
            const g = graphOf(cx);
            if (self.node == .none) {
                self.node = g.create(.{ .kind = .derived, .state = .dirty, .ctx = self, .recompute = recompute });
                // Without a node, compute under the reader so it still sees the sources.
                if (self.node == .none) return self.compute(self, g);
            }
            g.fresh(self.node);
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

/// Releases the nodes of every `Signal` and `Derived` field of `owner`.
pub fn release(g: *Graph, owner: anytype) void {
    const Owner = @TypeOf(owner.*);
    inline for (@typeInfo(Owner).@"struct".field_names) |name| {
        const F = @FieldType(Owner, name);
        if (@typeInfo(F) == .@"struct" and @hasDecl(F, "reactive_node")) @field(owner, name).deinit(g);
    }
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
