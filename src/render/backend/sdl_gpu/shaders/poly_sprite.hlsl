#define WITH_CLIPS
#define CLIP_SLOT 1
#define CLIP_REGISTER t1
#include "common.hlsl"

struct PolySprite {
    float4 bounds;
    float4 corner_radii;
    float4 uv;
    float4 params; // opacity, grayscale bits, transform bits, clip bits
    uint4 misc; // order, texture, unused
};

[[vk::binding(0, 0)]] StructuredBuffer<PolySprite> sprites : register(t0, space0);
[[vk::binding(1, 0)]] StructuredBuffer<Transform> transforms : register(t1, space0);
[[vk::binding(0, 2)]] Texture2D<float4> atlas : register(t0, space2);
[[vk::binding(0, 2)]] SamplerState atlas_sampler : register(s0, space2);

struct VsOut {
    float4 position : SV_Position;
    float2 local : TEXCOORD0;
    float2 uv : TEXCOORD1;
    nointerpolation float4 bounds : TEXCOORD2;
    nointerpolation float4 corner_radii : TEXCOORD3;
    nointerpolation float4 extra : TEXCOORD4; // opacity, grayscale, clip bits, px
    nointerpolation float3 frame : TEXCOORD5;
};

VsOut vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    PolySprite s = sprites[first_instance + instance_id];
    Transform t = transforms[asuint(s.params.z)];
    float2 corner = unit_corners[vertex_id];
    VsOut o;
    o.local = s.bounds.xy + corner * s.bounds.zw;
    o.position = to_ndc(apply(t, o.local));
    o.uv = s.uv.xy + corner * s.uv.zw;
    o.bounds = s.bounds;
    o.corner_radii = s.corner_radii;
    o.extra = float4(s.params.x, asuint(s.params.y) != 0 ? 1.0 : 0.0, s.params.w, pixel_scale(t));
    o.frame = float3(scale, origin);
    return o;
}

float4 ps_main(VsOut i) : SV_Target0 {
    float4 color = atlas.Sample(atlas_sampler, i.uv);
    if (i.extra.y > 0.5) color.rgb = dot(color.rgb, float3(0.2126, 0.7152, 0.0722));
    float coverage = i.extra.x * clip_coverage(i.position.xy, asuint(i.extra.z), i.frame);
    if (any(i.corner_radii > 0.0)) coverage *= box_coverage(i.local, i.bounds, i.corner_radii, i.extra.w);
    return color * coverage;
}
