#version 300 es

const vec2 _201[6] = vec2[](vec2(0.0), vec2(1.0, 0.0), vec2(0.0, 1.0), vec2(0.0, 1.0), vec2(1.0, 0.0), vec2(1.0));

layout(std140) uniform Globals
{
    vec2 viewport;
    float scale;
    uint first_instance;
    vec2 origin;
    float hidden;
    float flip;
} _86;

layout(std140) uniform Tables
{
    uvec4 table_starts[2];
} _137;

uniform highp usampler2D tables;

flat out vec4 v0;

void main()
{
    uint _267 = _86.first_instance & 2147483647u;
    uint _316 = _137.table_starts[1].w + (((_86.first_instance == _267) ? (_267 + uint(gl_InstanceID)) : (_267 - uint(gl_InstanceID))) * 3u);
    vec4 _334 = uintBitsToFloat(texelFetch(tables, ivec3(int(_316 & 2047u), int(_316 >> uint(11)), 0).xy, 0));
    uint _321 = _316 + 1u;
    uint _325 = _316 + 2u;
    vec4 _468;
    do
    {
        float _414 = float(texelFetch(tables, ivec3(int(_325 & 2047u), int(_325 >> uint(11)), 0).xy, 0).x & 16777215u);
        if (_414 <= _86.hidden)
        {
            _468 = vec4(-2.0, -2.0, 0.0, 1.0);
            break;
        }
        vec2 _427 = (((mix(_334.xy, _334.zw, _201[uint(gl_VertexID)]) - roundEven(_86.origin * _86.scale)) / _86.viewport) * 2.0) - vec2(1.0);
        _468 = vec4(_427.x, _427.y * _86.flip, (max(65534.0 - _414, 0.0) * 3.05180437862873077392578125e-05) - 1.0, 1.0);
        break;
    } while(false);
    gl_Position = _468;
    v0 = uintBitsToFloat(texelFetch(tables, ivec3(int(_321 & 2047u), int(_321 >> uint(11)), 0).xy, 0));
}

