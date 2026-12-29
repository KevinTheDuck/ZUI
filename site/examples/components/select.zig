//! A select of an enum, and an optional one.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 230 };

// [example]
const Plan = enum { solo, team, company };
const Region = enum { europe, america, asia };

pub const Example = struct {
    plan: Plan = .team,
    region: ?Region = null,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.row(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16) } }).children(.{
            kit.select(cx, Plan, .{ .label = "Plan", .bind = &self.plan, .style = .{ .flex_grow = 1 } }),
            kit.select(cx, ?Region, .{ .label = "Region", .bind = &self.region, .style = .{ .flex_grow = 1 } }),
        });
    }
};
// [/example]
