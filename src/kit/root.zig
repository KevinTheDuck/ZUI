//! Components built on `ui`: controls, menus, tooltips, dialogs and toasts with their roles, keys, states and a look an app can
//! theme. Each returns its `*Element`, takes `class` and `style` on top of its look, and keeps
//! its value where the app says (see `State`):
//!
//!   kit.button(cx, .{ .text = "Save", .variant = .primary, .on_click = .on0(cx, self, save) })
//!   kit.checkbox(cx, .{ .text = "Wrap lines", .bind = &self.wrap })
//!   kit.segmented(cx, Range, .{ .signal = &self.range, .label = "Range" })

pub const Look = @import("Look.zig");
pub const state = @import("state.zig");
pub const Change = state.Change;

const button_mod = @import("button.zig");
const check_mod = @import("check.zig");
const choice_mod = @import("choice.zig");
const menu_mod = @import("menu.zig");
const select_mod = @import("select.zig");
const tooltip_mod = @import("tooltip.zig");
const modal_mod = @import("modal.zig");
const toast_mod = @import("toast.zig");
const palette_mod = @import("palette.zig");
const field_mod = @import("field.zig");
const slider_mod = @import("slider.zig");
const tabs_mod = @import("tabs.zig");
const split_mod = @import("split.zig");
const scroll_mod = @import("scroll.zig");
const list_mod = @import("list.zig");
const image_mod = @import("image.zig");
const code_mod = @import("code.zig");
const markdown_mod = @import("markdown.zig");
const svg_view_mod = @import("svg_view.zig");
const pager_mod = @import("pager.zig");
const feedback_mod = @import("feedback.zig");
const disclosure_mod = @import("disclosure.zig");
const bars_mod = @import("bars.zig");
const form_mod = @import("form.zig");
const number_mod = @import("number.zig");
const combo_mod = @import("combo.zig");
const dates_mod = @import("dates.zig");
const color_mod = @import("color.zig");
pub const fuzzy = @import("fuzzy.zig");
pub const icons = @import("icons.zig");
/// What menus and selects are built on, for an app's own: `Popup`, kept with `cx.state`,
/// opens and closes with focus moving as the APG describes; `toggle`, `buttonKeys`,
/// `dismissed`, `tabOut` and `closing` are the handlers its button, list and items take.
pub const popup = @import("popup.zig");

pub const ButtonOptions = button_mod.Options;
pub const button = button_mod.button;
pub const CheckOptions = check_mod.Options;
pub const checkbox = check_mod.checkbox;
pub const SwitchOptions = check_mod.SwitchOptions;
pub const toggleSwitch = check_mod.toggleSwitch;
pub const ChoiceOptions = choice_mod.Options;
pub const Option = choice_mod.Option;
/// A control's options: `given`, or for an enum left without any, its fields named.
pub const optionsOf = choice_mod.optionsOf;
/// Where a control's value lives (`bind`, `signal`, or `value` with `on_change`), for an
/// app's own controls to take as the kit's do.
pub const State = state.State;
pub const radioGroup = choice_mod.radioGroup;
pub const segmented = choice_mod.segmented;
pub const MenuItem = menu_mod.Item;
pub const MenuButtonOptions = menu_mod.ButtonOptions;
pub const ContextMenuOptions = menu_mod.ContextOptions;
pub const menuButton = menu_mod.menuButton;
pub const contextMenu = menu_mod.contextMenu;
pub const SelectOptions = select_mod.Options;
pub const select = select_mod.select;
pub const TooltipOptions = tooltip_mod.Options;
pub const tooltip = tooltip_mod.tooltip;
pub const ModalOptions = modal_mod.Options;
pub const modal = modal_mod.modal;
pub const actions = modal_mod.actions;
pub const SheetOptions = modal_mod.SheetOptions;
pub const sheet = modal_mod.sheet;
pub const Toast = toast_mod.Toast;
pub const ToastKind = toast_mod.Kind;
pub const ToasterOptions = toast_mod.ToasterOptions;
pub const toast = toast_mod.toast;
pub const toaster = toast_mod.toaster;
pub const Command = palette_mod.Command;
pub const CommandRun = palette_mod.Run;
pub const CommandPaletteOptions = palette_mod.Options;
pub const commandPalette = palette_mod.commandPalette;
pub const TextFieldOptions = field_mod.Options;
pub const textField = field_mod.textField;
pub const SliderOptions = slider_mod.Options;
pub const slider = slider_mod.slider;
pub const Tab = tabs_mod.Tab;
pub const TabsOptions = tabs_mod.Options;
pub const tabs = tabs_mod.tabs;
pub const tabList = tabs_mod.tabList;
pub const SplitOptions = split_mod.Options;
pub const splitPane = split_mod.splitPane;
pub const ScrollViewOptions = scroll_mod.Options;
pub const scrollView = scroll_mod.scrollView;
pub const ScrollBars = scroll_mod.Bars;
pub const ScrollAxis = scroll_mod.Axis;
pub const List = list_mod.List;
pub const ListOptions = list_mod.Options;
pub const Row = list_mod.Row;
pub const ListEvent = list_mod.Event;
pub const ListAlign = list_mod.Align;
pub const ListColumns = list_mod.Columns;
pub const ListDirection = list_mod.Direction;
pub const list = list_mod.list;
pub const ImageOptions = image_mod.Options;
pub const image = image_mod.image;
pub const AvatarOptions = image_mod.AvatarOptions;
pub const AvatarSize = image_mod.AvatarSize;
pub const avatar = image_mod.avatar;
pub const CodeBlockOptions = code_mod.Options;
pub const codeBlock = code_mod.codeBlock;
pub const codeSpans = code_mod.codeSpans;
pub const MarkdownOptions = markdown_mod.Options;
pub const MarkdownLink = markdown_mod.Link;
pub const MarkdownCode = markdown_mod.CodeHook;
pub const markdown = markdown_mod.markdown;
pub const SvgViewOptions = svg_view_mod.Options;
pub const svgView = svg_view_mod.svgView;
pub const ColorOptions = color_mod.Options;
pub const colorPicker = color_mod.colorPicker;
pub const colorWell = color_mod.colorWell;
pub const PagerOptions = pager_mod.Options;
pub const pager = pager_mod.pager;
pub const Kind = feedback_mod.Kind;
pub const ProgressOptions = feedback_mod.ProgressOptions;
pub const progress = feedback_mod.progress;
pub const SpinnerOptions = feedback_mod.SpinnerOptions;
pub const spinner = feedback_mod.spinner;
pub const SkeletonOptions = feedback_mod.SkeletonOptions;
pub const skeleton = feedback_mod.skeleton;
pub const BadgeOptions = feedback_mod.BadgeOptions;
pub const badge = feedback_mod.badge;
pub const BannerOptions = feedback_mod.BannerOptions;
pub const banner = feedback_mod.banner;
pub const DisclosureOptions = disclosure_mod.Options;
pub const disclosure = disclosure_mod.disclosure;
pub const AccordionOptions = disclosure_mod.AccordionOptions;
pub const Section = disclosure_mod.Section;
pub const accordion = disclosure_mod.accordion;
pub const ToolbarOptions = bars_mod.ToolbarOptions;
pub const toolbar = bars_mod.toolbar;
pub const toolbarSeparator = bars_mod.toolbarSeparator;
pub const Crumb = bars_mod.Crumb;
pub const BreadcrumbsOptions = bars_mod.BreadcrumbsOptions;
pub const breadcrumbs = bars_mod.breadcrumbs;
pub const Form = form_mod.Form;
pub const Submit = form_mod.Submit;
pub const Rule = form_mod.Rule;
pub const FormFieldOptions = form_mod.FieldOptions;
pub const formField = form_mod.formField;
pub const FieldGroupOptions = form_mod.GroupOptions;
pub const fieldGroup = form_mod.fieldGroup;
pub const NumberFieldOptions = number_mod.Options;
pub const numberField = number_mod.numberField;
pub const ComboBoxOptions = combo_mod.Options;
pub const comboBox = combo_mod.comboBox;
pub const MultiSelectOptions = combo_mod.MultiOptions;
pub const multiSelect = combo_mod.multiSelect;
pub const Toggle = combo_mod.Toggle;
pub const AddOption = combo_mod.Add;
pub const CalendarOptions = dates_mod.CalendarOptions;
pub const calendar = dates_mod.calendar;
pub const DateFieldOptions = dates_mod.DateOptions;
pub const dateField = dates_mod.dateField;
pub const TimeFieldOptions = dates_mod.TimeOptions;
pub const timeField = dates_mod.timeField;
/// The page numbers a pager shows, for an app's own.
pub const pageNumbers = pager_mod.pageNumbers;

const theme_mod = @import("theme.zig");
pub const use = theme_mod.use;
pub const look = theme_mod.look;

test {
    _ = Look;
    _ = state;
    _ = button_mod;
    _ = check_mod;
    _ = choice_mod;
    _ = menu_mod;
    _ = select_mod;
    _ = tooltip_mod;
    _ = modal_mod;
    _ = toast_mod;
    _ = palette_mod;
    _ = field_mod;
    _ = slider_mod;
    _ = tabs_mod;
    _ = split_mod;
    _ = scroll_mod;
    _ = list_mod;
    _ = @import("Lines.zig");
    _ = image_mod;
    _ = code_mod;
    _ = markdown_mod;
    _ = svg_view_mod;
    _ = pager_mod;
    _ = color_mod;
    _ = fuzzy;
    _ = icons;
    _ = popup;
    _ = theme_mod;
    _ = feedback_mod;
    _ = disclosure_mod;
    _ = bars_mod;
    _ = @import("tests.zig");
    _ = form_mod;
    _ = number_mod;
    _ = combo_mod;
    _ = dates_mod;
    _ = @import("feedback_tests.zig");
    _ = @import("form_tests.zig");
    _ = @import("popup_tests.zig");
    _ = @import("list_tests.zig");
}
