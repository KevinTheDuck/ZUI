//! Installs the look used by all components of the app, in light and in dark mode.

const App = @import("app").App;
const Signal = @import("reactive").Signal;
const Look = @import("Look.zig");

/// What `use` sets.
pub const Installed = struct {
    light: Signal(*const Look) = .init(&Look.light),
    dark: Signal(*const Look) = .init(&Look.dark),
};

/// Installs `to` for both light and dark mode. Views that display components render again.
pub fn use(app: *App, to: *const Look) void {
    usePair(app, to, to);
}

/// Makes these the looks of the kit's components in light and in dark: see `App.setScheme`.
pub fn usePair(app: *App, light: *const Look, dark: *const Look) void {
    const in = app.global(Installed) catch return;
    in.light.set(app, light);
    in.dark.set(app, dark);
    app.setColors(light.colors, dark.colors);
}

/// Returns the current look.
pub fn look(cx: *App.RenderCx) *const Look {
    const in = cx.app.global(Installed) catch return &Look.light;
    return switch (cx.app.appearance(cx)) {
        .light => in.light.get(cx),
        .dark => in.dark.get(cx),
    };
}
