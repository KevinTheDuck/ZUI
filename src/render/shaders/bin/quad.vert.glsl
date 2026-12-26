#version 300 es

const vec2 _228[6] = vec2[](vec2(0.0), vec2(1.0, 0.0), vec2(0.0, 1.0), vec2(0.0, 1.0), vec2(1.0, 0.0), vec2(1.0));

layout(std140) uniform Tables
{
    uvec4 table_starts[2];
} _115;

layout(std140) uniform Globals
{
    vec2 viewport;
    float scale;
    uint first_instance;
    vec2 origin;
    float hidden;
    float flip;
} _240;

uniform highp usampler2D tables;

out vec2 v0;
flat out vec4 v1;
flat out vec4 v2;
flat out vec4 v3;
flat out vec4 v4;
flat out vec4 v5;
flat out vec4 v6;
flat out uvec4 v7;
flat out vec2 v8;
flat out vec4 v9;
flat out vec3 v10;
flat out vec4 v11;
flat out vec4 v12;
flat out vec4 v13;

void main()
{
    uint _866 = _115.table_starts[0].y + ((_240.first_instance + uint(gl_InstanceID)) * 13u);
    vec4 _936 = uintBitsToFloat(texelFetch(tables, ivec3(int(_866 & 2047u), int(_866 >> uint(11)), 0).xy, 0));
    uint _871 = _866 + 1u;
    vec4 _963 = uintBitsToFloat(texelFetch(tables, ivec3(int(_871 & 2047u), int(_871 >> uint(11)), 0).xy, 0));
    uint _875 = _866 + 2u;
    vec4 _990 = uintBitsToFloat(texelFetch(tables, ivec3(int(_875 & 2047u), int(_875 >> uint(11)), 0).xy, 0));
    uint _879 = _866 + 3u;
    vec4 _1017 = uintBitsToFloat(texelFetch(tables, ivec3(int(_879 & 2047u), int(_879 >> uint(11)), 0).xy, 0));
    uint _883 = _866 + 4u;
    vec4 _1044 = uintBitsToFloat(texelFetch(tables, ivec3(int(_883 & 2047u), int(_883 >> uint(11)), 0).xy, 0));
    uint _887 = _866 + 5u;
    vec4 _1071 = uintBitsToFloat(texelFetch(tables, ivec3(int(_887 & 2047u), int(_887 >> uint(11)), 0).xy, 0));
    uint _891 = _866 + 6u;
    uint _895 = _866 + 7u;
    uint _899 = _866 + 8u;
    uint _903 = _866 + 9u;
    uvec4 _1194 = texelFetch(tables, ivec3(int(_903 & 2047u), int(_903 >> uint(11)), 0).xy, 0);
    uint _907 = _866 + 10u;
    uvec4 _1215 = texelFetch(tables, ivec3(int(_907 & 2047u), int(_907 >> uint(11)), 0).xy, 0);
    uint _923 = _866 + 11u;
    uint _927 = _866 + 12u;
    vec4 _1248 = uintBitsToFloat(texelFetch(tables, ivec3(int(_927 & 2047u), int(_927 >> uint(11)), 0).xy, 0));
    uint _1280 = _115.table_starts[1].x + (_1194.w * 2u);
    vec4 _1294 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1280 & 2047u), int(_1280 >> uint(11)), 0).xy, 0));
    uint _1285 = _1280 + 1u;
    float _1348 = _1294.x;
    float _1350 = _1294.w;
    float _1353 = _1294.y;
    float _1355 = _1294.z;
    float _1361 = max(_240.scale * sqrt(abs((_1348 * _1350) - (_1353 * _1355))), 9.9999999747524270787835121154785e-07);
    vec4 _757 = vec4(_936.xy, _936.xy + _936.zw);
    vec4 _772 = _757 + ((step(vec4(0.00390625), abs(_1248 - _757) * _1361) / vec4(_1361)) * vec4(-1.0, -1.0, 1.0, 1.0));
    vec4 _1372 = clamp(_1248, _772.xyxy, _772.zwzw);
    vec4 _1818;
    if ((_1372.z <= _1372.x) || (_1372.w <= _1372.y))
    {
        _1818 = _772.xwxw;
    }
    else
    {
        _1818 = _1372;
    }
    uint _1389 = uint(gl_VertexID) / 6u;
    vec4 _1769;
    if (_1389 == 0u)
    {
        _1769 = vec4(_772.xyz, _1818.y);
    }
    else
    {
        vec4 _1770;
        if (_1389 == 1u)
        {
            _1770 = vec4(_772.x, _1818.w, _772.zw);
        }
        else
        {
            vec4 _1771;
            if (_1389 == 2u)
            {
                _1771 = vec4(_772.x, _1818.yxw);
            }
            else
            {
                _1771 = vec4(_1818.zy, _772.z, _1818.w);
            }
            _1770 = _1771;
        }
        _1769 = _1770;
    }
    vec2 _1448 = mix(_1769.xy, _1769.zw, _228[uint(gl_VertexID) % 6u]);
    float _1454 = _1448.x;
    float _1459 = _1448.y;
    vec4 _1772;
    do
    {
        float _1501 = float(_1215.z & 16777215u);
        if (_1501 <= _240.hidden)
        {
            _1772 = vec4(-2.0, -2.0, 0.0, 1.0);
            break;
        }
        vec2 _1514 = (((((vec2((_1348 * _1454) + (_1355 * _1459), (_1353 * _1454) + (_1350 * _1459)) + uintBitsToFloat(texelFetch(tables, ivec3(int(_1285 & 2047u), int(_1285 >> uint(11)), 0).xy, 0)).xy) - _240.origin) * _240.scale) / _240.viewport) * 2.0) - vec2(1.0);
        _1772 = vec4(_1514.x, _1514.y * _240.flip, (max(65534.0 - _1501, 0.0) * 3.05180437862873077392578125e-05) - 1.0, 1.0);
        break;
    } while(false);
    float _1537 = _963.w;
    float _1550 = _990.w;
    float _1563 = _1017.w;
    float _1576 = _1044.w;
    float _1589 = _1071.w;
    gl_Position = _1772;
    v0 = _1448;
    v1 = _936;
    v2 = vec4(_963.xyz * _1537, _1537);
    v3 = vec4(_990.xyz * _1550, _1550);
    v4 = uintBitsToFloat(texelFetch(tables, ivec3(int(_891 & 2047u), int(_891 >> uint(11)), 0).xy, 0));
    v5 = uintBitsToFloat(texelFetch(tables, ivec3(int(_895 & 2047u), int(_895 >> uint(11)), 0).xy, 0));
    v6 = uintBitsToFloat(texelFetch(tables, ivec3(int(_899 & 2047u), int(_899 >> uint(11)), 0).xy, 0));
    v7 = uvec4(_1194.x | (_1215.w << uint(16)), _1194.yz, _1215.x);
    v8 = vec2(_1361, uintBitsToFloat(_1215.y));
    v9 = uintBitsToFloat(texelFetch(tables, ivec3(int(_923 & 2047u), int(_923 >> uint(11)), 0).xy, 0));
    v10 = vec3(_240.scale * _240.flip, _240.origin.x, (_240.flip > 0.0) ? _240.origin.y : (_240.origin.y + (_240.viewport.y / _240.scale)));
    v11 = vec4(_1017.xyz * _1563, _1563);
    v12 = vec4(_1044.xyz * _1576, _1576);
    v13 = vec4(_1071.xyz * _1589, _1589);
}

