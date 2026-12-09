[[vk::binding(0, 1)]] cbuffer Globals : register(b0, space1) {
    float2 viewport;
    float scale;
    uint first_instance;
};

static const float2 unit_corners[6] = {
    float2(0, 0), float2(1, 0), float2(0, 1),
    float2(0, 1), float2(1, 0), float2(1, 1),
};

float4 to_ndc(float2 px) {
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
