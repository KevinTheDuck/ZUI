//! Styles the element tree into the layout tree. Each box's computed style is cached by box,
//! and shared by every box styled from the same classes, own style, states and inherited
//! values. A full pass styles every box; a retained pass styles again only the boxes whose
//! states or inherited values changed and the views that rendered again.

const std = @import("std");
const style = @import("style");
const layout = @import("layout");
const Element = @import("Element.zig");
const Presence = @import("Presence.zig");
const Frame = @import("Frame.zig");
const in_motion = @import("in_motion.zig");
const scrolling = @import("scrolling.zig");
const image_boxes = @import("image_boxes.zig");
const rich_text = @import("rich_text.zig");
const text_boxes = @import("text_boxes.zig");
const TextInput = @import("TextInput.zig");

const isScroller = scrolling.isScroller;
const motion = in_motion.motion;
const presenceHooks = in_motion.presenceHooks;
const resolveViewportScrollbar = scrolling.resolveViewportScrollbar;
const scrollOf = scrolling.scrollOf;
const setGutter = scrolling.setGutter;
const Env = Frame.Env;
const Error = Frame.Error;

/// A computed style with its hashes, for the boxes that share it.
pub const Shared = struct {
    computed: *style.Computed,
    inherited: u64,
    layout: u128,

    fn of(c: *style.Computed) Shared {
        return .{ .computed = c, .inherited = c.inheritedHash(), .layout = c.layoutHash() };
    }
};

pub const CachedStyle = struct {
    computed: *style.Computed,
    states: style.Style.States,
    gid: u64,
    parent_inh_hash: u64,
    own_inh_hash: u64,
    layout_hash: u128,
    root_font_size: f32,
    node: layout.NodeId,
    /// 0 = normal, 1 = leaving descendant, 2 = leaving root (with `inert` overlay).
    leaving_mode: u2 = 0,
    /// The last full pass that styled the box: the next drops the boxes it no longer has.
    seen: u32 = 0,
    /// The last pass that synced the box in place: a frame of motion that restyles a subtree
    /// leaves the boxes in it alone afterwards.
    synced: u32 = 0,
    /// It was styled with `display: none`: not measured, nor its children styled.
    hidden: bool = false,
};

/// `replaced`: the box was styled again from scratch, so its parent links its new node.
pub const SyncResult = enum { ok, replaced, rebuild };

pub fn statesOf(self: *const Frame, el: *const Element, env: *const Env) style.Style.States {
    var s: style.Style.States = .{ .selected = el.selected, .disabled = el.disabled };
    if (el.leaving) return s;
    if (env.states) |st| {
        const got = st.f(st.ctx, el);
        s.hover = got.hover;
        s.active = got.active;
        s.focus_visible = got.focus_visible;
        s.focus_within = got.focus_within;
        s.group_hover = self.in_group;
        s.can_drop = got.can_drop;
        s.drag_over = got.drag_over;
        s.dragging = got.dragging;
    }
    return s;
}

/// Forgets the boxes the full pass just made did not style: their views rendered again or
/// went, and their memory may be another box's now. Their computed styles stay, shared.
pub fn dropUnseenStyles(self: *Frame) void {
    var it = self.cached_styles.iterator();
    while (it.next()) |kv| if (kv.value_ptr.seen != self.visit_gen) self.cached_styles.removeByPtr(kv.key_ptr);
}

pub fn syncRetained(
    self: *Frame,
    el: *Element,
    parent: ?*const Element,
    index: u32,
    env: *const Env,
    key_override: Element.Key,
    parent_inh_hash: u64,
    layout_dirty: *bool,
) Error!SyncResult {
    if (!el.styled or el.leaving) return .rebuild;
    const slot = self.cached_styles.getPtr(el) orelse return .rebuild;
    const key = if (key_override != .none) key_override else el.key;
    const gid = Element.idOf(if (parent) |p| p.gid else 0, key, index);
    if (slot.gid != gid or slot.leaving_mode != 0) return .rebuild;
    slot.synced = self.visit_gen;
    el.gid = gid;
    el.order = self.next_order;
    self.next_order += 1;
    const states = statesOf(self, el, env);
    var child_inh_hash = slot.own_inh_hash;
    if (!std.meta.eql(states, slot.states) or parent_inh_hash != slot.parent_inh_hash) {
        const rfs: f32 = if (parent == null) 16 else self.root_font_size;
        const shared = try computeShared(self, el, parent, states, env, rfs, parent_inh_hash, 0);
        const new_comp = shared.computed;
        // Its children appear or go, or it starts or stops scrolling them: style it afresh.
        if ((new_comp.display == .none) != (slot.computed.display == .none) or isScroller(new_comp) != isScroller(slot.computed)) {
            const p = parent orelse return .rebuild;
            self.next_order -= 1;
            _ = try styleTree(self, el, p, index, env, key_override, parent_inh_hash, false);
            return .replaced;
        }
        if (parent == null) {
            if (new_comp.font_size != self.root_font_size) return .rebuild;
            const gutter_was = scrolling.viewportGutter(self);
            self.viewport_scrollbar = resolveViewportScrollbar(env, new_comp);
            if (scrolling.viewportGutter(self) != gutter_was) {
                self.tree.markDirty(slot.node);
                layout_dirty.* = true;
            }
        }
        // A scroll container's style is its own: its gutter changes with its bars.
        if (isScroller(new_comp)) new_comp.gutter = slot.computed.gutter;
        if (!slot.computed.layoutEqual(new_comp)) {
            self.tree.markDirty(slot.node);
            layout_dirty.* = true;
        }
        slot.computed = new_comp;
        slot.states = states;
        slot.parent_inh_hash = parent_inh_hash;
        slot.own_inh_hash = shared.inherited;
        slot.layout_hash = shared.layout;
        slot.root_font_size = rfs;
        child_inh_hash = slot.own_inh_hash;
    }
    const shown = try motion(self, el, gid, slot.computed, index, env, if (parent == null) 16 else self.root_font_size);
    if (slot.hidden and shown.computed.display != .none) return .rebuild;
    el.computed = shown.computed;
    el.node = slot.node;
    self.tree.setStyle(slot.node, shown.computed);
    if (el.kind == .input and TextInput.resized(el)) {
        self.tree.markDirty(slot.node);
        layout_dirty.* = true;
    }
    if (shown.relayout) {
        self.tree.markDirty(slot.node);
        layout_dirty.* = true;
    }
    if (shown.computed != slot.computed) child_inh_hash = shown.computed.inheritedHash();
    if (isScroller(shown.computed)) {
        setGutter(shown.computed, scrollOf(self, el));
        for (self.scrollers.items) |*sc| if (sc.el == el) {
            sc.computed = shown.computed;
            sc.seen = self.visit_gen;
        };
    }
    if (el.eventsOf().on_resize != null) for (self.observed.items) |*o| if (o.el == el) {
        o.seen = self.visit_gen;
    };
    if (el.computed.display == .none) {
        el.lines = null;
        return .ok;
    }
    return if (try syncChildren(self, el, env, child_inh_hash, layout_dirty) == .rebuild) .rebuild else .ok;
}

const ViewTree = struct { root: *Element, view: u64 };

/// The tree view `id` shows, and the view it is from: another one when its whole tree is that
/// view. Inside a leaving box, the last tree.
fn treeOf(self: *Frame, env: *const Env, id: u64) Error!?ViewTree {
    const v = env.views orelse return null;
    const view_was = self.view_now;
    defer self.view_now = view_was;
    var at = id;
    while (true) {
        const root = (if (!self.in_leaver) try v.f(v.ctx, at) else if (v.left) |f| f(v.ctx, at) else null) orelse return null;
        if (root.kind != .view) return .{ .root = root, .view = at };
        self.view_now = at;
        at = root.data.view.id;
    }
}

/// Syncs `el`'s children in place against `inh_hash`, its inherited values. `.replaced` when
/// some were styled afresh, whose new nodes it has linked.
pub fn syncChildren(self: *Frame, el: *Element, env: *const Env, child_inh_hash: u64, layout_dirty: *bool) Error!SyncResult {
    const group_was = self.in_group;
    defer self.in_group = group_was;
    if (el.group and statesOf(self, el, env).hover) self.in_group = true;
    var raw = el.first;
    var i: u32 = 0;
    var replaced = false;
    while (raw) |c| : (raw = c.next) {
        if (c.kind == .view) {
            const tree = try treeOf(self, env, c.data.view.id);
            const r = if (tree) |t| t.root else null;
            // A view that rendered again may reuse its old root's memory: unstyled, it is new.
            if (r != c.data.view.resolved or (r != null and !r.?.styled)) {
                if (!try restyleView(self, el, c, tree, i, env, child_inh_hash)) return .rebuild;
                replaced = true;
                i += 1;
                continue;
            }
            const rr = r orelse continue;
            const view_was = self.view_now;
            self.view_now = tree.?.view;
            defer self.view_now = view_was;
            switch (try syncRetained(self, rr, el, i, env, c.key, child_inh_hash, layout_dirty)) {
                .ok => {},
                .replaced => replaced = true,
                .rebuild => return .rebuild,
            }
            i += 1;
        } else {
            switch (try syncRetained(self, c, el, i, env, .none, child_inh_hash, layout_dirty)) {
                .ok => {},
                .replaced => replaced = true,
                .rebuild => return .rebuild,
            }
            i += 1;
        }
    }
    if (replaced) {
        var ids: std.ArrayList(layout.NodeId) = .empty;
        raw = el.first;
        while (raw) |c| : (raw = c.next) {
            const kid = if (c.kind == .view) c.data.view.resolved orelse continue else c;
            try ids.append(env.arena, kid.node);
        }
        try self.tree.setChildren(el.node, ids.items);
        layout_dirty.* = true;
        return .replaced;
    }
    return .ok;
}

/// Styles a view that rendered again in place of its old tree, leaving the rest as it is.
/// False when only a full pass will do: the view's box appears, goes or changes key, which
/// presence may have to play out, or its parent's children are arranged for presence.
pub fn restyleView(self: *Frame, parent: *Element, c: *Element, tree: ?ViewTree, index: u32, env: *const Env, inh_hash: u64) Error!bool {
    const old = c.data.view.resolved orelse return false;
    const t = tree orelse return false;
    const new = t.root;
    // The old root's memory may be the new root's, so its key is read from what was styled.
    const was = self.cached_styles.get(old) orelse return false;
    const new_key = if (c.key != .none) c.key else new.key;
    if (was.gid != Element.idOf(parent.gid, new_key, index)) return false;
    if (parent.shown != null or self.presence.parents.contains(parent.gid)) return false;
    c.data.view.resolved = new;
    self.restyled_view = true;
    const view_was = self.view_now;
    defer self.view_now = view_was;
    self.view_now = t.view;
    const now = try styleTree(self, new, parent, index, env, c.key, inh_hash, false);
    try self.tree.keep(&self.tree, was.node, now);
    return true;
}

/// The computed style of `el`, shared with every box whose style comes from the same: its
/// classes and own style (by value, as they are made again each render), states, inherited
/// values and root font size. A scroll container gets its own, as its gutter is set in it.
pub fn computeShared(self: *Frame, el: *const Element, parent: ?*const Element, states: style.Style.States, env: *const Env, rfs: f32, parent_inh_hash: u64, leaving_mode: u2) Error!Shared {
    var h: style.deep_hash.Hasher = .init(parent_inh_hash);
    style.deep_hash.deep(&h, states);
    style.deep_hash.deep(&h, rfs);
    h.word(@as(u64, @intFromBool(parent == null)) | @as(u64, @intFromBool(el.kind == .icon)) << 1);
    if (el.kind == .icon) style.deep_hash.deep(&h, el.data.icon.size.*);
    var extra_buf: [2]*const style.Style = undefined;
    var extra_len: usize = 0;
    if (leaving_mode != 0) {
        if (el.leave) |l| {
            extra_buf[extra_len] = l;
            extra_len += 1;
        }
        if (leaving_mode == 2) {
            extra_buf[extra_len] = &Presence.inert;
            extra_len += 1;
        }
    }
    const extra = extra_buf[0..extra_len];
    h.word(el.class.len + extra.len);
    for (el.class) |cl| {
        const got = try self.class_hashes.getOrPut(self.gpa, cl);
        if (!got.found_existing) got.value_ptr.* = style.deep_hash.of128(cl.*);
        h.word(@truncate(got.value_ptr.*));
        h.word(@truncate(got.value_ptr.* >> 64));
    }
    for (extra) |cl| {
        const got = try self.class_hashes.getOrPut(self.gpa, cl);
        if (!got.found_existing) got.value_ptr.* = style.deep_hash.of128(cl.*);
        h.word(@truncate(got.value_ptr.*));
        h.word(@truncate(got.value_ptr.* >> 64));
    }
    style.deep_hash.deep(&h, el.style);
    const key = h.final128();
    if (self.shared_styles.get(key)) |c| return c;

    const style_alloc = self.style_arena.allocator();
    const class_slice = if (extra.len == 0) el.class else blk: {
        const buf = try env.arena.alloc(*const style.Style, el.class.len + extra.len);
        @memcpy(buf[0..el.class.len], el.class);
        @memcpy(buf[el.class.len..], extra);
        break :blk buf;
    };
    const cascaded = style.Style.cascade(class_slice, el.style, states, env.viewport);
    const comp = try style_alloc.create(style.Computed);
    comp.* = try style.Computed.compute(&cascaded, if (parent) |p| p.computed else &self.base, .{
        .theme = env.theme,
        .arena = style_alloc,
        .viewport = env.viewport,
        .root_font_size = rfs,
        .scale = env.scale,
    });
    self.style_allocs += 1;
    if (style.Style.cascadeStarting(class_slice, el.style, states, env.viewport)) |st| {
        const start = try style_alloc.create(style.Computed);
        start.* = try style.Computed.compute(&st, if (parent) |p| p.computed else &self.base, .{
            .theme = env.theme,
            .arena = style_alloc,
            .viewport = env.viewport,
            .root_font_size = rfs,
            .scale = env.scale,
        });
        comp.starting = start;
    }
    if (el.kind == .icon) {
        const size = style.Computed.length(el.data.icon.size.*, comp.font_size, .{
            .theme = env.theme,
            .arena = style_alloc,
            .viewport = env.viewport,
            .root_font_size = rfs,
            .scale = env.scale,
        });
        if (comp.width.auto) comp.width = size;
        if (comp.height.auto) comp.height = size;
    }
    const shared: Shared = .of(comp);
    if (!isScroller(comp)) try self.shared_styles.put(self.gpa, key, shared);
    return shared;
}

/// Room past twice the full tree's size, so a small tree is not rebuilt for every view that
/// renders again.
const outgrown_slack = 256;

/// Whether boxes styled again since the last full pass left enough behind (their old layout
/// nodes and cached styles) that the next pass should be a full one, which starts afresh.
pub fn outgrown(self: *const Frame) bool {
    const limit = 2 * self.full_nodes + outgrown_slack;
    return self.tree.nodeCount() > limit or self.cached_styles.count() > limit;
}

pub fn styleTree(self: *Frame, el: *Element, parent: ?*const Element, index: u32, env: *const Env, key_override: Element.Key, parent_inh_hash: u64, leaving_root: bool) Error!layout.NodeId {
    const key = if (key_override != .none) key_override else el.key;
    const gid = Element.idOf(if (parent) |p| p.gid else 0, key, index);
    el.gid = gid;
    el.order = self.next_order;
    self.next_order += 1;
    el.leaving = self.in_leaver;
    const leaving_mode: u2 = if (!self.in_leaver) 0 else if (leaving_root) 2 else 1;
    const states = statesOf(self, el, env);

    const rfs: f32 = if (parent == null) 16 else self.root_font_size;
    var comp: *style.Computed = undefined;
    var own_inh_hash: u64 = 0;
    var layout_hash: u128 = 0;

    // A box not styled yet may sit in an old one's memory: its slot is not its own.
    const cached = if (el.styled) self.cached_styles.getPtr(el) else null;
    if (cached) |slot| {
        slot.seen = self.visit_gen;
        if (slot.gid == gid and std.meta.eql(slot.states, states) and slot.parent_inh_hash == parent_inh_hash and slot.root_font_size == rfs and slot.leaving_mode == leaving_mode) {
            comp = slot.computed;
            own_inh_hash = slot.own_inh_hash;
            layout_hash = slot.layout_hash;
        } else {
            const shared = try computeShared(self, el, parent, states, env, rfs, parent_inh_hash, leaving_mode);
            comp = shared.computed;
            own_inh_hash = shared.inherited;
            layout_hash = shared.layout;
            slot.computed = comp;
            slot.states = states;
            slot.gid = gid;
            slot.parent_inh_hash = parent_inh_hash;
            slot.own_inh_hash = own_inh_hash;
            slot.layout_hash = layout_hash;
            slot.root_font_size = rfs;
            slot.leaving_mode = leaving_mode;
        }
    } else {
        const shared = try computeShared(self, el, parent, states, env, rfs, parent_inh_hash, leaving_mode);
        comp = shared.computed;
        own_inh_hash = shared.inherited;
        layout_hash = shared.layout;
        try self.cached_styles.put(self.gpa, el, .{
            .computed = comp,
            .states = states,
            .gid = gid,
            .parent_inh_hash = parent_inh_hash,
            .own_inh_hash = own_inh_hash,
            .layout_hash = layout_hash,
            .root_font_size = rfs,
            .node = 0,
            .leaving_mode = leaving_mode,
            .seen = self.visit_gen,
        });
    }

    if (parent == null) {
        self.root_font_size = comp.font_size;
        self.viewport_scrollbar = resolveViewportScrollbar(env, comp);
    }

    const target = comp;
    comp = (try motion(self, el, gid, target, index, env, rfs)).computed;
    if (comp != target) {
        own_inh_hash = comp.inheritedHash();
        layout_hash = comp.layoutHash();
    }
    el.computed = comp;
    el.styled = true;
    el.lines = null;
    el.laid_whole = null;
    el.laid_wrapped = null;
    el.shown = null;
    if (comp.display == .none) {
        el.node = try self.tree.add(comp, null);
        if (self.cached_styles.getPtr(el)) |slot| {
            slot.node = el.node;
            slot.hidden = true;
        }
        self.tree.sign(el.node, .init(@backingInt(comp.display)));
        return el.node;
    }
    if (isScroller(comp)) {
        if (el.scroll == null) {
            const e = try self.scrolls.getOrPut(self.gpa, el.gid);
            if (!e.found_existing) e.value_ptr.* = .{};
            e.value_ptr.seen = self.visit_gen;
        }
        setGutter(comp, scrollOf(self, el));
        try self.scrollers.append(self.gpa, .{ .el = el, .computed = comp, .seen = self.visit_gen });
    }
    if (el.eventsOf().on_resize != null) try self.observed.append(self.gpa, .{ .el = el, .seen = self.visit_gen });
    el.node = try self.tree.add(comp, switch (el.kind) {
        .text, .rich => text_boxes.measureOf(el),
        .input => TextInput.measureOf(el),
        .image => image_boxes.measureOf(el),
        else => null,
    });
    if (el.overlay) |o| self.tree.setTopLayer(el.node, if (o.past_window) if (self.screen) |s| s.size else null else null);
    if (self.cached_styles.getPtr(el)) |slot| {
        slot.node = el.node;
        slot.hidden = false;
    }

    // The children, views resolved (inside a leaving box, those that leave with it).
    var list: std.ArrayList(Presence.Child) = .empty;
    var raw = el.first;
    var i: u32 = 0;
    while (raw) |c| : (raw = c.next) {
        if (c.kind == .view) {
            const tree = try treeOf(self, env, c.data.view.id);
            c.data.view.resolved = if (tree) |t| t.root else null;
            const r = c.data.view.resolved orelse continue;
            const k = if (c.key != .none) c.key else r.key;
            try list.append(env.arena, .{ .el = r, .key = c.key, .index = i, .view = tree.?.view, .gid = Element.idOf(gid, k, i) });
        } else {
            try list.append(env.arena, .{ .el = c, .index = i, .view = self.view_now, .gid = Element.idOf(gid, c.key, i) });
        }
        i += 1;
    }
    const kids = if (self.in_leaver) list.items else try self.presence.arrange(self.gpa, env.arena, el, list.items, presenceHooks(self), env.now_ms, self.visit_gen);
    if (kids.ptr != list.items.ptr or kids.len != list.items.len) {
        // Kept by frames that style only what moves, until the next full pass.
        const alloc = self.style_arena.allocator();
        const shown = try alloc.alloc(*Element, kids.len);
        for (kids, shown) |k, *s| s.* = k.el;
        const list_of = try alloc.create([]const *Element);
        list_of.* = shown;
        el.shown = list_of;
        self.style_allocs += 1;
    }
    const ids = try env.arena.alloc(layout.NodeId, kids.len);
    const group_was = self.in_group;
    defer self.in_group = group_was;
    if (el.group and states.hover) self.in_group = true;
    for (kids, ids) |k, *id| {
        const view_was = self.view_now;
        const leaver_was = self.in_leaver;
        defer {
            self.view_now = view_was;
            self.in_leaver = leaver_was;
        }
        self.view_now = k.view;
        if (k.leaving) self.in_leaver = true;
        id.* = try styleTree(self, k.el, el, k.index, env, k.key, own_inh_hash, k.leaving);
    }
    try self.tree.setChildren(el.node, ids);
    self.tree.sign(el.node, signOf(el, parent, layout_hash, env));
    return el.node;
}

/// All that `el`'s layout comes from but its children and the room it gets; null when its size
/// may change without its being styled again.
fn signOf(el: *const Element, parent: ?*const Element, layout_hash: u128, env: *const Env) ?style.deep_hash.Hasher {
    var h: style.deep_hash.Hasher = .init(@truncate(layout_hash));
    h.word(@truncate(layout_hash >> 64));
    style.deep_hash.deep(&h, .{
        // Whether margins pass a block's edges is by what is around it.
        if (parent) |p| p.computed.display else null,
        el.computed.gutter,
        el.kind,
        if (el.overlay) |o| o.past_window else null,
    });
    switch (el.kind) {
        .text => h.bytes(el.data.text),
        .rich => rich_text.sign(&h, el.data.rich.spans, env),
        .input => {
            if (el.computed.field_sizing == .content) return null;
            style.deep_hash.deep(&h, el.data.input.multiline);
        },
        .image => style.deep_hash.deep(&h, .{ el.data.image.ratio, el.data.image.entry.size() }),
        else => {},
    }
    return h;
}
