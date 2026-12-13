pub const Element = @import("Element.zig");
pub const Frame = @import("Frame.zig");
pub const Scroll = @import("Scroll.zig");
pub const Presence = @import("Presence.zig");
pub const WindowRegion = Element.WindowRegion;
pub const ui = @import("ui.zig");
pub const paint = @import("paint.zig");
pub const events = @import("events.zig");
pub const Handler = events.Handler;
pub const MouseEvent = events.MouseEvent;
pub const KeyEvent = events.KeyEvent;
pub const WheelEvent = events.WheelEvent;
pub const FocusEvent = events.FocusEvent;
pub const ScrollEvent = events.ScrollEvent;
pub const MotionEvent = events.MotionEvent;
pub const Action = events.Action;
pub const ActionId = events.ActionId;
pub const ActionHandler = events.ActionHandler;

test {
    _ = @import("Animations.zig");
    _ = @import("Transitions.zig");
    _ = @import("Presence.zig");
    _ = @import("styling.zig");
    _ = @import("in_motion.zig");
    _ = @import("scrolling.zig");
    _ = @import("text_boxes.zig");
    _ = @import("svg_outlines.zig");
    _ = @import("paint_tree.zig");
    _ = Element;
    _ = Frame;
    _ = Scroll;
    _ = ui;
    _ = paint;
    _ = events;
}
