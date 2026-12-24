// What the tests of apps' own shaders draw: where it is, and the app's first number.

cbuffer Box : register(b0, space3) {
    float2 size;
    float time;
    float scale;
    float4 params[4];
};

float4 ps_main(float4 position : SV_Position, float2 uv : TEXCOORD0) : SV_Target0 {
    return float4(uv, params[0].x, 1.0);
}
