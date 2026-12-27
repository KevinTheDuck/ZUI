struct type_5 {
    member: vec4<f32>,
    member_1: vec2<f32>,
    member_2: u32,
    member_3: f32,
    member_4: vec4<f32>,
    member_5: vec4<f32>,
}

struct type_7 {
    member: array<type_5>,
}

@group(0) @binding(5)
var<storage> global: type_7;
@group(2) @binding(0)
var global_1: texture_2d<f32>;
@group(2) @binding(1)
var global_2: sampler;
var<private> global_3: vec4<f32>;
var<private> global_4: vec2<f32>;
var<private> global_5: vec4<f32>;
var<private> global_6: u32;
var<private> global_7: vec3<f32>;
var<private> global_8: vec4<f32>;

fn function_() {
    var phi_1813_: f32;
    var phi_1812_: u32;
    var phi_1811_: u32;
    var phi_2018_: vec2<f32>;
    var phi_1830_: f32;
    var phi_1819_: vec2<f32>;
    var phi_1818_: vec2<f32>;
    var phi_1817_: i32;
    var phi_1816_: u32;
    var phi_1832_: i32;
    var phi_1864_: i32;
    var local: i32;
    var local_1: vec2<f32>;
    var local_2: vec2<f32>;
    var local_3: vec2<f32>;
    var local_4: vec2<f32>;
    var local_5: vec2<f32>;
    var phi_2017_: vec2<f32>;
    var phi_1821_: i32;
    var phi_1820_: u32;
    var phi_1827_: i32;
    var phi_1871_: i32;
    var local_6: i32;
    var phi_2016_: vec2<f32>;
    var phi_1823_: i32;
    var phi_1822_: u32;
    var phi_1824_: i32;
    var phi_1872_: i32;
    var local_7: i32;
    var phi_1836_: f32;
    var phi_1814_: f32;
    var phi_1863_: f32;
    var local_8: f32;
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

    let _e30 = global_3;
    let _e31 = global_4;
    let _e32 = global_5;
    let _e33 = global_6;
    let _e34 = global_7;
    let _e35 = textureSample(global_1, global_2, _e31);
    let _e39 = global_7[0u];
    let _e40 = abs(_e39);
    let _e44 = ((_e30.xy / vec2(_e39)) + _e34.yz);
    phi_1813_ = 1f;
    phi_1812_ = _e33;
    phi_1811_ = 0u;
    loop {
        let _e46 = phi_1813_;
        let _e48 = phi_1812_;
        let _e50 = phi_1811_;
        local_8 = _e46;
        if ((_e50 < 64u) && (_e48 != 0u)) {
            let _e57 = global.member[_e48].member;
            let _e61 = global.member[_e48].member_1;
            let _e65 = global.member[_e48].member_2;
            let _e69 = global.member[_e48].member_3;
            let _e73 = global.member[_e48].member_4;
            let _e77 = global.member[_e48].member_5;
            let _e91 = (vec2<f32>(((_e57.x * _e44.x) + (_e57.z * _e44.y)), ((_e57.y * _e44.x) + (_e57.w * _e44.y))) + _e61);
            local_10 = _e65;
            if (_e77.x < 0f) {
                let _e94 = (_e48 + 1u);
                let _e96 = u32(_e77.y);
                let _e99 = (_e69 * _e40);
                switch i32(0u) {
                    default: {
                        if (_e96 < 3u) {
                            phi_1836_ = 0f;
                            break;
                        }
                        let _e102 = (_e96 - 1u);
                        let _e104 = (_e94 + (_e102 / 8u));
                        let _e108 = global.member[_e104].member;
                        let _e112 = global.member[_e104].member_1;
                        let _e116 = global.member[_e104].member_2;
                        let _e120 = global.member[_e104].member_3;
                        let _e124 = global.member[_e104].member_4;
                        let _e128 = global.member[_e104].member_5;
                        let _e129 = (_e102 % 8u);
                        let _e142 = select(select(select(_e128, _e124, vec4((_e129 < 6u))), vec4<f32>(_e112.x, _e112.y, bitcast<f32>(_e116), _e120), vec4((_e129 < 4u))), _e108, vec4((_e129 < 2u)));
                        let _e148 = select(_e142.xy, _e142.zw, vec2(((_e129 & 1u) != 0u)));
                        phi_2018_ = _e148;
                        phi_1830_ = 100000000000000000000f;
                        phi_1819_ = vec2<f32>(1f, 0f);
                        phi_1818_ = vec2<f32>(0f, 0f);
                        phi_1817_ = 0i;
                        phi_1816_ = 0u;
                        loop {
                            let _e150 = phi_2018_;
                            let _e152 = phi_1830_;
                            let _e154 = phi_1819_;
                            let _e156 = phi_1818_;
                            let _e158 = phi_1817_;
                            let _e160 = phi_1816_;
                            local = _e158;
                            local_1 = _e156;
                            local_2 = _e154;
                            local_3 = _e154;
                            local_4 = _e154;
                            local_5 = _e156;
                            if (_e160 < _e96) {
                                let _e163 = (_e94 + (_e160 / 8u));
                                let _e167 = global.member[_e163].member;
                                let _e171 = global.member[_e163].member_1;
                                let _e175 = global.member[_e163].member_2;
                                let _e179 = global.member[_e163].member_3;
                                let _e183 = global.member[_e163].member_4;
                                let _e187 = global.member[_e163].member_5;
                                let _e188 = (_e160 % 8u);
                                let _e201 = select(select(select(_e187, _e183, vec4((_e188 < 6u))), vec4<f32>(_e171.x, _e171.y, bitcast<f32>(_e175), _e179), vec4((_e188 < 4u))), _e167, vec4((_e188 < 2u)));
                                let _e207 = select(_e201.xy, _e201.zw, vec2(((_e188 & 1u) != 0u)));
                                let _e208 = (_e150 - _e207);
                                let _e209 = (_e91 - _e207);
                                let _e216 = (_e209 - (_e208 * clamp((dot(_e209, _e208) / max(dot(_e208, _e208), 0.000000000001f)), 0f, 1f)));
                                let _e217 = dot(_e216, _e216);
                                let _e218 = (_e217 < _e152);
                                let _e220 = vec2(_e218);
                                let _e225 = (_e91.y >= _e207.y);
                                let _e227 = (_e91.y < _e150.y);
                                let _e234 = ((_e208.x * _e209.y) > (_e208.y * _e209.x));
                                local_11 = _e207;
                                local_12 = select(_e152, _e217, _e218);
                                local_13 = select(_e154, _e208, _e220);
                                local_14 = select(_e156, _e216, _e220);
                                phi_1832_ = _e158;
                                if ((_e225 && _e227) && _e234) {
                                    phi_1832_ = (_e158 + 1i);
                                }
                                let _e239 = phi_1832_;
                                phi_1864_ = _e239;
                                if ((!(_e225) && !(_e227)) && !(_e234)) {
                                    phi_1864_ = (_e239 - 1i);
                                }
                                let _e247 = phi_1864_;
                                local_15 = _e247;
                                continue;
                            } else {
                                break;
                            }
                            continuing {
                                let _e517 = local_11;
                                phi_2018_ = _e517;
                                let _e520 = local_12;
                                phi_1830_ = _e520;
                                let _e523 = local_13;
                                phi_1819_ = _e523;
                                let _e526 = local_14;
                                phi_1818_ = _e526;
                                let _e529 = local_15;
                                phi_1817_ = _e529;
                                phi_1816_ = (_e160 + u32(1i));
                            }
                        }
                        let _e251 = local;
                        let _e252 = (_e251 != 0i);
                        let _e254 = local_1;
                        let _e256 = (length(_e254) * _e99);
                        if ((_e252 && (_e77.z > 0f)) && (_e256 < 0.5f)) {
                            let _e261 = local_2;
                            let _e265 = local_3;
                            let _e269 = local_4;
                            let _e274 = (vec2<f32>(-(_e261.y), _e265.x) * (0.1f / (_e99 * max(length(_e269), 0.000001f))));
                            let _e275 = (_e256 < 0.01f);
                            let _e278 = local_5;
                            let _e282 = select((_e91 - (_e278 * 2f)), (_e91 - _e274), vec2(_e275));
                            phi_2017_ = _e148;
                            phi_1821_ = 0i;
                            phi_1820_ = 0u;
                            loop {
                                let _e284 = phi_2017_;
                                let _e286 = phi_1821_;
                                let _e288 = phi_1820_;
                                local_6 = _e286;
                                if (_e288 < _e96) {
                                    let _e291 = (_e94 + (_e288 / 8u));
                                    let _e295 = global.member[_e291].member;
                                    let _e299 = global.member[_e291].member_1;
                                    let _e303 = global.member[_e291].member_2;
                                    let _e307 = global.member[_e291].member_3;
                                    let _e311 = global.member[_e291].member_4;
                                    let _e315 = global.member[_e291].member_5;
                                    let _e316 = (_e288 % 8u);
                                    let _e329 = select(select(select(_e315, _e311, vec4((_e316 < 6u))), vec4<f32>(_e299.x, _e299.y, bitcast<f32>(_e303), _e307), vec4((_e316 < 4u))), _e295, vec4((_e316 < 2u)));
                                    let _e335 = select(_e329.xy, _e329.zw, vec2(((_e316 & 1u) != 0u)));
                                    let _e336 = (_e284 - _e335);
                                    let _e337 = (_e282 - _e335);
                                    let _e340 = (_e282.y >= _e335.y);
                                    let _e342 = (_e282.y < _e284.y);
                                    let _e349 = ((_e336.x * _e337.y) > (_e336.y * _e337.x));
                                    local_16 = _e335;
                                    phi_1827_ = _e286;
                                    if ((_e340 && _e342) && _e349) {
                                        phi_1827_ = (_e286 + 1i);
                                    }
                                    let _e354 = phi_1827_;
                                    phi_1871_ = _e354;
                                    if ((!(_e340) && !(_e342)) && !(_e349)) {
                                        phi_1871_ = (_e354 - 1i);
                                    }
                                    let _e362 = phi_1871_;
                                    local_17 = _e362;
                                    continue;
                                } else {
                                    break;
                                }
                                continuing {
                                    let _e541 = local_16;
                                    phi_2017_ = _e541;
                                    let _e544 = local_17;
                                    phi_1821_ = _e544;
                                    phi_1820_ = (_e288 + u32(1i));
                                }
                            }
                            let _e366 = local_6;
                            let _e369 = (_e91 + _e274);
                            phi_2016_ = _e148;
                            phi_1823_ = 0i;
                            phi_1822_ = 0u;
                            loop {
                                let _e371 = phi_2016_;
                                let _e373 = phi_1823_;
                                let _e375 = phi_1822_;
                                local_7 = _e373;
                                if (_e375 < _e96) {
                                    let _e378 = (_e94 + (_e375 / 8u));
                                    let _e382 = global.member[_e378].member;
                                    let _e386 = global.member[_e378].member_1;
                                    let _e390 = global.member[_e378].member_2;
                                    let _e394 = global.member[_e378].member_3;
                                    let _e398 = global.member[_e378].member_4;
                                    let _e402 = global.member[_e378].member_5;
                                    let _e403 = (_e375 % 8u);
                                    let _e416 = select(select(select(_e402, _e398, vec4((_e403 < 6u))), vec4<f32>(_e386.x, _e386.y, bitcast<f32>(_e390), _e394), vec4((_e403 < 4u))), _e382, vec4((_e403 < 2u)));
                                    let _e422 = select(_e416.xy, _e416.zw, vec2(((_e403 & 1u) != 0u)));
                                    let _e423 = (_e371 - _e422);
                                    let _e424 = (_e369 - _e422);
                                    let _e427 = (_e369.y >= _e422.y);
                                    let _e429 = (_e369.y < _e371.y);
                                    let _e436 = ((_e423.x * _e424.y) > (_e423.y * _e424.x));
                                    local_18 = _e422;
                                    phi_1824_ = _e373;
                                    if ((_e427 && _e429) && _e436) {
                                        phi_1824_ = (_e373 + 1i);
                                    }
                                    let _e441 = phi_1824_;
                                    phi_1872_ = _e441;
                                    if ((!(_e427) && !(_e429)) && !(_e436)) {
                                        phi_1872_ = (_e441 - 1i);
                                    }
                                    let _e449 = phi_1872_;
                                    local_19 = _e449;
                                    continue;
                                } else {
                                    break;
                                }
                                continuing {
                                    let _e551 = local_18;
                                    phi_2016_ = _e551;
                                    let _e554 = local_19;
                                    phi_1823_ = _e554;
                                    phi_1822_ = (_e375 + u32(1i));
                                }
                            }
                            let _e453 = local_7;
                            if ((_e366 != 0i) && (!(_e275) || (_e453 != 0i))) {
                                phi_1836_ = 1f;
                                break;
                            }
                        }
                        phi_1836_ = clamp((0.5f + select(-(_e256), _e256, _e252)), 0f, 1f);
                        break;
                    }
                }
                let _e462 = phi_1836_;
                phi_1863_ = (_e46 * _e462);
            } else {
                let _e466 = (_e73.zw * 0.5f);
                let _e469 = (_e91 - (_e73.xy + _e466));
                switch i32(0u) {
                    default: {
                        if (_e469.x < 0f) {
                            phi_1814_ = select(_e77.w, _e77.x, (_e469.y < 0f));
                            break;
                        }
                        phi_1814_ = select(_e77.z, _e77.y, (_e469.y < 0f));
                        break;
                    }
                }
                let _e483 = phi_1814_;
                let _e487 = ((abs(_e469) - _e466) + vec2(_e483));
                phi_1863_ = (_e46 * clamp((0.5f - (((length(max(_e487, vec2<f32>(0f, 0f))) + min(max(_e487.x, _e487.y), 0f)) - _e483) * (_e69 * _e40))), 0f, 1f));
            }
            let _e501 = phi_1863_;
            local_9 = _e501;
            continue;
        } else {
            break;
        }
        continuing {
            let _e510 = local_9;
            phi_1813_ = _e510;
            let _e513 = local_10;
            phi_1812_ = _e513;
            phi_1811_ = (_e50 + u32(1i));
        }
    }
    let _e505 = local_8;
    global_8 = (_e32 * (_e35.x * _e505));
    return;
}

@fragment
fn ps_main(@builtin(position) param: vec4<f32>, @location(0) param_1: vec2<f32>, @location(1) @interpolate(flat) param_2: vec4<f32>, @location(2) @interpolate(flat) param_3: u32, @location(3) @interpolate(flat) param_4: vec3<f32>) -> @location(0) vec4<f32> {
    global_3 = param;
    global_4 = param_1;
    global_5 = param_2;
    global_6 = param_3;
    global_7 = param_4;
    function_();
    let _e11 = global_8;
    return _e11;
}
