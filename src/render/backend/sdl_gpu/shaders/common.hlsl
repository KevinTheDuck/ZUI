[[vk::binding(0, 1)]] cbuffer Globals : register(b0, space1) {
    float2 viewport;
    float scale;
    uint first_instance;
    // Top-left of the target in logical pixels: nonzero when drawing into a layer.
    float2 origin;
    float2 globals_pad;
};

struct Transform {
    float4 m;
    float4 t;
};

// Fragment-stage clips: inverse matrix, (translation, parent, px), bounds, radii.
struct Clip {
    float4 inverse;
    float4 t_parent_px;
    float4 bounds;
    float4 radii;
};

static const float2 unit_corners[6] = {
    float2(0, 0), float2(1, 0), float2(0, 1),
    float2(0, 1), float2(1, 0), float2(1, 1),
};

float2 apply(Transform t, float2 p) {
    return float2(t.m.x * p.x + t.m.z * p.y, t.m.y * p.x + t.m.w * p.y) + t.t.xy;
}

// Device pixels per local unit.
float pixel_scale(Transform t) {
    return scale * sqrt(abs(t.m.x * t.m.w - t.m.y * t.m.z));
}

float4 to_ndc(float2 logical) {
    float2 px = (logical - origin) * scale;
    return float4(px.x / viewport.x * 2.0 - 1.0, 1.0 - px.y / viewport.y * 2.0, 0.0, 1.0);
}

float4 premultiply(float4 c) {
    return float4(c.rgb * c.a, c.a);
}

// Radii are top-left, top-right, bottom-right, bottom-left; y grows downward.
float pick_radius(float2 p, float4 r) {
    if (p.x < 0.0) return p.y < 0.0 ? r.x : r.w;
    return p.y < 0.0 ? r.y : r.z;
}

float rounded_box_sdf(float2 p, float2 half_size, float r) {
    float2 q = abs(p) - half_size + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// Coverage of a rounded box at p, antialiased over one device pixel.
float box_coverage(float2 p, float4 bounds, float4 radii, float px) {
    float2 half_size = bounds.zw * 0.5;
    float2 rel = p - (bounds.xy + half_size);
    return saturate(0.5 - rounded_box_sdf(rel, half_size, pick_radius(rel, radii)) * px);
}

#ifdef WITH_CLIPS
// Fragment storage buffers come after sampled textures, so sprite shaders move the clips.
#ifndef CLIP_SLOT
#define CLIP_SLOT 0
#define CLIP_REGISTER t0
#endif
[[vk::binding(CLIP_SLOT, 2)]] StructuredBuffer<Clip> clips : register(CLIP_REGISTER, space2);

// `frame` is (scale, origin), passed from the vertex stage.
float clip_coverage(float2 device_pos, uint index, float3 frame) {
    float scale = frame.x;
    float2 p = device_pos / scale + frame.yz;
    float coverage = 1.0;
    [loop] for (uint k = 0; k < 16 && index != 0; k++) {
        Clip c = clips[index];
        float2 local = float2(c.inverse.x * p.x + c.inverse.z * p.y, c.inverse.y * p.x + c.inverse.w * p.y) + c.t_parent_px.xy;
        coverage *= box_coverage(local, c.bounds, c.radii, c.t_parent_px.w * scale);
        index = asuint(c.t_parent_px.z);
    }
    return coverage;
}
#endif
