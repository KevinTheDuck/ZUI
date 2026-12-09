#define WITH_CLIPS
#define CLIP_SLOT 1
#define CLIP_REGISTER t1
#include "common.hlsl"

struct MonoSprite {
    float4 bounds;
    float4 color;
    float4 uv;
    uint4 misc; // transform, clip, order, texture
};

[[vk::binding(0, 0)]] StructuredBuffer<MonoSprite> sprites : register(t0, space0);
[[vk::binding(1, 0)]] StructuredBuffer<Transform> transforms : register(t1, space0);
[[vk::binding(0, 2)]] Texture2D<float4> atlas : register(t0, space2);
[[vk::binding(0, 2)]] SamplerState atlas_sampler : register(s0, space2);

struct VsOut {
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
    nointerpolation float4 color : TEXCOORD1;
    nointerpolation float clip : TEXCOORD2;
    nointerpolation float3 frame : TEXCOORD3;
};

VsOut vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    MonoSprite s = sprites[first_instance + instance_id];
    float2 corner = unit_corners[vertex_id];
    VsOut o;
    o.position = to_ndc(apply(transforms[s.misc.x], s.bounds.xy + corner * s.bounds.zw));
    o.uv = s.uv.xy + corner * s.uv.zw;
    o.color = premultiply(s.color);
    o.clip = asfloat(s.misc.y);
    o.frame = float3(scale, origin);
    return o;
}

float4 ps_main(VsOut i) : SV_Target0 {
    float coverage = atlas.Sample(atlas_sampler, i.uv).r;
    return i.color * (coverage * clip_coverage(i.position.xy, asuint(i.clip), i.frame));
}
