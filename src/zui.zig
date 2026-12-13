//! ZUI: views render element trees from their state; signals they read re-render them.
//!
//! Three contexts, by where code runs:
//! - `*RenderCx` in `render`: build elements (`ui.div(cx, ...)`), read signals (`.get(cx)`),
//!   bind handlers (`cx.on(self, f, args)`), mount child views (`cx.mount`).
//! - `*EventCx` in handlers bound with `cx.on`: change signals (`.set(cx, v)`), move focus,
//!   `notify` the view.
//! - `*App` anywhere else (timers, threads that call `zui.app.wake`, setup): signals take it too.
//! `ui` builders also take a bare `*ui.Build`, for trees built outside a view (tests).
//!
//! Signals take any of them. A runtime update is `s.set(cx, s.peek() + n)`; `update` and
//! `mutate` take comptime functions, for updates that need no runtime values.
pub const core = @import("core");
pub const anim = @import("anim");
pub const reactive = @import("reactive");
pub const scene = @import("scene");
pub const platform = @import("platform");
pub const render = @import("render");
pub const text = @import("text");
pub const style = @import("style");
pub const layout = @import("layout");
/// Tracy zones, frame marks and messages, compiled away unless built with `-Dtracy=true`.
pub const trace = @import("trace");
pub const element = @import("element");
pub const ui = element.ui;
pub const Element = element.Element;
pub const input = @import("input");
pub const Input = input.Input;
pub const Keymap = input.Keymap;
pub const Action = element.Action;
pub const MouseEvent = element.MouseEvent;
pub const KeyEvent = element.KeyEvent;
pub const WheelEvent = element.WheelEvent;
pub const FocusEvent = element.FocusEvent;
pub const ScrollEvent = element.ScrollEvent;
pub const MotionEvent = element.MotionEvent;
pub const app = @import("app");
pub const App = app.App;
pub const View = app.App.View;
pub const RenderCx = app.App.RenderCx;
pub const EventCx = app.App.EventCx;
pub const bundled_fonts = @import("bundled_fonts");

pub const Color = core.Color;
pub const Easing = anim.Easing;
pub const Signal = reactive.Signal;
pub const Derived = reactive.Derived;
pub const Style = style.Style;
pub const Theme = style.Theme;
pub const Transition = style.Transition;
pub const Keyframe = style.Keyframe;
pub const Animation = style.Animation;
pub const Icon = scene.Icon;
pub const Svg = scene.Svg;

test {
    _ = core;
    _ = anim;
    _ = reactive;
    _ = scene;
    _ = text;
    _ = style;
    _ = layout;
    _ = element;
    _ = input;
    _ = app;
}
