#version 300 es
precision mediump float;
precision highp int;

layout(std140) uniform Tables
{
    uvec4 table_starts[2];
} _259;

uniform highp usampler2D tables;

in highp vec2 v0;
flat in highp vec4 v1;
flat in highp vec4 v2;
flat in highp vec4 v3;
flat in highp vec4 v4;
flat in highp vec4 v5;
flat in highp vec2 v6;
flat in highp vec3 v7;
flat in uvec3 v8;
flat in highp vec4 v9;
flat in highp vec4 v10;
layout(location = 0) out highp vec4 _entryPointOutput;

void main()
{
    highp vec4 _3355;
    do
    {
        bool _1312 = v8.x != 0u;
        highp vec2 _1329 = max(v3.xy - v0, (v0 - v3.xy) - v3.zw);
        highp float _3288;
        if ((max(_1329.x, _1329.y) * v6.y) < 1.0)
        {
            highp vec2 _1394 = v3.zw * 0.5;
            highp vec2 _1400 = v0 - (v3.xy + _1394);
            highp float _3287;
            do
            {
                if (_1400.x < 0.0)
                {
                    _3287 = (_1400.y < 0.0) ? v4.x : v4.w;
                    break;
                }
                _3287 = (_1400.y < 0.0) ? v4.y : v4.z;
                break;
            } while(false);
            highp vec2 _1448 = (abs(_1400) - _1394) + vec2(_3287);
            _3288 = clamp(0.5 - (((length(max(_1448, vec2(0.0))) + min(max(_1448.x, _1448.y), 0.0)) - _3287) * v6.y), 0.0, 1.0);
        }
        else
        {
            _3288 = 0.0;
        }
        if (_3288 == (_1312 ? 0.0 : 1.0))
        {
            _3355 = vec4(0.0);
            break;
        }
        highp float _3296;
        do
        {
            if ((v6.x * v6.y) < 0.25)
            {
                highp vec2 _1616 = v1.zw * 0.5;
                highp vec2 _1622 = v0 - (v1.xy + _1616);
                highp float _3295;
                do
                {
                    if (_1622.x < 0.0)
                    {
                        _3295 = (_1622.y < 0.0) ? v2.x : v2.w;
                        break;
                    }
                    _3295 = (_1622.y < 0.0) ? v2.y : v2.z;
                    break;
                } while(false);
                highp vec2 _1670 = (abs(_1622) - _1616) + vec2(_3295);
                _3296 = clamp(0.5 - (((length(max(_1670, vec2(0.0))) + min(max(_1670.x, _1670.y), 0.0)) - _3295) * v6.y), 0.0, 1.0);
                break;
            }
            highp vec2 _1517 = v1.zw * 0.5;
            highp vec2 _1525 = v0 - (v1.xy + _1517);
            if (v8.z == 2u)
            {
                bool _1798;
                highp vec2 _1704 = _1517 - abs(_1525);
                highp vec2 _1709 = _1704 * (0.707106769084930419921875 / v6.x);
                highp vec2 _1711 = abs(_1709);
                highp vec2 _1725 = vec2(1.0) + ((vec2(0.2783930003643035888671875) + ((vec2(0.23038899898529052734375) + ((_1711 * _1711) * 0.07810799777507781982421875)) * _1711)) * _1711);
                highp vec2 _1728 = _1725 * _1725;
                highp vec2 _1730 = sign(_1709);
                highp vec2 _1740 = vec2(0.5) + ((_1730 - (_1730 / (_1728 * _1728))) * 0.5);
                highp float _3292;
                do
                {
                    _1798 = _1525.x < 0.0;
                    if (_1798)
                    {
                        _3292 = (_1525.y < 0.0) ? v2.x : v2.w;
                        break;
                    }
                    _3292 = (_1525.y < 0.0) ? v2.y : v2.z;
                    break;
                } while(false);
                highp float _3293;
                do
                {
                    if (_1798)
                    {
                        _3293 = (_1525.y < 0.0) ? v10.x : v10.w;
                        break;
                    }
                    _3293 = (_1525.y < 0.0) ? v10.y : v10.z;
                    break;
                } while(false);
                highp vec2 _1753 = _1704 - vec2(0.22336600720882415771484375 * _3292);
                highp float _3294;
                do
                {
                    if (_1798)
                    {
                        _3294 = (_1525.y < 0.0) ? v9.x : v9.w;
                        break;
                    }
                    _3294 = (_1525.y < 0.0) ? v9.y : v9.z;
                    break;
                } while(false);
                _3296 = clamp((_1740.x * _1740.y) - ((_3294 * exp((-dot(_1753, _1753)) * _3293)) * (1.0 + (((((((-0.082731999456882476806640625) * _3292) * _3292) * _3293) * _3293) * _1753.x) * _1753.y))), 0.0, 1.0);
                break;
            }
            if (v8.z == 1u)
            {
                highp vec4 _1895 = vec4(_1525 + _1517, _1517 - _1525);
                highp vec4 _1900 = _1895 * (0.707106769084930419921875 / v6.x);
                highp vec4 _1972 = sign(_1900);
                highp vec4 _1974 = abs(_1900);
                highp vec4 _1988 = vec4(1.0) + ((vec4(0.2783930003643035888671875) + ((vec4(0.23038899898529052734375) + ((_1974 * _1974) * 0.07810799777507781982421875)) * _1974)) * _1974);
                highp vec4 _1991 = _1988 * _1988;
                highp vec4 _1998 = _1972 - (_1972 / (_1991 * _1991));
                highp vec4 _1918 = v2 * 0.22336600720882415771484375;
                highp vec4 _1919 = _1895.xzzx - _1918;
                highp vec4 _1925 = _1895.yyww - _1918;
                _3296 = clamp(((0.25 * (_1998.x + _1998.z)) * (_1998.y + _1998.w)) - dot((v9 * exp((-((_1919 * _1919) + (_1925 * _1925))) * v10)) * (vec4(1.0) + ((((((v2 * (-0.082731999456882476806640625)) * v2) * v10) * v10) * _1919) * _1925)), vec4(1.0)), 0.0, 1.0);
                break;
            }
            highp float _1545 = _1525.y;
            highp float _1547 = _1517.y;
            highp float _1548 = _1545 - _1547;
            highp float _1553 = _1545 + _1547;
            highp float _1558 = clamp((-3.0) * v6.x, _1548, _1553);
            highp float _1566 = clamp(3.0 * v6.x, _1548, _1553) - _1558;
            highp float _1567 = _1566 * 0.25;
            highp float _1571 = _1558 + (_1566 * 0.125);
            highp float _3290;
            _3290 = 0.0;
            int _3289 = 0;
            highp float _3291 = _1571;
            for (; _3289 < 4; )
            {
                highp float _1580 = _1545 - _3291;
                bvec2 _2012 = bvec2(_1580 < 0.0);
                highp vec2 _2013 = vec2(_2012.x ? v2.xy.x : v2.wz.x, _2012.y ? v2.xy.y : v2.wz.y);
                highp vec2 _2023 = min((vec2(_1547) - _2013) - vec2(abs(_1580)), vec2(0.0));
                highp vec2 _2038 = (vec2(_1517.x) - _2013) + sqrt(max(vec2(0.0), (_2013 * _2013) - (_2023 * _2023)));
                highp vec4 _2051 = (vec2(_1525.x) + vec2(-_2038.y, _2038.x)).xyxy * (0.707106769084930419921875 / v6.x);
                highp vec4 _2068 = sign(_2051);
                highp vec4 _2070 = abs(_2051);
                highp vec4 _2084 = vec4(1.0) + ((vec4(0.2783930003643035888671875) + ((vec4(0.23038899898529052734375) + ((_2070 * _2070) * 0.07810799777507781982421875)) * _2070)) * _2070);
                highp vec4 _2087 = _2084 * _2084;
                highp vec2 _2056 = vec2(0.5) + ((_2068 - (_2068 / (_2087 * _2087))).xy * 0.5);
                highp float _2099 = _3291 * _3291;
                _3291 += _1567;
                _3290 += (((_2056.y - _2056.x) * (exp((-_2099) / ((2.0 * v6.x) * v6.x)) / (2.5066282749176025390625 * v6.x))) * _1567);
                _3289++;
                continue;
            }
            _3296 = _3290;
            break;
        } while(false);
        highp float _2132 = abs(v7.x);
        highp vec2 _2225 = (gl_FragCoord.xy / vec2(_2132, v7.x)) + v7.yz;
        highp float _3305;
        _3305 = 1.0;
        uint _2251;
        highp float _3356;
        for (uint _3303 = 0u, _3304 = v8.y; (_3303 < 64u) && (_3304 != 0u); _3305 = _3356, _3304 = _2251, _3303++)
        {
            uint _2239 = _259.table_starts[1].y + (_3304 * 4u);
            uint _2241 = _2239 + 1u;
            uvec4 _2286 = texelFetch(tables, ivec3(int(_2241 & 2047u), int(_2241 >> uint(11)), 0).xy, 0);
            highp vec4 _2292 = uintBitsToFloat(texelFetch(tables, ivec3(int(_2239 & 2047u), int(_2239 >> uint(11)), 0).xy, 0));
            _2251 = _2286.z;
            highp float _2255 = uintBitsToFloat(_2286.w);
            uint _2258 = _2239 + 2u;
            highp vec4 _2319 = uintBitsToFloat(texelFetch(tables, ivec3(int(_2258 & 2047u), int(_2258 >> uint(11)), 0).xy, 0));
            uint _2262 = _2239 + 3u;
            highp vec4 _2346 = uintBitsToFloat(texelFetch(tables, ivec3(int(_2262 & 2047u), int(_2262 >> uint(11)), 0).xy, 0));
            highp float _2149 = _2225.x;
            highp float _2154 = _2225.y;
            highp vec2 _2171 = vec2((_2292.x * _2149) + (_2292.z * _2154), (_2292.y * _2149) + (_2292.w * _2154)) + uintBitsToFloat(_2286.xy);
            highp float _2173 = _2346.x;
            if (_2173 < 0.0)
            {
                uint _2180 = uint(_2346.y);
                highp float _2187 = _2255 * _2132;
                highp float _3328;
                do
                {
                    if (_2180 < 3u)
                    {
                        _3328 = 0.0;
                        break;
                    }
                    uint _2489 = _2180 - 1u;
                    uint _2589 = _259.table_starts[1].y + ((_3304 + 1u) * 4u);
                    uint _2592 = _2589 + (_2489 / 2u);
                    ivec2 _2619 = ivec3(int(_2592 & 2047u), int(_2592 >> uint(11)), 0).xy;
                    highp vec4 _2608 = uintBitsToFloat(texelFetch(tables, _2619, 0));
                    highp vec2 _2598 = _2608.zw;
                    highp vec2 _2600 = _2608.xy;
                    bvec2 _2601 = bvec2((_2489 & 1u) != 0u);
                    int _3309;
                    highp vec2 _3310;
                    highp vec2 _3311;
                    highp vec2 _3472;
                    _3472 = vec2(_2601.x ? _2598.x : _2600.x, _2601.y ? _2598.y : _2600.y);
                    _3311 = vec2(1.0, 0.0);
                    _3310 = vec2(0.0);
                    _3309 = 0;
                    highp vec2 _2651;
                    highp float _3477;
                    highp vec2 _3479;
                    highp vec2 _3481;
                    int _3357;
                    uint _3308 = 0u;
                    highp float _3322 = 100000002004087734272.0;
                    for (; _3308 < _2180; _3472 = _2651, _3322 = _3477, _3311 = _3479, _3310 = _3481, _3309 = _3357, _3308++)
                    {
                        uint _2641 = _2589 + (_3308 / 2u);
                        highp vec4 _2657 = uintBitsToFloat(texelFetch(tables, ivec3(int(_2641 & 2047u), int(_2641 >> uint(11)), 0).xy, 0));
                        highp vec2 _2647 = _2657.zw;
                        highp vec2 _2649 = _2657.xy;
                        bvec2 _2650 = bvec2((_3308 & 1u) != 0u);
                        _2651 = vec2(_2650.x ? _2647.x : _2649.x, _2650.y ? _2647.y : _2649.y);
                        highp vec2 _2503 = _3472 - _2651;
                        highp vec2 _2506 = _2171 - _2651;
                        highp vec2 _2519 = _2506 - (_2503 * clamp(dot(_2506, _2503) / max(dot(_2503, _2503), 9.9999999600419720025001879548654e-13), 0.0, 1.0));
                        highp float _2522 = dot(_2519, _2519);
                        bool _2524 = _2522 < _3322;
                        _3477 = _2524 ? _2522 : _3322;
                        bvec2 _3478 = bvec2(_2524);
                        _3479 = vec2(_3478.x ? _2503.x : _3311.x, _3478.y ? _2503.y : _3311.y);
                        _3481 = vec2(_3478.x ? _2519.x : _3310.x, _3478.y ? _2519.y : _3310.y);
                        highp float _2533 = _2171.y;
                        bool _2536 = _2533 >= _2651.y;
                        bool _2541 = _2533 < _3472.y;
                        bool _2552 = (_2503.x * _2506.y) > (_2503.y * _2506.x);
                        int _3324;
                        if ((_2536 && _2541) && _2552)
                        {
                            _3324 = _3309 + 1;
                        }
                        else
                        {
                            _3324 = _3309;
                        }
                        if (((!_2536) && (!_2541)) && (!_2552))
                        {
                            _3357 = _3324 - 1;
                        }
                        else
                        {
                            _3357 = _3324;
                        }
                    }
                    bool _2580 = _3309 != 0;
                    highp float _2409 = length(_3310) * _2187;
                    if ((_2580 && (_2346.z > 0.0)) && (_2409 < 0.5))
                    {
                        highp vec2 _2429 = vec2(-_3311.y, _3311.x) * (0.100000001490116119384765625 / (_2187 * max(length(_3311), 9.9999999747524270787835121154785e-07)));
                        bool _2431 = _2409 < 0.00999999977648258209228515625;
                        highp vec2 _2435 = _2171 - _2429;
                        highp vec2 _2439 = _2171 - (_3310 * 2.0);
                        bvec2 _2440 = bvec2(_2431);
                        highp vec2 _2441 = vec2(_2440.x ? _2435.x : _2439.x, _2440.y ? _2435.y : _2439.y);
                        highp vec4 _2816 = uintBitsToFloat(texelFetch(tables, _2619, 0));
                        highp vec2 _2806 = _2816.zw;
                        highp vec2 _2808 = _2816.xy;
                        int _3313;
                        highp vec2 _3471;
                        _3471 = vec2(_2601.x ? _2806.x : _2808.x, _2601.y ? _2806.y : _2808.y);
                        _3313 = 0;
                        highp vec2 _2859;
                        int _3364;
                        for (uint _3312 = 0u; _3312 < _2180; _3471 = _2859, _3313 = _3364, _3312++)
                        {
                            uint _2849 = _2589 + (_3312 / 2u);
                            highp vec4 _2865 = uintBitsToFloat(texelFetch(tables, ivec3(int(_2849 & 2047u), int(_2849 >> uint(11)), 0).xy, 0));
                            highp vec2 _2855 = _2865.zw;
                            highp vec2 _2857 = _2865.xy;
                            bvec2 _2858 = bvec2((_3312 & 1u) != 0u);
                            _2859 = vec2(_2858.x ? _2855.x : _2857.x, _2858.y ? _2855.y : _2857.y);
                            highp vec2 _2711 = _3471 - _2859;
                            highp vec2 _2714 = _2441 - _2859;
                            bool _2744 = _2441.y >= _2859.y;
                            bool _2749 = _2441.y < _3471.y;
                            bool _2760 = (_2711.x * _2714.y) > (_2711.y * _2714.x);
                            int _3319;
                            if ((_2744 && _2749) && _2760)
                            {
                                _3319 = _3313 + 1;
                            }
                            else
                            {
                                _3319 = _3313;
                            }
                            if (((!_2744) && (!_2749)) && (!_2760))
                            {
                                _3364 = _3319 - 1;
                            }
                            else
                            {
                                _3364 = _3319;
                            }
                        }
                        highp vec2 _2451 = _2171 + _2429;
                        highp vec4 _3024 = uintBitsToFloat(texelFetch(tables, _2619, 0));
                        highp vec2 _3014 = _3024.zw;
                        highp vec2 _3016 = _3024.xy;
                        int _3315;
                        highp vec2 _3470;
                        _3470 = vec2(_2601.x ? _3014.x : _3016.x, _2601.y ? _3014.y : _3016.y);
                        _3315 = 0;
                        highp vec2 _3067;
                        int _3365;
                        for (uint _3314 = 0u; _3314 < _2180; _3470 = _3067, _3315 = _3365, _3314++)
                        {
                            uint _3057 = _2589 + (_3314 / 2u);
                            highp vec4 _3073 = uintBitsToFloat(texelFetch(tables, ivec3(int(_3057 & 2047u), int(_3057 >> uint(11)), 0).xy, 0));
                            highp vec2 _3063 = _3073.zw;
                            highp vec2 _3065 = _3073.xy;
                            bvec2 _3066 = bvec2((_3314 & 1u) != 0u);
                            _3067 = vec2(_3066.x ? _3063.x : _3065.x, _3066.y ? _3063.y : _3065.y);
                            highp vec2 _2919 = _3470 - _3067;
                            highp vec2 _2922 = _2451 - _3067;
                            highp float _2949 = _2451.y;
                            bool _2952 = _2949 >= _3067.y;
                            bool _2957 = _2949 < _3470.y;
                            bool _2968 = (_2919.x * _2922.y) > (_2919.y * _2922.x);
                            int _3316;
                            if ((_2952 && _2957) && _2968)
                            {
                                _3316 = _3315 + 1;
                            }
                            else
                            {
                                _3316 = _3315;
                            }
                            if (((!_2952) && (!_2957)) && (!_2968))
                            {
                                _3365 = _3316 - 1;
                            }
                            else
                            {
                                _3365 = _3316;
                            }
                        }
                        if ((_3313 != 0) && ((!_2431) || (_3315 != 0)))
                        {
                            _3328 = 1.0;
                            break;
                        }
                    }
                    _3328 = clamp(0.5 + (_2580 ? _2409 : (-_2409)), 0.0, 1.0);
                    break;
                } while(false);
                _3356 = _3305 * _3328;
            }
            else
            {
                highp vec2 _3106 = _2319.zw * 0.5;
                highp vec2 _3112 = _2171 - (_2319.xy + _3106);
                highp float _3306;
                do
                {
                    if (_3112.x < 0.0)
                    {
                        _3306 = (_3112.y < 0.0) ? _2173 : _2346.w;
                        break;
                    }
                    _3306 = (_3112.y < 0.0) ? _2346.y : _2346.z;
                    break;
                } while(false);
                highp vec2 _3160 = (abs(_3112) - _3106) + vec2(_3306);
                _3356 = _3305 * clamp(0.5 - (((length(max(_3160, vec2(0.0))) + min(max(_3160.x, _3160.y), 0.0)) - _3306) * (_2255 * _2132)), 0.0, 1.0);
            }
        }
        _3355 = v5 * ((_1312 ? ((1.0 - _3296) * _3288) : (_3296 * (1.0 - _3288))) * _3305);
        break;
    } while(false);
    _entryPointOutput = _3355;
}

