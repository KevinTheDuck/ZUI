const primitives = @import("primitives.zig");

pub const Scene = @import("Scene.zig");
pub const Changes = @import("Changes.zig");
pub const Transform = @import("Transform.zig").Transform;
pub const Atlas = @import("Atlas.zig");
pub const Path = @import("Path.zig");
pub const stroke = @import("stroke.zig");
pub const svg = @import("svg.zig");
pub const surface = @import("surface.zig");
pub const Surface = surface.Surface;
pub const Pixels = surface.Pixels;
pub const Gpu = surface.Gpu;
pub const Shader = surface.Shader;
pub const Icon = Scene.Icon;
pub const Svg = Scene.Svg;
pub const Bounds = primitives.Bounds;
pub const Rgba = primitives.Rgba;
pub const Edges = primitives.Edges;
pub const Corners = primitives.Corners;
pub const Quad = primitives.Quad;
pub const BorderStyle = primitives.BorderStyle;
pub const Shadow = primitives.Shadow;
pub const MonoSprite = primitives.MonoSprite;
pub const PolySprite = primitives.PolySprite;
pub const Clip = primitives.Clip;
pub const Cover = primitives.Cover;
pub const Stop = primitives.Stop;

test {
    _ = primitives;
    _ = Scene;
    _ = Changes;
    _ = @import("clipping.zig");
    _ = @import("path_sprites.zig");
    _ = @import("svg_sprites.zig");
    _ = @import("batching.zig");
    _ = @import("Transform.zig");
    _ = @import("BoundsGrid.zig");
    _ = Path;
    _ = stroke;
    _ = svg;
    _ = @import("svg_document.zig");
    _ = @import("svg_css.zig");
    _ = @import("raster.zig");
}
