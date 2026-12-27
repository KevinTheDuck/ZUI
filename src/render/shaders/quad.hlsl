#define WITH_TRANSFORMS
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
    uint clip;
    float opacity;
    uint order;
    uint border_styles; // 2 bits a side: top, right, bottom, left
    float4 tile; // offset, size; zero size for the padding box
    float4 hole; // left, top, right, bottom of what is not drawn; empty for none
};

struct Stop {
    float4 color;
    float4 offset;
};

#ifdef WEBGL
Quad quad_at(uint i) {
    uint at = table_starts[0].y + i * 13u;
    Quad o;
    o.bounds = floats(at);
    o.background = floats(at + 1u);
    o.border_color_top = floats(at + 2u);
    o.border_color_right = floats(at + 3u);
    o.border_color_bottom = floats(at + 4u);
    o.border_color_left = floats(at + 5u);
    o.border_widths = floats(at + 6u);
    o.corner_radii = floats(at + 7u);
    o.paint_geometry = floats(at + 8u);
    o.paint = uints(at + 9u);
    uint4 u = uints(at + 10u);
    o.clip = u.x;
    o.opacity = asfloat(u.y);
    o.order = u.z;
    o.border_styles = u.w;
    o.tile = floats(at + 11u);
    o.hole = floats(at + 12u);
    return o;
}
#else
[[vk::binding(TABLE(1, 0, 0))]] StructuredBuffer<Quad> quads : register(t0, space0);

Quad quad_at(uint i) { return quads[i]; }
#endif
#ifdef WEBGL
Stop stop_at(uint i) {
    uint at = table_starts[1].z + i * 2u;
    Stop o;
    o.color = floats(at);
    o.offset = floats(at + 1u);
    return o;
}
#else
[[vk::binding(TABLE(6, 1, 2))]] StructuredBuffer<Stop> stops : register(t1, space2);

Stop stop_at(uint i) { return stops[i]; }
#endif

struct VsOut {
    float4 position : SV_Position;
    float2 local : TEXCOORD0;
    nointerpolation float4 bounds : TEXCOORD1;
    nointerpolation float4 background : TEXCOORD2;
    nointerpolation float4 border_color_top : TEXCOORD3;
    nointerpolation float4 border_widths : TEXCOORD4;
    nointerpolation float4 corner_radii : TEXCOORD5;
    nointerpolation float4 paint_geometry : TEXCOORD6;
    nointerpolation uint4 paint : TEXCOORD7; // kind | repeating flag | border styles << 16, first stop, stop count, clip
    nointerpolation float2 extra : TEXCOORD8; // px, opacity
    nointerpolation float4 tile : TEXCOORD10;
    nointerpolation float3 frame : TEXCOORD9;
    nointerpolation float4 border_color_right : TEXCOORD11;
    nointerpolation float4 border_color_bottom : TEXCOORD12;
    nointerpolation float4 border_color_left : TEXCOORD13;
};

VsOut vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    Quad q = quad_at(first_instance + instance_id);
    Transform t = transform_at(q.paint.w);
    float px = pixel_scale(t);
    float4 edges = float4(q.bounds.xy, q.bounds.xy + q.bounds.zw);
    // Edges the hole is up to are whole pixels, with nothing past them to smooth.
    float4 pad = step(1.0 / 256.0, abs(q.hole - edges) * px) / px;
    float2 local = ring_corner(vertex_id, edges + pad * float4(-1.0, -1.0, 1.0, 1.0), q.hole);
    VsOut o;
    o.position = to_ndc(apply(t, local), q.order);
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
    o.paint = uint4(q.paint.x | q.border_styles << 16, q.paint.yz, q.clip);
    o.extra = float2(px, q.opacity);
    o.tile = q.tile;
    o.frame = frame_of();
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
        float a = stop_at(first).offset.x;
        float span = stop_at(first + count - 1).offset.x - a;
        if (span > 0.0) t = a + frac((t - a) / span) * span;
    }
    float4 prev = premultiply(stop_at(first).color);
    float prev_offset = stop_at(first).offset.x;
    if (t <= prev_offset) return prev;
    for (uint k = 1; k < count; k++) {
        Stop s = stop_at(first + k);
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

// The distance from one dash of length `dash` to the next that spaces a line `len` long evenly
// with gaps nearest `gap`, as Chromium picks it. An open line starts and ends on a dash.
float dash_period(float len, float dash, float gap, bool closed) {
    float n = floor((closed ? len : len + gap) / (dash + gap));
    float gaps = closed ? n : n - 1.0;
    float fewer = gaps > 0.0 ? (len - n * dash) / gaps : 1e9;
    float more = gaps + 1.0 > 0.0 ? (len - (n + 1.0) * dash) / (gaps + 1.0) : -1.0;
    return dash + (more <= 0.0 || abs(fewer - gap) < abs(more - gap) ? fewer : more);
}

// How much of a dashed or dotted line `w` wide and `len` long covers the point `along` it from
// its start and `across` from its middle.
float dash_coverage(bool dashed, float along, float across, float len, float w, bool closed, float px) {
    bool thick = w * px >= 3.0;
    float dash = !dashed ? w : thick ? 2.0 * w : 3.0 * w;
    float period = dash_period(len, dash, !dashed || thick ? w : 2.0 * w, closed);
    // The outline's first dot is centered on its start; its first dash begins there.
    float middle = closed && !dashed ? 0.0 : dash * 0.5;
    float t = along - middle;
    t -= round(t / period) * period;
    float d = dashed ? abs(t) - dash * 0.5 : length(float2(t, across)) - w * 0.5;
    return saturate(0.5 - d * px);
}

// Where p is along the outline of a rounded box, clockwise from the end of its top left corner,
// how far across it, and the outline's length. `side` is the nearest one, from the top.
float3 along_outline(float2 p, float4 box, float4 r, uint side) {
    static const float quarter = 1.5707963;
    float2 q = p - box.xy;
    float w = box.z;
    float h = box.w;
    float top = w - r.x - r.y;
    float right = h - r.y - r.z;
    float bottom = w - r.z - r.w;
    float left = h - r.w - r.x;
    float s2 = top + quarter * r.y;
    float s3 = s2 + right + quarter * r.z;
    float s4 = s3 + bottom + quarter * r.w;
    float len = s4 + left + quarter * r.x;
    float2 c;
    if (q.x < r.x && q.y < r.x) {
        c = r.x - q;
        return float3(s4 + left + r.x * atan2(c.y, c.x), length(c) - r.x, len);
    }
    if (q.x > w - r.y && q.y < r.y) {
        c = float2(q.x - (w - r.y), r.y - q.y);
        return float3(top + r.y * atan2(c.x, c.y), length(c) - r.y, len);
    }
    if (q.x > w - r.z && q.y > h - r.z) {
        c = float2(q.x - (w - r.z), q.y - (h - r.z));
        return float3(s2 + right + r.z * atan2(c.y, c.x), length(c) - r.z, len);
    }
    if (q.x < r.w && q.y > h - r.w) {
        c = float2(r.w - q.x, q.y - (h - r.w));
        return float3(s3 + bottom + r.w * atan2(c.x, c.y), length(c) - r.w, len);
    }
    if (side == 0u) return float3(q.x - r.x, -q.y, len);
    if (side == 1u) return float3(s2 + q.y - r.y, q.x - w, len);
    if (side == 2u) return float3(s3 + w - r.z - q.x, q.y - h, len);
    return float3(s4 + h - r.w - q.y, -q.x, len);
}

// `r` for the box `bw` inside the one it rounds.
float4 inset_radii(float4 r, float4 bw) {
    return max(r - float4(max(bw.w, bw.x), max(bw.x, bw.y), max(bw.y, bw.z), max(bw.z, bw.w)), 0.0);
}

float4 inset_box(float4 b, float4 bw) {
    return float4(b.xy + float2(bw.w, bw.x), max(b.zw - float2(bw.y + bw.w, bw.x + bw.z), 0.0));
}

// How much of a dashed (1), dotted (2) or double (3) border side covers p.
float border_pattern(uint style, uint side, float2 p, float4 bounds, float4 radii, float4 bw, float px) {
    // Two lines a third of the width each.
    if (style == 3u) {
        float4 third = bw / 3.0;
        float outer = box_coverage(p, inset_box(bounds, third), inset_radii(radii, third), px);
        return saturate(1.0 - outer + box_coverage(p, inset_box(bounds, 2.0 * third), inset_radii(radii, 2.0 * third), px));
    }
    float w = side == 0u ? bw.x : side == 1u ? bw.y : side == 2u ? bw.z : bw.w;
    // Around rounded corners the dashes follow the middle of the whole border.
    if (any(radii > 0.0)) {
        float3 at = along_outline(p, inset_box(bounds, bw * 0.5), inset_radii(radii, bw * 0.5), side);
        return dash_coverage(style == 1u, at.x, at.y, at.z, w, true, px);
    }
    float2 q = p - bounds.xy;
    bool across = side == 0u || side == 2u;
    float depth = side == 0u ? q.y : side == 1u ? bounds.z - q.x : side == 2u ? bounds.w - q.y : q.x;
    return dash_coverage(style == 1u, across ? q.x : q.y, depth - w * 0.5, across ? bounds.z : bounds.w, w, false, px);
}

float4 ps_main(VsOut i) : SV_Target0 {
    float px = i.extra.x;
    float outer = box_coverage(i.local, i.bounds, i.corner_radii, px);

    float4 bw = i.border_widths;
    float4 inner_bounds = inset_box(i.bounds, bw);

    float4 fill = i.background;
    if ((i.paint.x & 0xffffu) != 0u) {
        // CSS positions the image in the padding box and repeats it under the border.
        float2 p = i.local - inner_bounds.xy - i.tile.xy;
        float2 tile = max(i.tile.z > 0.0 ? i.tile.zw : inner_bounds.zw, 1e-3);
        p -= floor(p / tile) * tile;
        float4 g = gradient(p, i.paint_geometry, i.paint.x, i.paint.y, i.paint.z);
        fill = g + fill * (1.0 - g.a);
    }

    float4 color = fill;
    if (any(bw > 0.0)) {
        float inside = box_coverage(i.local, inner_bounds, inset_radii(i.corner_radii, bw), px);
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
        if (r_left < best) { bc = i.border_color_left; side = 3u; }
        uint style = (i.paint.x >> (16u + side * 2u)) & 3u;
        if (style != 0u) bc *= border_pattern(style, side, i.local, i.bounds, i.corner_radii, bw, px);
        // CSS paints the background under the border (background-clip: border-box).
        float4 border = bc + fill * (1.0 - bc.a);
        color = lerp(border, fill, inside);
    }

    return color * (outer * i.extra.y * clip_coverage(i.position.xy, i.paint.w, i.frame));
}
