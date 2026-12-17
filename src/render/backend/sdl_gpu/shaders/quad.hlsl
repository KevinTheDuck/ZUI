#define WITH_CLIPS
#include "common.hlsl"

struct Quad {
    float4 bounds;
    float4 background;
    float4 border_color_top;
    float4 border_color_right;
    float4 border_color_bottom;
    float4 border_color_left;
    float4 border_widths;
    float4 corner_radii;
    float4 paint_geometry;
    uint4 paint; // kind | repeating flag, first stop, stop count, transform
    uint4 misc; // clip, opacity bits, order, border styles (2 bits a side: top, right, bottom, left)
    float4 tile; // offset, size; zero size for the padding box
};

struct Stop {
    float4 color;
    float4 offset;
};

[[vk::binding(0, 0)]] StructuredBuffer<Quad> quads : register(t0, space0);
[[vk::binding(1, 0)]] StructuredBuffer<Transform> transforms : register(t1, space0);
[[vk::binding(1, 2)]] StructuredBuffer<Stop> stops : register(t1, space2);

struct VsOut {
    float4 position : SV_Position;
    float2 local : TEXCOORD0;
    nointerpolation float4 bounds : TEXCOORD1;
    nointerpolation float4 background : TEXCOORD2;
    nointerpolation float4 border_color_top : TEXCOORD3;
    nointerpolation float4 border_widths : TEXCOORD4;
    nointerpolation float4 corner_radii : TEXCOORD5;
    nointerpolation float4 paint_geometry : TEXCOORD6;
    nointerpolation uint4 paint : TEXCOORD7;
    nointerpolation float4 extra : TEXCOORD8; // px, opacity, clip bits, border style bits
    nointerpolation float4 tile : TEXCOORD10;
    nointerpolation float3 frame : TEXCOORD9;
    nointerpolation float4 border_color_right : TEXCOORD11;
    nointerpolation float4 border_color_bottom : TEXCOORD12;
    nointerpolation float4 border_color_left : TEXCOORD13;
};

VsOut vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    Quad q = quads[first_instance + instance_id];
    Transform t = transforms[q.paint.w];
    float px = pixel_scale(t);
    float pad = 1.0 / px;
    float2 local = q.bounds.xy - pad + unit_corners[vertex_id] * (q.bounds.zw + 2.0 * pad);
    VsOut o;
    o.position = to_ndc(apply(t, local));
    o.local = local;
    o.bounds = q.bounds;
    o.background = premultiply(q.background);
    o.border_color_top = premultiply(q.border_color_top);
    o.border_color_right = premultiply(q.border_color_right);
    o.border_color_bottom = premultiply(q.border_color_bottom);
    o.border_color_left = premultiply(q.border_color_left);
    o.border_widths = q.border_widths;
    o.corner_radii = q.corner_radii;
    o.paint_geometry = q.paint_geometry;
    o.paint = q.paint;
    o.extra = float4(px, asfloat(q.misc.y), asfloat(q.misc.x), asfloat(q.misc.w));
    o.tile = q.tile;
    o.frame = float3(scale, origin);
    return o;
}

// CSS interpolates gradient stops in premultiplied sRGB.
float4 gradient(float2 p, float4 geometry, uint kind, uint first, uint count) {
    float t;
    if ((kind & 0xff) == 1) {
        float2 d = geometry.zw - geometry.xy;
        t = dot(p - geometry.xy, d) / max(dot(d, d), 1e-6);
    } else {
        t = length((p - geometry.xy) / max(geometry.zw, 1e-6));
    }
    if ((kind & 0x100) != 0) {
        float a = stops[first].offset.x;
        float span = stops[first + count - 1].offset.x - a;
        if (span > 0.0) t = a + frac((t - a) / span) * span;
    }
    float4 prev = premultiply(stops[first].color);
    float prev_offset = stops[first].offset.x;
    if (t <= prev_offset) return prev;
    for (uint k = 1; k < count; k++) {
        Stop s = stops[first + k];
        float4 color = premultiply(s.color);
        float offset = max(s.offset.x, prev_offset);
        if (t <= offset) {
            float f = offset > prev_offset ? (t - prev_offset) / (offset - prev_offset) : 1.0;
            return lerp(prev, color, f);
        }
        prev = color;
        prev_offset = offset;
    }
    return prev;
}

// How much of a dashed, dotted or double border side covers a point: `t` along a side `len`
// long, `depth` of the way across a border `w` wide. Dashes are three widths long and dots
// one, their gaps as long, spaced so a side starts and ends on one; double is two lines a
// third of the width each.
float border_pattern(uint style, float t, float len, float depth, float w, float px) {
    if (style == 3u) {
        float d = depth * w;
        float third = w / 3.0;
        return saturate((third - d) * px + 0.5) + saturate((d - 2.0 * third) * px + 0.5);
    }
    float dash = style == 1u ? 3.0 * w : w;
    float gap = dash;
    float n = max(1.0, round((len + gap) / (dash + gap)));
    // Period and dash scaled so n dashes span the side, end to end.
    float f = dash / (dash + gap);
    float period = n > 1.0 ? len / (n - 1.0 + f) : len;
    float on = period * f;
    if (n <= 1.0) on = len;
    if (style == 1u) {
        float phase = t - floor(t / period) * period;
        return saturate((on - phase) * px + 0.5) * saturate(phase * px + 0.5);
    }
    float k = clamp(round((t - on * 0.5) / period), 0.0, n - 1.0);
    float along = t - (k * period + on * 0.5);
    float across = depth * w - w * 0.5;
    return saturate((w * 0.5 - length(float2(along, across))) * px + 0.5);
}

float4 ps_main(VsOut i) : SV_Target0 {
    float px = i.extra.x;
    float outer = box_coverage(i.local, i.bounds, i.corner_radii, px);

    float4 bw = i.border_widths;
    float4 inner_bounds = float4(i.bounds.xy + float2(bw.w, bw.x), max(i.bounds.zw - float2(bw.y + bw.w, bw.x + bw.z), 0.0));

    float4 fill = i.background;
    if (i.paint.x != 0) {
        // CSS positions the image in the padding box and repeats it under the border.
        float2 p = i.local - inner_bounds.xy - i.tile.xy;
        float2 tile = max(i.tile.z > 0.0 ? i.tile.zw : inner_bounds.zw, 1e-3);
        p -= floor(p / tile) * tile;
        float4 g = gradient(p, i.paint_geometry, i.paint.x, i.paint.y, i.paint.z);
        fill = g + fill * (1.0 - g.a);
    }

    float4 color = fill;
    if (any(bw > 0.0)) {
        float4 inner_r = max(i.corner_radii - float4(max(bw.w, bw.x), max(bw.x, bw.y), max(bw.y, bw.z), max(bw.z, bw.w)), 0.0);
        float inside = box_coverage(i.local, inner_bounds, inner_r, px);
        // Select edge color by normalized distance from each border side along corner miters.
        float r_top = bw.x > 0.0 ? (i.local.y - i.bounds.y) / bw.x : 1e9;
        float r_right = bw.y > 0.0 ? (i.bounds.x + i.bounds.z - i.local.x) / bw.y : 1e9;
        float r_bottom = bw.z > 0.0 ? (i.bounds.y + i.bounds.w - i.local.y) / bw.z : 1e9;
        float r_left = bw.w > 0.0 ? (i.local.x - i.bounds.x) / bw.w : 1e9;
        float best = r_top;
        float4 bc = i.border_color_top;
        uint side = 0u;
        if (r_right < best) { best = r_right; bc = i.border_color_right; side = 1u; }
        if (r_bottom < best) { best = r_bottom; bc = i.border_color_bottom; side = 2u; }
        if (r_left < best) { best = r_left; bc = i.border_color_left; side = 3u; }
        uint style = (asuint(i.extra.w) >> (side * 2u)) & 3u;
        if (style != 0u) {
            float w = side == 0u ? bw.x : side == 1u ? bw.y : side == 2u ? bw.z : bw.w;
            bool across = side == 0u || side == 2u;
            float t = across ? i.local.x - i.bounds.x : i.local.y - i.bounds.y;
            float len = across ? i.bounds.z : i.bounds.w;
            bc *= border_pattern(style, t, len, best, w, px);
        }
        // CSS paints the background under the border (background-clip: border-box).
        float4 border = bc + fill * (1.0 - bc.a);
        color = lerp(border, fill, inside);
    }

    return color * (outer * i.extra.y * clip_coverage(i.position.xy, asuint(i.extra.z), i.frame));
}
