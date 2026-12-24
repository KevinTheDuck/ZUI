//! The look the app's components take, one for the whole app: a light and a dark one, by what
//! the app shows.

const App = @import("app").App;
const Signal = @import("reactive").Signal;
const Look = @import("Look.zig");

/// What `use` sets.
pub const Installed = struct {
    light: Signal(*const Look) = .init(&Look.light),
    dark: Signal(*const Look) = .init(&Look.dark),
};

/// Makes `to` the look of the kit's components, in light and dark alike; views showing them
/// render again.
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

/// The app's look now, as `use` or `usePair` set it.
pub fn look(cx: *App.RenderCx) *const Look {
    const in = cx.app.global(Installed) catch return &Look.light;
    return switch (cx.app.appearance(cx)) {
        .light => in.light.get(cx),
        .dark => in.dark.get(cx),
    };
}
