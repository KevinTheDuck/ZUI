// One direction of a separable Gaussian over a whole target, for backdrop-filter: blur().

[[vk::binding(0, 2)]] Texture2D<float4> source : register(t0, space2);
[[vk::binding(SAMPLER, 2)]] SamplerState source_sampler : register(s0, space2);

[[vk::binding(0, 3)]] cbuffer Blur : register(b0, space3) {
    float2 step; // one texel along the blur direction, in uv
    float sigma; // in texels
    float blur_pad;
};

struct VsOut {
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
};

VsOut vs_main(uint vertex_id : SV_VertexID) {
    float2 uv = float2((vertex_id << 1) & 2, vertex_id & 2);
    VsOut o;
#ifdef WEBGL
    // The first row is the bottom one there.
    o.position = float4(uv * 2.0 - 1.0, 0.0, 1.0);
#else
    o.position = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
#endif
    o.uv = uv;
    return o;
}

float4 ps_main(VsOut i) : SV_Target0 {
    int radius = (int)ceil(3.0 * sigma);
    float4 sum = source.Sample(source_sampler, i.uv);
    float total = 1.0;
    [loop] for (int k = 1; k <= radius; k++) {
        float w = exp(-(k * k) / (2.0 * sigma * sigma));
        sum += (source.Sample(source_sampler, i.uv + step * k) + source.Sample(source_sampler, i.uv - step * k)) * w;
        total += 2.0 * w;
    }
    return sum / total;
}
