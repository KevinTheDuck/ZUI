//! What a reader is answered when it asks about the app, a window or something in it.

const std = @import("std");
const platform = @import("platform");
const Grid = @import("../../Grid.zig");
const Tree = @import("../../Tree.zig");
const Bridge = @import("Bridge.zig");
const changes = @import("changes.zig");
const meaning = @import("meaning.zig");
const Node = Tree.Node;
const Text = @import("../../Text.zig");
const Interface = meaning.Interface;

const Allocator = std.mem.Allocator;
const Bus = platform.Bus;
const Body = Bus.Body;
const Reader = Bus.Reader;
const Error = error{ Bad, Unknown, OutOfMemory };

const lead = "org.a11y.atspi.";

/// What is asked about; the app when null.
const About = struct {
    app: *Bridge,
    a: Allocator,
    r: Reader,
    b: *Body,
    w: *const Bridge.Window,
    n: *const Node,

    fn tree(s: *const About) *const Tree {
        return &s.w.tree;
    }

    fn ref(s: *const About, id: u64) Bridge.Ref {
        return .{ .window = s.w.id, .node = id };
    }

    fn ask(s: *const About, what: @FieldType(Bridge.Request, "what")) Error!void {
        if (s.n.link) |l| return s.app.ask(.{ .window = s.w.id, .node = l[0], .what = if (what == .click) .{ .link = l[1] } else what });
        try s.app.ask(.{ .window = s.w.id, .node = s.n.stands_for orelse s.n.id, .what = what });
    }

    /// Answers whether it could be done, having asked for it when it can.
    fn tryTo(s: *const About, can: bool, what: @FieldType(Bridge.Request, "what")) Error![]const u8 {
        if (can) try s.ask(what);
        s.b.boolean(can);
        return "b";
    }
};

/// Writes the answer to `m` in `b`; the signature of what it wrote. What a reader asks to be done
/// waits in the bridge's `take`.
pub fn answer(app: *Bridge, a: Allocator, m: *const Bus.Message, b: *Body) Error![]const u8 {
    const at = Bridge.refAt(m.path) orelse return error.Unknown;
    if (m.is("org.freedesktop.DBus.Peer", "Ping")) return "";
    var r = m.reader();
    const props = std.mem.eql(u8, m.interface, "org.freedesktop.DBus.Properties");
    const named = if (props) try r.str() else m.interface;
    if (!std.mem.startsWith(u8, named, lead)) return error.Unknown;
    const interface = std.meta.stringToEnum(Interface, named[lead.len..]) orelse return error.Unknown;
    if (at.node == 0) {
        if (interface != .Accessible and interface != .Application and interface != .Component) return error.Unknown;
        if (props) return property(app, null, m.member, interface, &r, b);
        return appCall(app, interface, m.member, &r, b);
    }
    const w = for (app.windows.items) |w| {
        if (w.id == at.window and !w.fresh) break w;
    } else return error.Unknown;
    const n = w.tree.get(at.node) orelse return error.Unknown;
    if (n.role == .text_run or !meaning.has(&w.tree, n, interface)) return error.Unknown;
    var s: About = .{ .app = app, .a = a, .r = r, .b = b, .w = w, .n = n };
    if (props) return property(app, &s, m.member, interface, &s.r, b);
    return switch (interface) {
        .Accessible => accessible(&s, m.member),
        .Component => component(&s, m.member),
        .Action => action(&s, m.member),
        .Text => textCall(&s, m.member),
        .EditableText => edit(&s, m.member),
        .Table => table(&s, m.member),
        .TableCell => tableCell(&s, m.member),
        .Application, .Value => error.Unknown,
    };
}

const Property = enum {
    version,
    Name,
    Description,
    Parent,
    ChildCount,
    Locale,
    AccessibleId,
    HelpText,
    ToolkitName,
    Version,
    ToolkitVersion,
    AtspiVersion,
    InterfaceVersion,
    Id,
    NActions,
    MinimumValue,
    MaximumValue,
    MinimumIncrement,
    CurrentValue,
    Text,
    CharacterCount,
    CaretOffset,
    NRows,
    NColumns,
    NSelectedRows,
    NSelectedColumns,
    Caption,
    Summary,
    RowSpan,
    ColumnSpan,
    Position,
    Table,

    fn signature(p: Property) []const u8 {
        return switch (p) {
            .version, .InterfaceVersion => "u",
            .Name, .Description, .Locale, .AccessibleId, .HelpText, .ToolkitName, .Version, .ToolkitVersion, .AtspiVersion, .Text => "s",
            .Parent, .Caption, .Summary, .Table => "(so)",
            .Position => "(ii)",
            .ChildCount, .Id, .NActions, .CharacterCount, .CaretOffset, .NRows, .NColumns, .NSelectedRows, .NSelectedColumns, .RowSpan, .ColumnSpan => "i",
            .MinimumValue, .MaximumValue, .MinimumIncrement, .CurrentValue => "d",
        };
    }
};

fn propertiesOf(i: Interface) []const Property {
    return switch (i) {
        .Accessible => &.{ .version, .Name, .Description, .Parent, .ChildCount, .Locale, .AccessibleId, .HelpText },
        .Application => &.{ .ToolkitName, .Version, .ToolkitVersion, .AtspiVersion, .InterfaceVersion, .Id },
        .Component, .EditableText => &.{.version},
        .Action => &.{ .version, .NActions },
        .Value => &.{ .version, .MinimumValue, .MaximumValue, .MinimumIncrement, .CurrentValue, .Text },
        .Text => &.{ .version, .CharacterCount, .CaretOffset },
        .Table => &.{ .version, .NRows, .NColumns, .Caption, .Summary, .NSelectedRows, .NSelectedColumns },
        .TableCell => &.{ .version, .ColumnSpan, .Position, .RowSpan, .Table },
    };
}

fn property(app: *Bridge, s: ?*About, member: []const u8, interface: Interface, r: *Reader, b: *Body) Error![]const u8 {
    if (std.mem.eql(u8, member, "GetAll")) {
        const all = b.open(8);
        for (propertiesOf(interface)) |p| {
            b.entry(@tagName(p), p.signature());
            try put(app, s, p, b);
        }
        b.close(all);
        return "a{sv}";
    }
    const p = std.meta.stringToEnum(Property, try r.str()) orelse return error.Unknown;
    if (std.mem.indexOfScalar(Property, propertiesOf(interface), p) == null) return error.Unknown;
    if (std.mem.eql(u8, member, "Get")) {
        b.sig(p.signature());
        try put(app, s, p, b);
        return "v";
    }
    if (!std.mem.eql(u8, member, "Set") or !std.mem.eql(u8, try r.sig(), p.signature())) return error.Unknown;
    if (p == .Id) {
        app.id = try r.i();
        return "";
    }
    const about = s orelse return error.Unknown;
    if (p != .CurrentValue or !about.n.can.step) return error.Unknown;
    // Controls move by their own steps: one toward what was asked.
    const to = try r.double();
    const now = about.n.range.?.value;
    if (to > now) try about.ask(.more);
    if (to < now) try about.ask(.less);
    return "";
}

fn put(app: *Bridge, s: ?*About, p: Property, b: *Body) Error!void {
    const n: ?*const Node = if (s) |x| x.n else null;
    switch (p) {
        .version, .InterfaceVersion => b.u(1),
        .Name => b.str(if (n) |x| x.name else app.name),
        .Description => b.str(if (n) |x| x.description else ""),
        .Parent => if (s) |x|
            app.putRef(b, if (x.n.role == .window) .{} else x.ref(x.n.parent))
        else if (app.desktop) |d| {
            b.pad(8);
            b.str(d.name);
            b.str(d.path);
        } else app.putRef(b, null),
        .ChildCount => b.i(@intCast(if (s) |x| (try kids(x)).len else shownWindows(app))),
        .Locale, .AccessibleId, .HelpText, .Version, .ToolkitVersion => b.str(""),
        .ToolkitName => b.str("ZUI"),
        .AtspiVersion => b.str("2.1"),
        .Id => b.i(app.id),
        .NActions => b.i(@intCast((try actionsOf(s.?)).len)),
        .MinimumValue => b.double(n.?.range.?.min),
        .MaximumValue => b.double(n.?.range.?.max),
        .MinimumIncrement => b.double(n.?.range.?.step orelse 0),
        .CurrentValue => b.double(n.?.range.?.value),
        .Text => b.str(n.?.value),
        .CharacterCount => b.i(@intCast((try Text.of(s.?.a, s.?.tree(), n.?)).count())),
        .CaretOffset => {
            const t: Text = try .of(s.?.a, s.?.tree(), n.?);
            b.i(@intCast(if (n.?.selection) |sel| t.place(s.?.tree(), sel.focus) else 0));
        },
        .NRows => b.i(@intCast((try gridOf(s.?)).row_count)),
        .NColumns => b.i(@intCast((try gridOf(s.?)).column_count)),
        .NSelectedRows => b.i(@intCast((try selectedRows(s.?)).len)),
        .NSelectedColumns => b.i(0),
        .Caption, .Summary => app.putRef(b, null),
        .RowSpan, .ColumnSpan => b.i(1),
        .Position => {
            b.pad(8);
            for (try placeOf(s.?)) |v| b.i(@intCast(v));
        },
        .Table => app.putRef(b, s.?.ref(Grid.tableOf(s.?.tree(), n.?).?.id)),
    }
}

fn shownWindows(app: *const Bridge) usize {
    var count: usize = 0;
    for (app.windows.items) |w| count += @intFromBool(!w.fresh);
    return count;
}

fn appCall(app: *Bridge, interface: Interface, member: []const u8, r: *Reader, b: *Body) Error![]const u8 {
    if (interface == .Application) {
        if (!std.mem.eql(u8, member, "GetLocale") and !std.mem.eql(u8, member, "GetApplicationBusAddress")) return error.Unknown;
        b.str("");
        return "s";
    }
    if (interface != .Accessible) return error.Unknown;
    const Member = enum { GetChildAtIndex, GetChildren, GetIndexInParent, GetRelationSet, GetRole, GetRoleName, GetLocalizedRoleName, GetState, GetAttributes, GetApplication, GetInterfaces };
    switch (std.meta.stringToEnum(Member, member) orelse return error.Unknown) {
        .GetChildAtIndex => {
            const asked = try r.i();
            var at: i32 = 0;
            const found: ?Bridge.Ref = for (app.windows.items) |w| {
                if (w.fresh) continue;
                if (at == asked) break .{ .window = w.id, .node = Tree.window_id };
                at += 1;
            } else null;
            app.putRef(b, found);
            return "(so)";
        },
        .GetChildren => {
            const all = b.open(8);
            for (app.windows.items) |w| if (!w.fresh) app.putRef(b, .{ .window = w.id, .node = Tree.window_id });
            b.close(all);
            return "a(so)";
        },
        .GetIndexInParent => b.i(-1),
        .GetRelationSet => {
            b.close(b.open(8));
            return "a(ua(so))";
        },
        .GetRole => {
            b.u(75);
            return "u";
        },
        .GetRoleName, .GetLocalizedRoleName => {
            b.str("application");
            return "s";
        },
        .GetState => {
            putStates(b, .initMany(&.{ .enabled, .sensitive, .visible, .showing }));
            return "au";
        },
        .GetAttributes => {
            b.close(b.open(8));
            return "a{ss}";
        },
        .GetApplication => {
            app.putRef(b, .{});
            return "(so)";
        },
        .GetInterfaces => {
            const all = b.open(4);
            for ([_]Interface{ .Accessible, .Application }) |i| putInterface(b, i);
            b.close(all);
            return "as";
        },
    }
    return "i";
}

fn putInterface(b: *Body, i: Interface) void {
    switch (i) {
        inline else => |t| b.str(lead ++ @tagName(t)),
    }
}

fn putStates(b: *Body, s: meaning.States) void {
    var words = [2]u32{ 0, 0 };
    var each = s.iterator();
    while (each.next()) |one| {
        const bit: u6 = @backingInt(one);
        words[bit / 32] |= @as(u32, 1) << @intCast(bit % 32);
    }
    const all = b.open(4);
    for (words) |v| b.u(v);
    b.close(all);
}

/// What is in the node, without the lines of its text.
fn kids(s: *const About) Error![]const u64 {
    var out: std.ArrayList(u64) = .empty;
    for (s.n.children) |id| if (s.tree().get(id)) |c| if (c.role != .text_run) try out.append(s.a, id);
    return out.items;
}

fn accessible(s: *About, member: []const u8) Error![]const u8 {
    const Member = enum { GetChildAtIndex, GetChildren, GetIndexInParent, GetRelationSet, GetRole, GetRoleName, GetLocalizedRoleName, GetState, GetAttributes, GetApplication, GetInterfaces };
    const b = s.b;
    switch (std.meta.stringToEnum(Member, member) orelse return error.Unknown) {
        .GetChildAtIndex => {
            const i = try s.r.i();
            const all = try kids(s);
            s.app.putRef(b, if (i >= 0 and i < all.len) s.ref(all[@intCast(i)]) else null);
            return "(so)";
        },
        .GetChildren => {
            const all = b.open(8);
            for (try kids(s)) |id| s.app.putRef(b, s.ref(id));
            b.close(all);
            return "a(so)";
        },
        .GetIndexInParent => {
            b.i(if (s.n.role == .window) windowIndex(s) else changes.indexOf(s.tree(), s.n));
            return "i";
        },
        .GetRelationSet => {
            b.close(b.open(8));
            return "a(ua(so))";
        },
        .GetRole => {
            b.u(meaning.role(s.n)[0]);
            return "u";
        },
        .GetRoleName, .GetLocalizedRoleName => {
            b.str(meaning.role(s.n)[1]);
            return "s";
        },
        .GetState => {
            putStates(b, meaning.states(s.tree(), s.n, s.w.active));
            return "au";
        },
        .GetAttributes => {
            const all = b.open(8);
            var buf: [16]u8 = undefined;
            const n = s.n;
            putAttribute(b, "toolkit", "ZUI");
            if (n.level > 0) putAttribute(b, "level", std.fmt.bufPrint(&buf, "{d}", .{n.level}) catch unreachable);
            if (n.count > 0) {
                putAttribute(b, "posinset", std.fmt.bufPrint(&buf, "{d}", .{n.position}) catch unreachable);
                putAttribute(b, "setsize", std.fmt.bufPrint(&buf, "{d}", .{n.count}) catch unreachable);
            }
            if (n.placeholder.len > 0) putAttribute(b, "placeholder-text", n.placeholder);
            if (n.sorted) |way| putAttribute(b, "sort", if (way == .up) "ascending" else "descending");
            if (n.live != .off) putAttribute(b, "live", @tagName(n.live));
            b.close(all);
            return "a{ss}";
        },
        .GetApplication => {
            s.app.putRef(b, .{});
            return "(so)";
        },
        .GetInterfaces => {
            const all = b.open(4);
            for (std.enums.values(Interface)) |one| if (meaning.has(s.tree(), s.n, one)) putInterface(b, one);
            b.close(all);
            return "as";
        },
    }
}

fn windowIndex(s: *const About) i32 {
    var i: i32 = 0;
    for (s.app.windows.items) |w| {
        if (w == s.w) return i;
        i += @intFromBool(!w.fresh);
    }
    return -1;
}

fn putAttribute(b: *Body, name: []const u8, value: []const u8) void {
    b.pad(8);
    b.str(name);
    b.str(value);
}

const Rect = @FieldType(Node, "bounds");

/// What coordinates are from.
const From = enum(u32) { screen, window, parent, _ };

/// Where the coordinates `from` start, in the window's logical pixels. Where the system does not
/// say where a window is, the screen starts at the window.
fn origin(s: *const About, from: From) [2]f32 {
    return switch (from) {
        .parent => if (s.tree().get(s.n.parent)) |p| .{ p.bounds.x, p.bounds.y } else .{ 0, 0 },
        .screen => if (s.w.place.at) |at| .{ -at[0] / s.w.place.scale, -at[1] / s.w.place.scale } else .{ 0, 0 },
        else => .{ 0, 0 },
    };
}

/// Logical window bounds as whole pixels of the system's.
fn placed(s: *const About, r: Rect, from: From) [4]i32 {
    const o = origin(s, from);
    const k = s.w.place.scale;
    return .{ whole((r.x - o[0]) * k), whole((r.y - o[1]) * k), whole(r.w * k), whole(r.h * k) };
}

fn whole(v: f32) i32 {
    return @intFromFloat(std.math.clamp(@round(if (std.math.isNan(v)) 0 else v), -1e9, 1e9));
}

/// A point asked about, in the window's logical pixels.
fn pointIn(s: *About) Error![2]f32 {
    const x: f32 = @floatFromInt(try s.r.i());
    const y: f32 = @floatFromInt(try s.r.i());
    const o = origin(s, @fromBackingInt(try s.r.u()));
    return .{ x / s.w.place.scale + o[0], y / s.w.place.scale + o[1] };
}

fn within(r: Rect, p: [2]f32) bool {
    return p[0] >= r.x and p[1] >= r.y and p[0] < r.x + r.w and p[1] < r.y + r.h;
}

fn component(s: *About, member: []const u8) Error![]const u8 {
    const Member = enum { Contains, GetAccessibleAtPoint, GetExtents, GetPosition, GetSize, GetLayer, GetMDIZOrder, GrabFocus, GetAlpha, SetExtents, SetPosition, SetSize, ScrollTo, ScrollToPoint };
    const b = s.b;
    switch (std.meta.stringToEnum(Member, member) orelse return error.Unknown) {
        .Contains => b.boolean(within(s.n.bounds, try pointIn(s))),
        .GetAccessibleAtPoint => {
            const p = try pointIn(s);
            // What comes later is in or over what came before.
            var i = s.tree().nodes.items.len;
            const hit = while (i > 0) {
                i -= 1;
                const n = &s.tree().nodes.items[i];
                if (n.role != .text_run and within(n.bounds, p) and isIn(s.tree(), n, s.n.id)) break n.id;
            } else null;
            s.app.putRef(b, if (hit) |id| s.ref(id) else null);
            return "(so)";
        },
        .GetExtents => {
            b.pad(8);
            for (placed(s, s.n.bounds, @fromBackingInt(try s.r.u()))) |v| b.i(v);
            return "(iiii)";
        },
        .GetPosition => {
            for (placed(s, s.n.bounds, @fromBackingInt(try s.r.u()))[0..2]) |v| b.i(v);
            return "ii";
        },
        .GetSize => {
            for (placed(s, s.n.bounds, .window)[2..]) |v| b.i(v);
            return "ii";
        },
        .GetLayer => {
            // A window, and a widget in one.
            b.u(if (s.n.role == .window) 7 else 3);
            return "u";
        },
        .GetMDIZOrder => {
            b.raw(&.{ 0, 0 });
            return "n";
        },
        .GetAlpha => {
            b.double(1);
            return "d";
        },
        .GrabFocus => return s.tryTo(s.n.can.focus, .focus),
        .ScrollTo => return s.tryTo(s.n.role != .window, .show),
        .SetExtents, .SetPosition, .SetSize, .ScrollToPoint => b.boolean(false),
    }
    return "b";
}

fn isIn(tree: *const Tree, n: *const Node, id: u64) bool {
    var at = n;
    while (at.id != id) at = tree.get(at.parent) orelse return false;
    return true;
}

const Doing = struct { []const u8, @FieldType(Bridge.Request, "what") };

fn actionsOf(s: *const About) Error![]const Doing {
    var out: std.ArrayList(Doing) = .empty;
    if (s.n.can.click) try out.append(s.a, .{ "click", .click });
    if (s.n.can.step) try out.appendSlice(s.a, &.{ .{ "increment", .more }, .{ "decrement", .less } });
    return out.items;
}

fn action(s: *About, member: []const u8) Error![]const u8 {
    const Member = enum { GetDescription, GetName, GetLocalizedName, GetKeyBinding, GetActions, DoAction };
    const which = std.meta.stringToEnum(Member, member) orelse return error.Unknown;
    const all = try actionsOf(s);
    if (which == .GetActions) {
        const list = s.b.open(8);
        for (all) |d| {
            s.b.pad(8);
            s.b.str(d[0]);
            s.b.str("");
            s.b.str("");
        }
        s.b.close(list);
        return "a(sss)";
    }
    const i = try s.r.i();
    const one: ?Doing = if (i >= 0 and i < all.len) all[@intCast(i)] else null;
    if (which == .DoAction) return s.tryTo(one != null, if (one) |d| d[1] else .click);
    s.b.str(if (one) |d| (if (which == .GetName or which == .GetLocalizedName) d[0] else "") else "");
    return "s";
}

/// Where a character is, in the window's logical pixels.
fn charBounds(s: *const About, t: Text, byte: u32) Rect {
    for (s.n.children) |id| {
        const n = s.tree().get(id) orelse continue;
        if (n.role != .text_run) continue;
        const run = n.role.text_run;
        const from = run.start -| t.base;
        if (byte < from or byte >= from + n.value.len) continue;
        var at = from;
        for (run.lengths, 0..) |len, i| {
            at += len;
            if (byte >= at) continue;
            if (i >= run.at.len or i >= run.widths.len) break;
            const x = if (run.rtl) n.bounds.x + n.bounds.w - run.at[i] - run.widths[i] else n.bounds.x + run.at[i];
            return .{ .x = x, .y = n.bounds.y, .w = run.widths[i], .h = n.bounds.h };
        }
        return n.bounds;
    }
    return .{ .x = s.n.bounds.x, .y = s.n.bounds.y, .w = 0, .h = s.n.bounds.h };
}

fn rangeBounds(s: *const About, t: Text, from: u32, to: u32) Rect {
    var all = charBounds(s, t, from);
    var i = from;
    while (i < to) : (i += 1) {
        if (t.s[i] & 0xC0 == 0x80) continue;
        const c = charBounds(s, t, i);
        const right = @max(all.x + all.w, c.x + c.w);
        const bottom = @max(all.y + all.h, c.y + c.h);
        all.x = @min(all.x, c.x);
        all.y = @min(all.y, c.y);
        all.w = right - all.x;
        all.h = bottom - all.y;
    }
    return all;
}

fn textCall(s: *About, member: []const u8) Error![]const u8 {
    const Member = enum { GetStringAtOffset, GetText, SetCaretOffset, GetTextBeforeOffset, GetTextAtOffset, GetTextAfterOffset, GetCharacterAtOffset, GetAttributeValue, GetAttributes, GetDefaultAttributes, GetCharacterExtents, GetOffsetAtPoint, GetNSelections, GetSelection, AddSelection, RemoveSelection, SetSelection, GetRangeExtents, GetAttributeRun, GetDefaultAttributeSet, ScrollSubstringTo };
    const which = std.meta.stringToEnum(Member, member) orelse return error.Unknown;
    const b = s.b;
    const t: Text = try .of(s.a, s.tree(), s.n);
    const end: u32 = @intCast(t.s.len);
    const caret: u32, const anchor: u32 = if (s.n.selection) |sel| .{ t.byteAt(@intCast(t.place(s.tree(), sel.focus))), t.byteAt(@intCast(t.place(s.tree(), sel.anchor))) } else .{ 0, 0 };
    switch (which) {
        .GetText => {
            const from = t.byteAt(@max(0, try s.r.i()));
            const to = t.byteAt(try s.r.i());
            b.str(t.s[@min(from, to)..to]);
            return "s";
        },
        .GetStringAtOffset, .GetTextAtOffset, .GetTextBeforeOffset, .GetTextAfterOffset => {
            const at = t.byteAt(try s.r.i());
            const asked = try s.r.u();
            const unit: Text.Unit = if (which == .GetStringAtOffset) @fromBackingInt(asked) else switch (asked) {
                0 => .char,
                1, 2 => .word,
                3, 4 => .sentence,
                else => .line,
            };
            var span = t.around(s.tree(), s.n, unit, at);
            if (which == .GetTextBeforeOffset) span = if (span[0] == 0) .{ 0, 0 } else t.around(s.tree(), s.n, unit, span[0] - 1);
            if (which == .GetTextAfterOffset) span = if (span[1] >= end) .{ end, end } else t.around(s.tree(), s.n, unit, span[1]);
            b.str(t.s[span[0]..span[1]]);
            b.i(@intCast(t.charAt(span[0])));
            b.i(@intCast(t.charAt(span[1])));
            return "sii";
        },
        .GetCharacterAtOffset => {
            const at = t.byteAt(@max(0, try s.r.i()));
            const len = if (at < end) std.unicode.utf8ByteSequenceLength(t.s[at]) catch 1 else 0;
            b.i(if (len == 0 or at + len > end) 0 else std.unicode.utf8Decode(t.s[at..][0..len]) catch 0);
            return "i";
        },
        .GetAttributeValue => {
            b.str("");
            return "s";
        },
        .GetDefaultAttributes, .GetDefaultAttributeSet => {
            b.close(b.open(8));
            return "a{ss}";
        },
        .GetAttributes, .GetAttributeRun => {
            b.close(b.open(8));
            b.i(0);
            b.i(@intCast(t.count()));
            return "a{ss}ii";
        },
        .GetCharacterExtents => {
            const at = t.byteAt(@max(0, try s.r.i()));
            for (placed(s, charBounds(s, t, at), @fromBackingInt(try s.r.u()))) |v| b.i(v);
            return "iiii";
        },
        .GetRangeExtents => {
            const from = t.byteAt(@max(0, try s.r.i()));
            const to = t.byteAt(try s.r.i());
            for (placed(s, rangeBounds(s, t, from, to), @fromBackingInt(try s.r.u()))) |v| b.i(v);
            return "iiii";
        },
        .GetOffsetAtPoint => {
            const p = try pointIn(s);
            var i: u32 = 0;
            const hit: i32 = while (i < end) : (i += 1) {
                if (t.s[i] & 0xC0 != 0x80 and within(charBounds(s, t, i), p)) break @intCast(t.charAt(i));
            } else -1;
            b.i(hit);
            return "i";
        },
        .GetNSelections => {
            b.i(@intFromBool(caret != anchor));
            return "i";
        },
        .GetSelection => {
            const any = caret != anchor and try s.r.i() == 0;
            b.i(if (any) @intCast(t.charAt(@min(caret, anchor))) else 0);
            b.i(if (any) @intCast(t.charAt(@max(caret, anchor))) else 0);
            return "ii";
        },
        .SetCaretOffset => {
            const to = t.base + t.byteAt(try s.r.i());
            return s.tryTo(s.n.selection != null, .{ .select = .{ to, to } });
        },
        .AddSelection, .SetSelection => {
            const first = which == .AddSelection or try s.r.i() == 0;
            const from = t.base + t.byteAt(try s.r.i());
            const to = t.base + t.byteAt(try s.r.i());
            // An input has one.
            const can = s.n.selection != null and first and (which == .SetSelection or caret == anchor);
            return s.tryTo(can, .{ .select = .{ from, to } });
        },
        .RemoveSelection => {
            const can = try s.r.i() == 0 and caret != anchor;
            return s.tryTo(can, .{ .select = .{ t.base + caret, t.base + caret } });
        },
        .ScrollSubstringTo => return s.tryTo(true, .show),
    }
}

fn edit(s: *About, member: []const u8) Error![]const u8 {
    const Member = enum { SetTextContents, InsertText, DeleteText };
    switch (std.meta.stringToEnum(Member, member) orelse return error.Unknown) {
        .SetTextContents => return s.tryTo(true, .{ .set_text = try s.r.str() }),
        .InsertText, .DeleteText => |which| {
            const t: Text = try .of(s.a, s.tree(), s.n);
            // Of a very long text, or a secret one, the tree does not have it all to put back.
            const whole_text = !s.n.secret and s.n.value.len == t.s.len and (s.n.value.len > 0 or t.base == 0);
            const from = t.byteAt(@max(0, try s.r.i()));
            var to = from;
            var in: []const u8 = "";
            if (which == .InsertText) {
                const given: Text = .{ .s = try s.r.str() };
                in = given.s[0..given.byteAt(try s.r.i())];
            } else to = @max(from, t.byteAt(try s.r.i()));
            return s.tryTo(whole_text, .{ .set_text = try std.mem.concat(s.a, u8, &.{ t.s[0..from], in, t.s[to..] }) });
        },
    }
}

/// The table asked about, or the one the cell asked about is in.
fn gridOf(s: *const About) Error!Grid {
    return .of(s.a, s.tree(), if (Grid.isTable(s.n)) s.n else Grid.tableOf(s.tree(), s.n) orelse return error.Unknown);
}

/// The row and column of the cell asked about.
fn placeOf(s: *const About) Error![2]u32 {
    return try (try gridOf(s)).find(s.a, s.tree(), s.n.id) orelse error.Unknown;
}

/// The numbers of the selected rows that are built.
fn selectedRows(s: *const About) Error![]const u32 {
    const g = try gridOf(s);
    var out: std.ArrayList(u32) = .empty;
    for (g.rows, 0..) |id, i| if (s.tree().get(id).?.selected == true) try out.append(s.a, g.indexOfRow(s.tree(), i));
    return out.items;
}

const TableMember = enum { GetAccessibleAt, GetIndexAt, GetRowAtIndex, GetColumnAtIndex, GetRowDescription, GetColumnDescription, GetRowExtentAt, GetColumnExtentAt, GetRowHeader, GetColumnHeader, GetSelectedRows, GetSelectedColumns, IsRowSelected, IsColumnSelected, IsSelected, AddRowSelection, AddColumnSelection, RemoveRowSelection, RemoveColumnSelection, GetRowColumnExtentsAtIndex };

fn table(s: *About, member: []const u8) Error![]const u8 {
    const b = s.b;
    const g = try gridOf(s);
    const which = std.meta.stringToEnum(TableMember, member) orelse return error.Unknown;
    switch (which) {
        .GetAccessibleAt => {
            const at = try cellAsked(s, g);
            const id = if (at) |p| try g.item(s.a, s.tree(), p[0], p[1]) else null;
            s.app.putRef(b, if (id) |x| s.ref(x) else null);
            return "(so)";
        },
        .GetIndexAt => {
            const at = try cellAsked(s, g);
            b.i(if (at) |p| std.math.lossyCast(i32, @as(u64, p[0]) * g.column_count + p[1]) else -1);
            return "i";
        },
        .GetRowAtIndex, .GetColumnAtIndex => {
            const at = atIndex(g, try s.r.i());
            b.i(if (at) |p| @intCast(p[@intFromBool(which == .GetColumnAtIndex)]) else -1);
            return "i";
        },
        .GetRowDescription => {
            b.str("");
            return "s";
        },
        .GetColumnDescription => {
            const id = headerOf(g, try s.r.i());
            b.str(if (id) |x| s.tree().get(x).?.name else "");
            return "s";
        },
        .GetRowExtentAt, .GetColumnExtentAt => {
            b.i(if (try cellAsked(s, g) != null) 1 else 0);
            return "i";
        },
        .GetRowHeader => {
            s.app.putRef(b, null);
            return "(so)";
        },
        .GetColumnHeader => {
            const id = headerOf(g, try s.r.i());
            s.app.putRef(b, if (id) |x| s.ref(x) else null);
            return "(so)";
        },
        .GetSelectedRows, .GetSelectedColumns => {
            const all = b.open(4);
            if (which == .GetSelectedRows) for (try selectedRows(s)) |v| b.i(@intCast(v));
            b.close(all);
            return "ai";
        },
        .IsRowSelected, .IsSelected => {
            b.boolean(isSelected(s, g, try s.r.i()));
            return "b";
        },
        .IsColumnSelected, .AddRowSelection, .AddColumnSelection, .RemoveRowSelection, .RemoveColumnSelection => {
            b.boolean(false);
            return "b";
        },
        .GetRowColumnExtentsAtIndex => {
            const at = atIndex(g, try s.r.i());
            b.boolean(at != null);
            const p = at orelse .{ 0, 0 };
            for ([_]u32{ p[0], p[1], 1, 1 }) |v| b.i(@intCast(v));
            b.boolean(at != null and isSelected(s, g, @intCast(p[0])));
            return "biiiib";
        },
    }
}

/// The row and column asked about, when the table has them.
fn cellAsked(s: *About, g: Grid) Error!?[2]u32 {
    const row = try s.r.i();
    const column = try s.r.i();
    if (row < 0 or column < 0 or row >= g.row_count or column >= g.column_count) return null;
    return .{ @intCast(row), @intCast(column) };
}

/// Cells are numbered row by row.
fn atIndex(g: Grid, i: i32) ?[2]u32 {
    if (i < 0 or g.column_count == 0) return null;
    const at: u32 = @intCast(i);
    const row = at / g.column_count;
    return if (row < g.row_count) .{ row, at % g.column_count } else null;
}

fn headerOf(g: Grid, column: i32) ?u64 {
    return if (column >= 0 and column < g.headers.len) g.headers[@intCast(column)] else null;
}

fn isSelected(s: *const About, g: Grid, row: i32) bool {
    if (row < 0) return false;
    const n = g.rowAt(s.tree(), @intCast(row)) orelse return false;
    return n.selected == true;
}

const CellMember = enum { GetRowColumnSpan, GetColumnHeaderCells, GetRowHeaderCells };

fn tableCell(s: *About, member: []const u8) Error![]const u8 {
    const b = s.b;
    const p = try placeOf(s);
    switch (std.meta.stringToEnum(CellMember, member) orelse return error.Unknown) {
        .GetRowColumnSpan => {
            b.boolean(true);
            for ([_]u32{ p[0], p[1], 1, 1 }) |v| b.i(@intCast(v));
            return "biiii";
        },
        .GetColumnHeaderCells => {
            const all = b.open(8);
            if (headerOf(try gridOf(s), @intCast(p[1]))) |id| s.app.putRef(b, s.ref(id));
            b.close(all);
        },
        .GetRowHeaderCells => b.close(b.open(8)),
    }
    return "a(so)";
}

const testing = std.testing;

/// An app that shows one window, without a bus.
const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    app: Bridge,

    fn init(nodes: []const Node) !Fixture {
        var app: Bridge = .{ .gpa = testing.allocator, .name = try testing.allocator.dupe(u8, "Notes"), .session = null };
        const w = try app.window(3);
        w.next.deinit();
        w.next = try Tree.of(nodes);
        try app.changed(w, .{ .at = .{ 100, 50 }, .scale = 2 }, true);
        return .{ .arena = .init(testing.allocator), .app = app };
    }

    fn deinit(f: *Fixture) void {
        f.arena.deinit();
        f.app.deinit();
    }

    fn call(f: *Fixture, node: u64, interface: []const u8, member: []const u8, args: anytype) !struct { []const u8, Reader } {
        const a = f.arena.allocator();
        var in: Body = .{ .gpa = a };
        inline for (args) |v| switch (@TypeOf(v)) {
            comptime_int => in.i(v),
            u32 => in.u(v),
            f64 => {
                in.sig("d");
                in.double(v);
            },
            else => in.str(v),
        };
        var buf: [96]u8 = undefined;
        const m: Bus.Message = .{ .path = Bridge.pathOf(.{ .window = 3, .node = node }, &buf), .interface = interface, .member = member, .body = in.done().? };
        const out = try a.create(Body);
        out.* = .{ .gpa = a };
        const signature = try answer(&f.app, a, &m, out);
        return .{ signature, .{ .bytes = out.done().? } };
    }
};

test "a node is answered for by role, state, place and what it can do" {
    var f: Fixture = try .init(&.{
        .{ .id = 1, .role = .window, .name = "Notes", .bounds = .{ .x = 0, .y = 0, .w = 200, .h = 100 } },
        .{ .id = 2, .role = .{ .element = .checkbox }, .parent = 1, .name = "Wrap", .toggled = .on, .can = .{ .focus = true, .click = true }, .bounds = .{ .x = 10, .y = 20, .w = 30, .h = 10 } },
        .{ .id = 3, .role = .{ .element = .slider }, .parent = 1, .range = .{ .value = 4, .max = 9 }, .can = .{ .step = true }, .bounds = .{ .x = 10, .y = 40, .w = 30, .h = 10 } },
    });
    defer f.deinit();
    var got = try f.call(2, lead ++ "Accessible", "GetRole", .{});
    try testing.expectEqual(7, try got[1].u());
    got = try f.call(2, lead ++ "Accessible", "GetState", .{});
    try testing.expectEqualStrings("au", got[0]);
    _ = try got[1].array(4);
    const low = try got[1].u();
    const high = try got[1].u();
    try testing.expect(low & (1 << 4) != 0 and low & (1 << 11) != 0 and high & (1 << 9) != 0);
    // On the screen, whose pixels are half as big.
    got = try f.call(2, lead ++ "Component", "GetExtents", .{@as(u32, 0)});
    for ([_]i32{ 120, 90, 60, 20 }) |v| try testing.expectEqual(v, try got[1].i());
    got = try f.call(1, lead ++ "Component", "GetAccessibleAtPoint", .{ 130, 140, @as(u32, 0) });
    _ = try got[1].str();
    try testing.expectEqualStrings("/org/a11y/atspi/accessible/3/3", try got[1].str());
    got = try f.call(2, "org.freedesktop.DBus.Properties", "Get", .{ lead ++ "Accessible", "Name" });
    try testing.expectEqualStrings("s", try got[1].sig());
    try testing.expectEqualStrings("Wrap", try got[1].str());
    got = try f.call(0, lead ++ "Accessible", "GetChildren", .{});
    try testing.expect(got[1].bytes.len > 40);

    got = try f.call(2, lead ++ "Action", "DoAction", .{0});
    try testing.expectEqual(1, try got[1].u());
    try testing.expect(f.app.take().?.what == .click);
    got = try f.call(2, lead ++ "Action", "DoAction", .{1});
    try testing.expectEqual(0, try got[1].u());
    _ = try f.call(3, "org.freedesktop.DBus.Properties", "Set", .{ lead ++ "Value", "CurrentValue", @as(f64, 2) });
    try testing.expect(f.app.take().?.what == .less);
    try testing.expectEqual(null, f.app.take());
    // What it is not, and what is not there.
    try testing.expectError(error.Unknown, f.call(2, lead ++ "Value", "Anything", .{}));
    try testing.expectError(error.Unknown, f.call(9, lead ++ "Accessible", "GetRole", .{}));
    try testing.expectError(error.Bad, f.call(2, lead ++ "Component", "GetExtents", .{}));
}

test "an input's text is read, selected and edited by its characters" {
    var f: Fixture = try .init(&.{
        .{ .id = 1, .role = .window },
        .{ .id = 2, .role = .{ .element = .text_input }, .parent = 1, .value = "kůň běží", .can = .{ .set_text = true }, .selection = .{ .anchor = .{ .run = 5, .index = 4 }, .focus = .{ .run = 5, .index = 8 } } },
        .{ .id = 5, .role = .{ .text_run = .{ .start = 0, .lengths = &.{ 1, 2, 2, 1, 1, 2, 2, 2 }, .words = &.{ 0, 4 }, .at = &.{ 0, 5, 10, 15, 20, 25, 30, 35 }, .widths = &.{ 5, 5, 5, 5, 5, 5, 5, 5 } } }, .parent = 2, .value = "kůň běží", .bounds = .{ .x = 10, .y = 0, .w = 40, .h = 10 } },
    });
    defer f.deinit();
    const text_ = lead ++ "Text";
    var got = try f.call(2, text_, "GetText", .{ 1, -1 });
    try testing.expectEqualStrings("ůň běží", try got[1].str());
    got = try f.call(2, text_, "GetStringAtOffset", .{ 5, @as(u32, 1) });
    try testing.expectEqualStrings("běží", try got[1].str());
    try testing.expectEqual(4, try got[1].i());
    try testing.expectEqual(8, try got[1].i());
    got = try f.call(2, text_, "GetSelection", .{0});
    try testing.expectEqual(4, try got[1].i());
    try testing.expectEqual(8, try got[1].i());
    got = try f.call(2, text_, "GetCharacterExtents", .{ 2, @as(u32, 1) });
    for ([_]i32{ 40, 0, 10, 20 }) |v| try testing.expectEqual(v, try got[1].i());
    got = try f.call(2, text_, "GetOffsetAtPoint", .{ 42, 4, @as(u32, 1) });
    try testing.expectEqual(2, try got[1].i());
    got = try f.call(2, lead ++ "Accessible", "GetChildren", .{});
    try testing.expectEqual(0, try got[1].u());

    _ = try f.call(2, text_, "SetCaretOffset", .{3});
    try testing.expectEqual([2]u32{ 5, 5 }, f.app.take().?.what.select);
    _ = try f.call(2, lead ++ "EditableText", "InsertText", .{ 3, " tu", 3 });
    const r = f.app.take().?;
    defer f.app.done(r);
    try testing.expectEqualStrings("kůň tu běží", r.what.set_text);
}

test "a table is asked about by row and column" {
    var f: Fixture = try .init(&table_nodes);
    defer f.deinit();
    const table_ = lead ++ "Table";
    const props = "org.freedesktop.DBus.Properties";
    var got = try f.call(10, props, "Get", .{ table_, "NRows" });
    _ = try got[1].sig();
    try testing.expectEqual(40, try got[1].i());
    got = try f.call(10, table_, "GetAccessibleAt", .{ 6, 1 });
    _ = try got[1].str();
    try testing.expectEqualStrings("/org/a11y/atspi/accessible/3/10", try got[1].str());
    // A row that is not built, and one that is not there.
    for ([_]i32{ 7, 99, -1 }) |row| {
        var in = try f.call(10, table_, "GetIndexAt", .{ 0, 0 });
        try testing.expectEqual(0, try in[1].i());
        in = if (row == 7) try f.call(10, table_, "GetAccessibleAt", .{ 7, 1 }) else if (row == 99) try f.call(10, table_, "GetAccessibleAt", .{ 99, 1 }) else try f.call(10, table_, "GetAccessibleAt", .{ -1, 1 });
        _ = try in[1].str();
        try testing.expectEqualStrings("/org/a11y/atspi/null", try in[1].str());
    }
    got = try f.call(10, table_, "GetColumnDescription", .{1});
    try testing.expectEqualStrings("Size", try got[1].str());
    got = try f.call(10, table_, "GetRowColumnExtentsAtIndex", .{13});
    try testing.expectEqualStrings("biiiib", got[0]);
    for ([_]i32{ 1, 6, 1, 1, 1, 1 }) |v| try testing.expectEqual(v, try got[1].i());
    got = try f.call(10, table_, "GetSelectedRows", .{});
    try testing.expectEqualStrings("ai", got[0]);
    _ = try got[1].array(4);
    try testing.expectEqual(6, try got[1].i());

    const cell = lead ++ "TableCell";
    got = try f.call(16, props, "Get", .{ cell, "Position" });
    try testing.expectEqualStrings("(ii)", try got[1].sig());
    got = try f.call(16, cell, "GetColumnHeaderCells", .{});
    _ = try got[1].array(8);
    _ = try got[1].str();
    try testing.expectEqualStrings("/org/a11y/atspi/accessible/3/d", try got[1].str());
    try testing.expectError(error.Unknown, f.call(13, cell, "GetRowHeaderCells", .{}));
}

/// Forty rows, of which one is built.
const table_nodes = [_]Node{
    .{ .id = 1, .role = .window },
    .{ .id = 10, .role = .{ .element = .grid }, .parent = 1 },
    .{ .id = 11, .role = .{ .element = .row }, .parent = 10 },
    .{ .id = 12, .role = .{ .element = .column_header }, .parent = 11, .name = "Name" },
    .{ .id = 13, .role = .{ .element = .column_header }, .parent = 11, .name = "Size" },
    .{ .id = 14, .role = .{ .element = .row }, .parent = 10, .position = 7, .count = 40, .selected = true },
    .{ .id = 15, .role = .{ .element = .cell }, .parent = 14, .name = "a.zig" },
    .{ .id = 16, .role = .{ .element = .cell }, .parent = 14, .name = "4 KB" },
};

test "whatever is asked is answered or refused" {
    var f: Fixture = try .init(&([_]Node{
        .{ .id = 1, .role = .window },
        .{ .id = 2, .role = .{ .element = .text_input }, .parent = 1, .value = "kůň\nběží", .can = .{ .set_text = true, .step = true, .click = true, .focus = true }, .range = .{ .value = 1 }, .selection = .{ .anchor = .{ .run = 5, .index = 1 }, .focus = .{ .run = 5, .index = 3 } } },
        .{ .id = 5, .role = .{ .text_run = .{ .start = 0, .lengths = &.{ 1, 2, 2, 1 }, .words = &.{0}, .at = &.{ 0, 5, 10, 15 }, .widths = &.{ 5, 5, 5, 5 } } }, .parent = 2, .value = "kůň\n", .bounds = .{ .x = 0, .y = 0, .w = 20, .h = 10 } },
    } ++ table_nodes[1..].*));
    defer f.deinit();
    const members = comptime [_][]const u8{ "Get", "GetAll", "Set", "GetChildAtIndex", "Contains", "GetAccessibleAtPoint", "GetExtents", "GetPosition", "GetName", "DoAction", "GetText", "GetStringAtOffset", "GetTextBeforeOffset", "GetTextAtOffset", "GetTextAfterOffset", "GetCharacterAtOffset", "GetCharacterExtents", "GetRangeExtents", "GetOffsetAtPoint", "GetSelection", "SetSelection", "AddSelection", "RemoveSelection", "SetCaretOffset", "InsertText", "DeleteText", "SetTextContents", "GetState", "GetAttributes", "GetIndexInParent" } ++ std.meta.fieldNames(TableMember) ++ std.meta.fieldNames(CellMember);
    const nodes_asked = [_]u64{ 0, 1, 2, 10, 13, 16 };
    const ints = [_]i32{ 0, 1, -1, 2, 5, 8, 9, 100, std.math.maxInt(i32), std.math.minInt(i32) };
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();
    for (0..40_000) |_| {
        _ = f.arena.reset(.retain_capacity);
        var in: Body = .{ .gpa = f.arena.allocator() };
        const interface = random.enumValue(Interface);
        const props = random.uintLessThan(u8, 4) == 0;
        if (props) {
            in.str(try std.mem.concat(f.arena.allocator(), u8, &.{ lead, @tagName(interface) }));
            in.str(@tagName(random.enumValue(Property)));
            if (random.boolean()) {
                in.sig("d");
                in.double(@bitCast(random.int(u64)));
            }
        }
        for (0..random.uintLessThan(usize, 5)) |_| if (random.uintLessThan(u8, 4) == 0) in.str("ěx") else in.i(ints[random.uintLessThan(usize, ints.len)]);
        var buf: [96]u8 = undefined;
        const m: Bus.Message = .{
            .path = Bridge.pathOf(.{ .window = 3, .node = nodes_asked[random.uintLessThan(usize, nodes_asked.len)] }, &buf),
            .interface = if (props) "org.freedesktop.DBus.Properties" else try std.mem.concat(f.arena.allocator(), u8, &.{ lead, @tagName(interface) }),
            .member = members[random.uintLessThan(usize, members.len)],
            .body = in.done().?,
        };
        var out: Body = .{ .gpa = f.arena.allocator() };
        _ = answer(&f.app, f.arena.allocator(), &m, &out) catch |err| switch (err) {
            error.Bad, error.Unknown => {},
            error.OutOfMemory => return err,
        };
        while (f.app.take()) |r| f.app.done(r);
    }
}
