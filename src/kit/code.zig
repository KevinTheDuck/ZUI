//! A block of code, its tokens colored for its language, scrolling across when wider than
//! its box, under a bar with the language and a copy button.
//!
//!   kit.codeBlock(cx, .{ .text = source, .lang = "cpp" })

const std = @import("std");
const core = @import("core");
const style = @import("style");
const element = @import("element");
const syntax = @import("syntax");
const App = @import("app").App;
const kit = @import("root.zig");
const state = @import("state.zig");
const button = @import("button.zig").button;

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;
const Look = kit.Look;

pub const Options = struct {
    /// Copied.
    text: []const u8,
    /// What its tokens are colored as: a fence's or a file's name for it (`cpp`, `py`,
    /// `zig`); plain when unknown.
    lang: []const u8 = "",
    /// The bar over it, with the language and a copy button.
    head: bool = true,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// Whether its text went to the clipboard a moment ago: the button says so.
const Copy = struct {
    text: []const u8 = "",
    copied: bool = false,
    timer: ?App.TimerId = null,
    app: ?*App = null,
    view: core.Id = .none,

    pub fn deinit(self: *Copy, app: *App) void {
        if (self.timer) |t| app.cancel(t);
        app.gpa.free(self.text);
    }
};

pub fn codeBlock(cx: *RenderCx, opts: Options) *Element {
    const l = kit.look(cx);
    const block = ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, &.{&l.code.block}, opts.class),
        .style = opts.style,
    });
    if (opts.head) {
        const copy = cx.state(Copy, opts.key);
        keep(cx, copy, opts.text);
        block.add(ui.div(cx, .{ .class = &.{&l.code.head} }).children(.{
            ui.text(cx, .{ .class = &.{&l.code.lang} }, opts.lang),
            button(cx, .{
                .text = if (copy.copied) "Copied" else "Copy",
                .icon = if (copy.copied) l.check_icon else l.copy_icon,
                .variant = .ghost,
                .size = .sm,
                .class = &.{&l.code.copy},
                .on_click = .on(cx, copy, copied, .{}),
            }),
        }));
    }
    const spans = colored(cx, &l.syntax, syntax.languageFor(opts.lang), opts.text);
    return block.child(ui.div(cx, .{ .class = &.{&l.code.body} }).child(ui.rich(cx, .{ .class = &.{&l.code.text} }, spans)));
}

/// The text the button copies, kept with its state, as the frame's is gone by the click.
fn keep(cx: *RenderCx, copy: *Copy, text: []const u8) void {
    if (std.mem.eql(u8, copy.text, text)) return;
    const owned = cx.app.gpa.dupe(u8, text) catch {
        cx.build.failed = true;
        return;
    };
    cx.app.gpa.free(copy.text);
    copy.text = owned;
}

fn copied(copy: *Copy, cx: *EventCx, _: *element.MouseEvent) void {
    cx.setClipboardText(copy.text) catch return;
    copy.copied = true;
    if (copy.timer) |t| cx.app.cancel(t);
    copy.timer = cx.after(1500, copy, settle) catch null;
    cx.notify();
}

fn settle(copy: *Copy, cx: *EventCx) void {
    copy.timer = null;
    copy.copied = false;
    cx.notify();
}

/// `text` in spans colored by its tokens as the look has them, for a block of code laid out
/// another way: `ui.rich(cx, .{ .class = &.{&code} }, kit.codeSpans(cx, "cpp", text))`.
pub fn codeSpans(cx: *RenderCx, lang: []const u8, text: []const u8) []const element.Span {
    return colored(cx, &kit.look(cx).syntax, syntax.languageFor(lang), text);
}

/// `text` in spans by token, colored as `colors` says.
pub fn colored(cx: *RenderCx, colors: *const Look.Syntax, lang: ?*const syntax.Language, text: []const u8) []const element.Span {
    const arena = cx.build.arena;
    var tokens: std.ArrayList(syntax.Token) = .empty;
    var spans: std.ArrayList(element.Span) = .empty;
    fill(arena, colors, lang, text, &tokens, &spans) catch {
        cx.build.failed = true;
        return &.{};
    };
    return spans.items;
}

fn fill(arena: std.mem.Allocator, colors: *const Look.Syntax, lang: ?*const syntax.Language, text: []const u8, tokens: *std.ArrayList(syntax.Token), spans: *std.ArrayList(element.Span)) error{OutOfMemory}!void {
    try syntax.tokenize(arena, lang, text, tokens);
    var at: u32 = 0;
    for (tokens.items) |t| {
        if (t.start > at) try spans.append(arena, .{ .text = text[at..t.start] });
        try spans.append(arena, tokenSpan(colors, t.kind, text[t.start..t.end]));
        at = t.end;
    }
    if (at < text.len) try spans.append(arena, .{ .text = text[at..] });
}

fn tokenSpan(c: *const Look.Syntax, kind: syntax.Kind, s: []const u8) element.Span {
    return switch (kind) {
        .plain => .{ .text = s },
        .keyword => .{ .text = s, .color = c.keyword },
        .type => .{ .text = s, .color = c.type },
        .string => .{ .text = s, .color = c.string },
        .number => .{ .text = s, .color = c.number },
        .comment => .{ .text = s, .color = c.comment, .font_style = .italic },
        .function => .{ .text = s, .color = c.function, .weight = 500 },
        .attribute => .{ .text = s, .color = c.attribute },
        .preprocessor => .{ .text = s, .color = c.preprocessor },
    };
}
