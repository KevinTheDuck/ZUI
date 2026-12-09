# API sketch

How code written with ZUI reads, shown by porting real pieces of B2Course. These are design
targets, not working code yet; names may change while building M1–M3 (see roadmap.md).

## A window and a root view

```zig
const std = @import("std");
const zui = @import("zui");

pub fn main() !void {
    var app = try zui.App.init(std.heap.smp_allocator, .{ .name = "B2Course", .id = "com.b2course.desktop" });
    defer app.deinit();

    try app.fonts.addBundled(@embedFile("fonts/Outfit.ttf"));
    _ = try app.openWindow(.{
        .title = "B2Course",
        .size = .{ 1280, 820 },
        .min_size = .{ 720, 480 },
        .decorations = .client_side, // title bar drawn by the app on Windows and Linux
    }, Shell.init);
    app.run();
}
```

## Styles: classes from the existing CSS

`primitives.css` has:

```css
.btn {
  display: inline-flex; align-items: center; justify-content: center; gap: 8px;
  height: calc(36px * var(--d)); padding: 0 calc(14px * var(--d));
  border-radius: var(--r-md); border: 1px solid var(--line); background: var(--panel-2);
  color: var(--fg); font-size: 0.93em; white-space: nowrap;
  transition: background-color 0.2s, border-color 0.2s, color 0.2s, transform 0.18s var(--spring);
}
.btn:hover { background: var(--panel-3); border-color: var(--line-2); }
.btn:active { transform: scale(0.95); }
.btn:disabled { opacity: 0.45; transform: none; }
```

The CSS-subset compiler emits (or one writes by hand):

```zig
pub const btn: zui.Style = .{
    .display = .flex, .align_items = .center, .justify_content = .center, .gap = .px(8),
    .height = .d(36), .padding = .xy(.d(14), .zero),
    .radius = .all(.token(.r_md)), .border = .all(1, .token(.line)),
    .background = .solid(.token(.panel_2)), .color = .token(.fg),
    .font_size = .em(0.93), .white_space = .nowrap, .cursor = .pointer,
    .transition = &.{
        .{ .props = .{ .background = true, .border = true, .color = true }, .ms = 200 },
        .{ .props = .{ .transform = true }, .ms = 180, .ease = .token(.spring) },
    },
    .hover = &.{ .background = .solid(.token(.panel_3)), .border = .all(1, .token(.line_2)) },
    .active = &.{ .transform = .scale(0.95) },
    .disabled = &.{ .opacity = 0.45, .transform = .identity, .cursor = .default },
};
pub const btn_sm: zui.Style = .{ .height = .px(30), .padding = .xy(.px(10), .zero), .font_size = .em(0.88), .gap = .px(6) };
```

The hover colour, the press scale with its spring, and the disabled state come from the style.
No code is needed to animate them.

## A view

```zig
const ui = zui.ui;
const cls = @import("styles/classes.zig");

pub const StepNav = struct {
    courses: *CoursesStore,

    pub fn render(self: *StepNav, cx: *zui.RenderCx) *zui.Element {
        const idx = self.courses.current_step_idx.get(cx); // tracked: re-render when it changes
        const steps = self.courses.steps.get(cx);
        const pct = self.courses.chapter_completion_pct.get(cx);

        return ui.div(cx, .{ .style = .{ .display = .flex, .gap = .px(8), .align_items = .center } })
            .child(ui.button(cx, .{
                .class = &.{ cls.btn, cls.icon_btn },
                .disabled = idx == 0,
                .label = "Previous step",                         // accessibility label
                .on_click = cx.bind(self, StepNav.step, .{-1}),
            }).child(ui.icon(cx, .prev, 16)))
            .child(ui.div(cx, .{ .class = &.{cls.tab_pill} })
                .child(ProgressRing.el(cx, pct))
                .child(ui.text(cx, .{ .class = &.{cls.tab_title}, .style = .{ .max_width = .px(240), .text_overflow = .ellipsis } },
                    self.courses.chapter_title_short.get(cx)))
                .child(ui.textf(cx, .{ .class = &.{ cls.tab_sub, cls.mono } }, "{d}/{d}", .{ if (steps.len > 0) idx + 1 else 0, steps.len })))
            .child(ui.button(cx, .{
                .class = &.{ cls.btn, cls.icon_btn },
                .disabled = idx + 1 >= steps.len,
                .label = "Next step",
                .on_click = cx.bind(self, StepNav.step, .{1}),
            }).child(ui.icon(cx, .next, 16)));
    }

    fn step(self: *StepNav, cx: *zui.EventCx, _: *const zui.Click, delta: i32) void {
        self.courses.selectStep(cx, self.courses.current_step_idx.peek() +% delta);
    }
};
```

Notes:

- `ui.div(cx, opts)` allocates the element in the frame arena and returns `*Element`;
  `.child()` returns the same pointer, so trees nest like markup.
- Conditionals are ordinary Zig (`if (x) a else ui.none`). Lists are a loop over `.child()`
  with `.key` set on each item.
- `get(cx)` tracks, `peek()` reads without tracking (for handlers).

## Lists, keys and stagger

The side rail items rise in with `transition-delay: calc(var(--i) * 32ms + 90ms)`:

```zig
var rail = ui.nav(cx, .{ .class = &.{cls.rail} });
for (self.items, 0..) |item, i| {
    rail.child(ui.button(cx, .{
        .key = .of(item.id),
        .index = i,                       // feeds per-index delays
        .class = &.{ cls.rail_btn },
        .selected = item.id == current,
        .on_click = cx.bind(self, SideRail.navigate, .{item.id}),
    }).child(ui.icon(cx, item.icon, 18)).child(ui.text(cx, .{}, item.label)));
}
```

with the class carrying

```zig
.transition = &.{ .{ .props = .{ .transform = true }, .ms = 500, .ease = .token(.spring),
                    .delay_ms = 90, .delay_per_index_ms = 32 } },
```

## Enter and leave: presence

The toast (`ToastBanner.vue`, `<Transition enter-active-class="…" leave-active-class="leave-toast">`):

```zig
pub const toast_in = zui.keyframes(.{
    .{ 0.0, .{ .opacity = 0, .transform = .{ .translate = .{ .x = .pct(-50), .y = .px(12) }, .scale = 0.96 } } },
    .{ 1.0, .{ .opacity = 1, .transform = .{ .translate = .{ .x = .pct(-50), .y = .zero } } } },
});
pub const toast_out = zui.keyframes(.{
    .{ 1.0, .{ .opacity = 0, .transform = .{ .translate = .{ .x = .pct(-50), .y = .px(-10) }, .scale = 0.96 } } },
});

// in Shell.render
const toast = self.toasts.current.get(cx);
root.child(ui.overlay(cx, .{}).child(
    ui.presence(cx, .{
        .enter = .{ .frames = toast_in, .ms = 320, .ease = .token(.ease) },
        .leave = .{ .frames = toast_out, .ms = 200, .ease = .token(.ease) },
    }).childIf(toast != null, if (toast) |t| ToastBanner.el(cx, t) else undefined),
));
```

When `toast` becomes null the banner is not rendered again: its last frame is kept as a layer
and fades up and out over 200 ms.

## Implicit layout transitions

`SlidePanel.vue` animates `width` over 0.46 s. In ZUI, the width is just state:

```zig
ui.div(cx, .{
    .key = .of("agent-panel"),
    .style = .{
        .width = if (open) .px(self.size) else .zero,
        .transition = &.{ .{ .props = .{ .width = true }, .ms = 460, .ease = .token(.ease) } },
    },
})
```

Each frame of the animation relayouts the studio row (tens of microseconds) instead of
restyling and repainting a webview.

## Drag to resize

```zig
ui.div(cx, .{
    .class = &.{cls.split_handle},
    .style = .{ .cursor = .col_resize },
    .on_drag = cx.bind(self, Studio.dragSplit, .{}),
})

fn dragSplit(self: *Studio, cx: *zui.EventCx, d: *const zui.Drag) void {
    const avail = cx.boundsOf(.of("studio")).width;
    const pct = self.drag_start_pct + (d.start.x - d.pos.x) / avail * 100;
    self.ws_width_pct.set(cx, std.math.clamp(@round(pct), 30, 72));
}
```

`on_drag` captures the pointer from press to release; no global listeners to clean up.

## Theme change with the circle reveal

```zig
fn pickPack(self: *ThemeStrips, cx: *zui.EventCx, click: *const zui.Click, id: PackId) void {
    if (id == self.settings.theme_pack.peek()) return;
    cx.window.reveal(.{ .circle = .{ .center = click.pos, .ms = 500, .ease = .cubic(0.22, 1, 0.36, 1) } },
        cx.bind(self.settings, Settings.setThemePack, .{id}));
}
```

## Keymaps and the vim layer

```zig
pub const Actions = zui.actions(.{ "toggle_rail", "toggle_zen", "open_palette", "open_settings", "save", "run_tests", "step_next", "step_prev" });

pub const keymap = zui.keymap(&.{
    .{ "ctrl-\\", .toggle_rail, null },
    .{ "ctrl-shift-h", .toggle_zen, null },
    .{ "ctrl-k", .open_palette, null },
    .{ "ctrl-,", .open_settings, null },
    .{ "ctrl-s", .save, "Studio" },
    .{ "ctrl-enter", .run_tests, "Studio" },
    .{ "space n", .step_next, "Studio && vim && !Editor" },  // leader sequence
});
```

Views declare their key context (`.key_context = "Studio"`) and handle actions with
`.on_action = cx.actions(self, .{ .step_next = Studio.next, … })`. Pending multi-key sequences
are observable (`cx.window.pendingKeys()`), which is what the which-key HUD renders.

## Custom title bar

```zig
ui.header(cx, .{ .class = &.{cls.topbar}, .window_region = .drag })
    .child(...)
    .child(WindowControls.el(cx)); // buttons with .window_region = .minimize / .maximize / .close
```

## Rich content

```zig
ui.markdown(cx, .{ .source = step.body, .code_style = theme.code, .on_link = cx.bind(self, Reader.openLink, .{}) })
ui.selectionArea(cx, .{ .on_change = cx.bind(self, Reader.selectionChanged, .{}) }).child(...)
ui.svg(cx, .{ .data = diagram_svg, .fit = .contain, .zoom = self.zoom.get(cx) })
zui.editor.CodeEditor.el(cx, .{ .buffer = buf, .language = .cpp, .vim = settings.vim, .diagnostics = diags })
```
