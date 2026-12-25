//! Line, area, bar and pie charts, with tooltips, keyboard navigation, an interactive legend and an
//! optional table of the data.
//!
//!   charts.line(cx, .{
//!       .label = "Visits",
//!       .x = .{ .names = &months },
//!       .series = &.{ .{ .name = "This year", .values = &visits }, .{ .name = "Last year", .values = &before } },
//!   })
//!   charts.bar(cx, .{ ..., .stacked = true })
//!   charts.pie(cx, .{ .label = "Disk", .slices = &.{ .{ .name = "Photos", .value = 41.2 }, ... } })
//!
//! A chart fills the width of its container and is 240 pixels tall by default. The data passed in
//! the options is copied.

const xy = @import("xy.zig");
const pie_mod = @import("pie.zig");
const table_mod = @import("table.zig");
pub const scale = @import("scale.zig");

pub const Options = xy.Options;
pub const Series = xy.Series;
pub const X = xy.X;
pub const Mark = xy.Mark;
pub const Pick = xy.Pick;
pub const line = xy.line;
pub const area = xy.area;
pub const bar = xy.bar;
pub const PieOptions = pie_mod.Options;
pub const Slice = pie_mod.Slice;
pub const pie = pie_mod.pie;
pub const TableOptions = table_mod.Options;
pub const table = table_mod.table;

test {
    _ = scale;
    _ = xy;
    _ = pie_mod;
    _ = table_mod;
    _ = @import("tests.zig");
}
