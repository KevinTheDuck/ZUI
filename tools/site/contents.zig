//! What the site has, in the order it shows.

const Part = @import("reference.zig").Part;

pub const repository = "https://github.com/KevinTheDuck/ZUI";

pub const guide = [_][2][]const u8{
    .{ "getting-started", "Getting started" },
    .{ "first-app", "Tutorial" },
    .{ "how-it-works", "Core concepts" },
};

pub const topics = [_][2][]const u8{
    .{ "views", "Views and state" },
    .{ "styles", "Styles" },
    .{ "layout", "Layout" },
    .{ "text", "Text and inputs" },
    .{ "components", "Components" },
    .{ "theming", "Theming" },
    .{ "forms", "Forms" },
    .{ "lists", "Lists, tables and trees" },
    .{ "events", "Events and actions" },
    .{ "motion", "Animation" },
    .{ "drag-and-drop", "Drag and drop" },
    .{ "drawing", "Drawing and charts" },
    .{ "extensions", "Extensions" },
    .{ "jobs", "Background work" },
    .{ "files", "Files and settings" },
    .{ "windows", "Windows, menus and the tray" },
    .{ "accessibility", "Accessibility" },
    .{ "languages", "Languages and regions" },
    .{ "testing", "Testing" },
    .{ "debugging", "Debugging and performance" },
    .{ "platforms", "Platforms" },
    .{ "distribution", "Distribution" },
    .{ "browser", "Web browsers" },
};

pub const Reference = struct { slug: []const u8, title: []const u8, parts: []const Part };

pub const references = [_]Reference{
    .{ .slug = "api-ui", .title = "zui.ui", .parts = &.{.{ .file = "src/element/ui.zig", .only = &.{ "div", "row", "col", "spacer", "text", "fmt", "rich", "input", "textArea", "button", "scroll", "image", "icon", "canvas", "surface", "classes", "keep", "none", "Options" } }} },
    .{ .slug = "api-app", .title = "App", .parts = &.{
        .{ .file = "src/app/App.zig", .name = "App", .only_fields = &.{ "keymap", "on_error" }, .only = &.{ "create", "destroy", "run", "view", "release", "global", "setScheme", "setColors", "setTheme", "appearance", "after", "cancel", "now", "spawn", "watch", "unwatch", "openWindow", "chooseFiles", "openUrl", "clipboardText", "setClipboardText", "setMenus", "setTray", "showNotification", "setReducedMotion", "reveal", "dataDir", "quit", "Options", "FileDialog", "WindowOptions", "DefaultFont", "TextCache", "Scheme", "Appearance", "View" } },
        .{ .file = "src/app/run.zig", .of = "Options", .name = "RunOptions" },
        .{ .file = "src/app/run.zig", .of = "wake", .name = "zui.app.wake" },
    } },
    .{ .slug = "api-render", .title = "RenderCx", .parts = &.{.{ .file = "src/app/RenderCx.zig", .fields = false, .only = &.{ "mount", "state", "image", "pixels", "windowSize", "dragged", "isMaximized", "isFullScreen", "windowActions" } }} },
    .{ .slug = "api-event", .title = "EventCx", .parts = &.{.{ .file = "src/app/EventCx.zig", .fields = false }} },
    .{ .slug = "api-signals", .title = "Signals", .parts = &.{
        .{ .file = "src/reactive/Graph.zig", .of = "Signal", .name = "zui.Signal", .fields = false },
        .{ .file = "src/reactive/Graph.zig", .of = "Derived", .name = "zui.Derived", .fields = false },
    } },
    .{ .slug = "api-events", .title = "Events and handlers", .parts = &.{
        .{ .file = "src/element/events.zig", .fields = false },
        .{ .file = "src/element/dragging.zig", .fields = false, .only = &.{ "Item", "Files", "DroppedText", "Drop", "DragEvent", "DragEndEvent" } },
    } },
    .{ .slug = "api-element", .title = "Element options", .parts = &.{
        .{ .file = "src/element/A11y.zig", .name = "A11y" },
        .{ .file = "src/element/Overlay.zig", .name = "Overlay", .only = &.{ "Anchor", "Side", "Align" } },
        .{ .file = "src/element/Gutter.zig", .name = "Gutter", .only = &.{"Line"} },
        .{ .file = "src/element/rich_text.zig", .of = "Span" },
    } },
    .{ .slug = "api-style", .title = "Style", .parts = &.{.{ .file = "src/style/Style.zig", .name = "Style", .only = &.{ "Keyframe", "Animation" } }} },
    .{ .slug = "api-values", .title = "Style values", .parts = &.{
        .{ .file = "src/style/values.zig" },
        .{ .file = "src/anim/easing.zig", .only = &.{ "Easing", "CubicBezier", "Spring" } },
    } },
    .{ .slug = "api-color", .title = "Color, date and time", .parts = &.{
        .{ .file = "src/core/Color.zig", .name = "Color" },
        .{ .file = "src/core/Date.zig", .name = "Date" },
        .{ .file = "src/core/Time.zig", .name = "Time" },
        .{ .file = "src/core/Locale.zig", .name = "Locale", .fields = false },
    } },
    .{ .slug = "api-field", .title = "TextField", .parts = &.{
        .{ .file = "src/text/Field.zig", .name = "TextField", .fields = false },
        .{ .file = "src/text/Marks.zig", .of = "Mark" },
        .{ .file = "src/text/Marks.zig", .of = "Underline" },
        .{ .file = "src/text/Marks.zig", .of = "Tint" },
    } },
    .{ .slug = "api-keymap", .title = "Keymap", .parts = &.{.{ .file = "src/input/Keymap.zig", .name = "Keymap", .fields = false, .only = &.{ "bind", "Keystroke" } }} },
    .{ .slug = "api-canvas", .title = "Canvas", .parts = &.{.{ .file = "src/element/Canvas.zig", .name = "Canvas", .fields = false, .only = &.{ "path", "fill", "stroke", "line", "rect", "circle", "text", "measure", "fmt", "image", "icon", "svg", "region", "save", "restore", "translate", "scaleBy", "rotate", "transform", "clip", "opacity", "animate", "color", "snap", "Path", "Fill", "Stroke", "Rect", "Text", "Image", "Gradient", "Stop" } }} },
    .{ .slug = "api-surface", .title = "Surfaces and images", .parts = &.{
        .{ .file = "src/scene/surface.zig", .only = &.{ "Pixels", "Shader", "Gpu" }, .fields = false },
        .{ .file = "src/image/image.zig", .of = "Source", .name = "ImageSource" },
        .{ .file = "src/scene/Scene.zig", .of = "Icon" },
    } },
    .{ .slug = "api-charts", .title = "zui.charts", .parts = &.{
        .{ .file = "src/charts/root.zig", .only = &.{"scale"} },
        .{ .file = "src/charts/xy.zig", .only = &.{ "line", "area", "bar", "Options", "Series", "X", "Mark", "Pick" }, .fields = false },
        .{ .file = "src/charts/pie.zig", .only = &.{ "pie", "Options", "Slice" }, .names = &.{.{ "Options", "PieOptions" }}, .fields = false },
        .{ .file = "src/charts/table.zig", .only = &.{ "table", "Options" }, .names = &.{.{ "Options", "TableOptions" }}, .fields = false },
    } },
    .{ .slug = "api-jobs", .title = "Job and Progress", .parts = &.{
        .{ .file = "src/app/Job.zig", .name = "Job", .fields = false },
        .{ .file = "src/app/Tasks.zig", .of = "Progress", .fields = false },
    } },
    .{ .slug = "api-system", .title = "Menus, tray, instances", .parts = &.{
        .{ .file = "src/app/Menus.zig", .fields = false, .only = &.{ "Menu", "Tray", "Notification" } },
        .{ .file = "src/app/OnlyInstance.zig", .name = "OnlyInstance", .fields = false, .only = &.{ "claim", "onOpen", "release", "Opened" } },
    } },
    .{ .slug = "api-headless", .title = "Headless", .parts = &.{.{ .file = "src/app/Headless.zig", .name = "zui.app.Headless", .fields = false }} },
};

pub const Component = struct {
    file: []const u8,
    title: []const u8,
    /// The example the page shows, with what is in it, when it has none of its own.
    example: ?[]const u8 = null,
};

pub const components = [_]Component{
    .{ .file = "button", .title = "Button" },
    .{ .file = "check", .title = "Checkbox and switch" },
    .{ .file = "choice", .title = "Radio group and segmented" },
    .{ .file = "select", .title = "Select" },
    .{ .file = "combo", .title = "Combo box and multi-select" },
    .{ .file = "field", .title = "Text field" },
    .{ .file = "number", .title = "Number field" },
    .{ .file = "slider", .title = "Slider" },
    .{ .file = "dates", .title = "Calendar, date and time" },
    .{ .file = "color", .title = "Color picker" },
    .{ .file = "form", .title = "Form", .example = "forms A form with a name, an email address, a plan, a number of seats and a switch" },
    .{ .file = "menu", .title = "Menu" },
    .{ .file = "menu_bar", .title = "Menu bar" },
    .{ .file = "palette", .title = "Command palette" },
    .{ .file = "popover", .title = "Popover" },
    .{ .file = "tooltip", .title = "Tooltip" },
    .{ .file = "modal", .title = "Modal and sheet" },
    .{ .file = "toast", .title = "Toast" },
    .{ .file = "tabs", .title = "Tabs" },
    .{ .file = "split", .title = "Split pane" },
    .{ .file = "dock", .title = "Dock" },
    .{ .file = "scroll", .title = "Scroll view" },
    .{ .file = "list", .title = "List" },
    .{ .file = "table", .title = "Table" },
    .{ .file = "tree", .title = "Tree" },
    .{ .file = "Selection", .title = "Selection" },
    .{ .file = "pager", .title = "Pager" },
    .{ .file = "disclosure", .title = "Disclosure and accordion" },
    .{ .file = "bars", .title = "Toolbar, breadcrumbs and title bar" },
    .{ .file = "feedback", .title = "Progress, badge, banner" },
    .{ .file = "image", .title = "Image and avatar" },
    .{ .file = "code", .title = "Code block" },
    .{ .file = "markdown", .title = "Markdown" },
    .{ .file = "svg_view", .title = "SVG view" },
    .{ .file = "state", .title = "Change and State" },
    .{ .file = "theme", .title = "Installing a look" },
    .{ .file = "Look", .title = "Look" },
    .{ .file = "icons", .title = "Icons" },
};

/// Copied as they are: from, to.
pub const files = [_][2][]const u8{
    .{ "site/style.css", "style.css" },
    .{ "site/search.js", "search.js" },
    .{ "site/theme.js", "theme.js" },
    .{ "site/code.js", "code.js" },
    .{ "site/live.js", "live.js" },
    .{ "brand/mark-small.svg", "mark.svg" },
    .{ "brand/banner.jpg", "banner.jpg" },
    .{ "assets/fonts/outfit/Outfit[wght].ttf", "outfit.ttf" },
    .{ "assets/fonts/jetbrains-mono/JetBrainsMono[wght].ttf", "jetbrains-mono.ttf" },
};
