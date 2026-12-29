//! Text fields with a description, an icon and a hidden password.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;
const icons = kit.icons;

pub const size: [2]u32 = .{ 480, 280 };

// [example]
pub const Example = struct {
    email: zui.TextField = .{},
    password: zui.TextField = .{},
    query: zui.TextField = .{},

    pub fn deinit(self: *Example, app: *zui.App) void {
        self.email.deinit(app);
        self.password.deinit(app);
        self.query.deinit(app);
    }

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16) } }).children(.{
            kit.textField(cx, .{
                .label = "Email",
                .placeholder = "you@example.com",
                .description = "Used to sign in",
                .keyboard = .email,
                .rules = &.{.email},
            }, &self.email),
            kit.textField(cx, .{ .label = "Password", .secret = true }, &self.password),
            kit.textField(cx, .{ .icon = &icons.search, .placeholder = "Search", .clearable = true }, &self.query),
        });
    }
};
// [/example]
