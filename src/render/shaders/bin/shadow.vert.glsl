#version 300 es

const vec2 _230[6] = vec2[](vec2(0.0), vec2(1.0, 0.0), vec2(0.0, 1.0), vec2(0.0, 1.0), vec2(1.0, 0.0), vec2(1.0));

layout(std140) uniform Tables
{
    uvec4 table_starts[2];
} _117;

layout(std140) uniform Globals
{
    vec2 viewport;
    float scale;
    uint first_instance;
    vec2 origin;
    float hidden;
    float flip;
} _242;

uniform highp usampler2D tables;

out vec2 v0;
flat out vec4 v1;
flat out vec4 v2;
flat out vec4 v3;
flat out vec4 v4;
flat out vec4 v5;
flat out vec2 v6;
flat out vec3 v7;
flat out uvec3 v8;
flat out vec4 v9;
flat out vec4 v10;

void main()
{
    uint _1020 = _117.table_starts[0].x + ((_242.first_instance + uint(gl_InstanceID)) * 7u);
    vec4 _1072 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1020 & 2047u), int(_1020 >> uint(11)), 0).xy, 0));
    uint _1025 = _1020 + 1u;
    uint _1029 = _1020 + 2u;
    vec4 _1126 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1029 & 2047u), int(_1029 >> uint(11)), 0).xy, 0));
    uint _1033 = _1020 + 3u;
    vec4 _1153 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1033 & 2047u), int(_1033 >> uint(11)), 0).xy, 0));
    uint _1037 = _1020 + 4u;
    vec4 _1180 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1037 & 2047u), int(_1037 >> uint(11)), 0).xy, 0));
    uint _1041 = _1020 + 5u;
    uvec4 _1222 = texelFetch(tables, ivec3(int(_1041 & 2047u), int(_1041 >> uint(11)), 0).xy, 0);
    float _1045 = uintBitsToFloat(_1222.x);
    uint _1048 = _1222.y;
    uint _1057 = _1020 + 6u;
    uvec4 _1243 = texelFetch(tables, ivec3(int(_1057 & 2047u), int(_1057 >> uint(11)), 0).xy, 0);
    uint _1254 = _117.table_starts[1].x + (_1222.z * 2u);
    vec4 _1268 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1254 & 2047u), int(_1254 >> uint(11)), 0).xy, 0));
    uint _1259 = _1254 + 1u;
    float _1322 = _1268.x;
    float _1324 = _1268.w;
    float _1327 = _1268.y;
    float _1329 = _1268.z;
    float _1335 = max(_242.scale * sqrt(abs((_1322 * _1324) - (_1327 * _1329))), 9.9999999747524270787835121154785e-07);
    bool _819 = _1048 != 0u;
    bvec4 _825 = bvec4(_819);
    vec4 _826 = vec4(_825.x ? _1126.x : _1072.x, _825.y ? _1126.y : _1072.y, _825.z ? _1126.z : _1072.z, _825.w ? _1126.w : _1072.w);
    float _832 = 1.0 / _1335;
    float _841 = min(_1072.z, _1072.w) * 0.5;
    vec4 _843 = min(uintBitsToFloat(texelFetch(tables, ivec3(int(_1025 & 2047u), int(_1025 >> uint(11)), 0).xy, 0)), vec4(_841));
    vec4 _853 = max(vec4(0.25 * (_1045 * _1045)) + ((_843 * 0.0351569987833499908447265625) * _843), vec4(9.9999999747524270787835121154785e-07));
    float _867 = _1153.x;
    float _869 = _1153.w;
    float _874 = _1153.y;
    float _879 = _1153.z;
    vec4 _904 = (_1126.xyxy + vec4(0.0, 0.0, _1126.zw)) + (((vec4(max(_867, _869), max(_867, _874), max(_874, _879), max(_879, _869)) * 0.29289329051971435546875) + vec4(_832)) * vec4(1.0, 1.0, -1.0, -1.0));
    bvec4 _905 = bvec4((_819 || (_1327 != 0.0)) || (_1329 != 0.0));
    vec4 _917 = (_826.xyxy + vec4(0.0, 0.0, _826.zw)) + (vec4(-1.0, -1.0, 1.0, 1.0) * ((_819 ? 0.0 : uintBitsToFloat(_1243.y)) + _832));
    vec4 _1346 = clamp(vec4(_905.x ? vec4(0.0).x : _904.x, _905.y ? vec4(0.0).y : _904.y, _905.z ? vec4(0.0).z : _904.z, _905.w ? vec4(0.0).w : _904.w), _917.xyxy, _917.zwzw);
    vec4 _1734;
    if ((_1346.z <= _1346.x) || (_1346.w <= _1346.y))
    {
        _1734 = _917.xwxw;
    }
    else
    {
        _1734 = _1346;
    }
    uint _1363 = uint(gl_VertexID) / 6u;
    vec4 _1670;
    if (_1363 == 0u)
    {
        _1670 = vec4(_917.xyz, _1734.y);
    }
    else
    {
        vec4 _1671;
        if (_1363 == 1u)
        {
            _1671 = vec4(_917.x, _1734.w, _917.zw);
        }
        else
        {
            vec4 _1672;
            if (_1363 == 2u)
            {
                _1672 = vec4(_917.x, _1734.yxw);
            }
            else
            {
                _1672 = vec4(_1734.zy, _917.z, _1734.w);
            }
            _1671 = _1672;
        }
        _1670 = _1671;
    }
    vec2 _1422 = mix(_1670.xy, _1670.zw, _230[uint(gl_VertexID) % 6u]);
    float _1428 = _1422.x;
    float _1433 = _1422.y;
    vec4 _1673;
    do
    {
        float _1475 = float(_1243.x & 16777215u);
        if (_1475 <= _242.hidden)
        {
            _1673 = vec4(-2.0, -2.0, 0.0, 1.0);
            break;
        }
        vec2 _1488 = (((((vec2((_1322 * _1428) + (_1329 * _1433), (_1327 * _1428) + (_1324 * _1433)) + uintBitsToFloat(texelFetch(tables, ivec3(int(_1259 & 2047u), int(_1259 >> uint(11)), 0).xy, 0)).xy) - _242.origin) * _242.scale) / _242.viewport) * 2.0) - vec2(1.0);
        _1673 = vec4(_1488.x, _1488.y * _242.flip, (max(65534.0 - _1475, 0.0) * 3.05180437862873077392578125e-05) - 1.0, 1.0);
        break;
    } while(false);
    float _1511 = _1180.w;
    gl_Position = _1673;
    v0 = _1422;
    v1 = _1072;
    v2 = _843;
    v3 = _1126;
    v4 = _1153;
    v5 = vec4(_1180.xyz * _1511, _1511);
    v6 = vec2(_1045 * 0.5, _1335);
    v7 = vec3(_242.scale * _242.flip, _242.origin.x, (_242.flip > 0.0) ? _242.origin.y : (_242.origin.y + (_242.viewport.y / _242.scale)));
    v8 = uvec3(_1048, _1222.w, (!all(lessThanEqual(_843, vec4(_1045 * 1.75)))) ? 0u : ((_841 < ((_1045 * 1.625) + (0.5 * max(max(_843.x, _843.y), max(_843.z, _843.w))))) ? 1u : 2u));
    v9 = ((_843 * 0.21460179984569549560546875) * _843) / (_853 * 6.283185482025146484375);
    v10 = vec4(0.5) / _853;
}

