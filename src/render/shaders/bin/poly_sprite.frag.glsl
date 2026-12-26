#version 300 es
precision mediump float;
precision highp int;

layout(std140) uniform Tables
{
    uvec4 table_starts[2];
} _227;

uniform highp usampler2D tables;
uniform highp sampler2D atlas;

in highp vec2 v0;
in highp vec2 v1;
flat in highp vec4 v2;
flat in highp vec4 v3;
flat in highp vec2 v4;
flat in highp vec3 v5;
flat in uvec3 v6;
flat in highp vec4 v7;
layout(location = 0) out highp vec4 _entryPointOutput;

void main()
{
    uvec2 _805 = uvec2(textureSize(atlas, 0));
    highp vec2 _821 = min(vec2(0.5) / vec2(float(_805.x), float(_805.y)), v7.zw * 0.5);
    highp vec4 _840 = texture(atlas, clamp(v1, v7.xy + _821, (v7.xy + v7.zw) - _821));
    highp vec4 _2243;
    if (v6.x != 0u)
    {
        highp float _847 = dot(_840.xyz, vec3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875));
        highp vec4 _2182 = _840;
        _2182.x = _847;
        _2182.y = _847;
        _2182.z = _847;
        _2243 = _2182;
    }
    else
    {
        _2243 = _840;
    }
    highp float _908 = abs(v5.x);
    highp vec2 _1001 = (gl_FragCoord.xy / vec2(_908, v5.x)) + v5.yz;
    highp float _2103;
    _2103 = 1.0;
    uint _1027;
    highp float _2156;
    for (uint _2101 = 0u, _2102 = v6.y; (_2101 < 64u) && (_2102 != 0u); _2103 = _2156, _2102 = _1027, _2101++)
    {
        uint _1015 = _227.table_starts[1].y + (_2102 * 4u);
        uint _1017 = _1015 + 1u;
        uvec4 _1062 = texelFetch(tables, ivec3(int(_1017 & 2047u), int(_1017 >> uint(11)), 0).xy, 0);
        highp vec4 _1068 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1015 & 2047u), int(_1015 >> uint(11)), 0).xy, 0));
        _1027 = _1062.z;
        highp float _1031 = uintBitsToFloat(_1062.w);
        uint _1034 = _1015 + 2u;
        highp vec4 _1095 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1034 & 2047u), int(_1034 >> uint(11)), 0).xy, 0));
        uint _1038 = _1015 + 3u;
        highp vec4 _1122 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1038 & 2047u), int(_1038 >> uint(11)), 0).xy, 0));
        highp float _925 = _1001.x;
        highp float _930 = _1001.y;
        highp vec2 _947 = vec2((_1068.x * _925) + (_1068.z * _930), (_1068.y * _925) + (_1068.w * _930)) + uintBitsToFloat(_1062.xy);
        highp float _949 = _1122.x;
        if (_949 < 0.0)
        {
            uint _956 = uint(_1122.y);
            highp float _963 = _1031 * _908;
            highp float _2129;
            do
            {
                if (_956 < 3u)
                {
                    _2129 = 0.0;
                    break;
                }
                uint _1265 = _956 - 1u;
                uint _1365 = _227.table_starts[1].y + ((_2102 + 1u) * 4u);
                uint _1368 = _1365 + (_1265 / 2u);
                ivec2 _1395 = ivec3(int(_1368 & 2047u), int(_1368 >> uint(11)), 0).xy;
                highp vec4 _1384 = uintBitsToFloat(texelFetch(tables, _1395, 0));
                highp vec2 _1374 = _1384.zw;
                highp vec2 _1376 = _1384.xy;
                bvec2 _1377 = bvec2((_1265 & 1u) != 0u);
                int _2110;
                highp vec2 _2111;
                highp vec2 _2112;
                highp vec2 _2247;
                _2247 = vec2(_1377.x ? _1374.x : _1376.x, _1377.y ? _1374.y : _1376.y);
                _2112 = vec2(1.0, 0.0);
                _2111 = vec2(0.0);
                _2110 = 0;
                highp vec2 _1427;
                highp float _2267;
                highp vec2 _2269;
                highp vec2 _2271;
                int _2157;
                uint _2109 = 0u;
                highp float _2123 = 100000002004087734272.0;
                for (; _2109 < _956; _2247 = _1427, _2123 = _2267, _2112 = _2269, _2111 = _2271, _2110 = _2157, _2109++)
                {
                    uint _1417 = _1365 + (_2109 / 2u);
                    highp vec4 _1433 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1417 & 2047u), int(_1417 >> uint(11)), 0).xy, 0));
                    highp vec2 _1423 = _1433.zw;
                    highp vec2 _1425 = _1433.xy;
                    bvec2 _1426 = bvec2((_2109 & 1u) != 0u);
                    _1427 = vec2(_1426.x ? _1423.x : _1425.x, _1426.y ? _1423.y : _1425.y);
                    highp vec2 _1279 = _2247 - _1427;
                    highp vec2 _1282 = _947 - _1427;
                    highp vec2 _1295 = _1282 - (_1279 * clamp(dot(_1282, _1279) / max(dot(_1279, _1279), 9.9999999600419720025001879548654e-13), 0.0, 1.0));
                    highp float _1298 = dot(_1295, _1295);
                    bool _1300 = _1298 < _2123;
                    _2267 = _1300 ? _1298 : _2123;
                    bvec2 _2268 = bvec2(_1300);
                    _2269 = vec2(_2268.x ? _1279.x : _2112.x, _2268.y ? _1279.y : _2112.y);
                    _2271 = vec2(_2268.x ? _1295.x : _2111.x, _2268.y ? _1295.y : _2111.y);
                    highp float _1309 = _947.y;
                    bool _1312 = _1309 >= _1427.y;
                    bool _1317 = _1309 < _2247.y;
                    bool _1328 = (_1279.x * _1282.y) > (_1279.y * _1282.x);
                    int _2125;
                    if ((_1312 && _1317) && _1328)
                    {
                        _2125 = _2110 + 1;
                    }
                    else
                    {
                        _2125 = _2110;
                    }
                    if (((!_1312) && (!_1317)) && (!_1328))
                    {
                        _2157 = _2125 - 1;
                    }
                    else
                    {
                        _2157 = _2125;
                    }
                }
                bool _1356 = _2110 != 0;
                highp float _1185 = length(_2111) * _963;
                if ((_1356 && (_1122.z > 0.0)) && (_1185 < 0.5))
                {
                    highp vec2 _1205 = vec2(-_2112.y, _2112.x) * (0.100000001490116119384765625 / (_963 * max(length(_2112), 9.9999999747524270787835121154785e-07)));
                    bool _1207 = _1185 < 0.00999999977648258209228515625;
                    highp vec2 _1211 = _947 - _1205;
                    highp vec2 _1215 = _947 - (_2111 * 2.0);
                    bvec2 _1216 = bvec2(_1207);
                    highp vec2 _1217 = vec2(_1216.x ? _1211.x : _1215.x, _1216.y ? _1211.y : _1215.y);
                    highp vec4 _1592 = uintBitsToFloat(texelFetch(tables, _1395, 0));
                    highp vec2 _1582 = _1592.zw;
                    highp vec2 _1584 = _1592.xy;
                    int _2114;
                    highp vec2 _2246;
                    _2246 = vec2(_1377.x ? _1582.x : _1584.x, _1377.y ? _1582.y : _1584.y);
                    _2114 = 0;
                    highp vec2 _1635;
                    int _2164;
                    for (uint _2113 = 0u; _2113 < _956; _2246 = _1635, _2114 = _2164, _2113++)
                    {
                        uint _1625 = _1365 + (_2113 / 2u);
                        highp vec4 _1641 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1625 & 2047u), int(_1625 >> uint(11)), 0).xy, 0));
                        highp vec2 _1631 = _1641.zw;
                        highp vec2 _1633 = _1641.xy;
                        bvec2 _1634 = bvec2((_2113 & 1u) != 0u);
                        _1635 = vec2(_1634.x ? _1631.x : _1633.x, _1634.y ? _1631.y : _1633.y);
                        highp vec2 _1487 = _2246 - _1635;
                        highp vec2 _1490 = _1217 - _1635;
                        bool _1520 = _1217.y >= _1635.y;
                        bool _1525 = _1217.y < _2246.y;
                        bool _1536 = (_1487.x * _1490.y) > (_1487.y * _1490.x);
                        int _2120;
                        if ((_1520 && _1525) && _1536)
                        {
                            _2120 = _2114 + 1;
                        }
                        else
                        {
                            _2120 = _2114;
                        }
                        if (((!_1520) && (!_1525)) && (!_1536))
                        {
                            _2164 = _2120 - 1;
                        }
                        else
                        {
                            _2164 = _2120;
                        }
                    }
                    highp vec2 _1227 = _947 + _1205;
                    highp vec4 _1800 = uintBitsToFloat(texelFetch(tables, _1395, 0));
                    highp vec2 _1790 = _1800.zw;
                    highp vec2 _1792 = _1800.xy;
                    int _2116;
                    highp vec2 _2245;
                    _2245 = vec2(_1377.x ? _1790.x : _1792.x, _1377.y ? _1790.y : _1792.y);
                    _2116 = 0;
                    highp vec2 _1843;
                    int _2165;
                    for (uint _2115 = 0u; _2115 < _956; _2245 = _1843, _2116 = _2165, _2115++)
                    {
                        uint _1833 = _1365 + (_2115 / 2u);
                        highp vec4 _1849 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1833 & 2047u), int(_1833 >> uint(11)), 0).xy, 0));
                        highp vec2 _1839 = _1849.zw;
                        highp vec2 _1841 = _1849.xy;
                        bvec2 _1842 = bvec2((_2115 & 1u) != 0u);
                        _1843 = vec2(_1842.x ? _1839.x : _1841.x, _1842.y ? _1839.y : _1841.y);
                        highp vec2 _1695 = _2245 - _1843;
                        highp vec2 _1698 = _1227 - _1843;
                        highp float _1725 = _1227.y;
                        bool _1728 = _1725 >= _1843.y;
                        bool _1733 = _1725 < _2245.y;
                        bool _1744 = (_1695.x * _1698.y) > (_1695.y * _1698.x);
                        int _2117;
                        if ((_1728 && _1733) && _1744)
                        {
                            _2117 = _2116 + 1;
                        }
                        else
                        {
                            _2117 = _2116;
                        }
                        if (((!_1728) && (!_1733)) && (!_1744))
                        {
                            _2165 = _2117 - 1;
                        }
                        else
                        {
                            _2165 = _2117;
                        }
                    }
                    if ((_2114 != 0) && ((!_1207) || (_2116 != 0)))
                    {
                        _2129 = 1.0;
                        break;
                    }
                }
                _2129 = clamp(0.5 + (_1356 ? _1185 : (-_1185)), 0.0, 1.0);
                break;
            } while(false);
            _2156 = _2103 * _2129;
        }
        else
        {
            highp vec2 _1882 = _1095.zw * 0.5;
            highp vec2 _1888 = _947 - (_1095.xy + _1882);
            highp float _2107;
            do
            {
                if (_1888.x < 0.0)
                {
                    _2107 = (_1888.y < 0.0) ? _949 : _1122.w;
                    break;
                }
                _2107 = (_1888.y < 0.0) ? _1122.y : _1122.z;
                break;
            } while(false);
            highp vec2 _1936 = (abs(_1888) - _1882) + vec2(_2107);
            _2156 = _2103 * clamp(0.5 - (((length(max(_1936, vec2(0.0))) + min(max(_1936.x, _1936.y), 0.0)) - _2107) * (_1031 * _908)), 0.0, 1.0);
        }
    }
    highp float _866 = v4.x * _2103;
    highp float _2106;
    if (v6.z != 0u)
    {
        highp vec2 _1960 = v2.zw * 0.5;
        highp vec2 _1966 = v0 - (v2.xy + _1960);
        highp float _2104;
        do
        {
            if (_1966.x < 0.0)
            {
                _2104 = (_1966.y < 0.0) ? v3.x : v3.w;
                break;
            }
            _2104 = (_1966.y < 0.0) ? v3.y : v3.z;
            break;
        } while(false);
        highp vec2 _2014 = (abs(_1966) - _1960) + vec2(_2104);
        _2106 = _866 * clamp(0.5 - (((length(max(_2014, vec2(0.0))) + min(max(_2014.x, _2014.y), 0.0)) - _2104) * v4.y), 0.0, 1.0);
    }
    else
    {
        _2106 = _866;
    }
    _entryPointOutput = _2243 * _2106;
}

