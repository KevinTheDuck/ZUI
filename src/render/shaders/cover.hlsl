#include "common.hlsl"

// The solid middle of an opaque quad, on whole device pixels.
struct Cover {
    float4 rect; // left, top, right, bottom
    float4 color;
    uint4 misc; // order
};

#ifdef WEBGL
Cover cover_at(uint i) {
    uint at = table_starts[1].w + i * 3u;
    Cover o;
    o.rect = floats(at);
    o.color = floats(at + 1u);
    o.misc = uints(at + 2u);
    return o;
}
#else
[[vk::binding(TABLE(7, 0, 0))]] StructuredBuffer<Cover> covers : register(t0, space0);

Cover cover_at(uint i) { return covers[i]; }
#endif

struct VsOut {
    float4 position : SV_Position;
    nointerpolation float4 color : TEXCOORD0;
};

VsOut vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    // With the top bit set, backward from there.
    uint at = first_instance & 0x7fffffffu;
    Cover c = cover_at(first_instance == at ? at + instance_id : at - instance_id);
    VsOut o;
    o.position = pixel_to_ndc(lerp(c.rect.xy, c.rect.zw, unit_corners[vertex_id]) - round(origin * scale), c.misc.x);
    o.color = c.color;
    return o;
}

float4 ps_main(VsOut i) : SV_Target0 {
    return i.color;
}
