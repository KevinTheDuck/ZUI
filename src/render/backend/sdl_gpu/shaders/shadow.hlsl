#define WITH_CLIPS
#include "common.hlsl"

struct Shadow {
    float4 bounds;
    float4 corner_radii;
    float4 box;
    float4 box_radii;
    float4 color;
    float blur;
    uint inset;
    uint transform;
    uint clip;
    uint4 misc;
};

[[vk::binding(0, 0)]] StructuredBuffer<Shadow> shadows : register(t0, space0);
[[vk::binding(1, 0)]] StructuredBuffer<Transform> transforms : register(t1, space0);

struct VsOut {
    float4 position : SV_Position;
    float2 local : TEXCOORD0;
    nointerpolation float4 bounds : TEXCOORD1;
    nointerpolation float4 corner_radii : TEXCOORD2;
    nointerpolation float4 box : TEXCOORD3;
    nointerpolation float4 box_radii : TEXCOORD4;
    nointerpolation float4 color : TEXCOORD5;
    nointerpolation float2 extra : TEXCOORD6; // sigma, px
    nointerpolation float3 frame : TEXCOORD7;
    nointerpolation uint2 flags : TEXCOORD8; // inset, clip
};

VsOut vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    Shadow s = shadows[first_instance + instance_id];
    Transform t = transforms[s.transform];
    float px = pixel_scale(t);
    // CSS blur radius is twice the Gaussian's standard deviation.
    float sigma = s.blur * 0.5;
    bool inset = s.inset != 0u;
    float4 area = inset ? s.box : s.bounds;
    float margin = (inset ? 0.0 : 3.0 * sigma) + 1.0 / px;
    float2 local = area.xy - margin + unit_corners[vertex_id] * (area.zw + 2.0 * margin);
    VsOut o;
    o.position = to_ndc(apply(t, local));
    o.local = local;
    o.bounds = s.bounds;
    o.corner_radii = s.corner_radii;
    o.box = s.box;
    o.box_radii = s.box_radii;
    o.color = premultiply(s.color);
    o.extra = float2(sigma, px);
    o.flags = uint2(s.inset, s.clip);
    o.frame = float3(scale, origin);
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

// `y` picks the corners at the two ends of its row, left and right.
float blur_along_x(float x, float y, float sigma, float4 radii, float2 half_size) {
    float2 corner = min(y < 0.0 ? radii.xy : radii.wz, min(half_size.x, half_size.y));
    float2 delta = min(half_size.y - corner - abs(y), 0.0);
    float2 curved = half_size.x - corner + sqrt(max(0.0, corner * corner - delta * delta));
    float2 integral = 0.5 + 0.5 * erf2((x + float2(-curved.y, curved.x)) * (sqrt(0.5) / sigma));
    return integral.y - integral.x;
}

// Evan Wallace's closed-form blur of a rounded box: exact along x, four samples along y.
float blurred_box(float2 p, float4 bounds, float4 radii, float sigma, float px) {
    if (sigma * px < 0.25) return box_coverage(p, bounds, radii, px);
    float2 half_size = bounds.zw * 0.5;
    float2 rel = p - (bounds.xy + half_size);
    float low = rel.y - half_size.y;
    float high = rel.y + half_size.y;
    float start = clamp(-3.0 * sigma, low, high);
    float end = clamp(3.0 * sigma, low, high);
    float step = (end - start) / 4.0;
    float y = start + step * 0.5;
    float alpha = 0.0;
    for (int k = 0; k < 4; k++) {
        alpha += blur_along_x(rel.x, rel.y - y, sigma, radii, half_size) * gaussian(y, sigma) * step;
        y += step;
    }
    return alpha;
}

float4 ps_main(VsOut i) : SV_Target0 {
    float sigma = i.extra.x;
    float px = i.extra.y;
    float shape = blurred_box(i.local, i.bounds, i.corner_radii, sigma, px);
    float box = box_coverage(i.local, i.box, i.box_radii, px);
    float alpha = i.flags.x != 0u ? (1.0 - shape) * box : shape * (1.0 - box);
    return i.color * (alpha * clip_coverage(i.position.xy, i.flags.y, i.frame));
}
