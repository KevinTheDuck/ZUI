const primitives = @import("primitives.zig");

pub const Scene = @import("Scene.zig");
pub const Transform = @import("Transform.zig");
pub const Bounds = primitives.Bounds;
pub const Rgba = primitives.Rgba;
pub const Edges = primitives.Edges;
pub const Corners = primitives.Corners;
pub const Quad = primitives.Quad;
pub const Shadow = primitives.Shadow;
pub const Clip = primitives.Clip;
pub const Stop = primitives.Stop;

test {
    _ = primitives;
    _ = Scene;
    _ = Transform;
    _ = @import("BoundsGrid.zig");
}
