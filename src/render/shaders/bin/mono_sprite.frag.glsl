#version 300 es
precision mediump float;
precision highp int;

layout(std140) uniform Tables
{
    uvec4 table_starts[2];
} _226;

uniform highp usampler2D tables;
uniform highp sampler2D atlas;

in highp vec2 v0;
flat in highp vec4 v1;
flat in uint v2;
flat in highp vec3 v3;
layout(location = 0) out highp vec4 _entryPointOutput;

void main()
{
    highp vec4 _703 = texture(atlas, v0);
    highp float _740 = abs(v3.x);
    highp vec2 _833 = (gl_FragCoord.xy / vec2(_740, v3.x)) + v3.yz;
    highp float _1836;
    _1836 = 1.0;
    uint _859;
    highp float _1886;
    for (uint _1834 = 0u, _1835 = v2; (_1834 < 64u) && (_1835 != 0u); _1836 = _1886, _1835 = _859, _1834++)
    {
        uint _847 = _226.table_starts[1].y + (_1835 * 4u);
        uint _849 = _847 + 1u;
        uvec4 _894 = texelFetch(tables, ivec3(int(_849 & 2047u), int(_849 >> uint(11)), 0).xy, 0);
        highp vec4 _900 = uintBitsToFloat(texelFetch(tables, ivec3(int(_847 & 2047u), int(_847 >> uint(11)), 0).xy, 0));
        _859 = _894.z;
        highp float _863 = uintBitsToFloat(_894.w);
        uint _866 = _847 + 2u;
        highp vec4 _927 = uintBitsToFloat(texelFetch(tables, ivec3(int(_866 & 2047u), int(_866 >> uint(11)), 0).xy, 0));
        uint _870 = _847 + 3u;
        highp vec4 _954 = uintBitsToFloat(texelFetch(tables, ivec3(int(_870 & 2047u), int(_870 >> uint(11)), 0).xy, 0));
        highp float _757 = _833.x;
        highp float _762 = _833.y;
        highp vec2 _779 = vec2((_900.x * _757) + (_900.z * _762), (_900.y * _757) + (_900.w * _762)) + uintBitsToFloat(_894.xy);
        highp float _781 = _954.x;
        if (_781 < 0.0)
        {
            uint _788 = uint(_954.y);
            highp float _795 = _863 * _740;
            highp float _1859;
            do
            {
                if (_788 < 3u)
                {
                    _1859 = 0.0;
                    break;
                }
                uint _1097 = _788 - 1u;
                uint _1197 = _226.table_starts[1].y + ((_1835 + 1u) * 4u);
                uint _1200 = _1197 + (_1097 / 2u);
                ivec2 _1227 = ivec3(int(_1200 & 2047u), int(_1200 >> uint(11)), 0).xy;
                highp vec4 _1216 = uintBitsToFloat(texelFetch(tables, _1227, 0));
                highp vec2 _1206 = _1216.zw;
                highp vec2 _1208 = _1216.xy;
                bvec2 _1209 = bvec2((_1097 & 1u) != 0u);
                int _1840;
                highp vec2 _1841;
                highp vec2 _1842;
                highp vec2 _1953;
                _1953 = vec2(_1209.x ? _1206.x : _1208.x, _1209.y ? _1206.y : _1208.y);
                _1842 = vec2(1.0, 0.0);
                _1841 = vec2(0.0);
                _1840 = 0;
                highp vec2 _1259;
                highp float _1958;
                highp vec2 _1960;
                highp vec2 _1962;
                int _1887;
                uint _1839 = 0u;
                highp float _1853 = 100000002004087734272.0;
                for (; _1839 < _788; _1953 = _1259, _1853 = _1958, _1842 = _1960, _1841 = _1962, _1840 = _1887, _1839++)
                {
                    uint _1249 = _1197 + (_1839 / 2u);
                    highp vec4 _1265 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1249 & 2047u), int(_1249 >> uint(11)), 0).xy, 0));
                    highp vec2 _1255 = _1265.zw;
                    highp vec2 _1257 = _1265.xy;
                    bvec2 _1258 = bvec2((_1839 & 1u) != 0u);
                    _1259 = vec2(_1258.x ? _1255.x : _1257.x, _1258.y ? _1255.y : _1257.y);
                    highp vec2 _1111 = _1953 - _1259;
                    highp vec2 _1114 = _779 - _1259;
                    highp vec2 _1127 = _1114 - (_1111 * clamp(dot(_1114, _1111) / max(dot(_1111, _1111), 9.9999999600419720025001879548654e-13), 0.0, 1.0));
                    highp float _1130 = dot(_1127, _1127);
                    bool _1132 = _1130 < _1853;
                    _1958 = _1132 ? _1130 : _1853;
                    bvec2 _1959 = bvec2(_1132);
                    _1960 = vec2(_1959.x ? _1111.x : _1842.x, _1959.y ? _1111.y : _1842.y);
                    _1962 = vec2(_1959.x ? _1127.x : _1841.x, _1959.y ? _1127.y : _1841.y);
                    highp float _1141 = _779.y;
                    bool _1144 = _1141 >= _1259.y;
                    bool _1149 = _1141 < _1953.y;
                    bool _1160 = (_1111.x * _1114.y) > (_1111.y * _1114.x);
                    int _1855;
                    if ((_1144 && _1149) && _1160)
                    {
                        _1855 = _1840 + 1;
                    }
                    else
                    {
                        _1855 = _1840;
                    }
                    if (((!_1144) && (!_1149)) && (!_1160))
                    {
                        _1887 = _1855 - 1;
                    }
                    else
                    {
                        _1887 = _1855;
                    }
                }
                bool _1188 = _1840 != 0;
                highp float _1017 = length(_1841) * _795;
                if ((_1188 && (_954.z > 0.0)) && (_1017 < 0.5))
                {
                    highp vec2 _1037 = vec2(-_1842.y, _1842.x) * (0.100000001490116119384765625 / (_795 * max(length(_1842), 9.9999999747524270787835121154785e-07)));
                    bool _1039 = _1017 < 0.00999999977648258209228515625;
                    highp vec2 _1043 = _779 - _1037;
                    highp vec2 _1047 = _779 - (_1841 * 2.0);
                    bvec2 _1048 = bvec2(_1039);
                    highp vec2 _1049 = vec2(_1048.x ? _1043.x : _1047.x, _1048.y ? _1043.y : _1047.y);
                    highp vec4 _1424 = uintBitsToFloat(texelFetch(tables, _1227, 0));
                    highp vec2 _1414 = _1424.zw;
                    highp vec2 _1416 = _1424.xy;
                    int _1844;
                    highp vec2 _1952;
                    _1952 = vec2(_1209.x ? _1414.x : _1416.x, _1209.y ? _1414.y : _1416.y);
                    _1844 = 0;
                    highp vec2 _1467;
                    int _1894;
                    for (uint _1843 = 0u; _1843 < _788; _1952 = _1467, _1844 = _1894, _1843++)
                    {
                        uint _1457 = _1197 + (_1843 / 2u);
                        highp vec4 _1473 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1457 & 2047u), int(_1457 >> uint(11)), 0).xy, 0));
                        highp vec2 _1463 = _1473.zw;
                        highp vec2 _1465 = _1473.xy;
                        bvec2 _1466 = bvec2((_1843 & 1u) != 0u);
                        _1467 = vec2(_1466.x ? _1463.x : _1465.x, _1466.y ? _1463.y : _1465.y);
                        highp vec2 _1319 = _1952 - _1467;
                        highp vec2 _1322 = _1049 - _1467;
                        bool _1352 = _1049.y >= _1467.y;
                        bool _1357 = _1049.y < _1952.y;
                        bool _1368 = (_1319.x * _1322.y) > (_1319.y * _1322.x);
                        int _1850;
                        if ((_1352 && _1357) && _1368)
                        {
                            _1850 = _1844 + 1;
                        }
                        else
                        {
                            _1850 = _1844;
                        }
                        if (((!_1352) && (!_1357)) && (!_1368))
                        {
                            _1894 = _1850 - 1;
                        }
                        else
                        {
                            _1894 = _1850;
                        }
                    }
                    highp vec2 _1059 = _779 + _1037;
                    highp vec4 _1632 = uintBitsToFloat(texelFetch(tables, _1227, 0));
                    highp vec2 _1622 = _1632.zw;
                    highp vec2 _1624 = _1632.xy;
                    int _1846;
                    highp vec2 _1951;
                    _1951 = vec2(_1209.x ? _1622.x : _1624.x, _1209.y ? _1622.y : _1624.y);
                    _1846 = 0;
                    highp vec2 _1675;
                    int _1895;
                    for (uint _1845 = 0u; _1845 < _788; _1951 = _1675, _1846 = _1895, _1845++)
                    {
                        uint _1665 = _1197 + (_1845 / 2u);
                        highp vec4 _1681 = uintBitsToFloat(texelFetch(tables, ivec3(int(_1665 & 2047u), int(_1665 >> uint(11)), 0).xy, 0));
                        highp vec2 _1671 = _1681.zw;
                        highp vec2 _1673 = _1681.xy;
                        bvec2 _1674 = bvec2((_1845 & 1u) != 0u);
                        _1675 = vec2(_1674.x ? _1671.x : _1673.x, _1674.y ? _1671.y : _1673.y);
                        highp vec2 _1527 = _1951 - _1675;
                        highp vec2 _1530 = _1059 - _1675;
                        highp float _1557 = _1059.y;
                        bool _1560 = _1557 >= _1675.y;
                        bool _1565 = _1557 < _1951.y;
                        bool _1576 = (_1527.x * _1530.y) > (_1527.y * _1530.x);
                        int _1847;
                        if ((_1560 && _1565) && _1576)
                        {
                            _1847 = _1846 + 1;
                        }
                        else
                        {
                            _1847 = _1846;
                        }
                        if (((!_1560) && (!_1565)) && (!_1576))
                        {
                            _1895 = _1847 - 1;
                        }
                        else
                        {
                            _1895 = _1847;
                        }
                    }
                    if ((_1844 != 0) && ((!_1039) || (_1846 != 0)))
                    {
                        _1859 = 1.0;
                        break;
                    }
                }
                _1859 = clamp(0.5 + (_1188 ? _1017 : (-_1017)), 0.0, 1.0);
                break;
            } while(false);
            _1886 = _1836 * _1859;
        }
        else
        {
            highp vec2 _1714 = _927.zw * 0.5;
            highp vec2 _1720 = _779 - (_927.xy + _1714);
            highp float _1837;
            do
            {
                if (_1720.x < 0.0)
                {
                    _1837 = (_1720.y < 0.0) ? _781 : _954.w;
                    break;
                }
                _1837 = (_1720.y < 0.0) ? _954.y : _954.z;
                break;
            } while(false);
            highp vec2 _1768 = (abs(_1720) - _1714) + vec2(_1837);
            _1886 = _1836 * clamp(0.5 - (((length(max(_1768, vec2(0.0))) + min(max(_1768.x, _1768.y), 0.0)) - _1837) * (_863 * _740)), 0.0, 1.0);
        }
    }
    _entryPointOutput = v1 * (_703.x * _1836);
}

