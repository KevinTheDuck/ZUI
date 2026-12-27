struct type_7 {
    member: vec4<f32>,
    member_1: vec2<f32>,
    member_2: u32,
    member_3: f32,
    member_4: vec4<f32>,
    member_5: vec4<f32>,
}

struct type_9 {
    member: array<type_7>,
}

@group(0) @binding(5)
var<storage> global: type_9;
var<private> global_1: vec4<f32>;
var<private> global_2: vec2<f32>;
var<private> global_3: vec4<f32>;
var<private> global_4: vec4<f32>;
var<private> global_5: vec4<f32>;
var<private> global_6: vec4<f32>;
var<private> global_7: vec4<f32>;
var<private> global_8: vec2<f32>;
var<private> global_9: vec3<f32>;
var<private> global_10: vec3<u32>;
var<private> global_11: vec4<f32>;
var<private> global_12: vec4<f32>;
var<private> global_13: vec4<f32>;

fn function_() {
    var phi_3258_: f32;
    var phi_3259_: f32;
    var phi_3266_: f32;
    var phi_3263_: f32;
    var local: bool;
    var phi_3264_: f32;
    var local_1: bool;
    var phi_3265_: f32;
    var phi_3262_: f32;
    var phi_3261_: f32;
    var phi_3260_: i32;
    var phi_3267_: f32;
    var phi_3276_: f32;
    var phi_3275_: u32;
    var phi_3274_: u32;
    var phi_3531_: vec2<f32>;
    var phi_3293_: f32;
    var phi_3282_: vec2<f32>;
    var phi_3281_: vec2<f32>;
    var phi_3280_: i32;
    var phi_3279_: u32;
    var phi_3295_: i32;
    var phi_3328_: i32;
    var local_2: i32;
    var local_3: vec2<f32>;
    var local_4: vec2<f32>;
    var local_5: vec2<f32>;
    var local_6: vec2<f32>;
    var local_7: vec2<f32>;
    var phi_3530_: vec2<f32>;
    var phi_3284_: i32;
    var phi_3283_: u32;
    var phi_3290_: i32;
    var phi_3335_: i32;
    var local_8: i32;
    var phi_3529_: vec2<f32>;
    var phi_3286_: i32;
    var phi_3285_: u32;
    var phi_3287_: i32;
    var phi_3336_: i32;
    var local_9: i32;
    var phi_3299_: f32;
    var phi_3277_: f32;
    var phi_3327_: f32;
    var local_10: f32;
    var phi_3326_: vec4<f32>;
    var local_11: f32;
    var local_12: f32;
    var local_13: u32;
    var local_14: vec2<f32>;
    var local_15: f32;
    var local_16: vec2<f32>;
    var local_17: vec2<f32>;
    var local_18: i32;
    var local_19: vec2<f32>;
    var local_20: i32;
    var local_21: vec2<f32>;
    var local_22: i32;

    let _e53 = global_1;
    let _e54 = global_2;
    let _e55 = global_3;
    let _e56 = global_4;
    let _e57 = global_5;
    let _e58 = global_7;
    let _e59 = global_9;
    let _e60 = global_11;
    let _e61 = global_12;
    switch i32(0u) {
        default: {
            let _e64 = global_10[0u];
            let _e65 = (_e64 != 0u);
            let _e66 = _e57.xy;
            let _e69 = _e57.zw;
            let _e71 = max((_e66 - _e54), ((_e54 - _e66) - _e69));
            let _e76 = global_8[1u];
            phi_3259_ = 0f;
            if ((max(_e71.x, _e71.y) * _e76) < 1f) {
                let _e79 = (_e69 * 0.5f);
                let _e81 = (_e54 - (_e66 + _e79));
                switch i32(0u) {
                    default: {
                        if (_e81.x < 0f) {
                            let _e88 = global_6[0u];
                            let _e90 = global_6[3u];
                            phi_3258_ = select(_e90, _e88, (_e81.y < 0f));
                            break;
                        }
                        let _e95 = global_6[1u];
                        let _e97 = global_6[2u];
                        phi_3258_ = select(_e97, _e95, (_e81.y < 0f));
                        break;
                    }
                }
                let _e100 = phi_3258_;
                let _e104 = ((abs(_e81) - _e79) + vec2(_e100));
                phi_3259_ = clamp((0.5f - (((length(max(_e104, vec2<f32>(0f, 0f))) + min(max(_e104.x, _e104.y), 0f)) - _e100) * _e76)), 0f, 1f);
            }
            let _e117 = phi_3259_;
            if (_e117 == select(1f, 0f, _e65)) {
                phi_3326_ = vec4<f32>(0f, 0f, 0f, 0f);
                break;
            }
            switch i32(0u) {
                default: {
                    let _e122 = global_8[0u];
                    if ((_e122 * _e76) < 0.25f) {
                        let _e126 = (_e55.zw * 0.5f);
                        let _e129 = (_e54 - (_e55.xy + _e126));
                        switch i32(0u) {
                            default: {
                                if (_e129.x < 0f) {
                                    let _e136 = global_4[0u];
                                    let _e138 = global_4[3u];
                                    phi_3266_ = select(_e138, _e136, (_e129.y < 0f));
                                    break;
                                }
                                let _e143 = global_4[1u];
                                let _e145 = global_4[2u];
                                phi_3266_ = select(_e145, _e143, (_e129.y < 0f));
                                break;
                            }
                        }
                        let _e148 = phi_3266_;
                        let _e152 = ((abs(_e129) - _e126) + vec2(_e148));
                        phi_3267_ = clamp((0.5f - (((length(max(_e152, vec2<f32>(0f, 0f))) + min(max(_e152.x, _e152.y), 0f)) - _e148) * _e76)), 0f, 1f);
                        break;
                    }
                    let _e165 = (_e55.zw * 0.5f);
                    let _e168 = (_e54 - (_e55.xy + _e165));
                    let _e170 = global_10[2u];
                    if (_e170 == 2u) {
                        let _e173 = (_e165 - abs(_e168));
                        let _e175 = (_e173 * (0.70710677f / _e122));
                        let _e176 = abs(_e175);
                        let _e183 = (vec2<f32>(1f, 1f) + ((vec2<f32>(0.278393f, 0.278393f) + ((vec2<f32>(0.230389f, 0.230389f) + ((_e176 * _e176) * 0.078108f)) * _e176)) * _e176));
                        let _e184 = (_e183 * _e183);
                        let _e185 = sign(_e175);
                        let _e190 = (vec2<f32>(0.5f, 0.5f) + ((_e185 - (_e185 / (_e184 * _e184))) * 0.5f));
                        switch i32(0u) {
                            default: {
                                let _e193 = (_e168.x < 0f);
                                local = _e193;
                                local_1 = _e193;
                                if _e193 {
                                    let _e197 = global_4[0u];
                                    let _e199 = global_4[3u];
                                    phi_3263_ = select(_e199, _e197, (_e168.y < 0f));
                                    break;
                                }
                                let _e204 = global_4[1u];
                                let _e206 = global_4[2u];
                                phi_3263_ = select(_e206, _e204, (_e168.y < 0f));
                                break;
                            }
                        }
                        let _e209 = phi_3263_;
                        switch i32(0u) {
                            default: {
                                let _e212 = local;
                                if _e212 {
                                    let _e216 = global_12[0u];
                                    let _e218 = global_12[3u];
                                    phi_3264_ = select(_e218, _e216, (_e168.y < 0f));
                                    break;
                                }
                                let _e223 = global_12[1u];
                                let _e225 = global_12[2u];
                                phi_3264_ = select(_e225, _e223, (_e168.y < 0f));
                                break;
                            }
                        }
                        let _e228 = phi_3264_;
                        let _e231 = (_e173 - vec2((0.223366f * _e209)));
                        switch i32(0u) {
                            default: {
                                let _e238 = local_1;
                                if _e238 {
                                    let _e242 = global_11[0u];
                                    let _e244 = global_11[3u];
                                    phi_3265_ = select(_e244, _e242, (_e168.y < 0f));
                                    break;
                                }
                                let _e249 = global_11[1u];
                                let _e251 = global_11[2u];
                                phi_3265_ = select(_e251, _e249, (_e168.y < 0f));
                                break;
                            }
                        }
                        let _e254 = phi_3265_;
                        phi_3267_ = clamp(((_e190.x * _e190.y) - ((_e254 * exp((-(dot(_e231, _e231)) * _e228))) * (1f + ((((((-0.082732f * _e209) * _e209) * _e228) * _e228) * _e231.x) * _e231.y)))), 0f, 1f);
                        break;
                    }
                    if (_e170 == 1u) {
                        let _e272 = (_e168 + _e165);
                        let _e273 = (_e165 - _e168);
                        let _e278 = vec4<f32>(_e272.x, _e272.y, _e273.x, _e273.y);
                        let _e280 = (_e278 * (0.70710677f / _e122));
                        let _e281 = sign(_e280);
                        let _e282 = abs(_e280);
                        let _e289 = (vec4<f32>(1f, 1f, 1f, 1f) + ((vec4<f32>(0.278393f, 0.278393f, 0.278393f, 0.278393f) + ((vec4<f32>(0.230389f, 0.230389f, 0.230389f, 0.230389f) + ((_e282 * _e282) * 0.078108f)) * _e282)) * _e282));
                        let _e290 = (_e289 * _e289);
                        let _e293 = (_e281 - (_e281 / (_e290 * _e290)));
                        let _e303 = (_e56 * 0.223366f);
                        let _e304 = (_e278.xzzx - _e303);
                        let _e306 = (_e278.yyww - _e303);
                        phi_3267_ = clamp((((0.25f * (_e293.x + _e293.z)) * (_e293.y + _e293.w)) - dot(((_e60 * exp((-(((_e304 * _e304) + (_e306 * _e306))) * _e61))) * (vec4<f32>(1f, 1f, 1f, 1f) + ((((((_e56 * -0.082732f) * _e56) * _e61) * _e61) * _e304) * _e306))), vec4<f32>(1f, 1f, 1f, 1f))), 0f, 1f);
                        break;
                    }
                    let _e327 = (_e168.y - _e165.y);
                    let _e328 = (_e168.y + _e165.y);
                    let _e330 = clamp((-3f * _e122), _e327, _e328);
                    let _e333 = (clamp((3f * _e122), _e327, _e328) - _e330);
                    let _e334 = (_e333 * 0.25f);
                    phi_3262_ = (_e330 + (_e333 * 0.125f));
                    phi_3261_ = 0f;
                    phi_3260_ = 0i;
                    loop {
                        let _e338 = phi_3262_;
                        let _e340 = phi_3261_;
                        let _e342 = phi_3260_;
                        local_11 = _e340;
                        if (_e342 < 4i) {
                            continue;
                        } else {
                            break;
                        }
                        continuing {
                            let _e344 = (_e168.y - _e338);
                            let _e350 = select(_e56.wz, _e56.xy, vec2((_e344 < 0f)));
                            let _e356 = min(((vec2(_e165.y) - _e350) - vec2(abs(_e344))), vec2<f32>(0f, 0f));
                            let _e365 = ((vec2(_e165.x) - _e350) + sqrt(max(vec2<f32>(0f, 0f), ((_e350 * _e350) - (_e356 * _e356)))));
                            let _e374 = ((vec2(_e168.x) + vec2<f32>(-(_e365.y), _e365.x)).xyxy * (0.70710677f / _e122));
                            let _e375 = sign(_e374);
                            let _e376 = abs(_e374);
                            let _e383 = (vec4<f32>(1f, 1f, 1f, 1f) + ((vec4<f32>(0.278393f, 0.278393f, 0.278393f, 0.278393f) + ((vec4<f32>(0.230389f, 0.230389f, 0.230389f, 0.230389f) + ((_e376 * _e376) * 0.078108f)) * _e376)) * _e376));
                            let _e384 = (_e383 * _e383);
                            let _e390 = (vec2<f32>(0.5f, 0.5f) + ((_e375 - (_e375 / (_e384 * _e384))).xy * 0.5f));
                            phi_3262_ = (_e338 + _e334);
                            phi_3261_ = (_e340 + (((_e390.y - _e390.x) * (exp((-((_e338 * _e338)) / ((2f * _e122) * _e122))) / (2.5066283f * _e122))) * _e334));
                            phi_3260_ = (_e342 + 1i);
                        }
                    }
                    let _e902 = local_11;
                    phi_3267_ = _e902;
                    break;
                }
            }
            let _e408 = phi_3267_;
            let _e416 = global_10[1u];
            let _e418 = global_9[0u];
            let _e419 = abs(_e418);
            let _e423 = ((_e53.xy / vec2(_e418)) + _e59.yz);
            phi_3276_ = 1f;
            phi_3275_ = _e416;
            phi_3274_ = 0u;
            loop {
                let _e425 = phi_3276_;
                let _e427 = phi_3275_;
                let _e429 = phi_3274_;
                local_10 = _e425;
                if ((_e429 < 64u) && (_e427 != 0u)) {
                    let _e436 = global.member[_e427].member;
                    let _e440 = global.member[_e427].member_1;
                    let _e444 = global.member[_e427].member_2;
                    let _e448 = global.member[_e427].member_3;
                    let _e452 = global.member[_e427].member_4;
                    let _e456 = global.member[_e427].member_5;
                    let _e470 = (vec2<f32>(((_e436.x * _e423.x) + (_e436.z * _e423.y)), ((_e436.y * _e423.x) + (_e436.w * _e423.y))) + _e440);
                    local_13 = _e444;
                    if (_e456.x < 0f) {
                        let _e473 = (_e427 + 1u);
                        let _e475 = u32(_e456.y);
                        let _e478 = (_e448 * _e419);
                        switch i32(0u) {
                            default: {
                                if (_e475 < 3u) {
                                    phi_3299_ = 0f;
                                    break;
                                }
                                let _e481 = (_e475 - 1u);
                                let _e483 = (_e473 + (_e481 / 8u));
                                let _e487 = global.member[_e483].member;
                                let _e491 = global.member[_e483].member_1;
                                let _e495 = global.member[_e483].member_2;
                                let _e499 = global.member[_e483].member_3;
                                let _e503 = global.member[_e483].member_4;
                                let _e507 = global.member[_e483].member_5;
                                let _e508 = (_e481 % 8u);
                                let _e521 = select(select(select(_e507, _e503, vec4((_e508 < 6u))), vec4<f32>(_e491.x, _e491.y, bitcast<f32>(_e495), _e499), vec4((_e508 < 4u))), _e487, vec4((_e508 < 2u)));
                                let _e527 = select(_e521.xy, _e521.zw, vec2(((_e508 & 1u) != 0u)));
                                phi_3531_ = _e527;
                                phi_3293_ = 100000000000000000000f;
                                phi_3282_ = vec2<f32>(1f, 0f);
                                phi_3281_ = vec2<f32>(0f, 0f);
                                phi_3280_ = 0i;
                                phi_3279_ = 0u;
                                loop {
                                    let _e529 = phi_3531_;
                                    let _e531 = phi_3293_;
                                    let _e533 = phi_3282_;
                                    let _e535 = phi_3281_;
                                    let _e537 = phi_3280_;
                                    let _e539 = phi_3279_;
                                    local_2 = _e537;
                                    local_3 = _e535;
                                    local_4 = _e533;
                                    local_5 = _e533;
                                    local_6 = _e533;
                                    local_7 = _e535;
                                    if (_e539 < _e475) {
                                        let _e542 = (_e473 + (_e539 / 8u));
                                        let _e546 = global.member[_e542].member;
                                        let _e550 = global.member[_e542].member_1;
                                        let _e554 = global.member[_e542].member_2;
                                        let _e558 = global.member[_e542].member_3;
                                        let _e562 = global.member[_e542].member_4;
                                        let _e566 = global.member[_e542].member_5;
                                        let _e567 = (_e539 % 8u);
                                        let _e580 = select(select(select(_e566, _e562, vec4((_e567 < 6u))), vec4<f32>(_e550.x, _e550.y, bitcast<f32>(_e554), _e558), vec4((_e567 < 4u))), _e546, vec4((_e567 < 2u)));
                                        let _e586 = select(_e580.xy, _e580.zw, vec2(((_e567 & 1u) != 0u)));
                                        let _e587 = (_e529 - _e586);
                                        let _e588 = (_e470 - _e586);
                                        let _e595 = (_e588 - (_e587 * clamp((dot(_e588, _e587) / max(dot(_e587, _e587), 0.000000000001f)), 0f, 1f)));
                                        let _e596 = dot(_e595, _e595);
                                        let _e597 = (_e596 < _e531);
                                        let _e599 = vec2(_e597);
                                        let _e604 = (_e470.y >= _e586.y);
                                        let _e606 = (_e470.y < _e529.y);
                                        let _e613 = ((_e587.x * _e588.y) > (_e587.y * _e588.x));
                                        local_14 = _e586;
                                        local_15 = select(_e531, _e596, _e597);
                                        local_16 = select(_e533, _e587, _e599);
                                        local_17 = select(_e535, _e595, _e599);
                                        phi_3295_ = _e537;
                                        if ((_e604 && _e606) && _e613) {
                                            phi_3295_ = (_e537 + 1i);
                                        }
                                        let _e618 = phi_3295_;
                                        phi_3328_ = _e618;
                                        if ((!(_e604) && !(_e606)) && !(_e613)) {
                                            phi_3328_ = (_e618 - 1i);
                                        }
                                        let _e626 = phi_3328_;
                                        local_18 = _e626;
                                        continue;
                                    } else {
                                        break;
                                    }
                                    continuing {
                                        let _e912 = local_14;
                                        phi_3531_ = _e912;
                                        let _e915 = local_15;
                                        phi_3293_ = _e915;
                                        let _e918 = local_16;
                                        phi_3282_ = _e918;
                                        let _e921 = local_17;
                                        phi_3281_ = _e921;
                                        let _e924 = local_18;
                                        phi_3280_ = _e924;
                                        phi_3279_ = (_e539 + u32(1i));
                                    }
                                }
                                let _e630 = local_2;
                                let _e631 = (_e630 != 0i);
                                let _e633 = local_3;
                                let _e635 = (length(_e633) * _e478);
                                if ((_e631 && (_e456.z > 0f)) && (_e635 < 0.5f)) {
                                    let _e640 = local_4;
                                    let _e644 = local_5;
                                    let _e648 = local_6;
                                    let _e653 = (vec2<f32>(-(_e640.y), _e644.x) * (0.1f / (_e478 * max(length(_e648), 0.000001f))));
                                    let _e654 = (_e635 < 0.01f);
                                    let _e657 = local_7;
                                    let _e661 = select((_e470 - (_e657 * 2f)), (_e470 - _e653), vec2(_e654));
                                    phi_3530_ = _e527;
                                    phi_3284_ = 0i;
                                    phi_3283_ = 0u;
                                    loop {
                                        let _e663 = phi_3530_;
                                        let _e665 = phi_3284_;
                                        let _e667 = phi_3283_;
                                        local_8 = _e665;
                                        if (_e667 < _e475) {
                                            let _e670 = (_e473 + (_e667 / 8u));
                                            let _e674 = global.member[_e670].member;
                                            let _e678 = global.member[_e670].member_1;
                                            let _e682 = global.member[_e670].member_2;
                                            let _e686 = global.member[_e670].member_3;
                                            let _e690 = global.member[_e670].member_4;
                                            let _e694 = global.member[_e670].member_5;
                                            let _e695 = (_e667 % 8u);
                                            let _e708 = select(select(select(_e694, _e690, vec4((_e695 < 6u))), vec4<f32>(_e678.x, _e678.y, bitcast<f32>(_e682), _e686), vec4((_e695 < 4u))), _e674, vec4((_e695 < 2u)));
                                            let _e714 = select(_e708.xy, _e708.zw, vec2(((_e695 & 1u) != 0u)));
                                            let _e715 = (_e663 - _e714);
                                            let _e716 = (_e661 - _e714);
                                            let _e719 = (_e661.y >= _e714.y);
                                            let _e721 = (_e661.y < _e663.y);
                                            let _e728 = ((_e715.x * _e716.y) > (_e715.y * _e716.x));
                                            local_19 = _e714;
                                            phi_3290_ = _e665;
                                            if ((_e719 && _e721) && _e728) {
                                                phi_3290_ = (_e665 + 1i);
                                            }
                                            let _e733 = phi_3290_;
                                            phi_3335_ = _e733;
                                            if ((!(_e719) && !(_e721)) && !(_e728)) {
                                                phi_3335_ = (_e733 - 1i);
                                            }
                                            let _e741 = phi_3335_;
                                            local_20 = _e741;
                                            continue;
                                        } else {
                                            break;
                                        }
                                        continuing {
                                            let _e936 = local_19;
                                            phi_3530_ = _e936;
                                            let _e939 = local_20;
                                            phi_3284_ = _e939;
                                            phi_3283_ = (_e667 + u32(1i));
                                        }
                                    }
                                    let _e745 = local_8;
                                    let _e748 = (_e470 + _e653);
                                    phi_3529_ = _e527;
                                    phi_3286_ = 0i;
                                    phi_3285_ = 0u;
                                    loop {
                                        let _e750 = phi_3529_;
                                        let _e752 = phi_3286_;
                                        let _e754 = phi_3285_;
                                        local_9 = _e752;
                                        if (_e754 < _e475) {
                                            let _e757 = (_e473 + (_e754 / 8u));
                                            let _e761 = global.member[_e757].member;
                                            let _e765 = global.member[_e757].member_1;
                                            let _e769 = global.member[_e757].member_2;
                                            let _e773 = global.member[_e757].member_3;
                                            let _e777 = global.member[_e757].member_4;
                                            let _e781 = global.member[_e757].member_5;
                                            let _e782 = (_e754 % 8u);
                                            let _e795 = select(select(select(_e781, _e777, vec4((_e782 < 6u))), vec4<f32>(_e765.x, _e765.y, bitcast<f32>(_e769), _e773), vec4((_e782 < 4u))), _e761, vec4((_e782 < 2u)));
                                            let _e801 = select(_e795.xy, _e795.zw, vec2(((_e782 & 1u) != 0u)));
                                            let _e802 = (_e750 - _e801);
                                            let _e803 = (_e748 - _e801);
                                            let _e806 = (_e748.y >= _e801.y);
                                            let _e808 = (_e748.y < _e750.y);
                                            let _e815 = ((_e802.x * _e803.y) > (_e802.y * _e803.x));
                                            local_21 = _e801;
                                            phi_3287_ = _e752;
                                            if ((_e806 && _e808) && _e815) {
                                                phi_3287_ = (_e752 + 1i);
                                            }
                                            let _e820 = phi_3287_;
                                            phi_3336_ = _e820;
                                            if ((!(_e806) && !(_e808)) && !(_e815)) {
                                                phi_3336_ = (_e820 - 1i);
                                            }
                                            let _e828 = phi_3336_;
                                            local_22 = _e828;
                                            continue;
                                        } else {
                                            break;
                                        }
                                        continuing {
                                            let _e946 = local_21;
                                            phi_3529_ = _e946;
                                            let _e949 = local_22;
                                            phi_3286_ = _e949;
                                            phi_3285_ = (_e754 + u32(1i));
                                        }
                                    }
                                    let _e832 = local_9;
                                    if ((_e745 != 0i) && (!(_e654) || (_e832 != 0i))) {
                                        phi_3299_ = 1f;
                                        break;
                                    }
                                }
                                phi_3299_ = clamp((0.5f + select(-(_e635), _e635, _e631)), 0f, 1f);
                                break;
                            }
                        }
                        let _e841 = phi_3299_;
                        phi_3327_ = (_e425 * _e841);
                    } else {
                        let _e845 = (_e452.zw * 0.5f);
                        let _e848 = (_e470 - (_e452.xy + _e845));
                        switch i32(0u) {
                            default: {
                                if (_e848.x < 0f) {
                                    phi_3277_ = select(_e456.w, _e456.x, (_e848.y < 0f));
                                    break;
                                }
                                phi_3277_ = select(_e456.z, _e456.y, (_e848.y < 0f));
                                break;
                            }
                        }
                        let _e862 = phi_3277_;
                        let _e866 = ((abs(_e848) - _e845) + vec2(_e862));
                        phi_3327_ = (_e425 * clamp((0.5f - (((length(max(_e866, vec2<f32>(0f, 0f))) + min(max(_e866.x, _e866.y), 0f)) - _e862) * (_e448 * _e419))), 0f, 1f));
                    }
                    let _e880 = phi_3327_;
                    local_12 = _e880;
                    continue;
                } else {
                    break;
                }
                continuing {
                    let _e905 = local_12;
                    phi_3276_ = _e905;
                    let _e908 = local_13;
                    phi_3275_ = _e908;
                    phi_3274_ = (_e429 + u32(1i));
                }
            }
            let _e884 = local_10;
            phi_3326_ = (_e58 * (select((_e408 * (1f - _e117)), ((1f - _e408) * _e117), _e65) * _e884));
            break;
        }
    }
    let _e888 = phi_3326_;
    global_13 = _e888;
    return;
}

@fragment
fn ps_main(@builtin(position) param: vec4<f32>, @location(0) param_1: vec2<f32>, @location(1) @interpolate(flat) param_2: vec4<f32>, @location(2) @interpolate(flat) param_3: vec4<f32>, @location(3) @interpolate(flat) param_4: vec4<f32>, @location(4) @interpolate(flat) param_5: vec4<f32>, @location(5) @interpolate(flat) param_6: vec4<f32>, @location(6) @interpolate(flat) param_7: vec2<f32>, @location(7) @interpolate(flat) param_8: vec3<f32>, @location(8) @interpolate(flat) param_9: vec3<u32>, @location(9) @interpolate(flat) param_10: vec4<f32>, @location(10) @interpolate(flat) param_11: vec4<f32>) -> @location(0) vec4<f32> {
    global_1 = param;
    global_2 = param_1;
    global_3 = param_2;
    global_4 = param_3;
    global_5 = param_4;
    global_6 = param_5;
    global_7 = param_6;
    global_8 = param_7;
    global_9 = param_8;
    global_10 = param_9;
    global_11 = param_10;
    global_12 = param_11;
    function_();
    let _e25 = global_13;
    return _e25;
}
