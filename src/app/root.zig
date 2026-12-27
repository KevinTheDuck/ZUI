pub const App = @import("App.zig");
pub const Window = @import("Window.zig");
pub const Headless = @import("Headless.zig");
pub const Inspector = @import("Inspector.zig");
pub const run = @import("run.zig").run;
pub const RunOptions = @import("run.zig").Options;
/// Where a window opens and how: `RunOptions.position` and `.state`.
pub const Position = @import("platform").Window.Position;
pub const WindowState = @import("platform").Window.State;
pub const OnlyInstance = @import("OnlyInstance.zig");
pub const Menu = App.Menus.Menu;
pub const Tray = App.Menus.Tray;
pub const Notification = App.Menus.Notification;
pub const wake = @import("run.zig").wake;

test {
    _ = App;
    _ = Window;
    _ = Headless;
    _ = Inspector;
    _ = @import("run.zig");
    _ = @import("popup_windows.zig");
    _ = @import("InnerWindows.zig");
    _ = @import("placing.zig");
    _ = @import("Presented.zig");
    _ = OnlyInstance;
    _ = App.Menus;
    _ = @import("outside.zig");
    _ = @import("Images.zig");
    _ = @import("Tasks.zig");
    _ = @import("Job.zig");
    _ = @import("view_tests.zig");
    _ = @import("release_tests.zig");
    _ = @import("event_tests.zig");
    _ = @import("motion_tests.zig");
    _ = @import("text_tests.zig");
    _ = @import("hostile_tests.zig");
    _ = @import("dragging_tests.zig");
    _ = @import("canvas_tests.zig");
    _ = @import("editor_tests.zig");
    _ = @import("gesture_tests.zig");
    _ = @import("touch_tests.zig");
    _ = @import("appearance_tests.zig");
}
