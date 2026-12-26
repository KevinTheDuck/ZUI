#include "common.hlsl"

// The solid middle of an opaque quad, on whole device pixels.
struct Cover {
    float4 rect; // left, top, right, bottom
    float4 color;
    uint4 misc; // order
};

[[vk::binding(0, 0)]] StructuredBuffer<Cover> covers : register(t0, space0);

struct VsOut {
    float4 position : SV_Position;
    nointerpolation float4 color : TEXCOORD0;
};

VsOut vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    Cover c = covers[first_instance + instance_id];
    VsOut o;
    o.position = pixel_to_ndc(lerp(c.rect.xy, c.rect.zw, unit_corners[vertex_id]) - round(origin * scale), c.misc.x);
    o.color = c.color;
    return o;
}

float4 ps_main(VsOut i) : SV_Target0 {
    return i.color;
}
