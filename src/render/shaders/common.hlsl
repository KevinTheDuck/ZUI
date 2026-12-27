// Where a table of the scene is: SDL counts those of each stage, WebGPU has all in one group, in the
// order of `frame.Table`.
#ifdef WEBGPU
#define TABLE(at, slot, set) at, 0
#elif defined(METAL)
// Buffers are numbered through there: SDL has the vertex stage's globals first.
#define TABLE(at, slot, set) slot + (set == 0 ? 1 : 0), set
#else
#define TABLE(at, slot, set) slot, set
#endif

[[vk::binding(0, 1)]] cbuffer Globals : register(b0, space1) {
    float2 viewport;
    float scale;
    uint first_instance;
    // Top-left of the target in logical pixels: nonzero when drawing into a layer.
    float2 origin;
    // What is up to here in the order is under a color that fills the target.
    float hidden;
    // WebGL alone: -1 on the page's canvas, whose rows count from the bottom, else 1.
    float flip;
};

#ifdef WEBGL
// Without storage buffers there, the scene's arrays lie in one texture, 16 bytes a texel.
[[vk::binding(7, 4)]] Texture2D<uint4> tables : register(t7, space4);
// The texel each starts at, in the order of `frame.Table`.
[[vk::binding(8, 4)]] cbuffer Tables : register(b8, space4) { uint4 table_starts[2]; };

uint4 uints(uint at) { return tables.Load(int3(at & 2047u, at >> 11, 0)); }
float4 floats(uint at) { return asfloat(uints(at)); }
#endif

struct Transform {
    float4 m;
    float4 t;
};

#ifdef WITH_TRANSFORMS
#ifdef WEBGL
Transform transform_at(uint i) {
    uint at = table_starts[1].x + i * 2u;
    Transform t;
    t.m = floats(at);
    t.t = floats(at + 1u);
    return t;
}
#else
[[vk::binding(TABLE(4, 1, 0))]] StructuredBuffer<Transform> transforms : register(t1, space0);

Transform transform_at(uint i) { return transforms[i]; }
#endif
#endif

// Fragment-stage clips. Indices and flags stay integers end to end: small ones are denormal as
// floats, which a GPU may flush to zero.
struct Clip {
    float4 inverse;
    float2 inverse_t;
    uint parent;
    float px;
    float4 bounds;
    float4 radii;
};

static const float2 unit_corners[6] = {
    float2(0, 0), float2(1, 0), float2(0, 1),
    float2(0, 1), float2(1, 0), float2(1, 1),
};

// Corner `vertex` of the four rectangles, six vertices each, around `hole` in `outer`, both left,
// top, right, bottom. All of `outer` is the first one when there is no hole in it.
float2 ring_corner(uint vertex, float4 outer, float4 hole) {
    hole = clamp(hole, outer.xyxy, outer.zwzw);
    if (hole.z <= hole.x || hole.w <= hole.y) hole = outer.xwxw;
    float4 side;
    uint k = vertex / 6u;
    if (k == 0u) side = float4(outer.xyz, hole.y);
    else if (k == 1u) side = float4(outer.x, hole.w, outer.zw);
    else if (k == 2u) side = float4(outer.x, hole.y, hole.xw);
    else side = float4(hole.z, hole.y, outer.z, hole.w);
    return lerp(side.xy, side.zw, unit_corners[vertex % 6u]);
}

// What the fragment stage needs to tell where it is in the scene: see `scene_point`.
float3 frame_of() {
#ifdef WEBGL
    return float3(scale * flip, origin.x, flip > 0.0 ? origin.y : origin.y + viewport.y / scale);
#else
    return float3(scale, origin);
#endif
}

float2 scene_point(float2 device_pos, float3 frame) {
#ifdef WEBGL
    return device_pos / float2(abs(frame.x), frame.x) + frame.yz;
#else
    return device_pos / frame.x + frame.yz;
#endif
}

float2 apply(Transform t, float2 p) {
    return float2(t.m.x * p.x + t.m.z * p.y, t.m.y * p.x + t.m.w * p.y) + t.t.xy;
}

// Device pixels per local unit, never zero: shaders divide by it.
float pixel_scale(Transform t) {
    return max(scale * sqrt(abs(t.m.x * t.m.w - t.m.y * t.m.z)), 1e-6);
}

// Nearer the later it is drawn, one step of a 16-bit depth buffer an order: see `Scene.max_depth`.
float4 pixel_to_ndc(float2 px, uint order) {
    float place = float(order & 0xffffffu);
    // Every corner in one point draws nothing.
    if (place <= hidden) return float4(-2.0, -2.0, 0.0, 1.0);
    float2 at = px / viewport * 2.0 - 1.0;
    float depth = max(65534.0 - place, 0.0) / 65535.0;
#ifdef WEBGL
    return float4(at.x, at.y * flip, depth * 2.0 - 1.0, 1.0);
#else
    return float4(at.x, -at.y, depth, 1.0);
#endif
}

float4 to_ndc(float2 logical, uint order) {
    return pixel_to_ndc((logical - origin) * scale, order);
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
#ifdef WEBGL
Clip clip_at(uint i) {
    uint at = table_starts[1].y + i * 4u;
    uint4 b = uints(at + 1u);
    Clip c;
    c.inverse = floats(at);
    c.inverse_t = asfloat(b.xy);
    c.parent = b.z;
    c.px = asfloat(b.w);
    c.bounds = floats(at + 2u);
    c.radii = floats(at + 3u);
    return c;
}

// Point `j` of the polygon whose points start at entry `base`, eight to an entry.
float2 clip_point(uint base, uint j) {
    float4 v = floats(table_starts[1].y + base * 4u + j / 2u);
    return (j & 1u) != 0u ? v.zw : v.xy;
}
#else
// Fragment storage buffers come after sampled textures, so sprite shaders move the clips.
#ifndef CLIP_SLOT
#define CLIP_SLOT 0
#define CLIP_REGISTER t0
#elif defined(METAL)
#undef CLIP_SLOT
#define CLIP_SLOT 0
#endif
[[vk::binding(TABLE(5, CLIP_SLOT, 2))]] StructuredBuffer<Clip> clips : register(CLIP_REGISTER, space2);

Clip clip_at(uint i) { return clips[i]; }

// Point `j` of the polygon whose points start at entry `base`, eight to an entry.
float2 clip_point(uint base, uint j) {
    Clip d = clips[base + j / 8u];
    uint k = j % 8u;
    float4 v = k < 2u ? d.inverse : k < 4u ? float4(d.inverse_t, asfloat(d.parent), d.px) : k < 6u ? d.bounds : d.radii;
    return (k & 1u) != 0u ? v.zw : v.xy;
}
#endif

// Whether p is inside a polygon by the nonzero rule, and the vector to it from the nearest
// point of its outline, which lies on the side `along`.
bool in_polygon(float2 p, uint base, uint count, out float2 nearest, out float2 along) {
    float2 prev = clip_point(base, count - 1u);
    float d = 1e20;
    int winding = 0;
    nearest = 0.0;
    along = float2(1.0, 0.0);
    [loop] for (uint j = 0; j < count; j++) {
        float2 v = clip_point(base, j);
        float2 e = prev - v;
        float2 w = p - v;
        float2 b = w - e * saturate(dot(w, e) / max(dot(e, e), 1e-12));
        if (dot(b, b) < d) {
            d = dot(b, b);
            nearest = b;
            along = e;
        }
        bool c0 = p.y >= v.y;
        bool c1 = p.y < prev.y;
        bool c2 = e.x * w.y > e.y * w.x;
        if (c0 && c1 && c2) winding++;
        if (!c0 && !c1 && !c2) winding--;
        prev = v;
    }
    return winding != 0;
}

// Coverage of a polygon at p, by its signed distance, antialiased over one device pixel.
float polygon_coverage(float2 p, uint base, uint count, bool crossing, float px) {
    if (count < 3u) return 0.0;
    float2 to, along;
    bool inside = in_polygon(p, base, count, to, along);
    float d = length(to) * px;
    // A side of a polygon that crosses itself is no edge where both of its sides are inside.
    if (inside && crossing && d < 0.5) {
        float2 u, v;
        // On the side itself, look to both sides of it.
        float2 off = float2(-along.y, along.x) * (0.1 / (px * max(length(along), 1e-6)));
        bool on = d < 0.01;
        if (in_polygon(on ? p - off : p - 2.0 * to, base, count, u, v) && (!on || in_polygon(p + off, base, count, u, v))) return 1.0;
    }
    return saturate(0.5 + (inside ? d : -d));
}

float clip_coverage(float2 device_pos, uint index, float3 frame) {
    float scale = abs(frame.x);
    float2 p = scene_point(device_pos, frame);
    float coverage = 1.0;
    [loop] for (uint k = 0; k < 64 && index != 0; k++) {
        Clip c = clip_at(index);
        float2 local = float2(c.inverse.x * p.x + c.inverse.z * p.y, c.inverse.y * p.x + c.inverse.w * p.y) + c.inverse_t;
        if (c.radii.x < 0.0) {
            coverage *= polygon_coverage(local, index + 1u, (uint)c.radii.y, c.radii.z > 0.0, c.px * scale);
        } else {
            coverage *= box_coverage(local, c.bounds, c.radii, c.px * scale);
        }
        index = c.parent;
    }
    return coverage;
}
#endif
