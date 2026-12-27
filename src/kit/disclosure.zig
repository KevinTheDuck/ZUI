//! Sections that can be expanded and collapsed. `disclosure` creates one section. `accordion`
//! creates a group, in which `.one` limits the number of expanded sections to one.
//!
//!   kit.disclosure(cx, .{ .title = "Advanced", .bind = &self.advanced }, .{ self.proxy(cx), self.ports(cx) })
//!   kit.accordion(cx, .{ .one = true }, &.{
//!       .{ .title = "Shipping", .content = self.shipping(cx) },
//!       .{ .title = "Returns", .content = self.returns(cx) },
//!   })

const std = @import("std");
const reactive = @import("reactive");
const style = @import("style");
const scene = @import("scene");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");
const state = @import("state.zig");

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub const Options = struct {
    title: []const u8,
    icon: ?*const scene.Icon = null,
    /// An element at the end of the title row.
    end: ?*Element = null,
    /// Whether the section is expanded. If `value`, `bind` and `signal` are null, the component
    /// stores the state itself, starting collapsed.
    value: ?bool = null,
    bind: ?*bool = null,
    signal: ?*reactive.Signal(bool) = null,
    on_change: ?element.Handler(state.Change(bool)) = null,
    disabled: bool = false,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// Whether one that the app keeps no value for is open, kept with `cx.state`.
const Own = struct { open: bool = false };

pub fn disclosure(cx: *RenderCx, opts: Options, content: anytype) *Element {
    var s = state.State(bool).of(opts);
    if (s.value == null and s.bind == null and s.signal == null) s.bind = &cx.state(Own, opts.key).open;
    const open = s.get(cx) orelse false;
    return section(cx, opts, open, s.setTo(cx, !open), if (open) body(cx, opts.title).children(content) else null, &.{});
}

fn section(cx: *RenderCx, opts: Options, open: bool, toggle: ?element.Handler(element.MouseEvent), content: ?*Element, extra: []const *const style.Style) *Element {
    const all = kit.look(cx);
    const l = &all.structure;
    const parts: [2]*const style.Style = .{ &l.disclosure, if (extra.len > 0) extra[0] else &l.disclosure };
    return ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, parts[0 .. 1 + extra.len], opts.class),
        .style = opts.style,
    }).children(.{
        ui.div(cx, .{
            .class = &.{&l.disclosure_header},
            .disabled = opts.disabled,
            .a11y = .{ .role = .button, .label = opts.title, .expanded = open },
            .on_click = toggle,
        }).children(.{
            ui.icon(cx, .{ .class = if (open) &.{ &l.disclosure_arrow, &l.disclosure_arrow_open } else &.{&l.disclosure_arrow} }, all.right_icon, .px(16)),
            if (opts.icon) |i| ui.icon(cx, .{}, i, .px(16)) else null,
            ui.div(cx, .{ .style = .{ .flex_grow = 1, .min_width = .px(0) } }).child(opts.title),
            opts.end,
        }),
        content,
    });
}

fn body(cx: *RenderCx, title: []const u8) *Element {
    return ui.div(cx, .{ .key = .of("content"), .class = &.{&kit.look(cx).structure.disclosure_content}, .a11y = .{ .role = .group, .label = title } });
}

pub const Section = struct {
    title: []const u8,
    content: *Element,
    icon: ?*const scene.Icon = null,
    /// Whether the section is initially expanded.
    open: bool = false,
    disabled: bool = false,
};

pub const AccordionOptions = struct {
    /// Collapses other sections when one is expanded.
    one: bool = false,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// Which sections are open, by index, kept with `cx.state`.
const Open = struct {
    set: ?std.StaticBitSet(max_sections) = null,

    fn toggle(self: *Open, cx: *EventCx, i: usize, one: bool) void {
        const set = &self.set.?;
        const was = set.isSet(i);
        if (one) set.* = .empty;
        set.setValue(i, !was);
        cx.notify();
    }
};
const max_sections = 256;

/// Creates an accordion with up to 256 sections.
pub fn accordion(cx: *RenderCx, opts: AccordionOptions, sections: []const Section) *Element {
    const l = &kit.look(cx).structure;
    const o = cx.state(Open, opts.key);
    const shown = sections[0..@min(sections.len, max_sections)];
    if (o.set == null) {
        o.set = .empty;
        for (shown, 0..) |s, i| if (s.open and (!opts.one or o.set.?.count() == 0)) o.set.?.set(i);
    }
    const box = ui.div(cx, .{ .key = opts.key, .class = state.classes(cx, &.{&l.accordion}, opts.class), .style = opts.style });
    for (shown, 0..) |s, i| {
        const open = o.set.?.isSet(i);
        box.add(section(
            cx,
            .{ .title = s.title, .icon = s.icon, .disabled = s.disabled, .key = .of(i) },
            open,
            .on(cx, o, Open.toggle, .{ i, opts.one }),
            if (open) body(cx, s.title).child(s.content) else null,
            if (i > 0) &.{&l.accordion_next} else &.{},
        ));
    }
    return box;
}
