//! What a user does with the examples, as steps for `drive.mjs` to do in a browser, and pictures of
//! what is to come of them. Both come from running the same apps without a window.

const std = @import("std");
const zui = @import("zui");
const Headless = zui.app.Headless;
const Phase = zui.core.event.Touch.Phase;

const page = struct {
    /// The next step, as JSON.
    extern "zui" fn step(json: [*]const u8, len: usize) void;
    extern "zui" fn picture(rgba: [*]const u8, width: u32, height: u32) void;
    /// What screen readers are to get where the last step is: `Told`s as JSON.
    extern "zui" fn tree(json: [*]const u8, len: usize) void;
};

const Step = union(enum) {
    /// The app the next ones are for.
    app: struct { name: []const u8, size: [2]f32 },
    move: [2]f32,
    down: Press,
    up: Press,
    wheel: struct { at: [2]f32, by: [2]f32 },
    pinch: struct { at: [2]f32, by: f32 },
    touch: struct { phase: Phase, at: [2]f32 },
    key: []const u8,
    /// What a key types with AltGr, and its place.
    altgr: [2][]const u8,
    type: []const u8,
    /// What an input method shows, with its caret after so many characters.
    compose: struct { text: []const u8, cursor: i32 },
    commit: []const u8,
    resize: struct { size: [2]f32, scale: f32 },
    system: struct { dark: bool, still: bool },
    wait: u32,
    /// The app looks like the picture that follows, if not at once then soon.
    check: []const u8,
    /// Screen readers get the tree that follows.
    read: []const u8,

    const Press = struct { at: [2]f32, button: u8 = 0, clicks: u8 = 1 };
};

/// A node of the tree, in words `drive.mjs` has for what the browser made of it too.
const Told = struct {
    depth: usize,
    role: []const u8,
    name: []const u8,
    value: []const u8,
    description: []const u8,
    placeholder: []const u8,
    range: ?[3]f64,
    toggled: ?[]const u8,
    selected: ?bool,
    expanded: ?bool,
    sorted: ?[]const u8,
    level: u32,
    position: u32,
    count: u32,
    disabled: bool,
    read_only: bool,
    required: bool,
    invalid: bool,
    modal: bool,
    focused: bool,
    active: bool,

    /// Rows out of sight are there or not by how the app came to show the others.
    fn unseen(tree: anytype, n: anytype) bool {
        if (!n.is(.row) and !n.is(.option) and !n.is(.tree_item)) return false;
        var at = tree.get(n.parent);
        while (at) |p| : (at = tree.get(p.parent)) {
            if (!p.is(.table) and !p.is(.grid) and !p.is(.list_box) and !p.is(.tree)) continue;
            return n.bounds.y + n.bounds.h <= p.bounds.y + 1 or n.bounds.y >= p.bounds.y + p.bounds.h - 1;
        }
        return false;
    }

    fn list(gpa: std.mem.Allocator, out: *std.ArrayList(Told), tree: anytype, id: u64, depth: usize) !void {
        const n = tree.get(id) orelse return;
        if (n.role == .text_run or unseen(tree, n)) return;
        if (n.role == .element) try out.append(gpa, .{
            .depth = depth,
            .role = @tagName(n.role.element),
            .name = n.name,
            .value = n.value,
            .description = n.description,
            .placeholder = n.placeholder,
            .range = if (n.range) |r| .{ r.value, r.min, r.max } else null,
            .toggled = if (n.toggled) |t| @tagName(t) else null,
            .selected = n.selected,
            .expanded = n.expanded,
            .sorted = if (n.sorted) |d| @tagName(d) else null,
            .level = n.level,
            .position = n.position,
            .count = n.count,
            .disabled = n.disabled,
            .read_only = n.read_only,
            .required = n.required,
            .invalid = n.invalid,
            .modal = n.modal,
            .focused = tree.focus == id,
            .active = if (tree.get(tree.focus)) |f| f.active == id else false,
        });
        for (n.children) |c| try list(gpa, out, tree, c, depth + 1);
    }
};

const Script = struct {
    gpa: std.mem.Allocator,
    app: *zui.App,
    h: Headless,
    scale: f32 = 1,

    fn note(s: *Script, step: Step) !void {
        const json = try std.json.Stringify.valueAlloc(s.gpa, step, .{});
        defer s.gpa.free(json);
        page.step(json.ptr, json.len);
    }

    fn middle(s: *Script, role: Headless.Role, name: []const u8) ![2]f32 {
        const n = (try s.h.access()).find(role, name) orelse return error.NotThere;
        return .{ @round(n.bounds.x + n.bounds.w / 2), @round(n.bounds.y + n.bounds.h / 2) };
    }

    fn click(s: *Script, role: Headless.Role, name: []const u8) !void {
        try s.clickAt(try s.middle(role, name));
    }

    fn clickAt(s: *Script, at: [2]f32) !void {
        try s.note(.{ .move = at });
        try s.note(.{ .down = .{ .at = at } });
        try s.note(.{ .up = .{ .at = at } });
        // A frame passes while the button is down, as `drive.mjs` waits for.
        try s.h.hold(at[0], at[1]);
        try s.h.release(at[0], at[1]);
    }

    fn drag(s: *Script, from: [2]f32, to: [2]f32) !void {
        try s.note(.{ .move = from });
        try s.note(.{ .down = .{ .at = from } });
        try s.h.hold(from[0], from[1]);
        const half: [2]f32 = .{ (from[0] + to[0]) / 2, (from[1] + to[1]) / 2 };
        for ([_][2]f32{ half, to }) |at| {
            try s.note(.{ .move = at });
            try s.h.move(at[0], at[1]);
        }
        try s.note(.{ .up = .{ .at = to } });
        try s.h.release(to[0], to[1]);
    }

    fn away(s: *Script) !void {
        const size = s.h.window.size;
        const at: [2]f32 = .{ size[0] - 2, size[1] - 2 };
        try s.note(.{ .move = at });
        try s.h.move(at[0], at[1]);
    }

    fn press(s: *Script, keys: []const u8) !void {
        var it = std.mem.tokenizeScalar(u8, keys, ' ');
        while (it.next()) |key| try s.note(.{ .key = key });
        try s.h.press(keys);
    }

    fn write(s: *Script, text: []const u8) !void {
        try s.note(.{ .type = text });
        for (text, 0..) |c, i| {
            if (c != ' ') try s.h.press(&.{std.ascii.toLower(c)}) else try s.h.press("space");
            try s.h.textInput(text[i..][0..1]);
        }
    }

    fn compose(s: *Script, text: []const u8, cursor: i32) !void {
        try s.note(.{ .compose = .{ .text = text, .cursor = cursor } });
        try s.h.textEditing(text, cursor, 0);
    }

    fn commit(s: *Script, text: []const u8) !void {
        try s.note(.{ .commit = text });
        try s.h.textInput(text);
    }

    fn wheel(s: *Script, at: [2]f32, by: f32) !void {
        try s.note(.{ .wheel = .{ .at = at, .by = .{ 0, by } } });
        try s.h.wheel(at[0], at[1], by / 120);
    }

    /// `by` as a wheel turns: what a browser makes of a touchpad's fingers.
    fn pinch(s: *Script, at: [2]f32, by: f32) !void {
        try s.note(.{ .pinch = .{ .at = at, .by = by } });
        try s.h.pinch(at[0], at[1], @exp(-by / 100));
    }

    fn touch(s: *Script, phase: Phase, at: [2]f32) !void {
        try s.note(.{ .touch = .{ .phase = phase, .at = at } });
        try s.h.touch(phase, at[0], at[1]);
    }

    fn wait(s: *Script, ms: u32) !void {
        try s.note(.{ .wait = ms });
        try s.h.advance(ms);
    }

    fn resize(s: *Script, size: [2]f32, scale: f32) !void {
        try s.note(.{ .resize = .{ .size = size, .scale = scale } });
        s.scale = scale;
        s.h.window.resize(size, scale);
        try s.h.settle();
    }

    fn system(s: *Script, dark: bool, still: bool) !void {
        try s.note(.{ .system = .{ .dark = dark, .still = still } });
        s.app.setSystemTheme(if (dark) .dark else .light);
        s.app.setSystemReducedMotion(still);
        try s.h.settle();
    }

    fn check(s: *Script, name: []const u8) !void {
        // What moves comes to rest.
        for (0..30) |_| try s.h.advance(100);
        try s.shows(name);
    }

    fn read(s: *Script, name: []const u8) !void {
        for (0..30) |_| try s.h.advance(100);
        try s.note(.{ .read = name });
        try s.tell();
    }

    fn tell(s: *Script) !void {
        var told: std.ArrayList(Told) = .empty;
        defer told.deinit(s.gpa);
        const tree = try s.h.access();
        try Told.list(s.gpa, &told, tree, tree.nodes.items[0].id, 0);
        const json = try std.json.Stringify.valueAlloc(s.gpa, told.items, .{});
        defer s.gpa.free(json);
        page.tree(json.ptr, json.len);
    }

    fn shows(s: *Script, name: []const u8) !void {
        try s.note(.{ .check = name });
        try s.tell();
        var renderer = try zui.render.Renderer.initHeadless(s.gpa, .{});
        defer renderer.deinit();
        const w = &s.h.window;
        w.dirty = true;
        _ = try w.draw(renderer.atlas());
        const px: [2]u32 = .{ @intFromFloat(@round(w.size[0] * s.scale)), @intFromFloat(@round(w.size[1] * s.scale)) };
        const pixels = try renderer.snapshot(s.gpa, &w.scene, px, s.app.shown.named.get(.background));
        defer s.gpa.free(pixels);
        page.picture(pixels.ptr, px[0], px[1]);
        // The next is drawn with another atlas.
        w.dirty = true;
    }
};

pub fn main(init: std.process.Init) !void {
    var platform = try zui.platform.Platform.init();
    defer platform.deinit();
    inline for (.{
        .{ "tasks", @import("tasks"), "Tasks", .{ 480, 560 }, tasks },
        .{ "board", @import("board"), "Board", .{ 520, 260 }, board },
        .{ "lists", @import("lists"), "Cities", .{ 480, 400 }, lists },
        .{ "forms", @import("forms"), "Account", .{ 440, 480 }, forms },
        .{ "actions", @import("actions"), "Reader", .{ 480, 300 }, actions },
        .{ "views", @import("views"), "Shop", .{ 400, 360 }, views },
        .{ "styles", @import("styles"), "Packs", .{ 560, 180 }, styles },
        .{ "motion", @import("motion"), "Motion", .{ 420, 300 }, motion },
        .{ "jobs", @import("jobs"), "Primes", .{ 360, 160 }, jobs },
        .{ "drawing", @import("drawing"), "Week", .{ 640, 220 }, drawing },
        .{ "heard", @import("heard"), "Heard", .{ 480, 200 }, heard },
        .{ "typed", @import("typed"), "Typed", .{ 480, 420 }, typed },
        .{ "parts", @import("parts"), "Parts", .{ 640, 1400 }, parts },
    }) |x| {
        const name, const example, const View, const size, const steps = x;
        const app = try zui.App.create(init.gpa, .{ .io = init.io });
        defer app.destroy();
        zui.platform.Platform.readLocale(&app.locale);
        if (@hasDecl(example, "setUp")) try example.setUp(app);
        const view = try app.view(@field(example, View), if (@hasDecl(@field(example, View), "sample")) try .sample(app) else .{});
        var s: Script = .{ .gpa = init.gpa, .app = app, .h = .init(app, view, size) };
        defer s.h.deinit();
        s.h.window.input.tab_leaves = true;
        app.setSystemTheme(.light);
        try s.h.settle();
        try s.note(.{ .app = .{ .name = name, .size = size } });
        try steps(&s);
    }
}

fn tasks(s: *Script) !void {
    try s.click(.text_input, "What needs doing?");
    try s.write("Water the Plants");
    try s.press("enter");
    try s.write("Cal the bank");
    try s.press("home right right right");
    try s.write("l");
    try s.press("enter");
    try s.check("typed");
    try s.click(.checkbox, "Water the Plants");
    try s.away();
    try s.check("done");
    try s.resize(.{ 600, 420 }, 1);
    try s.check("resized");
    try s.resize(.{ 600, 420 }, 2);
    try s.check("zoomed");
    try s.system(true, false);
    try s.check("dark");
    try s.system(false, false);
    try s.resize(.{ 480, 560 }, 1);
    try s.click(.button, "Delete");
    try s.away();
    try s.check("deleted");
}

fn board(s: *Script) !void {
    try s.drag(.{ 80, 80 }, .{ 400, 120 });
    try s.away();
    try s.check("dropped");
    try s.touch(.start, .{ 80, 80 });
    try s.wait(700);
    try s.touch(.move, .{ 200, 100 });
    try s.touch(.move, .{ 400, 120 });
    try s.touch(.end, .{ 400, 120 });
    try s.check("dropped by finger");
}

fn lists(s: *Script) !void {
    try s.click(.column_header, "People");
    try s.away();
    try s.check("sorted");
    try s.wheel(.{ 200, 200 }, 360);
    try s.check("scrolled");
    try s.touch(.start, .{ 200, 300 });
    for (0..10) |i| try s.touch(.move, .{ 200, 280 - @as(f32, @floatFromInt(i)) * 20 });
    try s.wait(300);
    try s.touch(.end, .{ 200, 100 });
    try s.check("scrolled by finger");
    try s.clickAt(.{ 200, 200 });
    try s.press("down down shift-down shift-down");
    try s.check("picked");
}

fn forms(s: *Script) !void {
    try s.click(.text_input, "Name");
    try s.write("Ada");
    try s.press("tab");
    try s.write("ada");
    // What is wrong shows as the field is left, and moves the button from under the pointer.
    try s.click(.button, "Save");
    try s.check("wrong");
    try s.click(.text_input, "Email");
    try s.press("primary-a backspace");
    try s.write("ada@example.com");
    try s.click(.button, "Save");
    try s.check("saved");
}

fn actions(s: *Script) !void {
    try s.clickAt(.{ 200, 200 });
    try s.press("primary-= primary-= primary-- primary-=");
    try s.check("larger");
    try s.click(.menu_item, "View");
    try s.check("menu");
    try s.press("down enter");
    try s.check("smaller");
}

fn views(s: *Script) !void {
    try s.click(.button, "Buy");
    try s.away();
    for (0..4) |_| try s.h.advance(1000);
    try s.shows("ticked");
}

fn styles(s: *Script) !void {
    try s.clickAt(.{ 60, 60 });
    try s.away();
    try s.check("picked");
}

fn motion(s: *Script) !void {
    try s.system(false, true);
    try s.click(.button, "Toggle");
    try s.away();
    try s.check("toggled");
    try s.system(false, false);
}

fn jobs(s: *Script) !void {
    try s.click(.button, "Count primes");
    try s.away();
    try s.h.finishTasks();
    try s.check("found");
}

fn drawing(s: *Script) !void {
    try s.check("drawn");
}

fn typed(s: *Script) !void {
    try s.check("in the browser's fonts");
    try s.click(.text_input, "Name");
    try s.write("a b");
    try s.press("left");
    try s.compose("に", 1);
    try s.compose("にほん", 2);
    try s.check("composing");
    try s.commit("日本");
    try s.check("composed");
    try s.compose("か", 1);
    try s.compose("", 0);
    try s.check("given up");
}

fn parts(s: *Script) !void {
    try s.read("controls");
    try s.click(.tab, "Fields");
    try s.read("fields");
    try s.click(.button, "Send");
    try s.read("what is wrong in them");
    try s.write("Ada");
    try s.click(.combo_box, "Size");
    try s.press("down");
    try s.read("a list to select from");
    try s.press("escape");
    try s.click(.combo_box, "City");
    try s.write("o");
    try s.press("down");
    try s.read("a list to search");
    try s.press("escape");
    try s.click(.tab, "Lists");
    try s.read("lists");
    try s.click(.option, "File 2");
    try s.press("down shift-down");
    try s.read("rows picked");
    try s.click(.tree_item, "Node 1");
    try s.press("right down");
    try s.read("a tree opened");
    try s.click(.tab, "Content");
    try s.read("content");
    try s.click(.tab, "Layers");
    try s.read("layers");
    try s.click(.button, "Sort");
    try s.press("down down right");
    try s.read("menus");
    try s.press("escape escape");
    try s.click(.menu_item, "File");
    try s.read("the menu bar");
    try s.press("escape");
    try s.click(.button, "Ask");
    try s.read("a dialog");
    try s.press("escape");
    try s.click(.button, "Slide");
    try s.read("a sheet");
    try s.press("escape");
    try s.click(.button, "Command");
    try s.write("sort");
    try s.press("down");
    try s.read("the command palette");
    try s.press("escape");
}

fn heard(s: *Script) !void {
    const at: [2]f32 = .{ 240, 100 };
    try s.clickAt(at);
    for ([_][]const u8{ "a", "shift-a", "ctrl-shift-1", "alt-x", "f5", "up", "ctrl-/", "delete" }) |key| {
        try s.press(key);
        try s.check(key);
    }
    // Shortcuts are where Latin has its letters, and AltGr is no modifier.
    try s.note(.{ .key = "ctrl-\u{444}" });
    try s.h.press("ctrl-a");
    try s.check("Cyrillic");
    try s.note(.{ .altgr = .{ "@", "KeyQ" } });
    try s.h.press("q");
    try s.check("AltGr");
    for (1..4) |clicks| {
        const p: Step.Press = .{ .at = at, .clicks = @intCast(clicks) };
        try s.note(.{ .down = p });
        try s.note(.{ .up = p });
        try s.h.pointer(at[0], at[1], @intCast(clicks), .{}, at);
    }
    try s.check("triple click");
    try s.note(.{ .down = .{ .at = at, .button = 2 } });
    try s.note(.{ .up = .{ .at = at, .button = 2 } });
    try s.h.rightClick(at[0], at[1]);
    try s.check("right click");
    try s.wheel(at, 240);
    try s.check("wheel");
    try s.pinch(at, -20);
    try s.check("pinch");
}
