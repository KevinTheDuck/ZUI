//! Compiles every declaration of a generated styles file, and composes its default theme.

const std = @import("std");
const zui = @import("zui");
const styles = @import("styles");

test "generated styles compile and compose" {
    @setEvalBranchQuota(100_000);
    inline for (.{ styles.tok, styles.variants, styles.cls, styles.attr }) |ns| {
        inline for (@typeInfo(ns).@"struct".decl_names) |d| _ = &@field(ns, d);
    }
    const c = styles.compose(.{});
    const theme = c.theme();
    try std.testing.expect(theme.colors.len == c.colors.len);
    // Every class is a style the cascade takes.
    inline for (@typeInfo(styles.cls).@"struct".decl_names) |d| {
        const s: *const zui.Style = &@field(styles.cls, d);
        _ = zui.Style.cascade(&.{s}, null, .{ .hover = true, .active = true, .focus_visible = true, .disabled = true }, .{ 1280, 800 });
    }
}
