#include "common.hlsl"

struct Shadow {
    float4 bounds;
    float4 corner_radii;
    float4 color;
    float4 params;
};

[[vk::binding(0, 0)]] StructuredBuffer<Shadow> shadows : register(t0, space0);

struct VsOut {
    float4 position : SV_Position;
    nointerpolation float4 bounds : TEXCOORD0;
    nointerpolation float4 corner_radii : TEXCOORD1;
    nointerpolation float4 color : TEXCOORD2;
    nointerpolation float sigma : TEXCOORD3;
};

VsOut vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    Shadow s = shadows[first_instance + instance_id];
    float4 b = s.bounds * scale;
    // CSS blur radius is twice the Gaussian's standard deviation.
    float sigma = max(s.params.x * scale * 0.5, 0.0001);
    float margin = 3.0 * sigma + 1.0;
    VsOut o;
    o.position = to_ndc(b.xy - margin + unit_corners[vertex_id] * (b.zw + 2.0 * margin));
    o.bounds = b;
    o.corner_radii = s.corner_radii * scale;
    o.color = premultiply(s.color);
    o.sigma = sigma;
    return o;
}

static const float PI = 3.14159265;

float gaussian(float x, float sigma) {
    return exp(-(x * x) / (2.0 * sigma * sigma)) / (sqrt(2.0 * PI) * sigma);
}

float2 erf2(float2 x) {
    float2 s = sign(x);
    float2 a = abs(x);
    float2 r = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
    r *= r;
    return s - s / (r * r);
}

float blur_along_x(float x, float y, float sigma, float corner, float2 half_size) {
    float delta = min(half_size.y - corner - abs(y), 0.0);
    float curved = half_size.x - corner + sqrt(max(0.0, corner * corner - delta * delta));
    float2 integral = 0.5 + 0.5 * erf2((x + float2(-curved, curved)) * (sqrt(0.5) / sigma));
    return integral.y - integral.x;
}

// Evan Wallace's closed-form blur of a rounded box: exact along x, four samples along y.
float4 ps_main(VsOut i) : SV_Target0 {
    float2 half_size = i.bounds.zw * 0.5;
    float2 point_rel = i.position.xy - (i.bounds.xy + half_size);
    float corner = min(pick_radius(point_rel, i.corner_radii), min(half_size.x, half_size.y));
    float low = point_rel.y - half_size.y;
    float high = point_rel.y + half_size.y;
    float start = clamp(-3.0 * i.sigma, low, high);
    float end = clamp(3.0 * i.sigma, low, high);
    float step = (end - start) / 4.0;
    float y = start + step * 0.5;
    float alpha = 0.0;
    for (int k = 0; k < 4; k++) {
        alpha += blur_along_x(point_rel.x, point_rel.y - y, i.sigma, corner, half_size) * gaussian(y, i.sigma) * step;
        y += step;
    }
    return i.color * alpha;
}
