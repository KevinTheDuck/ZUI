pub const core = @import("core");
pub const anim = @import("anim");

pub const Color = core.Color;
pub const Easing = anim.Easing;

test {
    _ = core;
    _ = anim;
}
