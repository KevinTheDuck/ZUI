//! A form with rules, and controls bound to fields of the view.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

// [state]
pub const Account = struct {
    form: kit.Form = .{},
    name: zui.TextField = .{},
    email: zui.TextField = .{},
    plan: Plan = .team,
    seats: u8 = 4,
    updates: bool = true,
    saved: bool = false,

    const Plan = enum { solo, team, company };

    pub fn deinit(self: *Account, app: *zui.App) void {
        self.name.deinit(app.gpa);
        self.email.deinit(app.gpa);
    }
    // [/state]

    fn save(self: *Account, cx: *zui.EventCx) void {
        self.saved = true;
        kit.toast(cx, .{ .text = "Saved", .kind = .success });
    }

    // [render]
    pub fn render(self: *Account, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(20) } }).children(.{
            kit.textField(cx, .{
                .label = "Name",
                .form = &self.form,
                .rules = &.{.required},
            }, &self.name),
            kit.textField(cx, .{
                .label = "Email",
                .placeholder = "you@example.com",
                .form = &self.form,
                .rules = &.{ .required, .email },
            }, &self.email),
            kit.formField(cx, .{ .label = "Plan", .row = true }, kit.segmented(cx, Plan, .{
                .bind = &self.plan,
                .label = "Plan",
            })),
            kit.numberField(cx, u8, .{
                .label = "Seats",
                .bind = &self.seats,
                .min = 1,
                .max = 50,
            }),
            kit.toggleSwitch(cx, .{ .text = "Email me about updates", .bind = &self.updates }),
            kit.actions(cx, kit.button(cx, .{
                .text = "Save",
                .variant = .primary,
                .on_click = self.form.submit(cx, .on0(cx, self, save)),
            })),
            kit.toaster(cx, .{}),
        });
    }
    // [/render]
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Account, .{}), .{ .title = "Account", .size = .{ 440, 480 } });
}

test "it saves once nothing is wrong" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Account, .{});
    var h: zui.app.Headless = .init(app, view, .{ 440, 480 });
    defer h.deinit();
    try h.settle();
    const account = view.get(app).?;
    try h.fill(.text_input, "Name", "Ada");
    try h.fill(.text_input, "Email", "ada");
    try h.clickOn(.button, "Save");
    try std.testing.expect(!account.saved);
    try h.fill(.text_input, "Email", "ada@example.com");
    try h.clickOn(.button, "Save");
    try std.testing.expect(account.saved);
}
