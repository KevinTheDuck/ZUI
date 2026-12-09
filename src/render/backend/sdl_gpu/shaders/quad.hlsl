#include "common.hlsl"

struct Quad {
    float4 bounds;
    float4 background;
    float4 border_color;
    float4 border_widths;
    float4 corner_radii;
};

[[vk::binding(0, 0)]] StructuredBuffer<Quad> quads : register(t0, space0);

struct VsOut {
    float4 position : SV_Position;
    nointerpolation float4 bounds : TEXCOORD0;
    nointerpolation float4 background : TEXCOORD1;
    nointerpolation float4 border_color : TEXCOORD2;
    nointerpolation float4 border_widths : TEXCOORD3;
    nointerpolation float4 corner_radii : TEXCOORD4;
};

VsOut vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    Quad q = quads[first_instance + instance_id];
    float4 b = q.bounds * scale;
    float2 origin = b.xy - 1.0;
    float2 size = b.zw + 2.0;
    VsOut o;
    o.position = to_ndc(origin + unit_corners[vertex_id] * size);
    o.bounds = b;
    o.background = premultiply(q.background);
    o.border_color = premultiply(q.border_color);
    o.border_widths = q.border_widths * scale;
    o.corner_radii = q.corner_radii * scale;
    return o;
}

float4 ps_main(VsOut i) : SV_Target0 {
    float2 p = i.position.xy;
    float2 half_size = i.bounds.zw * 0.5;
    float2 rel = p - (i.bounds.xy + half_size);
    float outer = saturate(0.5 - rounded_box_sdf(rel, half_size, pick_radius(rel, i.corner_radii)));

    float4 bw = i.border_widths;
    float inside = 1.0;
    if (any(bw > 0.0)) {
        float2 inner_min = i.bounds.xy + float2(bw.w, bw.x);
        float2 inner_max = i.bounds.xy + i.bounds.zw - float2(bw.y, bw.z);
        float2 inner_half = max((inner_max - inner_min) * 0.5, 0.0);
        float2 inner_rel = p - (inner_min + inner_max) * 0.5;
        float4 inner_r = max(i.corner_radii - float4(max(bw.w, bw.x), max(bw.x, bw.y), max(bw.y, bw.z), max(bw.z, bw.w)), 0.0);
        inside = saturate(0.5 - rounded_box_sdf(inner_rel, inner_half, pick_radius(inner_rel, inner_r)));
    }

    // CSS paints the background under the border (background-clip: border-box).
    float4 border = i.border_color + i.background * (1.0 - i.border_color.a);
    return lerp(border, i.background, inside) * outer;
}
