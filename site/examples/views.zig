//! Views, signals and child views.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

// [clock]
/// Renders once per second, independently of its parent.
const Clock = struct {
    seconds: u32 = 0,

    pub fn mounted(self: *Clock, cx: *zui.EventCx) !void {
        _ = try cx.after(1000, self, tick);
    }

    fn tick(self: *Clock, cx: *zui.EventCx) !void {
        self.seconds += 1;
        cx.notify();
        _ = try cx.after(1000, self, tick);
    }

    pub fn render(self: *Clock, cx: *zui.RenderCx) *zui.Element {
        return ui.text(cx, .{ .style = .{ .font_size = .px(28), .font_features = &.{.on("tnum")} } }, ui.fmt(cx, "{d}:{d:0>2}", .{ self.seconds / 60, self.seconds % 60 }));
    }
};
// [/clock]

// [shared]
/// State shared by several views.
const Cart = struct {
    items: zui.Signal(u32) = .init(0),
    free_shipping: zui.Derived(bool) = .of(Cart, "free_shipping", isFree),

    fn isFree(self: *Cart, graph: *zui.Graph) bool {
        return self.items.get(graph) >= 3;
    }
};

const Product = struct {
    cart: *Cart,
    name: []const u8,

    fn buy(self: *Product, cx: *zui.EventCx) void {
        self.cart.items.set(cx, self.cart.items.peek() + 1);
    }

    pub fn render(self: *Product, cx: *zui.RenderCx) *zui.Element {
        return ui.row(cx, .{ .class = &.{&card} }).children(.{
            self.name,
            ui.spacer(cx),
            kit.button(cx, .{ .text = "Buy", .size = .sm, .on_click = .on0(cx, self, buy) }),
        });
    }
};
// [/shared]

const card: zui.Style = .{ .align_items = .center, .padding = .px(12), .radius = .px(8), .background = .surface, .border = .all(.px(1), .border) };

// [parent]
pub const Shop = struct {
    cart: Cart = .{},

    pub fn render(self: *Shop, cx: *zui.RenderCx) *zui.Element {
        const products = ui.col(cx, .{ .style = .{ .gap = .px(8) } });
        for ([_][]const u8{ "Teapot", "Cup", "Saucer" }) |name| {
            products.add(cx.mount(.of(name), Product, .{ .cart = &self.cart, .name = name }));
        }
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16) } }).children(.{
            cx.mount(.of("clock"), Clock, .{}),
            products,
            ui.text(cx, .{ .style = .{ .color = .muted } }, ui.fmt(cx, "{d} in the cart{s}", .{ self.cart.items.get(cx), if (self.cart.free_shipping.get(cx)) ", free shipping" else "" })),
        });
    }
};
// [/parent]

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Shop, .{}), .{ .title = "Views", .size = .{ 400, 360 } });
}

test "the cart counts what is bought, and the clock ticks by itself" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Shop, .{});
    var h: zui.app.Headless = .init(app, view, .{ 400, 360 });
    defer h.deinit();
    try h.settle();
    try h.clickOn(.button, "Buy");
    try std.testing.expectEqual(1, view.get(app).?.cart.items.peek());
    try h.advance(1000);
    const shown = try h.dumpAlloc(std.testing.allocator);
    defer std.testing.allocator.free(shown);
    try std.testing.expect(std.mem.find(u8, shown, "0:01") != null);
}
