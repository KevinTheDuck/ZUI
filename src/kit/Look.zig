//! The styles of all components, created from a palette at compile time with `make`. A palette can
//! reference theme tokens (`.accent = .{ .token = .from(C.accent) }`). Install a look with
//! `kit.use` or `kit.usePair`. The default looks are `Look.light` and `Look.dark`.

const style = @import("style");
const scene = @import("scene");
const SpanBox = @import("element").SpanBox;

const Style = style.Style;
const ColorRef = style.ColorRef;
const Len = style.Len;

const Look = @This();
pub const Feedback = @import("look/feedback.zig");
pub const Structure = @import("look/structure.zig");
pub const Forms = @import("look/forms.zig");
pub const Data = @import("look/data.zig");
pub const Charts = @import("look/charts.zig");

/// The values of the theme colors.
colors: style.Colors,
button: Style,
variant: Variants,
size: Sizes,
/// Added to buttons with only an icon.
icon_size: Sizes,
check: Style,
check_box: Style,
radio_dot: Style,
switch_track: Style,
switch_thumb: Style,
segmented: Style,
segment: Style,
/// The list of a menu or a select.
menu: Style,
menu_item: Style,
menu_item_danger: Style,
/// An item whose submenu is open.
menu_item_open: Style,
/// The column for icons and check marks.
menu_lead: Style,
/// The shortcut or submenu arrow at the end of an item.
menu_end: Style,
menu_separator: Style,
menu_heading: Style,
/// The menu bar and its titles.
menu_bar: Style,
menu_title: Style,
menu_title_open: Style,
select: Style,
/// The value of a select when nothing is selected.
placeholder: Style,
/// Added to `menu` for the list of a select.
select_list: Style,
/// Added to an option in a list that has a description.
option_described: Style,
/// The second line of an option.
option_description: Style,
popover: Style,
tooltip: Style,
/// The shortcut in a tooltip.
tooltip_end: Style,
/// The area behind a modal dialog.
backdrop: Style,
dialog: Style,
/// The width of a dialog for each size.
dialog_size: Sizes,
dialog_title: Style,
dialog_close: Style,
/// The row of buttons in a dialog.
actions: Style,
/// The container of toasts.
toaster: Style,
toast: Style,
/// The style a toast transitions to when it is removed.
toast_leave: Style,
toast_text: Style,
toast_description: Style,
/// The icon color for each kind of toast.
toast_icon: struct { info: Style, success: Style, warning: Style, danger: Style },
/// Added to `backdrop` for the command palette.
palette_backdrop: Style,
palette: Style,
/// The row with the search icon and the input.
palette_search: Style,
palette_input: Style,
palette_list: Style,
palette_item: Style,
/// The group displayed before the name of a command.
palette_group: Style,
/// The characters that match the search.
palette_match: Style,
palette_shortcut: Style,
/// The text displayed when nothing matches.
palette_empty: Style,
/// A key of a shortcut.
kbd: Style,
/// A text field: its label, box, icons and description.
field: Style,
field_label: Style,
field_box: Style,
/// Added to the box for each size.
field_size: Sizes,
/// Added to the box of a multi-line field.
field_box_area: Style,
/// Added to the box of an invalid field.
field_invalid: Style,
field_input: Style,
field_description: Style,
field_error: Style,
/// The clear button.
field_clear: Style,
tabs: Style,
tab_list: Style,
tab: Style,
/// The close button of a tab.
tab_close: Style,
/// Added to the close button of the selected tab.
tab_close_shown: Style,
tab_panel: Style,
split: Style,
/// Added to `split` for vertical panes.
split_vertical: Style,
split_pane: Style,
/// The divider and the area around it that receives pointer events.
split_divider: Style,
split_divider_vertical: Style,
split_handle: Style,
split_handle_vertical: Style,
/// An image, and the styles added while loading, on failure, when loaded and while fading in.
image: Style,
image_loading: Style,
image_failed: Style,
image_ready: Style,
image_landed: Style,
/// An avatar: its sizes, picture and initials.
avatar: Style,
avatar_sizes: AvatarSizes,
avatar_image: Style,
avatar_initials: Style,
avatar_tints: [6]Style,
/// A scroll view, the styles added for each axis, and its scrollbars.
scroll_view: Style,
scroll_vertical: Style,
scroll_horizontal: Style,
scroll_both: Style,
scroll_bars_auto: Style,
scroll_bars_always: Style,
scroll_bars_none: Style,
list: Style,
list_row: Style,
list_row_picks: Style,
/// A line of a list, and a sticky group header.
list_line: Style,
list_header: Style,
/// The active row of a list with multiple selection, and the list header.
list_row_active: Style,
list_head: Style,
slider: Style,
slider_track: Style,
slider_fill: Style,
slider_thumb: Style,
/// The parts of `kit.colorPicker`.
color_picker: Style,
color_area: Style,
color_ring: Style,
color_row: Style,
color_swatch: Style,
/// The popup of `kit.colorWell`.
color_popup: Style,
/// The styles of `kit.markdown`.
prose: Prose,
/// The styles and syntax colors of `kit.codeBlock`.
code: Code,
syntax: Syntax,
/// The styles of `kit.svgView`.
svg_view: SvgView,
feedback: Feedback,
structure: Structure,
forms: Forms,
data: Data,
charts: Charts,
/// The check marks of a checkbox, checked and indeterminate, in 16 units.
check_icon: *const scene.Icon = &check_mark,
mixed_icon: *const scene.Icon = &dash,
/// The arrows of selects and submenus, in 16 units.
down_icon: *const scene.Icon = &chevron_down,
right_icon: *const scene.Icon = &chevron_right,
up_icon: *const scene.Icon = &chevron_up,
left_icon: *const scene.Icon = &chevron_left,
/// The icons of date and time fields.
calendar_icon: *const scene.Icon = &calendar,
clock_icon: *const scene.Icon = &clock,
close_icon: *const scene.Icon = &cross,
/// The icons of toasts and banners by kind.
info_icon: *const scene.Icon = &info,
success_icon: *const scene.Icon = &success,
warning_icon: *const scene.Icon = &warning,
error_icon: *const scene.Icon = &failure,
search_icon: *const scene.Icon = &magnifier,
copy_icon: *const scene.Icon = &copy,
zoom_in_icon: *const scene.Icon = &plus,
zoom_out_icon: *const scene.Icon = &minus,

pub const Variant = enum { primary, secondary, ghost, danger };
pub const Size = enum { sm, md, lg };
pub const Variants = struct { primary: Style, secondary: Style, ghost: Style, danger: Style };
pub const Sizes = struct { sm: Style, md: Style, lg: Style };
pub const AvatarSizes = struct { sm: Style, md: Style, lg: Style, xl: Style };

/// The color of each kind of token in highlighted code. Other text uses the color of the block.
pub const Syntax = struct {
    keyword: ColorRef = .hex("#7fbfff"),
    type: ColorRef = .hex("#7fe3c4"),
    string: ColorRef = .hex("#f2e58a"),
    number: ColorRef = .hex("#ffb27a"),
    comment: ColorRef = .hex("#7f7f7f"),
    function: ?ColorRef = null,
    attribute: ColorRef = .hex("#ff9bea"),
    preprocessor: ColorRef = .hex("#ff9bea"),

    pub const light: Syntax = .{
        .keyword = .hex("#1a5fb4"),
        .type = .hex("#0d7356"),
        .string = .hex("#7d5f00"),
        .number = .hex("#b0500a"),
        .comment = .hex("#767676"),
        .attribute = .hex("#a3218f"),
        .preprocessor = .hex("#a3218f"),
    };
};

pub const Prose = struct {
    /// The container, including the space between blocks.
    root: Style,
    paragraph: Style,
    /// Added to paragraphs in compact lists.
    paragraph_tight: Style = .{},
    callout_last: Style = .{},
    /// Headings from level 1 to 6.
    headings: [6]Style,
    quote: Style,
    callout: Style,
    /// Added for each kind of callout: note, tip, important, warning, caution.
    callouts: [5]Style,
    callout_head: Style,
    callout_heads: [5]Style,
    list: Style,
    /// A list with compact spacing.
    list_tight: Style,
    item: Style,
    /// The bullet, number or checkbox of an item.
    marker: Style,
    /// Custom bullets for the first, second and deeper levels.
    bullets: ?[3]Style = null,
    task: Style,
    task_done: Style,
    item_body: Style,
    /// The scroll container of a table.
    table_wrap: Style,
    table: Style,
    head_cell: Style,
    cell: Style,
    /// Added to the cells of even rows.
    cell_even: Style,
    cell_last_column: Style,
    cell_last_row: Style,
    rule: Style,
    image: Style,
    /// Inline text styles.
    strong: Inline = .{ .font_weight = 600 },
    em: Inline = .{ .italic = true },
    code: Inline,
    link: Inline,
    strike: Inline = .{ .decoration = .line_through },

    pub const Inline = struct {
        font_weight: ?u16 = null,
        italic: bool = false,
        font: ?style.FontRef = null,
        /// A multiple of the text size.
        size: ?f32 = null,
        color: ?ColorRef = null,
        background: ?ColorRef = null,
        /// Padding, border and corner radius.
        box: ?SpanBox = null,
        decoration: ?style.TextDecoration = null,
    };
};

pub const SvgView = struct {
    root: Style,
    /// The scroll container, and the styles added when zoomed and while dragging.
    pan: Style,
    pan_zoomed: Style,
    pan_dragging: Style,
    canvas: Style,
    controls: Style,
    percent: Style,
};

pub const Code = struct {
    block: Style,
    /// The header with the language and the copy button.
    head: Style,
    lang: Style,
    copy: Style,
    /// The scroll container and the text.
    body: Style,
    text: Style,
};

pub const Palette = struct {
    /// The window background. Defaults to `surface`.
    background: ?ColorRef = null,
    text: ColorRef,
    muted: ColorRef,
    /// The background of controls.
    surface: ColorRef,
    border: ColorRef,
    /// The track of switches and segmented controls.
    track: ColorRef,
    /// The selected item of a segmented control.
    raised: ColorRef,
    /// The background of menus and popups.
    popover: ColorRef,
    accent: ColorRef,
    on_accent: ColorRef,
    danger: ColorRef,
    on_danger: ColorRef,
    success: ColorRef = .hex("#3fae6a"),
    warning: ColorRef = .hex("#d99a2b"),
    /// The focus ring.
    focus: ColorRef,
    shadow: ColorRef = .of(.rgba8(0, 0, 0, 0.3)),
    /// The corners of controls. Popups and dialogs are a few pixels rounder. A length token can
    /// change while the app runs.
    radius: Len = .px(6),
    /// The accent of note callouts.
    info: ColorRef = .hex("#6db5ff"),
    /// The accent of important callouts.
    important: ColorRef = .hex("#c56bdc"),
    /// The background of code blocks. Defaults to `track`.
    code_background: ?ColorRef = null,
    syntax: Syntax = .{},
    /// The colors of chart series, in order. Adjacent colors should be distinguishable with color
    /// vision deficiencies.
    series: [8]ColorRef = .{ .hex("#338ced"), .hex("#e76624"), .hex("#00a888"), .hex("#d28e05"), .hex("#e24d8b"), .hex("#0aac23"), .hex("#9887ef"), .hex("#eb6263") },
    code_font: style.FontRef = .{ .stack = &.{ "JetBrains Mono", "monospace" } },

    /// The palettes of the default looks, to change some values of.
    pub const light: Palette = .{
        .background = .hex("#f7f7f8"),
        .text = .hex("#1b1b1f"),
        .muted = .hex("#6b6b75"),
        .surface = .hex("#ffffff"),
        .border = .hex("#d4d4da"),
        .track = .hex("#e6e6ea"),
        .raised = .hex("#ffffff"),
        .popover = .hex("#ffffff"),
        .accent = .hex("#2f63d1"),
        .on_accent = .hex("#ffffff"),
        .danger = .hex("#c93636"),
        .on_danger = .hex("#ffffff"),
        .focus = .hex("#2f63d1"),
        .shadow = .of(.rgba8(0, 0, 0, 0.15)),
        .info = .hex("#1a66b8"),
        .important = .hex("#a3218f"),
        .code_background = .hex("#fafaf8"),
        .syntax = .light,
        .series = .{ .hex("#257de0"), .hex("#f47230"), .hex("#00b894"), .hex("#f2a600"), .hex("#ee7fac"), .hex("#008a17"), .hex("#6a4ce2"), .hex("#ec4647") },
    };
    pub const dark: Palette = .{
        .background = .hex("#121215"),
        .text = .hex("#e8e8ea"),
        .muted = .hex("#9a9aa3"),
        .surface = .hex("#1d1d22"),
        .border = .hex("#34343c"),
        .track = .hex("#16161a"),
        .raised = .hex("#2c2c33"),
        .popover = .hex("#1b1b20"),
        .accent = .hex("#4f7fe0"),
        .on_accent = .hex("#ffffff"),
        .danger = .hex("#d84a4a"),
        .on_danger = .hex("#ffffff"),
        .focus = .hex("#7aa7ff"),
        .shadow = .of(.rgba8(0, 0, 0, 0.45)),
    };
};

pub const dark: Look = .make(.dark);
pub const light: Look = .make(.light);

fn proseLook(comptime p: Palette) Prose {
    const r = p.radius;
    const panel: ColorRef = .mixed(p.text, 5, p.surface);
    const heading: Style = .{ .color = p.text, .font_weight = 600, .line_height = .{ .factor = 1.3 }, .margin = .{ .top = .px(12) } };
    const tints = [5]ColorRef{ p.info, p.success, p.important, p.warning, p.danger };
    var callouts: [5]Style = undefined;
    var heads: [5]Style = undefined;
    for (tints, 0..) |t, i| {
        callouts[i] = .{ .border = .{ .color = .{ .left = t } }, .background = .color(ColorRef.mixed(t, 8, panel)) };
        heads[i] = .{ .color = t };
    }
    return .{
        .root = .{
            .name = "kit-markdown",
            .user_select = true,
            .display = .flex,
            .flex_direction = .column,
            .gap = .px(14),
            .min_width = .px(0),
            .color = .mixed(p.text, 88, p.muted),
            .line_height = .{ .factor = 1.65 },
            // Hard line breaks, which the parser leaves as newlines.
            .white_space = .pre_line,
        },
        .paragraph = .{},
        .headings = .{
            over(heading, .{ .font_size = .em(1.6), .margin = .{ .top = .px(16) } }),
            over(heading, .{ .font_size = .em(1.3), .padding = .{ .bottom = .px(6) }, .border = .{ .width = .{ .bottom = .px(1) }, .color = .all(p.border) } }),
            over(heading, .{ .font_size = .em(1.14) }),
            over(heading, .{ .font_size = .em(1.02) }),
            over(heading, .{ .font_size = .em(1) }),
            over(heading, .{ .font_size = .em(0.9), .color = p.muted }),
        },
        .quote = .{
            .display = .flex,
            .flex_direction = .column,
            .gap = .px(10),
            .padding = .xy(.px(14), .px(10)),
            .border = .{ .width = .{ .left = .px(3) }, .color = .all(p.border) },
            .radius = .{ .top_right = r, .bottom_right = r },
            .background = .color(panel),
            .color = p.muted,
        },
        .callout = .{
            .display = .flex,
            .flex_direction = .column,
            .gap = .px(6),
            .padding = .xy(.px(15), .px(11)),
            .border = .{ .width = .{ .top = .px(1), .right = .px(1), .bottom = .px(1), .left = .px(3) }, .color = .all(p.border) },
            .radius = .all(r.plus(.px(2))),
        },
        .callouts = callouts,
        .callout_head = .{ .font_size = .em(0.78), .font_weight = 600, .letter_spacing = .em(0.06), .text_transform = .uppercase },
        .callout_heads = heads,
        .list = .{ .display = .flex, .flex_direction = .column, .gap = .px(10) },
        .list_tight = .{ .gap = .px(4) },
        .item = .{ .display = .flex, .flex_direction = .row, .gap = .px(8) },
        .marker = .{ .flex_shrink = 0, .min_width = .px(14), .text_align = .end, .color = p.muted, .user_select = false },
        .task = .{
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .flex_shrink = 0,
            .width = .px(15),
            .height = .px(15),
            .margin = .{ .top = .em(0.3) },
            .radius = .px(4),
            .border = .all(.px(1), p.border),
            .background = .color(p.surface),
            .color = p.on_accent,
        },
        .task_done = .{ .background = .color(p.accent), .border = .all(.px(1), p.accent) },
        .item_body = .{ .display = .flex, .flex_direction = .column, .gap = .px(8), .flex_grow = 1, .min_width = .px(0) },
        .table_wrap = .{
            .display = .flex,
            .overflow_x = .auto,
            .overflow_y = .hidden,
            .border = .all(.px(1), p.border),
            .radius = .all(r.plus(.px(2))),
            .background = .color(p.surface),
            .scrollbar = bars(p, true),
        },
        .table = .{ .display = .grid, .flex_grow = 1, .font_size = .em(0.92) },
        .head_cell = .{ .background = .color(panel), .color = p.text, .font_weight = 600 },
        .cell = .{
            .padding = .xy(.px(12), .px(8)),
            .border = .{ .width = .{ .right = .px(1), .bottom = .px(1) }, .color = .all(p.border) },
        },
        .cell_even = .{ .background = .color(ColorRef.mixed(panel, 65, .transparent)) },
        .cell_last_column = .{ .border = .{ .width = .{ .right = .px(0) } } },
        .cell_last_row = .{ .border = .{ .width = .{ .bottom = .px(0) } } },
        .rule = .{ .height = .px(1), .background = .color(p.border), .margin = .xy(.px(0), .px(6)) },
        .image = .{ .max_width = .pct(100), .radius = .all(r.plus(.px(2))), .align_self = .start },
        .strong = .{ .font_weight = 600, .color = p.text },
        .code = .{ .font = p.code_font, .size = 0.88, .background = panel, .color = p.text },
        .link = .{ .color = p.accent, .decoration = .underline },
    };
}

fn over(comptime base: Style, comptime extra: Style) Style {
    var s = base;
    s.merge(&extra);
    return s;
}

fn codeLook(comptime p: Palette) Code {
    const r = p.radius;
    return .{
        .block = .{
            .name = "kit-code",
            .position = .relative,
            .display = .flex,
            .flex_direction = .column,
            .min_width = .px(0),
            .radius = .all(r.plus(.px(2))),
            .border = .all(.px(1), p.border),
            .background = .color(p.code_background orelse p.track),
            .overflow_x = .hidden,
            .overflow_y = .hidden,
        },
        .head = .{
            .display = .flex,
            .align_items = .center,
            .gap = .px(8),
            .height = .px(32),
            .padding = .{ .left = .px(14), .right = .px(6) },
            .border = .{ .width = .{ .bottom = .px(1) }, .color = .all(p.border) },
            .color = p.muted,
            .font_size = .px(12),
        },
        .lang = .{ .flex_grow = 1, .font = p.code_font },
        .copy = .{},
        .body = .{ .display = .flex, .overflow_x = .auto, .overflow_y = .hidden, .scrollbar = bars(p, true), .user_select = true },
        .text = .{
            .flex_shrink = 0,
            .padding = .xy(.px(16), .px(12)),
            .font = p.code_font,
            .font_size = .px(13),
            .line_height = .{ .factor = 1.6 },
            .white_space = .pre,
            .color = p.text,
        },
    };
}

/// Overlay scrollbars with a rounded thumb.
pub fn bars(comptime p: Palette, comptime auto_hide: bool) style.Scrollbar {
    return .{
        .size = .px(10),
        .thumb = .mixed(p.muted, 55, .transparent),
        .thumb_pressed = .mixed(p.muted, 85, .transparent),
        .thumb_inset = .px(2),
        .thumb_radius = .px(5),
        .overlay = true,
        .auto_hide = auto_hide,
    };
}

pub fn make(comptime p: Palette) Look {
    @setEvalBranchQuota(20_000);
    const r = p.radius;
    const quick: []const style.Transition = &.{.{ .props = .{ .background = true, .border = true, .color = true, .shadow = true }, .ms = 120 }};
    const sliding: []const style.Transition = &.{.{ .props = .{ .background = true, .border = true, .transform = true }, .ms = 160, .ease = .{ .easing = .ease_out } }};
    const focus_ring = focusRing(p);
    const strong_border = ColorRef.mixed(p.border, 70, p.muted);
    const item_on = itemOn(p);
    return .{
        .colors = .{
            .background = p.background orelse p.surface,
            .text = p.text,
            .muted = p.muted,
            .surface = p.surface,
            .border = p.border,
            .accent = p.accent,
            .on_accent = p.on_accent,
            .danger = p.danger,
            .success = p.success,
            .warning = p.warning,
        },
        .button = .{
            .name = "kit-button",
            .display = .inline_flex,
            .align_items = .center,
            .justify_content = .center,
            .flex_shrink = 0,
            .radius = .all(r),
            .border = .all(.px(1), .transparent),
            .font_weight = 500,
            .white_space = .nowrap,
            .user_select = false,
            .cursor = .pointer,
            .transition = quick,
            .focus_visible = focus_ring,
            .disabled = disabled,
            // A pressed toggle button, whatever its variant.
            .selected = &.{ .background = .color(ColorRef.mixed(p.accent, 22, p.surface)), .border = .all(.px(1), ColorRef.mixed(p.accent, 55, p.border)), .color = p.text },
        },
        .variant = .{
            .primary = fill(p.accent, p.on_accent, p.accent),
            .secondary = fill(p.surface, p.text, p.border),
            .ghost = .{
                .color = p.text,
                .hover = &.{ .background = .color(ColorRef.mixed(p.text, 8, .transparent)) },
                .active = &.{ .background = .color(ColorRef.mixed(p.text, 14, .transparent)) },
            },
            .danger = fill(p.danger, p.on_danger, p.danger),
        },
        .size = .{
            .sm = .{ .height = .d(28), .padding = .{ .left = .d(10), .right = .d(10) }, .gap = .d(6), .font_size = .px(13) },
            .md = .{ .height = .d(32), .padding = .{ .left = .d(12), .right = .d(12) }, .gap = .d(8), .font_size = .px(14) },
            .lg = .{ .height = .d(40), .padding = .{ .left = .d(16), .right = .d(16) }, .gap = .d(8), .font_size = .px(15) },
        },
        .icon_size = .{
            .sm = .{ .width = .d(28), .padding = .{ .left = .px(0), .right = .px(0) } },
            .md = .{ .width = .d(32), .padding = .{ .left = .px(0), .right = .px(0) } },
            .lg = .{ .width = .d(40), .padding = .{ .left = .px(0), .right = .px(0) } },
        },
        .check = .{
            .name = "kit-check",
            .display = .inline_flex,
            .align_items = .center,
            .gap = .px(8),
            .radius = .px(4),
            .color = p.text,
            .user_select = false,
            .cursor = .pointer,
            .focus_visible = focus_ring,
            .disabled = disabled,
        },
        .check_box = .{
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .flex_shrink = 0,
            .width = .px(16),
            .height = .px(16),
            .radius = .px(4),
            .border = .all(.px(1), strong_border),
            .background = .color(p.surface),
            .color = p.on_accent,
            .transition = quick,
            .selected = &.{ .background = .color(p.accent), .border = .all(.px(1), p.accent) },
        },
        .radio_dot = .{
            .width = .px(6),
            .height = .px(6),
            .radius = .px(3),
            .background = .color(p.on_accent),
            .transform = .scale(0),
            .transition = sliding,
            .selected = &.{ .transform = .scale(1) },
        },
        .switch_track = .{
            .display = .flex,
            .align_items = .center,
            .flex_shrink = 0,
            .width = .px(32),
            .height = .px(18),
            .padding = .px(2),
            .radius = .px(9),
            .background = .color(p.track),
            .border = .all(.px(1), strong_border),
            .transition = sliding,
            .selected = &.{ .background = .color(p.accent), .border = .all(.px(1), p.accent) },
        },
        .switch_thumb = .{
            .width = .px(12),
            .height = .px(12),
            .radius = .px(6),
            .background = .color(ColorRef.mixed(p.on_accent, 85, p.muted)),
            .shadow = .{ .list = &.{.{ .y = .px(1), .blur = .px(2), .color = p.shadow }} },
            .transition = sliding,
            .selected = &.{ .transform = .translate(.px(14), .zero), .background = .color(p.on_accent) },
        },
        .segmented = .{
            .name = "kit-segmented",
            .display = .inline_flex,
            .flex_shrink = 0,
            .padding = .px(2),
            .gap = .px(2),
            .radius = .all(r),
            .background = .color(p.track),
            .border = .all(.px(1), p.border),
        },
        .segment = .{
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .flex_grow = 1,
            .height = .d(28),
            .padding = .{ .left = .d(12), .right = .d(12) },
            .radius = .all(r.plus(.px(-2))),
            .color = p.muted,
            .font_weight = 500,
            .white_space = .nowrap,
            .user_select = false,
            .cursor = .pointer,
            .transition = quick,
            .hover = &.{ .color = p.text },
            .active = &.{ .color = p.text },
            .selected = &.{ .color = p.text, .background = .color(p.raised), .shadow = .{ .list = &.{.{ .y = .px(1), .blur = .px(3), .color = p.shadow }} } },
            .focus_visible = focus_ring,
            .disabled = disabled,
        },
        .menu = .{
            .name = "kit-menu",
            .display = .flex,
            .flex_direction = .column,
            .min_width = .px(160),
            .overflow_y = .auto,
            .padding = .d(4),
            .radius = .all(r.plus(.px(2))),
            .background = .color(p.popover),
            .border = .all(.px(1), p.border),
            .color = p.text,
            .font_size = .px(14),
            .shadow = .{ .list = &.{.{ .y = .px(8), .blur = .px(24), .color = p.shadow }} },
        },
        .menu_item = .{
            .display = .flex,
            .align_items = .center,
            .gap = .d(8),
            .min_height = .d(30),
            .padding = .{ .left = .d(8), .right = .d(8) },
            .radius = .all(r.plus(.px(-2))),
            .white_space = .nowrap,
            .user_select = false,
            .cursor = .pointer,
            .hover = item_on,
            .active = item_on,
            // The item focus is on is lit as the hovered one: in a menu, focus is the
            // pointer's stand-in.
            .focus_visible = item_on,
            .disabled = &.{ .opacity = 0.45, .cursor = .default, .background = .color(.transparent) },
        },
        .menu_item_danger = .{ .color = p.danger },
        .menu_item_open = item_on.*,
        .menu_lead = .{ .display = .flex, .align_items = .center, .justify_content = .center, .flex_shrink = 0, .width = .px(16), .height = .px(16) },
        .menu_end = .{ .display = .flex, .align_items = .center, .margin = .{ .left = .d(16) }, .color = p.muted, .font_size = .px(12) },
        .menu_separator = .{ .flex_shrink = 0, .height = .px(1), .margin = .{ .top = .d(4), .bottom = .d(4), .left = .d(-4), .right = .d(-4) }, .background = .color(p.border) },
        .menu_heading = .{ .padding = .{ .left = .d(8), .right = .d(8), .top = .d(6), .bottom = .d(4) }, .color = p.muted, .font_size = .px(12), .font_weight = 500 },
        .menu_bar = .{ .name = "kit-menu-bar", .display = .flex, .align_items = .center, .gap = .d(2), .color = p.text, .font_size = .px(13) },
        .menu_title = .{
            .display = .flex,
            .align_items = .center,
            .height = .d(26),
            .padding = .{ .left = .d(8), .right = .d(8) },
            .radius = .all(r.plus(.px(-2))),
            .white_space = .nowrap,
            .user_select = false,
            .hover = item_on,
            .active = item_on,
            .focus_visible = focus_ring,
        },
        .menu_title_open = item_on.*,
        .select = .{ .position = .relative, .justify_content = .space_between, .min_width = .px(140), .padding = .{ .left = .d(10), .right = .d(10) } },
        .placeholder = .{ .color = p.muted },
        .select_list = .{ .position = .absolute, .min_width = Len.pct(100).plus(.px(2)) },
        .option_described = .{ .align_items = .start, .padding = .{ .left = .d(8), .right = .d(12), .top = .d(5), .bottom = .d(6) } },
        .option_description = .{ .color = p.muted, .font_size = .px(12) },
        .popover = .{
            .name = "kit-popover",
            .display = .flex,
            .flex_direction = .column,
            .gap = .d(8),
            .overflow_y = .auto,
            .padding = .d(12),
            .radius = .all(r.plus(.px(2))),
            .background = .color(p.popover),
            .border = .all(.px(1), p.border),
            .color = p.text,
            .font_size = .px(14),
            .shadow = .{ .list = &.{.{ .y = .px(8), .blur = .px(24), .color = p.shadow }} },
        },
        .tooltip = .{
            .name = "kit-tooltip",
            .display = .flex,
            .align_items = .center,
            .max_width = .px(280),
            .padding = .{ .left = .d(8), .right = .d(8), .top = .d(4), .bottom = .d(5) },
            .radius = .all(r.plus(.px(-2))),
            .background = .color(p.text),
            .color = p.popover,
            .font_size = .px(12),
            .font_weight = 500,
            .pointer_events = false,
            .animation = &.{.{ .keyframes = &.{ .{ .at = 0, .style = .{ .opacity = 0, .transform = .scale(0.96) } }, .{ .at = 1, .style = .{ .opacity = 1, .transform = .identity } } }, .ms = 110, .ease = .{ .easing = .ease_out } }},
        },
        .tooltip_end = .{ .margin = .{ .left = .d(8) }, .opacity = 0.65 },
        .backdrop = .{
            .name = "kit-backdrop",
            .inset = .px(0),
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .padding = .d(24),
            .background = .of(.rgba8(0, 0, 0, 0.5)),
            .animation = &.{.{ .keyframes = &.{ .{ .at = 0, .style = .{ .opacity = 0 } }, .{ .at = 1, .style = .{ .opacity = 1 } } }, .ms = 150 }},
        },
        .dialog = .{
            .name = "kit-dialog",
            .position = .relative,
            .display = .flex,
            .flex_direction = .column,
            .gap = .d(12),
            .max_width = .pct(100),
            .max_height = .pct(100),
            .overflow_y = .auto,
            .padding = .d(20),
            .radius = .all(r.plus(.px(6))),
            .background = .color(p.popover),
            .border = .all(.px(1), p.border),
            .color = p.text,
            .font_size = .px(14),
            .shadow = .{ .list = &.{.{ .y = .px(16), .blur = .px(48), .color = p.shadow }} },
            .animation = &.{.{ .keyframes = &.{ .{ .at = 0, .style = .{ .opacity = 0, .transform = .scale(0.96) } }, .{ .at = 1, .style = .{ .opacity = 1, .transform = .identity } } }, .ms = 160, .ease = .{ .easing = .ease_out } }},
        },
        .dialog_size = .{ .sm = .{ .width = .px(360) }, .md = .{ .width = .px(480) }, .lg = .{ .width = .px(640) } },
        .dialog_title = .{ .font_size = .px(16), .font_weight = 600, .padding = .{ .right = .d(28) } },
        .dialog_close = .{ .position = .absolute, .inset = .{ .top = .px(12), .right = .px(12) } },
        .actions = .{ .display = .flex, .justify_content = .end, .gap = .d(8), .margin = .{ .top = .d(8) } },
        .toaster = .{
            .name = "kit-toaster",
            .inset = .{ .right = .px(16), .bottom = .px(16) },
            .display = .flex,
            .flex_direction = .column,
            .width = .px(360),
            .max_width = Len.pct(100).plus(.px(-32)),
            .gap = .d(8),
            .pointer_events = false,
        },
        .toast = .{
            .display = .flex,
            .align_items = .start,
            .gap = .d(10),
            .padding = .{ .left = .d(12), .right = .d(8), .top = .d(8), .bottom = .d(8) },
            .radius = .all(r.plus(.px(2))),
            .background = .color(p.popover),
            .border = .all(.px(1), p.border),
            .color = p.text,
            .font_size = .px(14),
            .shadow = .{ .list = &.{.{ .y = .px(8), .blur = .px(24), .color = p.shadow }} },
            .pointer_events = true,
            .animation = &.{.{ .keyframes = &.{ .{ .at = 0, .style = .{ .opacity = 0, .transform = .translate(.zero, .px(8)) } }, .{ .at = 1, .style = .{ .opacity = 1, .transform = .identity } } }, .ms = 180, .ease = .{ .easing = .ease_out } }},
        },
        .toast_leave = .{ .opacity = 0, .transform = .translate(.px(16), .zero), .transition = &.{.{ .props = .{ .opacity = true, .transform = true }, .ms = 150 }} },
        // The icon and the first line are level with the buttons, which are 28 high.
        .toast_text = .{ .display = .flex, .flex_direction = .column, .gap = .d(2), .flex_grow = 1, .line_height = .{ .len = .px(20) }, .padding = .xy(.px(0), .d(4)) },
        .toast_description = .{ .color = p.muted, .font_size = .px(13) },
        .toast_icon = .{
            .info = .{ .color = p.accent, .flex_shrink = 0, .margin = .{ .top = .d(6) } },
            .success = .{ .color = p.success, .flex_shrink = 0, .margin = .{ .top = .d(6) } },
            .warning = .{ .color = p.warning, .flex_shrink = 0, .margin = .{ .top = .d(6) } },
            .danger = .{ .color = p.danger, .flex_shrink = 0, .margin = .{ .top = .d(6) } },
        },
        .field = .{ .display = .flex, .flex_direction = .column, .gap = .d(6), .min_width = .px(0) },
        .field_label = .{ .display = .flex, .font_size = .px(13), .font_weight = 500, .color = p.text, .user_select = false },
        .field_box = .{
            .name = "kit-field",
            .position = .relative,
            .display = .flex,
            .align_items = .center,
            .gap = .d(8),
            .padding = .{ .left = .d(10), .right = .d(10) },
            .radius = .all(r),
            .border = .all(.px(1), p.border),
            .background = .color(p.surface),
            .color = p.muted,
            .font_size = .px(14),
            .cursor = .text,
            .transition = &.{.{ .props = .{ .border = true }, .ms = 120 }},
            .hover = &.{ .border = .all(.px(1), strong_border) },
            .focus_within = &.{ .border = .all(.px(1), p.focus), .outline = .{ .width = .px(3), .color = ColorRef.mixed(p.focus, 30, .transparent), .offset = .px(0) } },
            .disabled = disabled,
        },
        .field_size = .{ .sm = .{ .height = .d(28), .font_size = .px(13) }, .md = .{ .height = .d(32) }, .lg = .{ .height = .d(40), .font_size = .px(15) } },
        .field_box_area = .{ .height = .auto, .align_items = .start, .padding = .{ .top = .d(8), .bottom = .d(8), .left = .d(10), .right = .d(10) } },
        .field_invalid = .{
            .border = .all(.px(1), p.danger),
            .hover = &.{ .border = .all(.px(1), p.danger) },
            .focus_within = &.{ .border = .all(.px(1), p.danger), .outline = .{ .width = .px(3), .color = ColorRef.mixed(p.danger, 30, .transparent), .offset = .px(0) } },
        },
        .field_input = .{ .flex_grow = 1, .min_width = .px(0), .color = p.text, .placeholder_color = p.muted, .caret_color = p.accent },
        .field_description = .{ .font_size = .px(12), .color = p.muted },
        .field_error = .{ .font_size = .px(12), .color = p.danger },
        .field_clear = .{ .margin = .{ .right = .d(-4) }, .width = .px(22), .height = .px(22), .padding = .px(0) },
        .tabs = .{ .display = .flex, .flex_direction = .column, .min_width = .px(0), .min_height = .px(0) },
        .tab_list = .{
            .name = "kit-tab-list",
            .display = .flex,
            .flex_shrink = 0,
            .min_width = .px(0),
            .overflow_x = .auto,
            .overflow_y = .hidden,
            .border = .{ .width = .{ .bottom = .px(1) }, .color = .all(p.border) },
        },
        .tab = .{
            .display = .flex,
            .align_items = .center,
            .gap = .d(6),
            .flex_shrink = 0,
            .height = .d(36),
            .padding = .{ .left = .d(12), .right = .d(12) },
            .border = .{ .width = .{ .bottom = .px(2) }, .color = .all(.transparent) },
            .color = p.muted,
            .font_size = .px(14),
            .font_weight = 500,
            .white_space = .nowrap,
            .user_select = false,
            .cursor = .pointer,
            .transition = quick,
            .hover = &.{ .color = p.text },
            .active = &.{ .color = p.text },
            .selected = &.{ .color = p.text, .border = .{ .width = .{ .bottom = .px(2) }, .color = .all(p.accent) } },
            .focus_visible = &.{ .outline = .{ .width = .px(2), .color = p.focus, .offset = .px(-2) }, .radius = .{ .top_left = r, .top_right = r } },
            .disabled = disabled,
        },
        .tab_close = .{
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .width = .px(18),
            .height = .px(18),
            .margin = .{ .right = .d(-6) },
            .radius = .px(4),
            .color = p.muted,
            .opacity = 0,
            .transition = quick,
            .group_hover = &.{ .opacity = 1 },
            .hover = &.{ .color = p.text, .background = .color(ColorRef.mixed(p.text, 12, .transparent)) },
            .active = &.{ .color = p.text, .background = .color(ColorRef.mixed(p.text, 12, .transparent)) },
        },
        .tab_close_shown = .{ .opacity = 1 },
        .tab_panel = .{ .display = .flex, .flex_direction = .column, .flex_grow = 1, .min_height = .px(0) },
        .split = .{ .name = "kit-split", .display = .flex, .min_width = .px(0), .min_height = .px(0), .overflow_x = .hidden, .overflow_y = .hidden },
        .split_vertical = .{ .flex_direction = .column },
        .split_pane = .{ .display = .flex, .flex_direction = .column, .min_width = .px(0), .min_height = .px(0), .overflow_x = .hidden, .overflow_y = .hidden },
        .split_divider = .{
            .position = .relative,
            .flex_shrink = 0,
            .width = .px(1),
            .background = .color(p.border),
            .transition = &.{.{ .props = .{ .background = true }, .ms = 120, .delay_ms = 80 }},
            .hover = &.{ .background = .color(p.accent) },
            .active = &.{ .background = .color(p.accent) },
            .focus_visible = &.{ .background = .color(p.focus) },
        },
        .split_divider_vertical = .{ .width = .auto, .height = .px(1) },
        .split_handle = .{ .touch_action = .none, .position = .absolute, .inset = .{ .top = .px(0), .bottom = .px(0), .left = .px(-4), .right = .px(-4) }, .cursor = .col_resize },
        .split_handle_vertical = .{ .inset = .{ .left = .px(0), .right = .px(0), .top = .px(-4), .bottom = .px(-4) }, .cursor = .row_resize },
        .image = .{ .name = "kit-image", .flex_shrink = 0, .min_width = .px(0) },
        .image_loading = .{ .background = .color(p.border) },
        .image_failed = .{ .background = .color(p.border) },
        .image_ready = .{},
        .image_landed = .{ .animation = &.{.{ .keyframes = &.{ .{ .at = 0, .style = .{ .opacity = 0 } }, .{ .at = 1, .style = .{ .opacity = 1 } } }, .ms = 220, .ease = .{ .easing = .ease_out } }} },
        .avatar = .{
            .name = "kit-avatar",
            .position = .relative,
            .display = .inline_flex,
            .flex_shrink = 0,
            .radius = .px(9999),
            .overflow_x = .hidden,
            .overflow_y = .hidden,
            .background = .color(p.track),
            .user_select = false,
        },
        .avatar_sizes = .{
            .sm = .{ .width = .px(24), .height = .px(24), .font_size = .px(10) },
            .md = .{ .width = .px(32), .height = .px(32), .font_size = .px(12) },
            .lg = .{ .width = .px(40), .height = .px(40), .font_size = .px(15) },
            .xl = .{ .width = .px(56), .height = .px(56), .font_size = .px(20) },
        },
        .avatar_image = .{ .position = .absolute, .inset = .px(0), .width = .pct(100), .height = .pct(100), .radius = .px(9999) },
        .avatar_initials = .{
            .position = .absolute,
            .inset = .px(0),
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .font_weight = 600,
            .color = .hex("#ffffff"),
            .letter_spacing = .px(0.2),
        },
        .avatar_tints = .{
            .{ .background = .hex("#3b6fd8") },
            .{ .background = .hex("#2a9d8f") },
            .{ .background = .hex("#4f9d4a") },
            .{ .background = .hex("#c98a1e") },
            .{ .background = .hex("#c2546f") },
            .{ .background = .hex("#5c6b7a") },
        },
        .prose = proseLook(p),
        .code = codeLook(p),
        .syntax = p.syntax,
        .feedback = .make(p),
        .structure = .make(p),
        .forms = .make(p),
        .data = .make(p),
        .charts = .make(p),
        .svg_view = .{
            .root = .{ .name = "kit-svg-view", .position = .relative, .display = .flex, .flex_direction = .column, .min_width = .px(0) },
            .pan = .{ .display = .flex, .overflow_x = .auto, .overflow_y = .auto, .min_width = .px(0), .scrollbar = bars(p, true) },
            .pan_zoomed = .{ .cursor = .grab },
            .pan_dragging = .{ .cursor = .grabbing, .user_select = false },
            .canvas = .{ .flex_shrink = 0, .margin = .all(.auto) },
            .controls = .{
                .position = .absolute,
                .inset = .{ .top = .px(8), .right = .px(8) },
                .display = .flex,
                .align_items = .center,
                .gap = .d(2),
                .padding = .d(2),
                .radius = .all(r.plus(.px(2))),
                .background = .color(ColorRef.mixed(p.popover, 92, .transparent)),
                .border = .all(.px(1), p.border),
                .shadow = .{ .list = &.{.{ .y = .px(2), .blur = .px(8), .color = p.shadow }} },
            },
            .percent = .{ .min_width = .px(52), .font_size = .px(12) },
        },
        .scroll_view = .{ .name = "kit-scroll", .display = .flex, .min_width = .px(0), .min_height = .px(0) },
        .scroll_vertical = .{ .flex_direction = .column, .overflow_y = .auto, .overflow_x = .hidden },
        .scroll_horizontal = .{ .flex_direction = .row, .overflow_x = .auto, .overflow_y = .hidden },
        .scroll_both = .{ .flex_direction = .column, .overflow_x = .auto, .overflow_y = .auto },
        .scroll_bars_auto = .{ .scrollbar = bars(p, true) },
        .scroll_bars_always = .{ .scrollbar = bars(p, false) },
        .scroll_bars_none = .{ .scrollbar = .{ .size = .zero, .thumb = .transparent, .overlay = true } },
        .list = .{ .name = "kit-list" },
        .list_row = .{ .display = .flex, .flex_direction = .column, .flex_shrink = 0 },
        .list_row_picks = .{
            .cursor = .pointer,
            .user_select = false,
            .radius = .all(r.plus(.px(-2))),
            .hover = item_on,
            .active = item_on,
            .selected = &.{ .background = .color(ColorRef.mixed(p.accent, 22, p.surface)), .color = p.text },
        },
        .list_line = .{ .display = .flex, .flex_shrink = 0 },
        .list_header = .{ .display = .flex, .flex_direction = .column, .flex_shrink = 0, .position = .sticky, .inset = .{ .top = .px(0), .left = .px(0) }, .background = .color(p.surface), .color = p.muted },
        .list_row_active = .{ .outline = .{ .width = .px(1), .color = ColorRef.mixed(p.focus, 60, .transparent), .offset = .px(-1) } },
        .list_head = .{ .display = .flex, .flex_direction = .column, .flex_shrink = 0, .position = .sticky, .inset = .{ .top = .px(0) }, .z = 1, .background = .color(p.surface), .color = p.muted },
        .slider = .{
            .name = "kit-slider",
            .position = .relative,
            .touch_action = .pan_y,
            .flex_shrink = 0,
            .width = .px(200),
            .height = .px(20),
            .cursor = .pointer,
            .user_select = false,
            .disabled = disabled,
        },
        .slider_track = .{
            .position = .absolute,
            .inset = .{ .left = .px(0), .right = .px(0), .top = .px(8) },
            .height = .px(4),
            .radius = .px(2),
            .overflow_x = .hidden,
            .overflow_y = .hidden,
            .background = .color(p.border),
        },
        .slider_fill = .{ .position = .absolute, .inset = .{ .left = .px(0), .top = .px(0), .bottom = .px(0) }, .background = .color(p.accent) },
        .color_picker = .{ .name = "kit-color-picker", .display = .flex, .flex_direction = .column, .gap = .d(10), .width = .px(220) },
        .color_area = .{
            .name = "kit-color-area",
            .position = .relative,
            .touch_action = .none,
            .height = .px(140),
            .radius = .px(6),
            .cursor = .crosshair,
            .user_select = false,
        },
        .color_ring = .{
            .name = "kit-color-ring",
            .position = .absolute,
            .width = .px(14),
            .height = .px(14),
            .margin = .{ .left = .px(-7), .top = .px(-7) },
            .radius = .px(7),
            .border = .{ .width = .px(2), .color = .all(.hex("#ffffff")) },
            .shadow = .{ .list = &.{.{ .spread = .px(1), .color = .rgba8(0, 0, 0, 0.35) }} },
            .focus_visible = &.{ .outline = .{ .width = .px(2), .color = p.accent, .offset = .px(2) } },
        },
        .color_row = .{ .display = .flex, .align_items = .center, .gap = .d(8) },
        .color_swatch = .{
            .name = "kit-color-swatch",
            .width = .px(28),
            .height = .px(28),
            .flex_shrink = 0,
            .radius = .px(6),
            .border = .{ .width = .px(1), .color = .all(p.border) },
        },
        .color_popup = .{
            .name = "kit-color-popup",
            .padding = .d(12),
            .radius = .all(r.plus(.px(2))),
            .background = .color(p.popover),
            .border = .all(.px(1), p.border),
            .color = p.text,
            .font_size = .px(14),
            .shadow = .{ .list = &.{.{ .y = .px(8), .blur = .px(24), .color = p.shadow }} },
        },
        .slider_thumb = .{
            .position = .absolute,
            .inset = .{ .top = .px(2) },
            .width = .px(16),
            .height = .px(16),
            .radius = .px(8),
            .background = .color(p.on_accent),
            .border = .all(.px(1), ColorRef.mixed(p.accent, 60, p.border)),
            .shadow = .{ .list = &.{.{ .y = .px(1), .blur = .px(3), .color = p.shadow }} },
            .transition = &.{.{ .props = .{ .transform = true }, .ms = 100 }},
            .hover = &.{ .transform = .scale(1.1) },
            .active = &.{ .transform = .scale(1.15) },
            .focus_visible = focus_ring,
        },
        .palette_backdrop = .{ .align_items = .start, .padding = .{ .top = .d(72), .left = .d(24), .right = .d(24), .bottom = .d(24) } },
        .palette = .{
            .name = "kit-palette",
            .display = .flex,
            .flex_direction = .column,
            .width = .px(560),
            .max_width = .pct(100),
            .max_height = .pct(100),
            .overflow_x = .hidden,
            .overflow_y = .hidden,
            .radius = .all(r.plus(.px(4))),
            .background = .color(p.popover),
            .border = .all(.px(1), p.border),
            .color = p.text,
            .font_size = .px(14),
            .shadow = .{ .list = &.{.{ .y = .px(16), .blur = .px(48), .color = p.shadow }} },
            .animation = &.{.{ .keyframes = &.{ .{ .at = 0, .style = .{ .opacity = 0, .transform = .scale(0.98) } }, .{ .at = 1, .style = .{ .opacity = 1, .transform = .identity } } }, .ms = 120, .ease = .{ .easing = .ease_out } }},
        },
        .palette_search = .{
            .display = .flex,
            .align_items = .center,
            .gap = .d(10),
            .flex_shrink = 0,
            .height = .d(48),
            .padding = .{ .left = .d(16), .right = .d(16) },
            .border = .{ .width = .{ .bottom = .px(1) }, .color = .all(p.border) },
            .color = p.muted,
        },
        .palette_input = .{
            .flex_grow = 1,
            .min_width = .px(0),
            .color = p.text,
            .font_size = .px(15),
            .placeholder_color = p.muted,
            .caret_color = p.accent,
        },
        .palette_list = .{
            .display = .flex,
            .flex_direction = .column,
            .flex_shrink = 1,
            .min_height = .px(0),
            .max_height = .px(352),
            .overflow_y = .auto,
            .padding = .d(6),
        },
        .palette_item = .{
            .display = .flex,
            .align_items = .center,
            .gap = .d(10),
            .flex_shrink = 0,
            .min_height = .d(36),
            .padding = .{ .left = .d(10), .right = .d(10) },
            .radius = .all(r),
            .white_space = .pre,
            .user_select = false,
            .cursor = .pointer,
            .selected = item_on,
            .disabled = &.{ .opacity = 0.45, .cursor = .default },
        },
        .palette_group = .{ .color = p.muted },
        .palette_match = .{ .color = p.accent, .font_weight = 600 },
        .palette_shortcut = .{ .display = .flex, .gap = .d(4), .margin = .{ .left = .auto }, .padding = .{ .left = .d(16) } },
        .palette_empty = .{ .padding = .d(20), .color = p.muted, .text_align = .center },
        .kbd = .{
            .display = .flex,
            .align_items = .center,
            .min_width = .px(20),
            .height = .px(20),
            .padding = .{ .left = .px(5), .right = .px(5) },
            .radius = .px(4),
            .border = .all(.px(1), p.border),
            .background = .color(p.raised),
            .color = p.muted,
            .font_size = .px(12),
            .justify_content = .center,
        },
    };
}

pub const disabled: *const Style = &.{ .opacity = 0.5, .cursor = .not_allowed };

pub fn focusRing(comptime p: Palette) *const Style {
    return &.{ .outline = .{ .width = .px(2), .color = p.focus, .offset = .px(2) } };
}

/// A menu item that is hovered or focused.
pub fn itemOn(comptime p: Palette) *const Style {
    return &.{ .background = .color(ColorRef.mixed(p.text, 9, .transparent)) };
}

/// A filled variant whose hover and press darken or lighten it toward its text.
fn fill(comptime bg: ColorRef, comptime fg: ColorRef, comptime border: ColorRef) Style {
    return .{
        .background = .color(bg),
        .color = fg,
        .border = .all(.px(1), border),
        .hover = &.{ .background = .color(ColorRef.mixed(bg, 90, fg)) },
        .active = &.{ .background = .color(ColorRef.mixed(bg, 82, fg)) },
    };
}

const copy: scene.Icon = .{ .view = 16, .parts = &.{
    .{ .d = "M5.5 5.5h7v7h-7z", .stroke = 1.3 },
    .{ .d = "M10.5 5.5V3.5h-7v7h2", .stroke = 1.3 },
} };
const plus: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M8 3.5v9M3.5 8h9", .stroke = 1.5 }} };
const minus: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M3.5 8h9", .stroke = 1.5 }} };
const check_mark: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M3.5 8.5 6.5 11.5 12.5 4.5", .stroke = 2 }} };
const chevron_down: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M4 6l4 4 4-4", .stroke = 1.5 }} };
const chevron_right: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M6 4l4 4-4 4", .stroke = 1.5 }} };
const chevron_up: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M4 10l4-4 4 4", .stroke = 1.5 }} };
const chevron_left: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M10 4l-4 4 4 4", .stroke = 1.5 }} };
const calendar: scene.Icon = .{ .view = 16, .parts = &.{ .{ .d = "M3.5 3.5h9a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1h-9a1 1 0 0 1-1-1v-8a1 1 0 0 1 1-1z", .stroke = 1.5 }, .{ .d = "M2.5 6.5h11M5.5 2v2.5M10.5 2v2.5", .stroke = 1.5 } } };
const clock: scene.Icon = .{ .view = 16, .parts = &.{ .{ .d = "M8 1.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13z", .stroke = 1.5 }, .{ .d = "M8 4.5V8l2.5 1.5", .stroke = 1.5 } } };
const cross: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M4 4l8 8M12 4l-8 8", .stroke = 1.5 }} };
const info: scene.Icon = .{ .view = 16, .parts = &.{ .{ .d = "M8 1.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13z", .stroke = 1.5 }, .{ .d = "M8 7.5v4M8 5v.01", .stroke = 1.5 } } };
const success: scene.Icon = .{ .view = 16, .parts = &.{ .{ .d = "M8 1.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13z", .stroke = 1.5 }, .{ .d = "M5.5 8.2l1.8 1.8 3.4-3.8", .stroke = 1.5 } } };
const warning: scene.Icon = .{ .view = 16, .parts = &.{ .{ .d = "M8 1.8l6.5 11.7H1.5z", .stroke = 1.5 }, .{ .d = "M8 6.5v3.2M8 11.6v.01", .stroke = 1.5 } } };
const failure: scene.Icon = .{ .view = 16, .parts = &.{ .{ .d = "M8 1.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13z", .stroke = 1.5 }, .{ .d = "M5.8 5.8l4.4 4.4M10.2 5.8l-4.4 4.4", .stroke = 1.5 } } };
const magnifier: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M7 2.5a4.5 4.5 0 1 0 0 9 4.5 4.5 0 0 0 0-9zM10.3 10.3 13.5 13.5", .stroke = 1.5 }} };
const dash: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M4 8h8", .stroke = 2 }} };
