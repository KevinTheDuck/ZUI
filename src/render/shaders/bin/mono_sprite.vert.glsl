#version 300 es

const vec2 _310[6] = vec2[](vec2(0.0), vec2(1.0, 0.0), vec2(0.0, 1.0), vec2(0.0, 1.0), vec2(1.0, 0.0), vec2(1.0));

layout(std140) uniform Tables
{
    uvec4 table_starts[2];
} _105;

layout(std140) uniform Globals
{
    vec2 viewport;
    float scale;
    uint first_instance;
    vec2 origin;
    float hidden;
    float flip;
} _130;

uniform highp usampler2D tables;

out vec2 v0;
flat out vec4 v1;
flat out uint v2;
flat out vec3 v3;

void main()
{
    uint _478 = _105.table_starts[0].z + ((_130.first_instance + uint(gl_InstanceID)) * 4u);
    vec4 _500 = uintBitsToFloat(texelFetch(tables, ivec3(int(_478 & 2047u), int(_478 >> uint(11)), 0).xy, 0));
    uint _483 = _478 + 1u;
    vec4 _527 = uintBitsToFloat(texelFetch(tables, ivec3(int(_483 & 2047u), int(_483 >> uint(11)), 0).xy, 0));
    uint _487 = _478 + 2u;
    vec4 _554 = uintBitsToFloat(texelFetch(tables, ivec3(int(_487 & 2047u), int(_487 >> uint(11)), 0).xy, 0));
    uint _491 = _478 + 3u;
    uvec4 _596 = texelFetch(tables, ivec3(int(_491 & 2047u), int(_491 >> uint(11)), 0).xy, 0);
    uint _607 = _105.table_starts[1].x + (_596.x * 2u);
    vec4 _621 = uintBitsToFloat(texelFetch(tables, ivec3(int(_607 & 2047u), int(_607 >> uint(11)), 0).xy, 0));
    uint _612 = _607 + 1u;
    vec2 _440 = _500.xy + (_310[uint(gl_VertexID)] * _500.zw);
    float _675 = _440.x;
    float _680 = _440.y;
    vec4 _844;
    do
    {
        float _722 = float(_596.z & 16777215u);
        if (_722 <= _130.hidden)
        {
            _844 = vec4(-2.0, -2.0, 0.0, 1.0);
            break;
        }
        vec2 _735 = (((((vec2((_621.x * _675) + (_621.z * _680), (_621.y * _675) + (_621.w * _680)) + uintBitsToFloat(texelFetch(tables, ivec3(int(_612 & 2047u), int(_612 >> uint(11)), 0).xy, 0)).xy) - _130.origin) * _130.scale) / _130.viewport) * 2.0) - vec2(1.0);
        _844 = vec4(_735.x, _735.y * _130.flip, (max(65534.0 - _722, 0.0) * 3.05180437862873077392578125e-05) - 1.0, 1.0);
        break;
    } while(false);
    float _758 = _527.w;
    gl_Position = _844;
    v0 = _554.xy + (_310[uint(gl_VertexID)] * _554.zw);
    v1 = vec4(_527.xyz * _758, _758);
    v2 = _596.y;
    v3 = vec3(_130.scale * _130.flip, _130.origin.x, (_130.flip > 0.0) ? _130.origin.y : (_130.origin.y + (_130.viewport.y / _130.scale)));
}

