pub const core = @import("core");
pub const anim = @import("anim");
pub const scene = @import("scene");
pub const platform = @import("platform");
pub const render = @import("render");
pub const text = @import("text");
pub const bundled_fonts = @import("bundled_fonts");

pub const Color = core.Color;
pub const Easing = anim.Easing;

test {
    _ = core;
    _ = anim;
    _ = scene;
    _ = text;
}
