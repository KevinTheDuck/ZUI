#version 300 es
precision mediump float;
precision highp int;

vec4 _5268;

layout(std140) uniform Tables
{
    uvec4 table_starts[2];
} _299;

uniform highp usampler2D tables;

in highp vec2 v0;
flat in highp vec4 v1;
flat in highp vec4 v2;
flat in highp vec4 v3;
flat in highp vec4 v4;
flat in highp vec4 v5;
flat in highp vec4 v6;
flat in uvec4 v7;
flat in highp vec2 v8;
flat in highp vec4 v9;
flat in highp vec3 v10;
flat in highp vec4 v11;
flat in highp vec4 v12;
flat in highp vec4 v13;
layout(location = 0) out highp vec4 _entryPointOutput;

void main()
{
    highp vec2 _2202 = v1.zw * 0.5;
    highp vec2 _2208 = v0 - (v1.xy + _2202);
    highp float _5248;
    do
    {
        if (_2208.x < 0.0)
        {
            _5248 = (_2208.y < 0.0) ? v5.x : v5.w;
            break;
        }
        _5248 = (_2208.y < 0.0) ? v5.y : v5.z;
        break;
    } while(false);
    highp vec2 _2256 = (abs(_2208) - _2202) + vec2(_5248);
    highp vec4 _2298 = vec4(v1.xy + vec2(v4.w, v4.x), max(v1.zw - vec2(v4.y + v4.w, v4.x + v4.z), vec2(0.0)));
    highp vec4 _5276;
    if ((v7.x & 65535u) != 0u)
    {
        highp vec2 _2007 = (v0 - _2298.xy) - v9.xy;
        highp vec2 _2015 = _2298.zw;
        bvec2 _2016 = bvec2(v9.z > 0.0);
        highp vec2 _2018 = max(vec2(_2016.x ? v9.zw.x : _2015.x, _2016.y ? v9.zw.y : _2015.y), vec2(0.001000000047497451305389404296875));
        highp vec2 _2026 = _2007 - (floor(_2007 / _2018) * _2018);
        highp vec4 _5262;
        do
        {
            highp float _5249;
            if ((v7.x & 255u) == 1u)
            {
                highp vec2 _2330 = v6.zw - v6.xy;
                _5249 = dot(_2026 - v6.xy, _2330) / max(dot(_2330, _2330), 9.9999999747524270787835121154785e-07);
            }
            else
            {
                _5249 = length((_2026 - v6.xy) / max(v6.zw, vec2(9.9999999747524270787835121154785e-07)));
            }
            highp float _5250;
            if ((v7.x & 256u) != 0u)
            {
                uint _2460 = (_299.table_starts[1].z + (v7.y * 2u)) + 1u;
                highp vec4 _2496 = uintBitsToFloat(texelFetch(tables, ivec3(int(_2460 & 2047u), int(_2460 >> uint(11)), 0).xy, 0));
                highp float _2359 = _2496.x;
                uint _2533 = (_299.table_starts[1].z + (((v7.y + v7.z) - 1u) * 2u)) + 1u;
                highp float _2367 = uintBitsToFloat(texelFetch(tables, ivec3(int(_2533 & 2047u), int(_2533 >> uint(11)), 0).xy, 0)).x - _2359;
                highp float _5251;
                if (_2367 > 0.0)
                {
                    _5251 = _2359 + (fract((_5249 - _2359) / _2367) * _2367);
                }
                else
                {
                    _5251 = _5249;
                }
                _5250 = _5251;
            }
            else
            {
                _5250 = _5249;
            }
            uint _2601 = _299.table_starts[1].z + (v7.y * 2u);
            highp vec4 _2615 = uintBitsToFloat(texelFetch(tables, ivec3(int(_2601 & 2047u), int(_2601 >> uint(11)), 0).xy, 0));
            highp float _2669 = _2615.w;
            highp vec4 _2676 = vec4(_2615.xyz * _2669, _2669);
            uint _2692 = _2601 + 1u;
            highp vec4 _2728 = uintBitsToFloat(texelFetch(tables, ivec3(int(_2692 & 2047u), int(_2692 >> uint(11)), 0).xy, 0));
            highp float _2389 = _2728.x;
            if (_5250 <= _2389)
            {
                _5262 = _2676;
                break;
            }
            highp vec4 _5255;
            _5255 = _2676;
            highp float _2412;
            highp vec4 _2835;
            bool _5256;
            highp vec4 _5263;
            uint _5252 = 1u;
            highp float _5253 = _2389;
            for (;;)
            {
                if (_5252 < v7.z)
                {
                    uint _2760 = _299.table_starts[1].z + ((v7.y + _5252) * 2u);
                    highp vec4 _2774 = uintBitsToFloat(texelFetch(tables, ivec3(int(_2760 & 2047u), int(_2760 >> uint(11)), 0).xy, 0));
                    uint _2765 = _2760 + 1u;
                    highp float _2828 = _2774.w;
                    _2835 = vec4(_2774.xyz * _2828, _2828);
                    _2412 = max(uintBitsToFloat(texelFetch(tables, ivec3(int(_2765 & 2047u), int(_2765 >> uint(11)), 0).xy, 0)).x, _5253);
                    if (_5250 <= _2412)
                    {
                        _5263 = mix(_5255, _2835, vec4((_2412 > _5253) ? ((_5250 - _5253) / (_2412 - _5253)) : 1.0));
                        _5256 = true;
                        break;
                    }
                    _5253 = _2412;
                    _5252++;
                    _5255 = _2835;
                    continue;
                }
                else
                {
                    _5263 = _5268;
                    _5256 = false;
                    break;
                }
            }
            if (_5256)
            {
                _5262 = _5263;
                break;
            }
            _5262 = _5255;
            break;
        } while(false);
        _5276 = _5262 + (v2 * (1.0 - _5262.w));
    }
    else
    {
        _5276 = v2;
    }
    highp vec4 _5296;
    if (any(greaterThan(v4, vec4(0.0))))
    {
        highp vec4 _2861 = max(v5 - vec4(max(v4.w, v4.x), max(v4.x, v4.y), max(v4.y, v4.z), max(v4.z, v4.w)), vec4(0.0));
        highp vec2 _2873 = _2298.zw * 0.5;
        highp vec2 _2879 = v0 - (_2298.xy + _2873);
        highp float _5277;
        do
        {
            if (_2879.x < 0.0)
            {
                _5277 = (_2879.y < 0.0) ? _2861.x : _2861.w;
                break;
            }
            _5277 = (_2879.y < 0.0) ? _2861.y : _2861.z;
            break;
        } while(false);
        highp vec2 _2927 = (abs(_2879) - _2873) + vec2(_5277);
        highp float _2070 = (v4.x > 0.0) ? ((v0.y - v1.y) / v4.x) : 1000000000.0;
        highp float _2085 = (v4.y > 0.0) ? (((v1.x + v1.z) - v0.x) / v4.y) : 1000000000.0;
        highp float _2100 = (v4.z > 0.0) ? (((v1.y + v1.w) - v0.y) / v4.z) : 1000000000.0;
        bool _2118 = _2085 < _2070;
        bvec4 _5590 = bvec4(_2118);
        highp vec4 _5591 = vec4(_5590.x ? v11.x : v3.x, _5590.y ? v11.y : v3.y, _5590.z ? v11.z : v3.z, _5590.w ? v11.w : v3.w);
        highp float _5593 = _2118 ? _2085 : _2070;
        bool _2126 = _2100 < _5593;
        bvec4 _5594 = bvec4(_2126);
        highp vec4 _5595 = vec4(_5594.x ? v12.x : _5591.x, _5594.y ? v12.y : _5591.y, _5594.z ? v12.z : _5591.z, _5594.w ? v12.w : _5591.w);
        bool _2134 = ((v4.w > 0.0) ? ((v0.x - v1.x) / v4.w) : 1000000000.0) < (_2126 ? _2100 : _5593);
        bvec4 _5598 = bvec4(_2134);
        highp vec4 _5599 = vec4(_5598.x ? v13.x : _5595.x, _5598.y ? v13.y : _5595.y, _5598.z ? v13.z : _5595.z, _5598.w ? v13.w : _5595.w);
        uint _5600 = _2134 ? 3u : (_2126 ? 2u : uint(_2118));
        uint _2145 = (v7.x >> (16u + (_5600 * 2u))) & 3u;
        highp vec4 _5584;
        if (_2145 != 0u)
        {
            highp float _5286;
            do
            {
                if (_2145 == 3u)
                {
                    highp vec4 _2995 = v4 * vec4(0.3333333432674407958984375);
                    highp float _3125 = _2995.w;
                    highp float _3127 = _2995.x;
                    highp float _3133 = _2995.y;
                    highp float _3140 = _2995.z;
                    highp vec4 _3149 = vec4(v1.xy + vec2(_3125, _3127), max(v1.zw - vec2(_3133 + _3125, _3127 + _3140), vec2(0.0)));
                    highp vec4 _3175 = max(v5 - vec4(max(_3125, _3127), max(_3127, _3133), max(_3133, _3140), max(_3140, _3125)), vec4(0.0));
                    highp vec2 _3187 = _3149.zw * 0.5;
                    highp vec2 _3193 = v0 - (_3149.xy + _3187);
                    highp float _5284;
                    do
                    {
                        if (_3193.x < 0.0)
                        {
                            _5284 = (_3193.y < 0.0) ? _3175.x : _3175.w;
                            break;
                        }
                        _5284 = (_3193.y < 0.0) ? _3175.y : _3175.z;
                        break;
                    } while(false);
                    highp vec2 _3241 = (abs(_3193) - _3187) + vec2(_5284);
                    highp vec4 _3008 = _2995 * 2.0;
                    highp float _3259 = _3008.w;
                    highp float _3261 = _3008.x;
                    highp float _3267 = _3008.y;
                    highp float _3274 = _3008.z;
                    highp vec4 _3283 = vec4(v1.xy + vec2(_3259, _3261), max(v1.zw - vec2(_3267 + _3259, _3261 + _3274), vec2(0.0)));
                    highp vec4 _3309 = max(v5 - vec4(max(_3259, _3261), max(_3261, _3267), max(_3267, _3274), max(_3274, _3259)), vec4(0.0));
                    highp vec2 _3321 = _3283.zw * 0.5;
                    highp vec2 _3327 = v0 - (_3283.xy + _3321);
                    highp float _5285;
                    do
                    {
                        if (_3327.x < 0.0)
                        {
                            _5285 = (_3327.y < 0.0) ? _3309.x : _3309.w;
                            break;
                        }
                        _5285 = (_3327.y < 0.0) ? _3309.y : _3309.z;
                        break;
                    } while(false);
                    highp vec2 _3375 = (abs(_3327) - _3321) + vec2(_5285);
                    _5286 = clamp((1.0 - clamp(0.5 - (((length(max(_3241, vec2(0.0))) + min(max(_3241.x, _3241.y), 0.0)) - _5284) * v8.x), 0.0, 1.0)) + clamp(0.5 - (((length(max(_3375, vec2(0.0))) + min(max(_3375.x, _3375.y), 0.0)) - _5285) * v8.x), 0.0, 1.0), 0.0, 1.0);
                    break;
                }
                bool _3022 = _5600 == 0u;
                bool _3026 = _5600 == 1u;
                bool _3030 = _5600 == 2u;
                highp float _3037 = _3022 ? v4.x : (_3026 ? v4.y : (_3030 ? v4.z : v4.w));
                if (any(greaterThan(v5, vec4(0.0))))
                {
                    highp vec4 _3043 = v4 * 0.5;
                    highp float _3393 = _3043.w;
                    highp float _3395 = _3043.x;
                    highp float _3401 = _3043.y;
                    highp float _3408 = _3043.z;
                    highp vec2 _3412 = max(v1.zw - vec2(_3401 + _3393, _3395 + _3408), vec2(0.0));
                    highp float _3415 = _3412.x;
                    highp float _3416 = _3412.y;
                    highp vec4 _3443 = max(v5 - vec4(max(_3393, _3395), max(_3395, _3401), max(_3401, _3408), max(_3408, _3393)), vec4(0.0));
                    highp vec3 _5283;
                    do
                    {
                        highp vec2 _3464 = v0 - vec4(v1.xy + vec2(_3393, _3395), _3415, _3416).xy;
                        highp float _3471 = _3443.x;
                        highp float _3474 = _3443.y;
                        highp float _3475 = (_3415 - _3471) - _3474;
                        highp float _3481 = _3443.z;
                        highp float _3486 = _3415 - _3481;
                        highp float _3488 = _3443.w;
                        highp float _3493 = _3416 - _3488;
                        highp float _3501 = _3475 + (1.5707962512969970703125 * _3474);
                        highp float _3504 = _3501 + ((_3416 - _3474) - _3481);
                        highp float _3508 = _3504 + (1.5707962512969970703125 * _3481);
                        highp float _3511 = _3508 + (_3486 - _3488);
                        highp float _3515 = _3511 + (1.5707962512969970703125 * _3488);
                        highp float _3518 = _3515 + (_3493 - _3471);
                        highp float _3522 = _3518 + (1.5707962512969970703125 * _3471);
                        highp float _3524 = _3464.x;
                        highp float _3529 = _3464.y;
                        if ((_3524 < _3471) && (_3529 < _3471))
                        {
                            highp vec2 _3539 = vec2(_3471) - _3464;
                            _5283 = vec3(_3518 + (_3471 * atan(_3539.y, _3539.x)), length(_3539) - _3471, _3522);
                            break;
                        }
                        highp float _3565 = _3415 - _3474;
                        if ((_3524 > _3565) && (_3529 < _3474))
                        {
                            highp float _3580 = _3524 - _3565;
                            highp float _3585 = _3474 - _3529;
                            _5283 = vec3(_3475 + (_3474 * atan(_3580, _3585)), length(vec2(_3580, _3585)) - _3474, _3522);
                            break;
                        }
                        highp float _3617 = _3416 - _3481;
                        if ((_3524 > _3486) && (_3529 > _3617))
                        {
                            highp float _3627 = _3524 - _3486;
                            highp float _3634 = _3529 - _3617;
                            _5283 = vec3(_3504 + (_3481 * atan(_3634, _3627)), length(vec2(_3627, _3634)) - _3481, _3522);
                            break;
                        }
                        if ((_3524 < _3488) && (_3529 > _3493))
                        {
                            highp float _3674 = _3488 - _3524;
                            highp float _3681 = _3529 - _3493;
                            _5283 = vec3(_3511 + (_3488 * atan(_3674, _3681)), length(vec2(_3674, _3681)) - _3488, _3522);
                            break;
                        }
                        if (_3022)
                        {
                            _5283 = vec3(_3524 - _3471, -_3529, _3522);
                            break;
                        }
                        if (_3026)
                        {
                            _5283 = vec3((_3501 + _3529) - _3474, _3524 - _3415, _3522);
                            break;
                        }
                        if (_3030)
                        {
                            _5283 = vec3(((_3508 + _3415) - _3481) - _3524, _3529 - _3416, _3522);
                            break;
                        }
                        _5283 = vec3(((_3515 + _3416) - _3488) - _3529, -_3524, _3522);
                        break;
                    } while(false);
                    bool _3054 = _2145 == 1u;
                    bool _3784 = (_3037 * v8.x) >= 3.0;
                    bool _3786 = !_3054;
                    highp float _3790 = 2.0 * _3037;
                    highp float _3794 = _3786 ? _3037 : (_3784 ? _3790 : (3.0 * _3037));
                    highp float _3802 = (_3786 || _3784) ? _3037 : _3790;
                    highp float _3860 = floor(_5283.z / (_3794 + _3802));
                    highp float _3875 = (_3860 > 0.0) ? ((_5283.z - (_3860 * _3794)) / _3860) : 1000000000.0;
                    highp float _3877 = _3860 + 1.0;
                    highp float _3888 = (_3877 > 0.0) ? ((_5283.z - (_3877 * _3794)) / _3877) : (-1.0);
                    highp float _3905 = _3794 + (((_3888 <= 0.0) || (abs(_3875 - _3802) < abs(_3888 - _3802))) ? _3875 : _3888);
                    highp float _3812 = _3794 * 0.5;
                    highp float _3816 = _5283.x - (_3786 ? 0.0 : _3812);
                    highp float _3824 = _3816 - (roundEven(_3816 / _3905) * _3905);
                    _5286 = clamp(0.5 - ((_3054 ? (abs(_3824) - _3812) : (length(vec2(_3824, _5283.y)) - (_3037 * 0.5))) * v8.x), 0.0, 1.0);
                    break;
                }
                highp vec2 _3068 = v0 - v1.xy;
                bool _3073 = _3022 || _3030;
                highp float _3077 = _3068.y;
                highp float _3083 = _3068.x;
                bool _3098 = _2145 == 1u;
                highp float _3107 = _3037 * 0.5;
                highp float _3114 = _3073 ? v1.z : v1.w;
                bool _3921 = (_3037 * v8.x) >= 3.0;
                bool _3923 = !_3098;
                highp float _3927 = 2.0 * _3037;
                highp float _3931 = _3923 ? _3037 : (_3921 ? _3927 : (3.0 * _3037));
                highp float _3939 = (_3923 || _3921) ? _3037 : _3927;
                highp float _3997 = floor((_3114 + _3939) / (_3931 + _3939));
                highp float _4001 = _3997 - 1.0;
                highp float _4012 = (_4001 > 0.0) ? ((_3114 - (_3997 * _3931)) / _4001) : 1000000000.0;
                highp float _4025 = (_3997 > 0.0) ? ((_3114 - ((_3997 + 1.0) * _3931)) / _3997) : (-1.0);
                highp float _4042 = _3931 + (((_4025 <= 0.0) || (abs(_4012 - _3939) < abs(_4025 - _3939))) ? _4012 : _4025);
                highp float _3949 = _3931 * 0.5;
                highp float _3953 = (_3073 ? _3083 : _3077) - _3949;
                highp float _3961 = _3953 - (roundEven(_3953 / _4042) * _4042);
                _5286 = clamp(0.5 - ((_3098 ? (abs(_3961) - _3949) : (length(vec2(_3961, (_3022 ? _3077 : (_3026 ? (v1.z - _3083) : (_3030 ? (v1.w - _3077) : _3083))) - _3107)) - _3107)) * v8.x), 0.0, 1.0);
                break;
            } while(false);
            _5584 = _5599 * _5286;
        }
        else
        {
            _5584 = _5599;
        }
        _5296 = mix(_5584 + (_5276 * (1.0 - _5584.w)), _5276, vec4(clamp(0.5 - (((length(max(_2927, vec2(0.0))) + min(max(_2927.x, _2927.y), 0.0)) - _5277) * v8.x), 0.0, 1.0)));
    }
    else
    {
        _5296 = _5276;
    }
    highp float _4065 = abs(v10.x);
    highp vec2 _4158 = (gl_FragCoord.xy / vec2(_4065, v10.x)) + v10.yz;
    highp float _5299;
    _5299 = 1.0;
    uint _4184;
    highp float _5349;
    for (uint _5297 = 0u, _5298 = v7.w; (_5297 < 64u) && (_5298 != 0u); _5299 = _5349, _5298 = _4184, _5297++)
    {
        uint _4172 = _299.table_starts[1].y + (_5298 * 4u);
        uint _4174 = _4172 + 1u;
        uvec4 _4219 = texelFetch(tables, ivec3(int(_4174 & 2047u), int(_4174 >> uint(11)), 0).xy, 0);
        highp vec4 _4225 = uintBitsToFloat(texelFetch(tables, ivec3(int(_4172 & 2047u), int(_4172 >> uint(11)), 0).xy, 0));
        _4184 = _4219.z;
        highp float _4188 = uintBitsToFloat(_4219.w);
        uint _4191 = _4172 + 2u;
        highp vec4 _4252 = uintBitsToFloat(texelFetch(tables, ivec3(int(_4191 & 2047u), int(_4191 >> uint(11)), 0).xy, 0));
        uint _4195 = _4172 + 3u;
        highp vec4 _4279 = uintBitsToFloat(texelFetch(tables, ivec3(int(_4195 & 2047u), int(_4195 >> uint(11)), 0).xy, 0));
        highp float _4082 = _4158.x;
        highp float _4087 = _4158.y;
        highp vec2 _4104 = vec2((_4225.x * _4082) + (_4225.z * _4087), (_4225.y * _4082) + (_4225.w * _4087)) + uintBitsToFloat(_4219.xy);
        highp float _4106 = _4279.x;
        if (_4106 < 0.0)
        {
            uint _4113 = uint(_4279.y);
            highp float _4120 = _4188 * _4065;
            highp float _5322;
            do
            {
                if (_4113 < 3u)
                {
                    _5322 = 0.0;
                    break;
                }
                uint _4422 = _4113 - 1u;
                uint _4522 = _299.table_starts[1].y + ((_5298 + 1u) * 4u);
                uint _4525 = _4522 + (_4422 / 2u);
                ivec2 _4552 = ivec3(int(_4525 & 2047u), int(_4525 >> uint(11)), 0).xy;
                highp vec4 _4541 = uintBitsToFloat(texelFetch(tables, _4552, 0));
                highp vec2 _4531 = _4541.zw;
                highp vec2 _4533 = _4541.xy;
                bvec2 _4534 = bvec2((_4422 & 1u) != 0u);
                int _5303;
                highp vec2 _5304;
                highp vec2 _5305;
                highp vec2 _5587;
                _5587 = vec2(_4534.x ? _4531.x : _4533.x, _4534.y ? _4531.y : _4533.y);
                _5305 = vec2(1.0, 0.0);
                _5304 = vec2(0.0);
                _5303 = 0;
                highp vec2 _4584;
                highp float _5601;
                highp vec2 _5603;
                highp vec2 _5605;
                int _5350;
                uint _5302 = 0u;
                highp float _5316 = 100000002004087734272.0;
                for (; _5302 < _4113; _5587 = _4584, _5316 = _5601, _5305 = _5603, _5304 = _5605, _5303 = _5350, _5302++)
                {
                    uint _4574 = _4522 + (_5302 / 2u);
                    highp vec4 _4590 = uintBitsToFloat(texelFetch(tables, ivec3(int(_4574 & 2047u), int(_4574 >> uint(11)), 0).xy, 0));
                    highp vec2 _4580 = _4590.zw;
                    highp vec2 _4582 = _4590.xy;
                    bvec2 _4583 = bvec2((_5302 & 1u) != 0u);
                    _4584 = vec2(_4583.x ? _4580.x : _4582.x, _4583.y ? _4580.y : _4582.y);
                    highp vec2 _4436 = _5587 - _4584;
                    highp vec2 _4439 = _4104 - _4584;
                    highp vec2 _4452 = _4439 - (_4436 * clamp(dot(_4439, _4436) / max(dot(_4436, _4436), 9.9999999600419720025001879548654e-13), 0.0, 1.0));
                    highp float _4455 = dot(_4452, _4452);
                    bool _4457 = _4455 < _5316;
                    _5601 = _4457 ? _4455 : _5316;
                    bvec2 _5602 = bvec2(_4457);
                    _5603 = vec2(_5602.x ? _4436.x : _5305.x, _5602.y ? _4436.y : _5305.y);
                    _5605 = vec2(_5602.x ? _4452.x : _5304.x, _5602.y ? _4452.y : _5304.y);
                    highp float _4466 = _4104.y;
                    bool _4469 = _4466 >= _4584.y;
                    bool _4474 = _4466 < _5587.y;
                    bool _4485 = (_4436.x * _4439.y) > (_4436.y * _4439.x);
                    int _5318;
                    if ((_4469 && _4474) && _4485)
                    {
                        _5318 = _5303 + 1;
                    }
                    else
                    {
                        _5318 = _5303;
                    }
                    if (((!_4469) && (!_4474)) && (!_4485))
                    {
                        _5350 = _5318 - 1;
                    }
                    else
                    {
                        _5350 = _5318;
                    }
                }
                bool _4513 = _5303 != 0;
                highp float _4342 = length(_5304) * _4120;
                if ((_4513 && (_4279.z > 0.0)) && (_4342 < 0.5))
                {
                    highp vec2 _4362 = vec2(-_5305.y, _5305.x) * (0.100000001490116119384765625 / (_4120 * max(length(_5305), 9.9999999747524270787835121154785e-07)));
                    bool _4364 = _4342 < 0.00999999977648258209228515625;
                    highp vec2 _4368 = _4104 - _4362;
                    highp vec2 _4372 = _4104 - (_5304 * 2.0);
                    bvec2 _4373 = bvec2(_4364);
                    highp vec2 _4374 = vec2(_4373.x ? _4368.x : _4372.x, _4373.y ? _4368.y : _4372.y);
                    highp vec4 _4749 = uintBitsToFloat(texelFetch(tables, _4552, 0));
                    highp vec2 _4739 = _4749.zw;
                    highp vec2 _4741 = _4749.xy;
                    int _5307;
                    highp vec2 _5586;
                    _5586 = vec2(_4534.x ? _4739.x : _4741.x, _4534.y ? _4739.y : _4741.y);
                    _5307 = 0;
                    highp vec2 _4792;
                    int _5357;
                    for (uint _5306 = 0u; _5306 < _4113; _5586 = _4792, _5307 = _5357, _5306++)
                    {
                        uint _4782 = _4522 + (_5306 / 2u);
                        highp vec4 _4798 = uintBitsToFloat(texelFetch(tables, ivec3(int(_4782 & 2047u), int(_4782 >> uint(11)), 0).xy, 0));
                        highp vec2 _4788 = _4798.zw;
                        highp vec2 _4790 = _4798.xy;
                        bvec2 _4791 = bvec2((_5306 & 1u) != 0u);
                        _4792 = vec2(_4791.x ? _4788.x : _4790.x, _4791.y ? _4788.y : _4790.y);
                        highp vec2 _4644 = _5586 - _4792;
                        highp vec2 _4647 = _4374 - _4792;
                        bool _4677 = _4374.y >= _4792.y;
                        bool _4682 = _4374.y < _5586.y;
                        bool _4693 = (_4644.x * _4647.y) > (_4644.y * _4647.x);
                        int _5313;
                        if ((_4677 && _4682) && _4693)
                        {
                            _5313 = _5307 + 1;
                        }
                        else
                        {
                            _5313 = _5307;
                        }
                        if (((!_4677) && (!_4682)) && (!_4693))
                        {
                            _5357 = _5313 - 1;
                        }
                        else
                        {
                            _5357 = _5313;
                        }
                    }
                    highp vec2 _4384 = _4104 + _4362;
                    highp vec4 _4957 = uintBitsToFloat(texelFetch(tables, _4552, 0));
                    highp vec2 _4947 = _4957.zw;
                    highp vec2 _4949 = _4957.xy;
                    int _5309;
                    highp vec2 _5585;
                    _5585 = vec2(_4534.x ? _4947.x : _4949.x, _4534.y ? _4947.y : _4949.y);
                    _5309 = 0;
                    highp vec2 _5000;
                    int _5358;
                    for (uint _5308 = 0u; _5308 < _4113; _5585 = _5000, _5309 = _5358, _5308++)
                    {
                        uint _4990 = _4522 + (_5308 / 2u);
                        highp vec4 _5006 = uintBitsToFloat(texelFetch(tables, ivec3(int(_4990 & 2047u), int(_4990 >> uint(11)), 0).xy, 0));
                        highp vec2 _4996 = _5006.zw;
                        highp vec2 _4998 = _5006.xy;
                        bvec2 _4999 = bvec2((_5308 & 1u) != 0u);
                        _5000 = vec2(_4999.x ? _4996.x : _4998.x, _4999.y ? _4996.y : _4998.y);
                        highp vec2 _4852 = _5585 - _5000;
                        highp vec2 _4855 = _4384 - _5000;
                        highp float _4882 = _4384.y;
                        bool _4885 = _4882 >= _5000.y;
                        bool _4890 = _4882 < _5585.y;
                        bool _4901 = (_4852.x * _4855.y) > (_4852.y * _4855.x);
                        int _5310;
                        if ((_4885 && _4890) && _4901)
                        {
                            _5310 = _5309 + 1;
                        }
                        else
                        {
                            _5310 = _5309;
                        }
                        if (((!_4885) && (!_4890)) && (!_4901))
                        {
                            _5358 = _5310 - 1;
                        }
                        else
                        {
                            _5358 = _5310;
                        }
                    }
                    if ((_5307 != 0) && ((!_4364) || (_5309 != 0)))
                    {
                        _5322 = 1.0;
                        break;
                    }
                }
                _5322 = clamp(0.5 + (_4513 ? _4342 : (-_4342)), 0.0, 1.0);
                break;
            } while(false);
            _5349 = _5299 * _5322;
        }
        else
        {
            highp vec2 _5039 = _4252.zw * 0.5;
            highp vec2 _5045 = _4104 - (_4252.xy + _5039);
            highp float _5300;
            do
            {
                if (_5045.x < 0.0)
                {
                    _5300 = (_5045.y < 0.0) ? _4106 : _4279.w;
                    break;
                }
                _5300 = (_5045.y < 0.0) ? _4279.y : _4279.z;
                break;
            } while(false);
            highp vec2 _5093 = (abs(_5045) - _5039) + vec2(_5300);
            _5349 = _5299 * clamp(0.5 - (((length(max(_5093, vec2(0.0))) + min(max(_5093.x, _5093.y), 0.0)) - _5300) * (_4188 * _4065)), 0.0, 1.0);
        }
    }
    _entryPointOutput = _5296 * ((clamp(0.5 - (((length(max(_2256, vec2(0.0))) + min(max(_2256.x, _2256.y), 0.0)) - _5248) * v8.x), 0.0, 1.0) * v8.y) * _5299);
}

