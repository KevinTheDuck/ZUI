struct type_6 {
    member: vec4<f32>,
    member_1: vec2<f32>,
    member_2: u32,
    member_3: f32,
    member_4: vec4<f32>,
    member_5: vec4<f32>,
}

struct type_8 {
    member: array<type_6>,
}

@group(0) @binding(5)
var<storage> global: type_8;
@group(2) @binding(0)
var global_1: texture_2d<f32>;
@group(2) @binding(1)
var global_2: sampler;
var<private> global_3: vec4<f32>;
var<private> global_4: vec2<f32>;
var<private> global_5: vec2<f32>;
var<private> global_6: vec4<f32>;
var<private> global_7: vec4<f32>;
var<private> global_8: vec2<f32>;
var<private> global_9: vec3<f32>;
var<private> global_10: vec3<u32>;
var<private> global_11: vec4<f32>;
var<private> global_12: vec4<f32>;

fn function_() {
    var phi_2307_: vec4<f32>;
    var phi_2079_: f32;
    var phi_2078_: u32;
    var phi_2077_: u32;
    var phi_2311_: vec2<f32>;
    var phi_2099_: f32;
    var phi_2088_: vec2<f32>;
    var phi_2087_: vec2<f32>;
    var phi_2086_: i32;
    var phi_2085_: u32;
    var phi_2101_: i32;
    var phi_2133_: i32;
    var local: i32;
    var local_1: vec2<f32>;
    var local_2: vec2<f32>;
    var local_3: vec2<f32>;
    var local_4: vec2<f32>;
    var local_5: vec2<f32>;
    var phi_2310_: vec2<f32>;
    var phi_2090_: i32;
    var phi_2089_: u32;
    var phi_2096_: i32;
    var phi_2140_: i32;
    var local_6: i32;
    var phi_2309_: vec2<f32>;
    var phi_2092_: i32;
    var phi_2091_: u32;
    var phi_2093_: i32;
    var phi_2141_: i32;
    var local_7: i32;
    var phi_2105_: f32;
    var phi_2083_: f32;
    var phi_2132_: f32;
    var local_8: f32;
    var phi_2080_: f32;
    var phi_2082_: f32;
    var local_9: f32;
    var local_10: u32;
    var local_11: vec2<f32>;
    var local_12: f32;
    var local_13: vec2<f32>;
    var local_14: vec2<f32>;
    var local_15: i32;
    var local_16: vec2<f32>;
    var local_17: i32;
    var local_18: vec2<f32>;
    var local_19: i32;

    let _e36 = global_3;
    let _e37 = global_4;
    let _e38 = global_5;
    let _e39 = global_6;
    let _e40 = global_9;
    let _e41 = global_11;
    let _e42 = textureDimensions(global_1, 0i);
    let _e49 = _e41.zw;
    let _e51 = min((vec2<f32>(0.5f, 0.5f) / vec2<f32>(f32(_e42.x), f32(_e42.y))), (_e49 * 0.5f));
    let _e52 = _e41.xy;
    let _e57 = textureSample(global_1, global_2, clamp(_e38, (_e52 + _e51), ((_e52 + _e49) - _e51)));
    let _e59 = global_10[0u];
    phi_2307_ = _e57;
    if (_e59 != 0u) {
        let _e62 = dot(_e57.xyz, vec3<f32>(0.2126f, 0.7152f, 0.0722f));
        let _e66 = vec4<f32>(_e62, _e57.y, _e57.z, _e57.w);
        let _e70 = vec4<f32>(_e66.x, _e62, _e66.z, _e66.w);
        phi_2307_ = vec4<f32>(_e70.x, _e70.y, _e62, _e70.w);
    }
    let _e76 = phi_2307_;
    let _e78 = global_8[0u];
    let _e81 = global_10[1u];
    let _e83 = global_9[0u];
    let _e84 = abs(_e83);
    let _e88 = ((_e36.xy / vec2(_e83)) + _e40.yz);
    phi_2079_ = 1f;
    phi_2078_ = _e81;
    phi_2077_ = 0u;
    loop {
        let _e90 = phi_2079_;
        let _e92 = phi_2078_;
        let _e94 = phi_2077_;
        local_8 = _e90;
        if ((_e94 < 64u) && (_e92 != 0u)) {
            let _e101 = global.member[_e92].member;
            let _e105 = global.member[_e92].member_1;
            let _e109 = global.member[_e92].member_2;
            let _e113 = global.member[_e92].member_3;
            let _e117 = global.member[_e92].member_4;
            let _e121 = global.member[_e92].member_5;
            let _e135 = (vec2<f32>(((_e101.x * _e88.x) + (_e101.z * _e88.y)), ((_e101.y * _e88.x) + (_e101.w * _e88.y))) + _e105);
            local_10 = _e109;
            if (_e121.x < 0f) {
                let _e138 = (_e92 + 1u);
                let _e140 = u32(_e121.y);
                let _e143 = (_e113 * _e84);
                switch i32(0u) {
                    default: {
                        if (_e140 < 3u) {
                            phi_2105_ = 0f;
                            break;
                        }
                        let _e146 = (_e140 - 1u);
                        let _e148 = (_e138 + (_e146 / 8u));
                        let _e152 = global.member[_e148].member;
                        let _e156 = global.member[_e148].member_1;
                        let _e160 = global.member[_e148].member_2;
                        let _e164 = global.member[_e148].member_3;
                        let _e168 = global.member[_e148].member_4;
                        let _e172 = global.member[_e148].member_5;
                        let _e173 = (_e146 % 8u);
                        let _e186 = select(select(select(_e172, _e168, vec4((_e173 < 6u))), vec4<f32>(_e156.x, _e156.y, bitcast<f32>(_e160), _e164), vec4((_e173 < 4u))), _e152, vec4((_e173 < 2u)));
                        let _e192 = select(_e186.xy, _e186.zw, vec2(((_e173 & 1u) != 0u)));
                        phi_2311_ = _e192;
                        phi_2099_ = 100000000000000000000f;
                        phi_2088_ = vec2<f32>(1f, 0f);
                        phi_2087_ = vec2<f32>(0f, 0f);
                        phi_2086_ = 0i;
                        phi_2085_ = 0u;
                        loop {
                            let _e194 = phi_2311_;
                            let _e196 = phi_2099_;
                            let _e198 = phi_2088_;
                            let _e200 = phi_2087_;
                            let _e202 = phi_2086_;
                            let _e204 = phi_2085_;
                            local = _e202;
                            local_1 = _e200;
                            local_2 = _e198;
                            local_3 = _e198;
                            local_4 = _e198;
                            local_5 = _e200;
                            if (_e204 < _e140) {
                                let _e207 = (_e138 + (_e204 / 8u));
                                let _e211 = global.member[_e207].member;
                                let _e215 = global.member[_e207].member_1;
                                let _e219 = global.member[_e207].member_2;
                                let _e223 = global.member[_e207].member_3;
                                let _e227 = global.member[_e207].member_4;
                                let _e231 = global.member[_e207].member_5;
                                let _e232 = (_e204 % 8u);
                                let _e245 = select(select(select(_e231, _e227, vec4((_e232 < 6u))), vec4<f32>(_e215.x, _e215.y, bitcast<f32>(_e219), _e223), vec4((_e232 < 4u))), _e211, vec4((_e232 < 2u)));
                                let _e251 = select(_e245.xy, _e245.zw, vec2(((_e232 & 1u) != 0u)));
                                let _e252 = (_e194 - _e251);
                                let _e253 = (_e135 - _e251);
                                let _e260 = (_e253 - (_e252 * clamp((dot(_e253, _e252) / max(dot(_e252, _e252), 0.000000000001f)), 0f, 1f)));
                                let _e261 = dot(_e260, _e260);
                                let _e262 = (_e261 < _e196);
                                let _e264 = vec2(_e262);
                                let _e269 = (_e135.y >= _e251.y);
                                let _e271 = (_e135.y < _e194.y);
                                let _e278 = ((_e252.x * _e253.y) > (_e252.y * _e253.x));
                                local_11 = _e251;
                                local_12 = select(_e196, _e261, _e262);
                                local_13 = select(_e198, _e252, _e264);
                                local_14 = select(_e200, _e260, _e264);
                                phi_2101_ = _e202;
                                if ((_e269 && _e271) && _e278) {
                                    phi_2101_ = (_e202 + 1i);
                                }
                                let _e283 = phi_2101_;
                                phi_2133_ = _e283;
                                if ((!(_e269) && !(_e271)) && !(_e278)) {
                                    phi_2133_ = (_e283 - 1i);
                                }
                                let _e291 = phi_2133_;
                                local_15 = _e291;
                                continue;
                            } else {
                                break;
                            }
                            continuing {
                                let _e609 = local_11;
                                phi_2311_ = _e609;
                                let _e612 = local_12;
                                phi_2099_ = _e612;
                                let _e615 = local_13;
                                phi_2088_ = _e615;
                                let _e618 = local_14;
                                phi_2087_ = _e618;
                                let _e621 = local_15;
                                phi_2086_ = _e621;
                                phi_2085_ = (_e204 + u32(1i));
                            }
                        }
                        let _e295 = local;
                        let _e296 = (_e295 != 0i);
                        let _e298 = local_1;
                        let _e300 = (length(_e298) * _e143);
                        if ((_e296 && (_e121.z > 0f)) && (_e300 < 0.5f)) {
                            let _e305 = local_2;
                            let _e309 = local_3;
                            let _e313 = local_4;
                            let _e318 = (vec2<f32>(-(_e305.y), _e309.x) * (0.1f / (_e143 * max(length(_e313), 0.000001f))));
                            let _e319 = (_e300 < 0.01f);
                            let _e322 = local_5;
                            let _e326 = select((_e135 - (_e322 * 2f)), (_e135 - _e318), vec2(_e319));
                            phi_2310_ = _e192;
                            phi_2090_ = 0i;
                            phi_2089_ = 0u;
                            loop {
                                let _e328 = phi_2310_;
                                let _e330 = phi_2090_;
                                let _e332 = phi_2089_;
                                local_6 = _e330;
                                if (_e332 < _e140) {
                                    let _e335 = (_e138 + (_e332 / 8u));
                                    let _e339 = global.member[_e335].member;
                                    let _e343 = global.member[_e335].member_1;
                                    let _e347 = global.member[_e335].member_2;
                                    let _e351 = global.member[_e335].member_3;
                                    let _e355 = global.member[_e335].member_4;
                                    let _e359 = global.member[_e335].member_5;
                                    let _e360 = (_e332 % 8u);
                                    let _e373 = select(select(select(_e359, _e355, vec4((_e360 < 6u))), vec4<f32>(_e343.x, _e343.y, bitcast<f32>(_e347), _e351), vec4((_e360 < 4u))), _e339, vec4((_e360 < 2u)));
                                    let _e379 = select(_e373.xy, _e373.zw, vec2(((_e360 & 1u) != 0u)));
                                    let _e380 = (_e328 - _e379);
                                    let _e381 = (_e326 - _e379);
                                    let _e384 = (_e326.y >= _e379.y);
                                    let _e386 = (_e326.y < _e328.y);
                                    let _e393 = ((_e380.x * _e381.y) > (_e380.y * _e381.x));
                                    local_16 = _e379;
                                    phi_2096_ = _e330;
                                    if ((_e384 && _e386) && _e393) {
                                        phi_2096_ = (_e330 + 1i);
                                    }
                                    let _e398 = phi_2096_;
                                    phi_2140_ = _e398;
                                    if ((!(_e384) && !(_e386)) && !(_e393)) {
                                        phi_2140_ = (_e398 - 1i);
                                    }
                                    let _e406 = phi_2140_;
                                    local_17 = _e406;
                                    continue;
                                } else {
                                    break;
                                }
                                continuing {
                                    let _e633 = local_16;
                                    phi_2310_ = _e633;
                                    let _e636 = local_17;
                                    phi_2090_ = _e636;
                                    phi_2089_ = (_e332 + u32(1i));
                                }
                            }
                            let _e410 = local_6;
                            let _e413 = (_e135 + _e318);
                            phi_2309_ = _e192;
                            phi_2092_ = 0i;
                            phi_2091_ = 0u;
                            loop {
                                let _e415 = phi_2309_;
                                let _e417 = phi_2092_;
                                let _e419 = phi_2091_;
                                local_7 = _e417;
                                if (_e419 < _e140) {
                                    let _e422 = (_e138 + (_e419 / 8u));
                                    let _e426 = global.member[_e422].member;
                                    let _e430 = global.member[_e422].member_1;
                                    let _e434 = global.member[_e422].member_2;
                                    let _e438 = global.member[_e422].member_3;
                                    let _e442 = global.member[_e422].member_4;
                                    let _e446 = global.member[_e422].member_5;
                                    let _e447 = (_e419 % 8u);
                                    let _e460 = select(select(select(_e446, _e442, vec4((_e447 < 6u))), vec4<f32>(_e430.x, _e430.y, bitcast<f32>(_e434), _e438), vec4((_e447 < 4u))), _e426, vec4((_e447 < 2u)));
                                    let _e466 = select(_e460.xy, _e460.zw, vec2(((_e447 & 1u) != 0u)));
                                    let _e467 = (_e415 - _e466);
                                    let _e468 = (_e413 - _e466);
                                    let _e471 = (_e413.y >= _e466.y);
                                    let _e473 = (_e413.y < _e415.y);
                                    let _e480 = ((_e467.x * _e468.y) > (_e467.y * _e468.x));
                                    local_18 = _e466;
                                    phi_2093_ = _e417;
                                    if ((_e471 && _e473) && _e480) {
                                        phi_2093_ = (_e417 + 1i);
                                    }
                                    let _e485 = phi_2093_;
                                    phi_2141_ = _e485;
                                    if ((!(_e471) && !(_e473)) && !(_e480)) {
                                        phi_2141_ = (_e485 - 1i);
                                    }
                                    let _e493 = phi_2141_;
                                    local_19 = _e493;
                                    continue;
                                } else {
                                    break;
                                }
                                continuing {
                                    let _e643 = local_18;
                                    phi_2309_ = _e643;
                                    let _e646 = local_19;
                                    phi_2092_ = _e646;
                                    phi_2091_ = (_e419 + u32(1i));
                                }
                            }
                            let _e497 = local_7;
                            if ((_e410 != 0i) && (!(_e319) || (_e497 != 0i))) {
                                phi_2105_ = 1f;
                                break;
                            }
                        }
                        phi_2105_ = clamp((0.5f + select(-(_e300), _e300, _e296)), 0f, 1f);
                        break;
                    }
                }
                let _e506 = phi_2105_;
                phi_2132_ = (_e90 * _e506);
            } else {
                let _e510 = (_e117.zw * 0.5f);
                let _e513 = (_e135 - (_e117.xy + _e510));
                switch i32(0u) {
                    default: {
                        if (_e513.x < 0f) {
                            phi_2083_ = select(_e121.w, _e121.x, (_e513.y < 0f));
                            break;
                        }
                        phi_2083_ = select(_e121.z, _e121.y, (_e513.y < 0f));
                        break;
                    }
                }
                let _e527 = phi_2083_;
                let _e531 = ((abs(_e513) - _e510) + vec2(_e527));
                phi_2132_ = (_e90 * clamp((0.5f - (((length(max(_e531, vec2<f32>(0f, 0f))) + min(max(_e531.x, _e531.y), 0f)) - _e527) * (_e113 * _e84))), 0f, 1f));
            }
            let _e545 = phi_2132_;
            local_9 = _e545;
            continue;
        } else {
            break;
        }
        continuing {
            let _e602 = local_9;
            phi_2079_ = _e602;
            let _e605 = local_10;
            phi_2078_ = _e605;
            phi_2077_ = (_e94 + u32(1i));
        }
    }
    let _e549 = local_8;
    let _e550 = (_e78 * _e549);
    let _e552 = global_10[2u];
    phi_2082_ = _e550;
    if (_e552 != 0u) {
        let _e555 = global_8[1u];
        let _e557 = (_e39.zw * 0.5f);
        let _e560 = (_e37 - (_e39.xy + _e557));
        switch i32(0u) {
            default: {
                if (_e560.x < 0f) {
                    let _e567 = global_7[0u];
                    let _e569 = global_7[3u];
                    phi_2080_ = select(_e569, _e567, (_e560.y < 0f));
                    break;
                }
                let _e574 = global_7[1u];
                let _e576 = global_7[2u];
                phi_2080_ = select(_e576, _e574, (_e560.y < 0f));
                break;
            }
        }
        let _e579 = phi_2080_;
        let _e583 = ((abs(_e560) - _e557) + vec2(_e579));
        phi_2082_ = (_e550 * clamp((0.5f - (((length(max(_e583, vec2<f32>(0f, 0f))) + min(max(_e583.x, _e583.y), 0f)) - _e579) * _e555)), 0f, 1f));
    }
    let _e597 = phi_2082_;
    global_12 = (_e76 * _e597);
    return;
}

@fragment
fn ps_main(@builtin(position) param: vec4<f32>, @location(0) param_1: vec2<f32>, @location(1) param_2: vec2<f32>, @location(2) @interpolate(flat) param_3: vec4<f32>, @location(3) @interpolate(flat) param_4: vec4<f32>, @location(4) @interpolate(flat) param_5: vec2<f32>, @location(5) @interpolate(flat) param_6: vec3<f32>, @location(6) @interpolate(flat) param_7: vec3<u32>, @location(7) @interpolate(flat) param_8: vec4<f32>) -> @location(0) vec4<f32> {
    global_3 = param;
    global_4 = param_1;
    global_5 = param_2;
    global_6 = param_3;
    global_7 = param_4;
    global_8 = param_5;
    global_9 = param_6;
    global_10 = param_7;
    global_11 = param_8;
    function_();
    let _e19 = global_12;
    return _e19;
}
