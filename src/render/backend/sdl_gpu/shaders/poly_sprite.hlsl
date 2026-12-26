#define WITH_CLIPS
#define CLIP_SLOT 1
#define CLIP_REGISTER t1
#include "common.hlsl"

struct PolySprite {
    float4 bounds;
    float4 corner_radii;
    float4 uv;
    float opacity;
    uint grayscale;
    uint transform;
    uint clip;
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
    nointerpolation float2 extra : TEXCOORD4; // opacity, px
    nointerpolation float3 frame : TEXCOORD5;
    nointerpolation uint3 flags : TEXCOORD6; // grayscale, clip, whether its edges are antialiased
    nointerpolation float4 uv_rect : TEXCOORD7;
};

VsOut vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    PolySprite s = sprites[first_instance + instance_id];
    Transform t = transforms[s.transform];
    float2 corner = unit_corners[vertex_id];
    VsOut o;
    float px = pixel_scale(t);
    // Turned, its edges cross pixels: it reaches one past them and fades out there.
    bool turned = t.m.y != 0.0 || t.m.z != 0.0;
    float2 pad = turned ? 1.0 / (px * max(s.bounds.zw, 1e-6)) : 0.0;
    corner = corner * (1.0 + 2.0 * pad) - pad;
    o.local = s.bounds.xy + corner * s.bounds.zw;
    o.position = to_ndc(apply(t, o.local), s.misc.x);
    o.uv = s.uv.xy + corner * s.uv.zw;
    o.bounds = s.bounds;
    o.corner_radii = s.corner_radii;
    o.extra = float2(s.opacity, px);
    o.flags = uint3(s.grayscale, s.clip, (turned || any(s.corner_radii > 0.0)) ? 1u : 0u);
    o.uv_rect = s.uv;
    o.frame = float3(scale, origin);
    return o;
}

float4 ps_main(VsOut i) : SV_Target0 {
    // No further than its outer texels' middles, or it would fade into the border around it.
    float2 texels;
    atlas.GetDimensions(texels.x, texels.y);
    float2 inset = min(0.5 / texels, i.uv_rect.zw * 0.5);
    float4 color = atlas.Sample(atlas_sampler, clamp(i.uv, i.uv_rect.xy + inset, i.uv_rect.xy + i.uv_rect.zw - inset));
    if (i.flags.x != 0u) color.rgb = dot(color.rgb, float3(0.2126, 0.7152, 0.0722));
    float coverage = i.extra.x * clip_coverage(i.position.xy, i.flags.y, i.frame);
    if (i.flags.z != 0u) coverage *= box_coverage(i.local, i.bounds, i.corner_radii, i.extra.y);
    return color * coverage;
}
