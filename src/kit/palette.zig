//! A command palette: a search box over the app's commands, found by fuzzy matching. A
//! command runs an action as its keys would, from where focus was before the palette opened,
//! and shows the shortcut the keymap has for it there; commands that nothing there handles are
//! left out. The ones run lately come first.
//!
//!   if (self.palette) kit.commandPalette(cx, .{ .commands = &commands, .on_close = .on0(cx, self, closePalette) }) else null,
//!
//!   const commands = [_]kit.Command{
//!       .{ .text = "Toggle sidebar", .group = "View", .action = .of(ToggleSidebar{}) },
//!       .{ .text = "Dark theme", .group = "Theme", .keywords = "appearance", .on_run = .of(app, App.dark) },
//!   };

const std = @import("std");
const KeyCode = @import("core").event.KeyCode;
const utf8 = @import("core").utf8;
const style = @import("style");
const scene = @import("scene");
const text = @import("text");
const element = @import("element");
const Input = @import("input").Input;
const App = @import("app").App;
const kit = @import("root.zig");
const modal = @import("modal.zig");
const fuzzy = @import("fuzzy.zig");

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub const Command = struct {
    /// What it does, as a menu item says it: "Toggle sidebar".
    text: []const u8,
    /// Its kind, shown before the text and matched with it: "View".
    group: []const u8 = "",
    /// Other words it is found by, not shown: "dark light appearance".
    keywords: []const u8 = "",
    /// What it runs, as its keys would. Its shortcut shows from the keymap, and it is left out
    /// where nothing handles it.
    action: ?element.Action = null,
    /// What it runs, when it has no action.
    on_run: ?Handler(Run) = null,
    /// Shown at its end instead of the keymap's: "Ctrl+K Ctrl+T".
    shortcut: ?[]const u8 = null,
    icon: ?*const scene.Icon = null,
    disabled: bool = false,
};

/// A command was chosen.
pub const Run = struct {
    command: *const Command,
};

pub const Options = struct {
    /// Copied: they can be built as it renders, with handlers bound then.
    commands: []const Command,
    /// Called to close it: the app stops rendering it. After a command runs, with `.done`.
    on_close: ?Handler(element.DismissEvent) = null,
    placeholder: []const u8 = "Type a command",
    /// Shown when nothing matches.
    empty: []const u8 = "No matching commands",
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

const Palette = struct {
    dialog: modal.Dialog = .{},
    query: text.Field = .{},
    /// What focus was on before it opened offered: its key contexts and the actions handled.
    scope: Input.Scope = .{},
    /// The lit row, in the order shown.
    active: usize = 0,
    /// What was shown, for the keys: the commands in order, valid until the next render.
    shown: []const *const Command = &.{},
    on_close: ?Handler(element.DismissEvent) = null,

    pub fn deinit(self: *Palette, app: *App) void {
        self.query.deinit(app.gpa);
        self.dialog.deinit(app);
    }

    fn inputKey(self: *const Palette) Element.Key {
        return key(self, 0xffff_ffff);
    }

    fn rowKey(self: *const Palette, i: usize) Element.Key {
        return key(self, i);
    }

    fn key(self: *const Palette, i: usize) Element.Key {
        var h = std.hash.Wyhash.init(0x6b69742d70616c);
        h.update(std.mem.asBytes(&@intFromPtr(self)));
        h.update(std.mem.asBytes(&i));
        return @fromBackingInt(h.final() & ~@as(u64, 1) | 2);
    }

    /// The first command that can run from row `i` on, going down or up, around the ends if
    /// `wrap`; the lit one when there is none.
    fn enabledFrom(self: *const Palette, i: usize, down: bool, wrap: bool) usize {
        const n = self.shown.len;
        for (0..if (wrap) n else if (down) n - i else i + 1) |k| {
            const at = if (down) (i + k) % n else (i + n - k) % n;
            if (!self.shown[at].disabled) return at;
        }
        return self.active;
    }

    fn moveTo(self: *Palette, cx: *EventCx, i: usize) void {
        self.active = i;
        cx.scrollTo(self.rowKey(i));
        cx.notify();
    }

    fn keys(self: *Palette, cx: *EventCx, e: *element.KeyEvent) void {
        const n = self.shown.len;
        const plain = @as(u8, @bitCast(e.mods)) == 0;
        const ctrl_only = @as(u8, @bitCast(e.mods)) == @as(u8, @bitCast(@TypeOf(e.mods){ .ctrl = true }));
        switch (e.code) {
            .down => if (plain and n > 0) self.moveTo(cx, self.enabledFrom((self.active + 1) % n, true, true)) else return,
            .up => if (plain and n > 0) self.moveTo(cx, self.enabledFrom((self.active + n - 1) % n, false, true)) else return,
            // At an end, back to the nearest that can run.
            .page_down => if (plain and n > 0) self.moveTo(cx, self.enabledFrom(@min(self.active + page, n - 1), false, false)) else return,
            .page_up => if (plain and n > 0) self.moveTo(cx, self.enabledFrom(self.active -| page, true, false)) else return,
            .enter => if (plain) {
                if (self.active < n) self.run(cx, self.shown[self.active]);
            } else return,
            else => if (ctrl_only and e.code == KeyCode.char('n') and n > 0)
                self.moveTo(cx, self.enabledFrom((self.active + 1) % n, true, true))
            else if (ctrl_only and e.code == KeyCode.char('p') and n > 0)
                self.moveTo(cx, self.enabledFrom((self.active + n - 1) % n, false, true))
            else
                return,
        }
        e.stop();
    }

    fn changed(self: *Palette, cx: *EventCx, _: *element.ChangeEvent) void {
        self.active = 0;
        cx.scrollTo(self.rowKey(0));
        cx.notify();
    }

    fn clicked(self: *Palette, cx: *EventCx, e: *element.MouseEvent, c: *const Command) void {
        e.stop();
        self.run(cx, c);
    }

    fn hovered(self: *Palette, cx: *EventCx, i: usize) void {
        if (self.active == i) return;
        self.active = i;
        cx.notify();
    }

    fn outside(self: *Palette, e: *element.MouseEvent) void {
        e.stop();
        if (!self.dialog.outside) return;
        self.close(.outside_press);
    }

    fn close(self: *Palette, reason: element.DismissEvent.Reason) void {
        var d: element.DismissEvent = .{ .reason = reason };
        if (self.on_close) |h| h.call(&d);
    }

    /// Focus goes back first, so the command acts where the app was, and stays wherever the
    /// command puts it.
    fn run(self: *Palette, cx: *EventCx, c: *const Command) void {
        if (c.disabled) return;
        if (cx.app.global(Recent)) |r| r.note(c) else |_| {}
        const restore = self.dialog.restore;
        self.dialog.opened = false;
        if (cx.window) |w| {
            w.input.focus(restore);
            if (c.action) |a| if (Input.hitOfKey(&w.frame, restore)) |at| {
                _ = w.input.dispatchFrom(&w.frame, at, a);
            };
        }
        if (c.on_run) |h| {
            var r: Run = .{ .command = c };
            h.call(&r);
        }
        self.close(.done);
        cx.notify();
    }
};

const page = 8;

/// The commands run lately, most recent first, shown first while the query is empty.
const Recent = struct {
    ids: [16]u64 = @splat(0),

    fn note(self: *Recent, c: *const Command) void {
        const id = idOf(c);
        const at = std.mem.indexOfScalar(u64, &self.ids, id) orelse self.ids.len - 1;
        std.mem.copyBackwards(u64, self.ids[1 .. at + 1], self.ids[0..at]);
        self.ids[0] = id;
    }

    fn rank(self: *const Recent, c: *const Command) usize {
        return std.mem.indexOfScalar(u64, &self.ids, idOf(c)) orelse self.ids.len;
    }

    fn idOf(c: *const Command) u64 {
        var h = std.hash.Wyhash.init(0);
        h.update(c.group);
        h.update(&.{0});
        h.update(c.text);
        return h.final() | 1;
    }
};

const Found = struct {
    command: *const Command,
    order: usize,
    score: i32,
    /// Matched byte offsets in "group: text"; empty when the keywords matched.
    at: []const u16,

    fn before(_: void, a: Found, b: Found) bool {
        if (a.score != b.score) return a.score > b.score;
        return a.order < b.order;
    }
};

const separator = ": ";

pub fn commandPalette(cx: *RenderCx, opts: Options) *Element {
    return build(cx, opts) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
}

fn build(cx: *RenderCx, opts: Options) error{OutOfMemory}!*Element {
    const l = kit.look(cx);
    const arena = cx.build.arena;
    const p = cx.state(Palette, opts.key);
    p.on_close = opts.on_close;
    if (!p.dialog.opened) if (cx.app.active_window) |w| {
        p.scope = w.input.scope;
    };
    _ = p.dialog.enter(cx, p.inputKey());

    const recent = cx.app.global(Recent) catch return error.OutOfMemory;
    // With their strings: a command run later must not point at the caller's render stack.
    const commands = try arena.dupe(Command, opts.commands);
    for (commands) |*c| {
        c.text = try arena.dupe(u8, c.text);
        c.group = try arena.dupe(u8, c.group);
        c.keywords = try arena.dupe(u8, c.keywords);
        if (c.shortcut) |sc| c.shortcut = try arena.dupe(u8, sc);
    }
    const query = std.mem.trim(u8, p.query.text(), &std.ascii.whitespace);
    var found: std.ArrayList(Found) = .empty;
    var hay: [fuzzy.max_text]u8 = undefined;
    var at: [fuzzy.max_query]u16 = undefined;
    for (commands, 0..) |*c, i| {
        if (c.action) |a| if (!p.scope.handles(a.id)) continue;
        if (query.len == 0) {
            try found.append(arena, .{ .command = c, .order = recent.rank(c) * commands.len + i, .score = 0, .at = &.{} });
            continue;
        }
        const label = labelOf(c, &hay);
        if (fuzzy.match(query, label, &at)) |m| {
            try found.append(arena, .{ .command = c, .order = i, .score = m.score, .at = try arena.dupe(u16, m.positions) });
        } else if (c.keywords.len > 0) if (fuzzy.match(query, c.keywords, &at)) |m| {
            try found.append(arena, .{ .command = c, .order = i, .score = m.score - 24, .at = &.{} });
        };
    }
    std.sort.pdq(Found, found.items, {}, Found.before);
    const shown = try arena.alloc(*const Command, found.items.len);
    for (found.items, shown) |f, *s| s.* = f.command;
    p.shown = shown;
    if (p.active >= shown.len) p.active = shown.len -| 1;
    if (shown.len > 0) p.active = p.enabledFrom(p.active, true, true);

    // Text lines up past an icon column when any command shown has an icon.
    var icons = false;
    for (shown) |c| icons = icons or c.icon != null;
    const list = if (shown.len == 0)
        ui.div(cx, .{ .class = &.{&l.palette_empty}, .a11y = .{ .role = .status, .live = .polite } }).child(opts.empty)
    else
        ui.div(cx, .{ .class = &.{&l.palette_list}, .a11y = .{ .role = .list_box, .label = opts.placeholder } });
    for (found.items, 0..) |f, i| {
        const c = f.command;
        const on = i == p.active;
        const row = ui.div(cx, .{
            .key = p.rowKey(i),
            .class = &.{&l.palette_item},
            .selected = on,
            .disabled = c.disabled,
            .a11y = .{ .role = .option, .label = c.text, .toggled = if (on) .on else .off, .focusable = false },
            .on_click = .on(cx, p, Palette.clicked, .{c}),
            .on_mouse_move = .on(cx, p, Palette.hovered, .{i}),
        });
        if (icons) row.add(ui.div(cx, .{ .class = &.{ &l.menu_lead, &l.palette_group } }).child(if (c.icon) |icon| ui.icon(cx, .{}, icon, 16) else null));
        row.add(try highlighted(cx, l, c, f.at));
        if (try shortcutOf(cx, l, p, c)) |s| row.add(s);
        list.add(row);
    }

    const palette = ui.div(cx, .{
        .class = kit.state.classes(cx, &.{&l.palette}, opts.class),
        .style = opts.style,
        .a11y = .{ .role = .dialog, .label = "Command palette", .modal = true },
        .on_click = .on0(cx, p, stop),
        .on_mouse_down = .on0(cx, &p.dialog, modal.Dialog.pressIn),
    }).children(.{
        ui.div(cx, .{ .class = &.{&l.palette_search} }).children(.{
            ui.icon(cx, .{}, l.search_icon, 16),
            ui.input(cx, .{
                .focus = p.inputKey(),
                .class = &.{&l.palette_input},
                .placeholder = opts.placeholder,
                .a11y = .{ .role = .combo_box, .label = opts.placeholder, .expanded = true },
                .on_key_down = .on(cx, p, Palette.keys, .{}),
                .on_change = .on(cx, p, Palette.changed, .{}),
            }, &p.query),
        }),
        list,
    });
    return ui.div(cx, .{
        .key = opts.key,
        .overlay = .{ .anchor = .window },
        .class = &.{ &l.backdrop, &l.palette_backdrop },
        .on_click = .on(cx, p, Palette.outside, .{}),
        .on_mouse_down = .on0(cx, &p.dialog, modal.Dialog.pressOut),
        .on_dismiss = opts.on_close,
    }).child(palette);
}

fn stop(_: *Palette, e: *element.MouseEvent) void {
    e.stop();
}

/// "group: text", or the text alone, in `buf`.
fn labelOf(c: *const Command, buf: *[fuzzy.max_text]u8) []const u8 {
    if (c.group.len == 0) return wholeChars(c.text[0..@min(c.text.len, buf.len)]);
    var w: std.Io.Writer = .fixed(buf);
    w.print("{s}" ++ separator ++ "{s}", .{ c.group, c.text }) catch {};
    return wholeChars(w.buffered());
}

/// `s` without a character cut short at its end.
fn wholeChars(s: []const u8) []const u8 {
    var i = s.len;
    // Back over continuation bytes to the last character's start.
    while (i > 0 and s[i - 1] & 0xc0 == 0x80) i -= 1;
    if (i == 0) return s[0..0];
    const want = std.unicode.utf8ByteSequenceLength(s[i - 1]) catch return s[0 .. i - 1];
    return if (s.len - (i - 1) >= want) s else s[0 .. i - 1];
}

const label_row: style.Style = .{ .display = .flex, .min_width = .px(0), .overflow_x = .hidden };

/// The command's group and text, the matched characters lit.
fn highlighted(cx: *RenderCx, l: *const kit.Look, c: *const Command, at: []const u16) error{OutOfMemory}!*Element {
    const row = ui.div(cx, .{ .style = label_row });
    var buf: [fuzzy.max_text]u8 = undefined;
    const label = labelOf(c, &buf);
    const text_start = if (c.group.len > 0) c.group.len + separator.len else 0;
    var i: usize = 0;
    var next: usize = 0;
    while (i < label.len) {
        const lit = next < at.len and at[next] == i;
        // A run of lit characters, or of plain ones, that stays on one side of the separator.
        var j = i;
        while (j < label.len) {
            if (j == text_start and j != i) break;
            const here = next < at.len and at[next] == j;
            if (here != lit) break;
            j = @min(label.len, j + utf8.at(label, j).len);
            while (next < at.len and at[next] < j) next += 1;
        }
        const muted = i < text_start;
        const cls: []const *const style.Style = if (lit and muted) &.{ &l.palette_group, &l.palette_match } else if (lit) &.{&l.palette_match} else if (muted) &.{&l.palette_group} else &.{};
        row.add(ui.text(cx, .{ .class = cls }, label[i..j]));
        i = j;
    }
    return row;
}

/// Its shortcut as key caps: the one given, or the keymap's from where the palette opened.
fn shortcutOf(cx: *RenderCx, l: *const kit.Look, p: *const Palette, c: *const Command) error{OutOfMemory}!?*Element {
    const caps = ui.div(cx, .{ .class = &.{&l.palette_shortcut} });
    if (c.shortcut) |s| {
        if (s.len == 0) return null;
        var it = std.mem.tokenizeScalar(u8, s, ' ');
        while (it.next()) |k| caps.add(ui.text(cx, .{ .class = &.{&l.kbd} }, k));
        return caps;
    }
    const a = c.action orelse return null;
    var path: [16][]const u8 = undefined;
    const b = cx.app.keymap.bindingFor(a, p.scope.path(&path)) orelse return null;
    for (b.sequence()) |k| caps.add(ui.text(cx, .{ .class = &.{&l.kbd} }, try std.fmt.allocPrint(cx.build.arena, "{f}", .{k})));
    return caps;
}
