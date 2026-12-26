#version 300 es

const vec2 _344[6] = vec2[](vec2(0.0), vec2(1.0, 0.0), vec2(0.0, 1.0), vec2(0.0, 1.0), vec2(1.0, 0.0), vec2(1.0));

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
} _131;

uniform highp usampler2D tables;

out vec2 v0;
out vec2 v1;
flat out vec4 v2;
flat out vec4 v3;
flat out vec2 v4;
flat out vec3 v5;
flat out uvec3 v6;
flat out vec4 v7;

void main()
{
    uint _639 = _105.table_starts[0].w + ((_131.first_instance + uint(gl_InstanceID)) * 5u);
    vec4 _677 = uintBitsToFloat(texelFetch(tables, ivec3(int(_639 & 2047u), int(_639 >> uint(11)), 0).xy, 0));
    uint _644 = _639 + 1u;
    vec4 _704 = uintBitsToFloat(texelFetch(tables, ivec3(int(_644 & 2047u), int(_644 >> uint(11)), 0).xy, 0));
    uint _648 = _639 + 2u;
    vec4 _731 = uintBitsToFloat(texelFetch(tables, ivec3(int(_648 & 2047u), int(_648 >> uint(11)), 0).xy, 0));
    uint _652 = _639 + 3u;
    uvec4 _773 = texelFetch(tables, ivec3(int(_652 & 2047u), int(_652 >> uint(11)), 0).xy, 0);
    uint _668 = _639 + 4u;
    uint _805 = _105.table_starts[1].x + (_773.z * 2u);
    vec4 _819 = uintBitsToFloat(texelFetch(tables, ivec3(int(_805 & 2047u), int(_805 >> uint(11)), 0).xy, 0));
    uint _810 = _805 + 1u;
    float _873 = _819.x;
    float _875 = _819.w;
    float _878 = _819.y;
    float _880 = _819.z;
    float _886 = max(_131.scale * sqrt(abs((_873 * _875) - (_878 * _880))), 9.9999999747524270787835121154785e-07);
    bool _547 = (_878 != 0.0) || (_880 != 0.0);
    vec2 _552 = _677.zw;
    vec2 _556 = vec2(1.0) / (max(_552, vec2(9.9999999747524270787835121154785e-07)) * _886);
    bvec2 _557 = bvec2(_547);
    vec2 _558 = vec2(_557.x ? _556.x : vec2(0.0).x, _557.y ? _556.y : vec2(0.0).y);
    vec2 _566 = (_344[uint(gl_VertexID)] * (vec2(1.0) + (_558 * 2.0))) - _558;
    vec2 _575 = _677.xy + (_566 * _552);
    float _892 = _575.x;
    float _897 = _575.y;
    vec4 _1089;
    do
    {
        float _939 = float(texelFetch(tables, ivec3(int(_668 & 2047u), int(_668 >> uint(11)), 0).xy, 0).x & 16777215u);
        if (_939 <= _131.hidden)
        {
            _1089 = vec4(-2.0, -2.0, 0.0, 1.0);
            break;
        }
        vec2 _952 = (((((vec2((_873 * _892) + (_880 * _897), (_878 * _892) + (_875 * _897)) + uintBitsToFloat(texelFetch(tables, ivec3(int(_810 & 2047u), int(_810 >> uint(11)), 0).xy, 0)).xy) - _131.origin) * _131.scale) / _131.viewport) * 2.0) - vec2(1.0);
        _1089 = vec4(_952.x, _952.y * _131.flip, (max(65534.0 - _939, 0.0) * 3.05180437862873077392578125e-05) - 1.0, 1.0);
        break;
    } while(false);
    gl_Position = _1089;
    v0 = _575;
    v1 = _731.xy + (_566 * _731.zw);
    v2 = _677;
    v3 = _704;
    v4 = vec2(uintBitsToFloat(_773.x), _886);
    v5 = vec3(_131.scale * _131.flip, _131.origin.x, (_131.flip > 0.0) ? _131.origin.y : (_131.origin.y + (_131.viewport.y / _131.scale)));
    v6 = uvec3(_773.yw, uint(_547 || any(greaterThan(_704, vec4(0.0)))));
    v7 = _731;
}

