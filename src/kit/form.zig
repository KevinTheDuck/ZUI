//! Forms: what is wrong with a field, when it is said, and a submit that waits until nothing
//! is. A field's `rules` and `check` show once the user has left it after changing it, or tried
//! to submit; submitting with something wrong puts focus on the first such field instead.
//!
//!   form: kit.Form = .{},
//!
//!   kit.textField(cx, .{ .label = "Email", .form = &self.form, .rules = &.{ .required, .email } }, &self.email),
//!   kit.formField(cx, .{ .label = "Plan", .form = &self.form, .check = if (self.plan == null) "Pick a plan" else null },
//!       kit.select(cx, Plan, .{ ... })),
//!   kit.button(cx, .{ .text = "Create", .on_click = self.form.submit(cx, .on0(cx, self, create)) }),

const std = @import("std");
const style = @import("style");
const text = @import("text");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");
const classes = @import("state.zig").classes;

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

/// Something a text must be. All but `required` let an empty one be.
pub const Rule = struct {
    is: Is,
    /// Said instead of the rule's own words: `.{ .is = .email, .message = "..." }`.
    message: ?[]const u8 = null,

    pub const Is = union(enum) {
        required,
        email,
        /// At least, or at most, this many characters.
        at_least: u32,
        at_most: u32,
        /// What is wrong with the text, or null: shown as it is, so not from the stack.
        custom: *const fn (text: []const u8) ?[]const u8,
    };

    pub const required: Rule = .{ .is = .required };
    pub const email: Rule = .{ .is = .email };

    pub fn atLeast(n: u32) Rule {
        return .{ .is = .{ .at_least = n } };
    }

    pub fn atMost(n: u32) Rule {
        return .{ .is = .{ .at_most = n } };
    }

    pub fn custom(f: *const fn (text: []const u8) ?[]const u8) Rule {
        return .{ .is = .{ .custom = f } };
    }

    /// What `s` breaks of `rules`, in their order.
    pub fn firstBroken(rules: []const Rule, s: []const u8) ?Broken {
        for (rules) |r| {
            const words: ?[]const u8 = switch (r.is) {
                .required => if (std.mem.trim(u8, s, &std.ascii.whitespace).len > 0) null else "",
                .email => if (s.len == 0 or isEmail(s)) null else "",
                .at_least => |n| if (s.len == 0 or count(s) >= n) null else "",
                .at_most => |n| if (count(s) <= n) null else "",
                .custom => |f| if (s.len == 0) null else f(s),
            };
            if (words) |w| return .{ .rule = r, .words = w };
        }
        return null;
    }

    pub const Broken = struct {
        rule: Rule,
        words: []const u8,

        fn message(b: Broken, arena: std.mem.Allocator) error{OutOfMemory}![]const u8 {
            if (b.rule.message) |m| return m;
            return switch (b.rule.is) {
                .required => "Fill this in",
                .email => "Not an email address",
                .at_least => |n| std.fmt.allocPrint(arena, "At least {d} character{s}", .{ n, if (n == 1) "" else "s" }),
                .at_most => |n| std.fmt.allocPrint(arena, "At most {d} character{s}", .{ n, if (n == 1) "" else "s" }),
                .custom => b.words,
            };
        }
    };

    fn count(s: []const u8) usize {
        return std.unicode.utf8CountCodepoints(s) catch s.len;
    }

    fn isEmail(s: []const u8) bool {
        const at = std.mem.findScalar(u8, s, '@') orelse return false;
        const host = s[at + 1 ..];
        if (at == 0 or std.mem.findScalar(u8, host, '@') != null) return false;
        for (s) |c| if (c <= ' ') return false;
        const dot = std.mem.findScalarLast(u8, host, '.') orelse return false;
        return dot > 0 and dot + 1 < host.len;
    }
};

/// Nothing is wrong, so the app can take what the form holds.
pub const Submit = struct {};

/// Kept in the view beside what its fields hold. Its fields are all in that view.
pub const Form = struct {
    /// Submitted with something wrong: every field says what is.
    tried: bool = false,
    /// Counts what `reset` starts over.
    round: u32 = 0,
    first: ?*Check = null,
    last: ?*Check = null,
    renders: u64 = 0,
    on_submit: ?Handler(Submit) = null,

    const Check = struct {
        next: ?*Check = null,
        control: *const Element,
        field: ?*const text.Field = null,
        rules: []const Rule = &.{},
        problem: ?[]const u8 = null,

        fn broken(c: *const Check) bool {
            if (c.field) |f| if (Rule.firstBroken(c.rules, f.text()) != null) return true;
            return c.problem != null;
        }
    };

    /// For the button that submits it. Enter in its text fields submits it too.
    pub fn submit(self: *Form, cx: *RenderCx, on_submit: Handler(Submit)) Handler(element.MouseEvent) {
        self.sync(cx);
        self.on_submit = on_submit;
        return .on(cx, self, clicked, .{});
    }

    /// Starts over, as for the next thing to fill in: nothing says it is wrong until it is
    /// changed or submitted. A submit that goes through does this by itself.
    pub fn reset(self: *Form) void {
        self.tried = false;
        self.round +%= 1;
    }

    /// Runs `on_submit` if nothing is wrong, else shows what is.
    pub fn send(self: *Form, cx: *EventCx) void {
        cx.notify();
        var c = self.first;
        while (c) |at| : (c = at.next) if (at.broken()) {
            self.tried = true;
            const key = focusOf(at.control);
            if (key != .none) cx.revealFocus(key);
            return;
        };
        self.reset();
        var e: Submit = .{};
        if (self.on_submit) |h| h.call(&e);
    }

    fn clicked(self: *Form, cx: *EventCx) void {
        self.send(cx);
    }

    /// Forgets the last render's fields as the first of this one's comes.
    fn sync(self: *Form, cx: *const RenderCx) void {
        if (self.renders == cx.renders()) return;
        self.renders = cx.renders();
        self.first = null;
        self.last = null;
        self.on_submit = null;
    }

    fn add(self: *Form, cx: *RenderCx, check: Check) void {
        self.sync(cx);
        const c = cx.build.arena.create(Check) catch {
            cx.build.failed = true;
            return;
        };
        c.* = check;
        if (self.last) |l| l.next = c else self.first = c;
        self.last = c;
    }
};

/// The focus key of the first control in `el`, itself included.
fn focusOf(el: *const Element) Element.Key {
    if (el.disabled) return .none;
    const own = el.focusKey();
    if (own != .none) return own;
    var it = el.iterator();
    while (it.next()) |c| {
        const k = focusOf(c);
        if (k != .none) return k;
    }
    return .none;
}

/// What a field keeps to know when to say what is wrong.
pub const Watch = struct {
    /// The form's round it was left in, once changed.
    left: ?u32 = null,
    changed: bool = false,

    fn round(form: ?*const Form) u32 {
        return if (form) |f| f.round else 0;
    }

    pub fn leave(self: *Watch, form: ?*const Form) void {
        if (self.changed) self.left = round(form);
        self.changed = false;
    }

    /// Whether it is time to say what is wrong.
    fn due(self: *const Watch, form: ?*const Form) bool {
        return self.left == round(form) or (if (form) |f| f.tried else false);
    }
};

/// Adds a text field to its form.
pub fn addText(cx: *RenderCx, form: ?*Form, control: *const Element, field: *const text.Field, rules: []const Rule, check: ?[]const u8) void {
    const f = form orelse return;
    const kept = cx.build.arena.dupe(Rule, rules) catch {
        cx.build.failed = true;
        return;
    };
    f.add(cx, .{ .control = control, .field = field, .rules = kept, .problem = check });
}

/// What to say of a text field now, if anything.
pub fn textProblem(cx: *RenderCx, w: *const Watch, form: ?*const Form, value: []const u8, rules: []const Rule, check: ?[]const u8) ?[]const u8 {
    if (!w.due(form)) return null;
    const broken = Rule.firstBroken(rules, value) orelse return check;
    return broken.message(cx.build.arena) catch {
        cx.build.failed = true;
        return null;
    };
}

pub const FieldOptions = struct {
    /// Shown above the control, or before it in a row. Copied.
    label: []const u8 = "",
    description: ?[]const u8 = null,
    /// What is wrong, shown at once: what a server said of it.
    @"error": ?[]const u8 = null,
    /// What is wrong with its value, if anything: shown once the user has left the control, or
    /// tried to submit, and until it is null `form` does not submit.
    check: ?[]const u8 = null,
    form: ?*Form = null,
    /// Marks the label.
    required: bool = false,
    /// The control at the end of a row, after the label and description, as settings have it.
    row: bool = false,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

const Leaving = struct {
    watch: *Watch,
    form: ?*Form,
    box: *const Element,

    fn out(self: *const Leaving, cx: *EventCx) void {
        const w = cx.window orelse return;
        // Into a popup of its own, or between its parts.
        if (w.input.focusIn(&w.frame, self.box)) return;
        self.watch.changed = true;
        self.watch.leave(self.form);
        cx.notify();
    }
};

/// Gives a control that has none of its own (a select, a switch, a slider, the app's) a label,
/// a description and what is wrong with it.
pub fn formField(cx: *RenderCx, opts: FieldOptions, control: *Element) *Element {
    const all = kit.look(cx);
    const l = &all.forms;
    const w = cx.state(Watch, opts.key);
    if (opts.form) |f| f.add(cx, .{ .control = control, .problem = opts.check });
    const problem = opts.@"error" orelse if (w.due(opts.form)) opts.check else null;
    const under = problem orelse opts.description;
    const leaving = cx.build.arena.create(Leaving) catch {
        cx.build.failed = true;
        return control;
    };
    const box = ui.div(cx, .{
        .key = opts.key,
        .class = classes(cx, &.{if (opts.row) &l.row else &all.field}, opts.class),
        .style = opts.style,
        .a11y = .{ .role = .group, .label = if (opts.label.len > 0) opts.label else null, .description = under },
        .on_focus_out = .on(cx, @as(*const Leaving, leaving), Leaving.out, .{}),
    });
    leaving.* = .{ .watch = w, .form = opts.form, .box = box };
    const title = if (opts.label.len > 0) labelOf(cx, opts.label, opts.required) else null;
    const words = if (under) |s| message(cx, s, problem != null) else null;
    return if (opts.row)
        box.children(.{ ui.div(cx, .{ .class = &.{&l.row_text} }).children(.{ title, words }), control })
    else
        box.children(.{ title, control, words });
}

pub fn labelOf(cx: *RenderCx, label: []const u8, required: bool) *Element {
    const l = kit.look(cx);
    return ui.div(cx, .{ .class = &.{&l.field_label} }).children(.{
        ui.text(cx, .{}, label),
        if (required) ui.text(cx, .{ .class = &.{&l.forms.required} }, "*") else null,
    });
}

/// The words under a field: its description, or what is wrong.
pub fn message(cx: *RenderCx, s: []const u8, wrong: bool) *Element {
    const l = kit.look(cx);
    return ui.div(cx, .{
        .class = &.{if (wrong) &l.field_error else &l.field_description},
        .a11y = if (wrong) .{ .role = .status, .live = .polite } else null,
    }).child(s);
}

pub const GroupOptions = struct {
    title: []const u8 = "",
    description: []const u8 = "",
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// Fields that go together, under a title.
pub fn fieldGroup(cx: *RenderCx, opts: GroupOptions, fields: anytype) *Element {
    const l = &kit.look(cx).forms;
    return ui.div(cx, .{
        .key = opts.key,
        .class = classes(cx, &.{&l.group}, opts.class),
        .style = opts.style,
        .a11y = .{ .role = .group, .label = if (opts.title.len > 0) opts.title else null },
    }).children(.{
        if (opts.title.len > 0) ui.div(cx, .{ .class = &.{&l.group_title}, .a11y = .{ .role = .heading, .level = 3 } }).child(opts.title) else null,
        if (opts.description.len > 0) ui.div(cx, .{ .class = &.{&l.group_description} }).child(opts.description) else null,
        ui.div(cx, .{ .class = &.{&l.group_fields} }).children(fields),
    });
}

test "rules say the first thing wrong, and let an empty text be unless it is required" {
    const testing = std.testing;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const S = struct {
        fn noDigits(s: []const u8) ?[]const u8 {
            for (s) |c| if (std.ascii.isDigit(c)) return "No digits";
            return null;
        }
        fn say(a: std.mem.Allocator, rules: []const Rule, s: []const u8) !?[]const u8 {
            return if (Rule.firstBroken(rules, s)) |b| try b.message(a) else null;
        }
    };
    const a = arena.allocator();
    const name: []const Rule = &.{ .required, .atLeast(3), .custom(S.noDigits), .atMost(5) };
    try testing.expectEqualStrings("Fill this in", (try S.say(a, name, "  ")).?);
    try testing.expectEqualStrings("At least 3 characters", (try S.say(a, name, "éé")).?);
    try testing.expectEqualStrings("No digits", (try S.say(a, name, "ab1")).?);
    try testing.expectEqualStrings("At most 5 characters", (try S.say(a, name, "abcdef")).?);
    try testing.expectEqual(null, try S.say(a, name, "ééééé"));
    const mail: []const Rule = &.{.{ .is = .email, .message = "Hm" }};
    for ([_][]const u8{ "", "a@b.co", "a.b+c@d.e.fr" }) |ok| try testing.expectEqual(null, try S.say(a, mail, ok));
    for ([_][]const u8{ "a", "@b.co", "a@b", "a@.co", "a@b.", "a b@c.de", "a@b@c.de" }) |bad| try testing.expectEqualStrings("Hm", (try S.say(a, mail, bad)).?);
}
