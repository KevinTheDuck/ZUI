#define WITH_TRANSFORMS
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
    uint order;
    float reach;
    uint2 pad;
};

#ifdef WEBGL
Shadow shadow_at(uint i) {
    uint at = table_starts[0].x + i * 7u;
    Shadow o;
    o.bounds = floats(at);
    o.corner_radii = floats(at + 1u);
    o.box = floats(at + 2u);
    o.box_radii = floats(at + 3u);
    o.color = floats(at + 4u);
    uint4 u = uints(at + 5u);
    o.blur = asfloat(u.x);
    o.inset = u.y;
    o.transform = u.z;
    o.clip = u.w;
    uint4 v = uints(at + 6u);
    o.order = v.x;
    o.reach = asfloat(v.y);
    return o;
}
#else
[[vk::binding(TABLE(0, 0, 0))]] StructuredBuffer<Shadow> shadows : register(t0, space0);

Shadow shadow_at(uint i) { return shadows[i]; }
#endif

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
    nointerpolation uint3 flags : TEXCOORD8; // inset, clip, soft
    nointerpolation float4 notch_peak : TEXCOORD9;
    nointerpolation float4 notch_fall : TEXCOORD10;
};

static const float PI = 3.14159265;

// What rounding a corner of radius 1 cuts off a square one: its area, how far its middle is from
// both edges, its variance along each and their covariance.
static const float notch_area = 0.2146018;
static const float notch_middle = 0.2233660;
static const float notch_variance = 0.0351570;
static const float notch_skew = -0.0206830;

VsOut vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    Shadow s = shadow_at(first_instance + instance_id);
    Transform t = transform_at(s.transform);
    float px = pixel_scale(t);
    // CSS blur radius is twice the Gaussian's standard deviation.
    float sigma = s.blur * 0.5;
    bool inset = s.inset != 0u;
    float4 area = inset ? s.box : s.bounds;
    float margin = (inset ? 0.0 : s.reach) + 1.0 / px;
    float4 radii = min(s.corner_radii, min(s.bounds.z, s.bounds.w) * 0.5);
    float4 spread = max(sigma * sigma + notch_variance * radii * radii, 1e-6);
    // An outer shadow has nothing in the middle of its box: see `ps_main`.
    float4 cut = s.box.xyxy + float4(0.0, 0.0, s.box.zw);
    float4 r = s.box_radii;
    float4 inside = 0.2928933 * float4(max(r.x, r.w), max(r.x, r.y), max(r.y, r.z), max(r.z, r.w)) + 1.0 / px;
    // Turned, the rectangles around it could show a seam.
    float4 hole = inset || t.m.y != 0.0 || t.m.z != 0.0 ? 0.0 : cut + inside * float4(1.0, 1.0, -1.0, -1.0);
    float2 local = ring_corner(vertex_id, area.xyxy + float4(0.0, 0.0, area.zw) + margin * float4(-1.0, -1.0, 1.0, 1.0), hole);
    VsOut o;
    o.position = to_ndc(apply(t, local), s.order);
    o.local = local;
    o.bounds = s.bounds;
    o.corner_radii = radii;
    o.box = s.box;
    o.box_radii = s.box_radii;
    o.color = premultiply(s.color);
    o.extra = float2(sigma, px);
    // 2 when the far sides of the box are too far to matter anywhere in a quarter of it.
    float reach = 3.25 * sigma + 0.5 * max(max(radii.x, radii.y), max(radii.z, radii.w));
    bool soft = all(radii <= 3.5 * sigma);
    o.flags = uint3(s.inset, s.clip, !soft ? 0u : min(s.bounds.z, s.bounds.w) * 0.5 < reach ? 1u : 2u);
    o.notch_peak = notch_area * radii * radii / (2.0 * PI * spread);
    o.notch_fall = 0.5 / spread;
    o.frame = frame_of();
    return o;
}

float gaussian(float x, float sigma) {
    return exp(-(x * x) / (2.0 * sigma * sigma)) / (sqrt(2.0 * PI) * sigma);
}

float4 erf4(float4 x) {
    float4 s = sign(x);
    float4 a = abs(x);
    float4 r = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
    r *= r;
    return s - s / (r * r);
}

// `y` picks the corners at the two ends of its row, left and right.
float blur_along_x(float x, float y, float sigma, float4 radii, float2 half_size) {
    float2 corner = y < 0.0 ? radii.xy : radii.wz;
    float2 delta = min(half_size.y - corner - abs(y), 0.0);
    float2 curved = half_size.x - corner + sqrt(max(0.0, corner * corner - delta * delta));
    float2 integral = 0.5 + 0.5 * erf4((x + float2(-curved.y, curved.x)).xyxy * (sqrt(0.5) / sigma)).xy;
    return integral.y - integral.x;
}

// A rounded box blurred by more than about its radii: the square one's blur, which is exact, less
// that of what each corner cuts off, taken as a Gaussian of the same area, middle and spread.
float soft_box(float2 rel, float2 half_size, VsOut i) {
    float4 edges = float4(rel + half_size, half_size - rel); // from the left, top, right, bottom
    float4 past = erf4(edges * (sqrt(0.5) / i.extra.x));
    float square = 0.25 * (past.x + past.z) * (past.y + past.w);
    float4 dx = edges.xzzx - notch_middle * i.corner_radii;
    float4 dy = edges.yyww - notch_middle * i.corner_radii;
    float4 skew = notch_skew * 4.0 * i.corner_radii * i.corner_radii * i.notch_fall * i.notch_fall;
    float4 notches = i.notch_peak * exp(-(dx * dx + dy * dy) * i.notch_fall) * (1.0 + skew * dx * dy);
    return saturate(square - dot(notches, 1.0));
}

// `soft_box` from the nearest corner and its two sides.
float soft_corner(float2 rel, float2 half_size, VsOut i) {
    float2 edges = half_size - abs(rel);
    float2 a = edges * (sqrt(0.5) / i.extra.x);
    float2 b = abs(a);
    float2 t = 1.0 + (0.278393 + (0.230389 + 0.078108 * (b * b)) * b) * b;
    t *= t;
    float2 past = 0.5 + 0.5 * (sign(a) - sign(a) / (t * t));
    float r = pick_radius(rel, i.corner_radii);
    float fall = pick_radius(rel, i.notch_fall);
    float2 d = edges - notch_middle * r;
    float skew = notch_skew * 4.0 * r * r * fall * fall;
    float notch = pick_radius(rel, i.notch_peak) * exp(-dot(d, d) * fall) * (1.0 + skew * d.x * d.y);
    return saturate(past.x * past.y - notch);
}

float blurred_box(VsOut i) {
    float sigma = i.extra.x;
    float4 radii = i.corner_radii;
    if (sigma * i.extra.y < 0.25) return box_coverage(i.local, i.bounds, radii, i.extra.y);
    float2 half_size = i.bounds.zw * 0.5;
    float2 rel = i.local - (i.bounds.xy + half_size);
    if (i.flags.z == 2u) return soft_corner(rel, half_size, i);
    if (i.flags.z == 1u) return soft_box(rel, half_size, i);
    // Evan Wallace's closed-form blur: exact along x, four samples along y.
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
    bool inset = i.flags.x != 0u;
    float box = 0.0;
    float2 past = max(i.box.xy - i.local, i.local - i.box.xy - i.box.zw);
    // Most of an outer shadow is clear of its box.
    [branch] if (max(past.x, past.y) * i.extra.y < 1.0) box = box_coverage(i.local, i.box, i.box_radii, i.extra.y);
    // An outer shadow is not drawn under its box, nor an inner one outside.
    if (box == (inset ? 0.0 : 1.0)) return 0.0;
    float shape = blurred_box(i);
    float alpha = inset ? (1.0 - shape) * box : shape * (1.0 - box);
    return i.color * (alpha * clip_coverage(i.position.xy, i.flags.y, i.frame));
}
