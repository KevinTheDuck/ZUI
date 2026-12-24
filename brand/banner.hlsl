// The banner's background: light swept along an arc, as a long exposure, with film grain.

cbuffer Box : register(b0, space3) {
    float2 size;
    float time;
    float scale;
    float4 params[4]; // x: where in the sweep it is
};

static const float3 ink = float3(0.012, 0.020, 0.060);
static const float3 deep = float3(0.035, 0.090, 0.300);
static const float3 blue = float3(0.130, 0.310, 0.860);
static const float3 ice = float3(0.720, 0.850, 1.000);
static const float3 amber = float3(1.000, 0.560, 0.160);
static const float3 rose = float3(0.960, 0.330, 0.330);

uint3 pcg(uint3 v) {
    v = v * 1664525u + 1013904223u;
    v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
    v ^= v >> 16u;
    v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
    return v;
}

float hash(int2 p, uint seed) {
    return pcg(uint3((uint2)(p + 32768), seed)).x / 4294967295.0;
}

float noise(float2 p, uint seed) {
    float2 i = floor(p);
    float2 f = p - i;
    f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    int2 n = (int2)i;
    return lerp(lerp(hash(n, seed), hash(n + int2(1, 0), seed), f.x),
                lerp(hash(n + int2(0, 1), seed), hash(n + int2(1, 1), seed), f.x), f.y);
}

float fbm(float2 p, uint seed) {
    float sum = 0.0;
    float amp = 0.5;
    for (uint k = 0u; k < 5u; k++) {
        sum += amp * noise(p, seed + k);
        p = p * float2(1.7, 2.1) + 7.3;
        amp *= 0.5;
    }
    return sum;
}

float bump(float x, float at, float width) {
    float d = (x - at) / width;
    return exp(-d * d);
}

float4 ps_main(float4 position : SV_Position, float2 uv : TEXCOORD0) : SV_Target0 {
    float aspect = size.x / size.y;
    float2 p = float2((uv.x - 0.5) * aspect, uv.y - 0.5);
    float t = params[0].x + time * 0.02;

    // Round a point far below the right: along the arc things smear, across it they do not.
    float2 from = p - float2(1.55, 2.35);
    float r = length(from);
    float along = atan2(from.x, -from.y);
    r += 0.10 * (fbm(float2(along * 1.6 + t, r * 0.9), 11u) - 0.5);

    float broad = fbm(float2(along * 1.3 - t, r * 1.7), 3u);
    float streaks = fbm(float2(along * 2.2 + t, r * 11.0), 23u);
    float fine = fbm(float2(along * 3.0, r * 46.0), 41u);

    // Dark ink at the bottom left, blue across, light at the top right.
    float light = 0.37 + 0.13 * p.x - 0.42 * p.y;
    light += 1.15 * (broad - 0.48) + 0.50 * (streaks - 0.48) + 0.16 * (fine - 0.48);
    light = saturate(light);

    float3 c = lerp(ink, deep, smoothstep(0.02, 0.38, light));
    c = lerp(c, blue, smoothstep(0.30, 0.68, light));
    c = lerp(c, ice, smoothstep(0.62, 1.05, light));

    // One warm band of light, sharp on its inner side.
    float edge = r - 2.36 - 0.05 * sin(along * 2.0);
    float glow = edge > 0.0 ? exp(-edge * 9.0) : exp(edge * 70.0);
    float reach = smoothstep(-0.75, -0.25, along) * smoothstep(0.55, 0.05, along);
    glow *= reach * (0.55 + 0.9 * streaks);
    c = lerp(c, lerp(rose, amber, smoothstep(0.16, 0.0, edge)), saturate(glow * 0.75));
    c += amber * bump(edge, 0.0, 0.006) * reach * 0.35;

    // Quieter where the mark stands.
    c *= 1.0 - 0.45 * exp(-dot(p, p) * 4.0);

    c = pow(saturate(c), 1.0 / 2.2);
    int2 dot2 = (int2)floor(position.xy);
    float grain = hash(dot2, 97u) + hash(dot2, 131u) - 1.0;
    float lum = dot(c, float3(0.3, 0.6, 0.1));
    c += grain * lerp(0.07, 0.13, saturate(1.0 - abs(lum - 0.5) * 1.6));
    return float4(saturate(c), 1.0);
}
