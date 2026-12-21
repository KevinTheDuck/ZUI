//! The look the app's components take, one for the whole app.

const App = @import("app").App;
const Signal = @import("reactive").Signal;
const Look = @import("Look.zig");

/// What `use` sets.
pub const Installed = struct { look: Signal(*const Look) = .init(&Look.dark) };

/// Makes `to` the look of the kit's components; views showing them render again.
pub fn use(app: *App, to: *const Look) void {
    const in = app.global(Installed) catch return;
    in.look.set(app, to);
}

/// The app's look, as `use` set it.
pub fn look(cx: *App.RenderCx) *const Look {
    const in = cx.app.global(Installed) catch return &Look.dark;
    return in.look.get(cx);
}
