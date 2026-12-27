#define WITH_TRANSFORMS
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

#ifdef WEBGL
MonoSprite sprite_at(uint i) {
    uint at = table_starts[0].z + i * 4u;
    MonoSprite o;
    o.bounds = floats(at);
    o.color = floats(at + 1u);
    o.uv = floats(at + 2u);
    o.misc = uints(at + 3u);
    return o;
}
#else
[[vk::binding(TABLE(2, 0, 0))]] StructuredBuffer<MonoSprite> sprites : register(t0, space0);

MonoSprite sprite_at(uint i) { return sprites[i]; }
#endif
[[vk::binding(0, 2)]] Texture2D<float4> atlas : register(t0, space2);
[[vk::binding(SAMPLER, 2)]] SamplerState atlas_sampler : register(s0, space2);

struct VsOut {
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
    nointerpolation float4 color : TEXCOORD1;
    nointerpolation uint clip : TEXCOORD2;
    nointerpolation float3 frame : TEXCOORD3;
};

VsOut vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    MonoSprite s = sprite_at(first_instance + instance_id);
    float2 corner = unit_corners[vertex_id];
    VsOut o;
    o.position = to_ndc(apply(transform_at(s.misc.x), s.bounds.xy + corner * s.bounds.zw), s.misc.z);
    o.uv = s.uv.xy + corner * s.uv.zw;
    o.color = premultiply(s.color);
    o.clip = s.misc.y;
    o.frame = frame_of();
    return o;
}

float4 ps_main(VsOut i) : SV_Target0 {
    float coverage = atlas.Sample(atlas_sampler, i.uv).r;
    return i.color * (coverage * clip_coverage(i.position.xy, i.clip, i.frame));
}
