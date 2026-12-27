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

struct type_11 {
    member: vec4<f32>,
    member_1: vec4<f32>,
}

struct type_13 {
    member: array<type_11>,
}

@group(0) @binding(5)
var<storage> global: type_9;
@group(0) @binding(6)
var<storage> global_1: type_13;
var<private> global_2: vec4<f32>;
var<private> global_3: vec2<f32>;
var<private> global_4: vec4<f32>;
var<private> global_5: vec4<f32>;
var<private> global_6: vec4<f32>;
var<private> global_7: vec4<f32>;
var<private> global_8: vec4<f32>;
var<private> global_9: vec4<f32>;
var<private> global_10: vec4<u32>;
var<private> global_11: vec2<f32>;
var<private> global_12: vec4<f32>;
var<private> global_13: vec3<f32>;
var<private> global_14: vec4<f32>;
var<private> global_15: vec4<f32>;
var<private> global_16: vec4<f32>;
var<private> global_17: vec4<f32>;

fn function_() {
    var phi_4907_: f32;
    var phi_4908_: f32;
    var phi_4910_: f32;
    var phi_4909_: f32;
    var phi_4912_: f32;
    var phi_4911_: u32;
    var phi_4914_: vec4<f32>;
    var phi_4922_: vec4<f32>;
    var phi_4915_: bool;
    var phi_4921_: vec4<f32>;
    var phi_4935_: vec4<f32>;
    var phi_4936_: f32;
    var phi_4943_: f32;
    var phi_4944_: f32;
    var phi_4942_: vec3<f32>;
    var phi_4945_: f32;
    var phi_5351_: vec4<f32>;
    var phi_4955_: vec4<f32>;
    var phi_4958_: f32;
    var phi_4957_: u32;
    var phi_4956_: u32;
    var phi_5354_: vec2<f32>;
    var phi_4975_: f32;
    var phi_4964_: vec2<f32>;
    var phi_4963_: vec2<f32>;
    var phi_4962_: i32;
    var phi_4961_: u32;
    var phi_4977_: i32;
    var phi_5009_: i32;
    var local: i32;
    var local_1: vec2<f32>;
    var local_2: vec2<f32>;
    var local_3: vec2<f32>;
    var local_4: vec2<f32>;
    var local_5: vec2<f32>;
    var phi_5353_: vec2<f32>;
    var phi_4966_: i32;
    var phi_4965_: u32;
    var phi_4972_: i32;
    var phi_5016_: i32;
    var local_6: i32;
    var phi_5352_: vec2<f32>;
    var phi_4968_: i32;
    var phi_4967_: u32;
    var phi_4969_: i32;
    var phi_5017_: i32;
    var local_7: i32;
    var phi_4981_: f32;
    var phi_4959_: f32;
    var phi_5008_: f32;
    var local_8: f32;
    var local_9: f32;
    var local_10: vec4<f32>;
    var local_11: vec4<f32>;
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

    let _e54 = global_2;
    let _e55 = global_3;
    let _e56 = global_4;
    let _e57 = global_5;
    let _e58 = global_6;
    let _e59 = global_7;
    let _e60 = global_8;
    let _e61 = global_9;
    let _e62 = global_12;
    let _e63 = global_13;
    let _e64 = global_14;
    let _e65 = global_15;
    let _e66 = global_16;
    let _e68 = global_11[0u];
    let _e69 = _e56.zw;
    let _e70 = (_e69 * 0.5f);
    let _e71 = _e56.xy;
    let _e73 = (_e55 - (_e71 + _e70));
    switch i32(0u) {
        default: {
            if (_e73.x < 0f) {
                let _e80 = global_8[0u];
                let _e82 = global_8[3u];
                phi_4907_ = select(_e82, _e80, (_e73.y < 0f));
                break;
            }
            let _e87 = global_8[1u];
            let _e89 = global_8[2u];
            phi_4907_ = select(_e89, _e87, (_e73.y < 0f));
            break;
        }
    }
    let _e92 = phi_4907_;
    let _e96 = ((abs(_e73) - _e70) + vec2(_e92));
    let _e109 = global_7[3u];
    let _e111 = global_7[0u];
    let _e113 = (_e71 + vec2<f32>(_e109, _e111));
    let _e115 = global_7[1u];
    let _e118 = global_7[2u];
    let _e122 = max((_e69 - vec2<f32>((_e115 + _e109), (_e111 + _e118))), vec2<f32>(0f, 0f));
    let _e127 = vec4<f32>(_e113.x, _e113.y, _e122.x, _e122.y);
    let _e129 = global_10[0u];
    phi_4935_ = _e57;
    if ((_e129 & 65535u) != 0u) {
        let _e135 = ((_e55 - _e127.xy) - _e62.xy);
        let _e137 = global_12[2u];
        let _e143 = max(select(_e127.zw, _e62.zw, vec2((_e137 > 0f))), vec2<f32>(0.001f, 0.001f));
        let _e147 = (_e135 - (floor((_e135 / _e143)) * _e143));
        let _e149 = global_10[1u];
        let _e151 = global_10[2u];
        switch i32(0u) {
            default: {
                if ((_e129 & 255u) == 1u) {
                    let _e156 = _e61.xy;
                    let _e157 = (_e61.zw - _e156);
                    phi_4908_ = (dot((_e147 - _e156), _e157) / max(dot(_e157, _e157), 0.000001f));
                } else {
                    phi_4908_ = length(((_e147 - _e61.xy) / max(_e61.zw, vec2<f32>(0.000001f, 0.000001f))));
                }
                let _e170 = phi_4908_;
                phi_4909_ = _e170;
                if ((_e129 & 256u) != 0u) {
                    let _e176 = global_1.member[_e149].member_1;
                    let _e183 = global_1.member[((_e149 + _e151) - 1u)].member_1;
                    let _e185 = (_e183.x - _e176.x);
                    phi_4910_ = _e170;
                    if (_e185 > 0f) {
                        phi_4910_ = (_e176.x + (fract(((_e170 - _e176.x) / _e185)) * _e185));
                    }
                    let _e193 = phi_4910_;
                    phi_4909_ = _e193;
                }
                let _e195 = phi_4909_;
                let _e199 = global_1.member[_e149].member;
                let _e202 = (_e199.xyz * _e199.w);
                let _e206 = vec4<f32>(_e202.x, _e202.y, _e202.z, _e199.w);
                let _e210 = global_1.member[_e149].member_1;
                if (_e195 <= _e210.x) {
                    phi_4921_ = _e206;
                    break;
                }
                phi_4912_ = _e210.x;
                phi_4911_ = 1u;
                phi_4914_ = _e206;
                loop {
                    let _e214 = phi_4912_;
                    let _e216 = phi_4911_;
                    let _e218 = phi_4914_;
                    phi_4922_ = vec4<f32>();
                    phi_4915_ = false;
                    local_11 = _e218;
                    if (_e216 < _e151) {
                        let _e220 = (_e149 + _e216);
                        let _e224 = global_1.member[_e220].member;
                        let _e228 = global_1.member[_e220].member_1;
                        let _e231 = (_e224.xyz * _e224.w);
                        let _e235 = vec4<f32>(_e231.x, _e231.y, _e231.z, _e224.w);
                        let _e237 = max(_e228.x, _e214);
                        local_9 = _e237;
                        local_10 = _e235;
                        if (_e195 <= _e237) {
                            phi_4922_ = mix(_e218, _e235, vec4(select(1f, ((_e195 - _e214) / (_e237 - _e214)), (_e237 > _e214))));
                            phi_4915_ = true;
                            break;
                        }
                        continue;
                    } else {
                        break;
                    }
                    continuing {
                        let _e1218 = local_9;
                        phi_4912_ = _e1218;
                        phi_4911_ = (_e216 + u32(1i));
                        let _e1222 = local_10;
                        phi_4914_ = _e1222;
                    }
                }
                let _e249 = phi_4922_;
                let _e251 = phi_4915_;
                phi_4921_ = _e249;
                if _e251 {
                    break;
                }
                let _e1227 = local_11;
                phi_4921_ = _e1227;
                break;
            }
        }
        let _e253 = phi_4921_;
        phi_4935_ = (_e253 + (_e57 * (1f - _e253.w)));
    }
    let _e259 = phi_4935_;
    phi_4955_ = _e259;
    if any((_e59 > vec4<f32>(0f, 0f, 0f, 0f))) {
        let _e268 = max((_e60 - vec4<f32>(max(_e109, _e111), max(_e111, _e115), max(_e115, _e118), max(_e118, _e109))), vec4<f32>(0f, 0f, 0f, 0f));
        let _e270 = (_e127.zw * 0.5f);
        let _e273 = (_e55 - (_e127.xy + _e270));
        switch i32(0u) {
            default: {
                if (_e273.x < 0f) {
                    phi_4936_ = select(_e268.w, _e268.x, (_e273.y < 0f));
                    break;
                }
                phi_4936_ = select(_e268.z, _e268.y, (_e273.y < 0f));
                break;
            }
        }
        let _e288 = phi_4936_;
        let _e292 = ((abs(_e273) - _e270) + vec2(_e288));
        let _e306 = global_3[1u];
        let _e308 = global_4[1u];
        let _e311 = select(1000000000f, ((_e306 - _e308) / _e111), (_e111 > 0f));
        let _e314 = global_4[0u];
        let _e316 = global_4[2u];
        let _e319 = global_3[0u];
        let _e322 = select(1000000000f, (((_e314 + _e316) - _e319) / _e115), (_e115 > 0f));
        let _e325 = global_4[3u];
        let _e329 = select(1000000000f, (((_e308 + _e325) - _e306) / _e118), (_e118 > 0f));
        let _e334 = (_e322 < _e311);
        let _e338 = select(_e311, _e322, _e334);
        let _e339 = (_e329 < _e338);
        let _e344 = (select(1000000000f, ((_e319 - _e314) / _e109), (_e109 > 0f)) < select(_e338, _e329, _e339));
        let _e346 = select(select(select(_e58, _e64, vec4(_e334)), _e65, vec4(_e339)), _e66, vec4(_e344));
        let _e347 = select(select(select(0u, 1u, _e334), 2u, _e339), 3u, _e344);
        let _e352 = ((_e129 >> u32((16u + (_e347 * 2u)))) & 3u);
        phi_5351_ = _e346;
        if (_e352 != 0u) {
            switch i32(0u) {
                default: {
                    if (_e352 == 3u) {
                        let _e356 = (_e59 * vec4<f32>(0.33333334f, 0.33333334f, 0.33333334f, 0.33333334f));
                        let _e360 = (_e71 + vec2<f32>(_e356.w, _e356.x));
                        let _e367 = max((_e69 - vec2<f32>((_e356.y + _e356.w), (_e356.x + _e356.z))), vec2<f32>(0f, 0f));
                        let _e372 = vec4<f32>(_e360.x, _e360.y, _e367.x, _e367.y);
                        let _e379 = max((_e60 - vec4<f32>(max(_e356.w, _e356.x), max(_e356.x, _e356.y), max(_e356.y, _e356.z), max(_e356.z, _e356.w))), vec4<f32>(0f, 0f, 0f, 0f));
                        let _e381 = (_e372.zw * 0.5f);
                        let _e384 = (_e55 - (_e372.xy + _e381));
                        switch i32(0u) {
                            default: {
                                if (_e384.x < 0f) {
                                    phi_4943_ = select(_e379.w, _e379.x, (_e384.y < 0f));
                                    break;
                                }
                                phi_4943_ = select(_e379.z, _e379.y, (_e384.y < 0f));
                                break;
                            }
                        }
                        let _e399 = phi_4943_;
                        let _e403 = ((abs(_e384) - _e381) + vec2(_e399));
                        let _e416 = (_e356 * 2f);
                        let _e420 = (_e71 + vec2<f32>(_e416.w, _e416.x));
                        let _e427 = max((_e69 - vec2<f32>((_e416.y + _e416.w), (_e416.x + _e416.z))), vec2<f32>(0f, 0f));
                        let _e432 = vec4<f32>(_e420.x, _e420.y, _e427.x, _e427.y);
                        let _e439 = max((_e60 - vec4<f32>(max(_e416.w, _e416.x), max(_e416.x, _e416.y), max(_e416.y, _e416.z), max(_e416.z, _e416.w))), vec4<f32>(0f, 0f, 0f, 0f));
                        let _e441 = (_e432.zw * 0.5f);
                        let _e444 = (_e55 - (_e432.xy + _e441));
                        switch i32(0u) {
                            default: {
                                if (_e444.x < 0f) {
                                    phi_4944_ = select(_e439.w, _e439.x, (_e444.y < 0f));
                                    break;
                                }
                                phi_4944_ = select(_e439.z, _e439.y, (_e444.y < 0f));
                                break;
                            }
                        }
                        let _e459 = phi_4944_;
                        let _e463 = ((abs(_e444) - _e441) + vec2(_e459));
                        phi_4945_ = clamp(((1f - clamp((0.5f - (((length(max(_e403, vec2<f32>(0f, 0f))) + min(max(_e403.x, _e403.y), 0f)) - _e399) * _e68)), 0f, 1f)) + clamp((0.5f - (((length(max(_e463, vec2<f32>(0f, 0f))) + min(max(_e463.x, _e463.y), 0f)) - _e459) * _e68)), 0f, 1f)), 0f, 1f);
                        break;
                    }
                    let _e477 = (_e347 == 0u);
                    let _e478 = (_e347 == 1u);
                    let _e479 = (_e347 == 2u);
                    let _e482 = select(select(select(_e109, _e118, _e479), _e115, _e478), _e111, _e477);
                    if any((_e60 > vec4<f32>(0f, 0f, 0f, 0f))) {
                        let _e485 = (_e59 * 0.5f);
                        let _e489 = (_e71 + vec2<f32>(_e485.w, _e485.x));
                        let _e496 = max((_e69 - vec2<f32>((_e485.y + _e485.w), (_e485.x + _e485.z))), vec2<f32>(0f, 0f));
                        let _e508 = max((_e60 - vec4<f32>(max(_e485.w, _e485.x), max(_e485.x, _e485.y), max(_e485.y, _e485.z), max(_e485.z, _e485.w))), vec4<f32>(0f, 0f, 0f, 0f));
                        switch i32(0u) {
                            default: {
                                let _e511 = (_e55 - vec4<f32>(_e489.x, _e489.y, _e496.x, _e496.y).xy);
                                let _e515 = ((_e496.x - _e508.x) - _e508.y);
                                let _e519 = (_e496.x - _e508.z);
                                let _e522 = (_e496.y - _e508.w);
                                let _e525 = (_e515 + (1.5707963f * _e508.y));
                                let _e526 = (_e525 + ((_e496.y - _e508.y) - _e508.z));
                                let _e528 = (_e526 + (1.5707963f * _e508.z));
                                let _e529 = (_e528 + (_e519 - _e508.w));
                                let _e531 = (_e529 + (1.5707963f * _e508.w));
                                let _e532 = (_e531 + (_e522 - _e508.x));
                                let _e534 = (_e532 + (1.5707963f * _e508.x));
                                if ((_e511.x < _e508.x) && (_e511.y < _e508.x)) {
                                    let _e541 = (vec2(_e508.x) - _e511);
                                    phi_4942_ = vec3<f32>((_e532 + (_e508.x * atan2(_e541.y, _e541.x))), (length(_e541) - _e508.x), _e534);
                                    break;
                                }
                                let _e550 = (_e496.x - _e508.y);
                                if ((_e511.x > _e550) && (_e511.y < _e508.y)) {
                                    let _e554 = (_e511.x - _e550);
                                    let _e555 = (_e508.y - _e511.y);
                                    phi_4942_ = vec3<f32>((_e515 + (_e508.y * atan2(_e554, _e555))), (length(vec2<f32>(_e554, _e555)) - _e508.y), _e534);
                                    break;
                                }
                                let _e564 = (_e496.y - _e508.z);
                                if ((_e511.x > _e519) && (_e511.y > _e564)) {
                                    let _e567 = (_e511.x - _e519);
                                    let _e568 = (_e511.y - _e564);
                                    phi_4942_ = vec3<f32>((_e526 + (_e508.z * atan2(_e568, _e567))), (length(vec2<f32>(_e567, _e568)) - _e508.z), _e534);
                                    break;
                                }
                                if ((_e511.x < _e508.w) && (_e511.y > _e522)) {
                                    let _e579 = (_e508.w - _e511.x);
                                    let _e580 = (_e511.y - _e522);
                                    phi_4942_ = vec3<f32>((_e529 + (_e508.w * atan2(_e579, _e580))), (length(vec2<f32>(_e579, _e580)) - _e508.w), _e534);
                                    break;
                                }
                                if _e477 {
                                    phi_4942_ = vec3<f32>((_e511.x - _e508.x), -(_e511.y), _e534);
                                    break;
                                }
                                if _e478 {
                                    phi_4942_ = vec3<f32>(((_e525 + _e511.y) - _e508.y), (_e511.x - _e496.x), _e534);
                                    break;
                                }
                                if _e479 {
                                    phi_4942_ = vec3<f32>((((_e528 + _e496.x) - _e508.z) - _e511.x), (_e511.y - _e496.y), _e534);
                                    break;
                                }
                                phi_4942_ = vec3<f32>((((_e531 + _e496.y) - _e508.w) - _e511.y), -(_e511.x), _e534);
                                break;
                            }
                        }
                        let _e606 = phi_4942_;
                        let _e607 = (_e352 == 1u);
                        let _e612 = ((_e482 * _e68) >= 3f);
                        let _e613 = !(_e607);
                        let _e614 = (2f * _e482);
                        let _e617 = select(select((3f * _e482), _e614, _e612), _e482, _e613);
                        let _e619 = select(_e614, _e482, (_e613 || _e612));
                        let _e622 = floor((_e606.z / (_e617 + _e619)));
                        let _e627 = select(1000000000f, ((_e606.z - (_e622 * _e617)) / _e622), (_e622 > 0f));
                        let _e628 = (_e622 + 1f);
                        let _e633 = select(-1f, ((_e606.z - (_e628 * _e617)) / _e628), (_e628 > 0f));
                        let _e642 = (_e617 + select(_e633, _e627, ((_e633 <= 0f) || (abs((_e627 - _e619)) < abs((_e633 - _e619))))));
                        let _e643 = (_e617 * 0.5f);
                        let _e645 = (_e606.x - select(_e643, 0f, _e613));
                        let _e649 = (_e645 - (round((_e645 / _e642)) * _e642));
                        phi_4945_ = clamp((0.5f - (select((length(vec2<f32>(_e649, _e606.y)) - (_e482 * 0.5f)), (abs(_e649) - _e643), _e607) * _e68)), 0f, 1f);
                        break;
                    }
                    let _e660 = (_e55 - _e71);
                    let _e661 = (_e477 || _e479);
                    let _e669 = (_e352 == 1u);
                    let _e671 = (_e482 * 0.5f);
                    let _e673 = select(_e325, _e316, _e661);
                    let _e675 = ((_e482 * _e68) >= 3f);
                    let _e676 = !(_e669);
                    let _e677 = (2f * _e482);
                    let _e680 = select(select((3f * _e482), _e677, _e675), _e482, _e676);
                    let _e682 = select(_e677, _e482, (_e676 || _e675));
                    let _e686 = floor(((_e673 + _e682) / (_e680 + _e682)));
                    let _e687 = (_e686 - 1f);
                    let _e692 = select(1000000000f, ((_e673 - (_e686 * _e680)) / _e687), (_e687 > 0f));
                    let _e698 = select(-1f, ((_e673 - ((_e686 + 1f) * _e680)) / _e686), (_e686 > 0f));
                    let _e707 = (_e680 + select(_e698, _e692, ((_e698 <= 0f) || (abs((_e692 - _e682)) < abs((_e698 - _e682))))));
                    let _e708 = (_e680 * 0.5f);
                    let _e709 = (select(_e660.y, _e660.x, _e661) - _e708);
                    let _e713 = (_e709 - (round((_e709 / _e707)) * _e707));
                    phi_4945_ = clamp((0.5f - (select((length(vec2<f32>(_e713, (select(select(select(_e660.x, (_e325 - _e660.y), _e479), (_e316 - _e660.x), _e478), _e660.y, _e477) - _e671))) - _e671), (abs(_e713) - _e708), _e669) * _e68)), 0f, 1f);
                    break;
                }
            }
            let _e724 = phi_4945_;
            phi_5351_ = (_e346 * _e724);
        }
        let _e727 = phi_5351_;
        phi_4955_ = mix((_e727 + (_e259 * (1f - _e727.w))), _e259, vec4(clamp((0.5f - (((length(max(_e292, vec2<f32>(0f, 0f))) + min(max(_e292.x, _e292.y), 0f)) - _e288) * _e68)), 0f, 1f)));
    }
    let _e735 = phi_4955_;
    let _e737 = global_11[1u];
    let _e741 = global_10[3u];
    let _e743 = global_13[0u];
    let _e744 = abs(_e743);
    let _e748 = ((_e54.xy / vec2(_e743)) + _e63.yz);
    phi_4958_ = 1f;
    phi_4957_ = _e741;
    phi_4956_ = 0u;
    loop {
        let _e750 = phi_4958_;
        let _e752 = phi_4957_;
        let _e754 = phi_4956_;
        local_8 = _e750;
        if ((_e754 < 64u) && (_e752 != 0u)) {
            let _e761 = global.member[_e752].member;
            let _e765 = global.member[_e752].member_1;
            let _e769 = global.member[_e752].member_2;
            let _e773 = global.member[_e752].member_3;
            let _e777 = global.member[_e752].member_4;
            let _e781 = global.member[_e752].member_5;
            let _e795 = (vec2<f32>(((_e761.x * _e748.x) + (_e761.z * _e748.y)), ((_e761.y * _e748.x) + (_e761.w * _e748.y))) + _e765);
            local_13 = _e769;
            if (_e781.x < 0f) {
                let _e798 = (_e752 + 1u);
                let _e800 = u32(_e781.y);
                let _e803 = (_e773 * _e744);
                switch i32(0u) {
                    default: {
                        if (_e800 < 3u) {
                            phi_4981_ = 0f;
                            break;
                        }
                        let _e806 = (_e800 - 1u);
                        let _e808 = (_e798 + (_e806 / 8u));
                        let _e812 = global.member[_e808].member;
                        let _e816 = global.member[_e808].member_1;
                        let _e820 = global.member[_e808].member_2;
                        let _e824 = global.member[_e808].member_3;
                        let _e828 = global.member[_e808].member_4;
                        let _e832 = global.member[_e808].member_5;
                        let _e833 = (_e806 % 8u);
                        let _e846 = select(select(select(_e832, _e828, vec4((_e833 < 6u))), vec4<f32>(_e816.x, _e816.y, bitcast<f32>(_e820), _e824), vec4((_e833 < 4u))), _e812, vec4((_e833 < 2u)));
                        let _e852 = select(_e846.xy, _e846.zw, vec2(((_e833 & 1u) != 0u)));
                        phi_5354_ = _e852;
                        phi_4975_ = 100000000000000000000f;
                        phi_4964_ = vec2<f32>(1f, 0f);
                        phi_4963_ = vec2<f32>(0f, 0f);
                        phi_4962_ = 0i;
                        phi_4961_ = 0u;
                        loop {
                            let _e854 = phi_5354_;
                            let _e856 = phi_4975_;
                            let _e858 = phi_4964_;
                            let _e860 = phi_4963_;
                            let _e862 = phi_4962_;
                            let _e864 = phi_4961_;
                            local = _e862;
                            local_1 = _e860;
                            local_2 = _e858;
                            local_3 = _e858;
                            local_4 = _e858;
                            local_5 = _e860;
                            if (_e864 < _e800) {
                                let _e867 = (_e798 + (_e864 / 8u));
                                let _e871 = global.member[_e867].member;
                                let _e875 = global.member[_e867].member_1;
                                let _e879 = global.member[_e867].member_2;
                                let _e883 = global.member[_e867].member_3;
                                let _e887 = global.member[_e867].member_4;
                                let _e891 = global.member[_e867].member_5;
                                let _e892 = (_e864 % 8u);
                                let _e905 = select(select(select(_e891, _e887, vec4((_e892 < 6u))), vec4<f32>(_e875.x, _e875.y, bitcast<f32>(_e879), _e883), vec4((_e892 < 4u))), _e871, vec4((_e892 < 2u)));
                                let _e911 = select(_e905.xy, _e905.zw, vec2(((_e892 & 1u) != 0u)));
                                let _e912 = (_e854 - _e911);
                                let _e913 = (_e795 - _e911);
                                let _e920 = (_e913 - (_e912 * clamp((dot(_e913, _e912) / max(dot(_e912, _e912), 0.000000000001f)), 0f, 1f)));
                                let _e921 = dot(_e920, _e920);
                                let _e922 = (_e921 < _e856);
                                let _e924 = vec2(_e922);
                                let _e929 = (_e795.y >= _e911.y);
                                let _e931 = (_e795.y < _e854.y);
                                let _e938 = ((_e912.x * _e913.y) > (_e912.y * _e913.x));
                                local_14 = _e911;
                                local_15 = select(_e856, _e921, _e922);
                                local_16 = select(_e858, _e912, _e924);
                                local_17 = select(_e860, _e920, _e924);
                                phi_4977_ = _e862;
                                if ((_e929 && _e931) && _e938) {
                                    phi_4977_ = (_e862 + 1i);
                                }
                                let _e943 = phi_4977_;
                                phi_5009_ = _e943;
                                if ((!(_e929) && !(_e931)) && !(_e938)) {
                                    phi_5009_ = (_e943 - 1i);
                                }
                                let _e951 = phi_5009_;
                                local_18 = _e951;
                                continue;
                            } else {
                                break;
                            }
                            continuing {
                                let _e1245 = local_14;
                                phi_5354_ = _e1245;
                                let _e1248 = local_15;
                                phi_4975_ = _e1248;
                                let _e1251 = local_16;
                                phi_4964_ = _e1251;
                                let _e1254 = local_17;
                                phi_4963_ = _e1254;
                                let _e1257 = local_18;
                                phi_4962_ = _e1257;
                                phi_4961_ = (_e864 + u32(1i));
                            }
                        }
                        let _e955 = local;
                        let _e956 = (_e955 != 0i);
                        let _e958 = local_1;
                        let _e960 = (length(_e958) * _e803);
                        if ((_e956 && (_e781.z > 0f)) && (_e960 < 0.5f)) {
                            let _e965 = local_2;
                            let _e969 = local_3;
                            let _e973 = local_4;
                            let _e978 = (vec2<f32>(-(_e965.y), _e969.x) * (0.1f / (_e803 * max(length(_e973), 0.000001f))));
                            let _e979 = (_e960 < 0.01f);
                            let _e982 = local_5;
                            let _e986 = select((_e795 - (_e982 * 2f)), (_e795 - _e978), vec2(_e979));
                            phi_5353_ = _e852;
                            phi_4966_ = 0i;
                            phi_4965_ = 0u;
                            loop {
                                let _e988 = phi_5353_;
                                let _e990 = phi_4966_;
                                let _e992 = phi_4965_;
                                local_6 = _e990;
                                if (_e992 < _e800) {
                                    let _e995 = (_e798 + (_e992 / 8u));
                                    let _e999 = global.member[_e995].member;
                                    let _e1003 = global.member[_e995].member_1;
                                    let _e1007 = global.member[_e995].member_2;
                                    let _e1011 = global.member[_e995].member_3;
                                    let _e1015 = global.member[_e995].member_4;
                                    let _e1019 = global.member[_e995].member_5;
                                    let _e1020 = (_e992 % 8u);
                                    let _e1033 = select(select(select(_e1019, _e1015, vec4((_e1020 < 6u))), vec4<f32>(_e1003.x, _e1003.y, bitcast<f32>(_e1007), _e1011), vec4((_e1020 < 4u))), _e999, vec4((_e1020 < 2u)));
                                    let _e1039 = select(_e1033.xy, _e1033.zw, vec2(((_e1020 & 1u) != 0u)));
                                    let _e1040 = (_e988 - _e1039);
                                    let _e1041 = (_e986 - _e1039);
                                    let _e1044 = (_e986.y >= _e1039.y);
                                    let _e1046 = (_e986.y < _e988.y);
                                    let _e1053 = ((_e1040.x * _e1041.y) > (_e1040.y * _e1041.x));
                                    local_19 = _e1039;
                                    phi_4972_ = _e990;
                                    if ((_e1044 && _e1046) && _e1053) {
                                        phi_4972_ = (_e990 + 1i);
                                    }
                                    let _e1058 = phi_4972_;
                                    phi_5016_ = _e1058;
                                    if ((!(_e1044) && !(_e1046)) && !(_e1053)) {
                                        phi_5016_ = (_e1058 - 1i);
                                    }
                                    let _e1066 = phi_5016_;
                                    local_20 = _e1066;
                                    continue;
                                } else {
                                    break;
                                }
                                continuing {
                                    let _e1269 = local_19;
                                    phi_5353_ = _e1269;
                                    let _e1272 = local_20;
                                    phi_4966_ = _e1272;
                                    phi_4965_ = (_e992 + u32(1i));
                                }
                            }
                            let _e1070 = local_6;
                            let _e1073 = (_e795 + _e978);
                            phi_5352_ = _e852;
                            phi_4968_ = 0i;
                            phi_4967_ = 0u;
                            loop {
                                let _e1075 = phi_5352_;
                                let _e1077 = phi_4968_;
                                let _e1079 = phi_4967_;
                                local_7 = _e1077;
                                if (_e1079 < _e800) {
                                    let _e1082 = (_e798 + (_e1079 / 8u));
                                    let _e1086 = global.member[_e1082].member;
                                    let _e1090 = global.member[_e1082].member_1;
                                    let _e1094 = global.member[_e1082].member_2;
                                    let _e1098 = global.member[_e1082].member_3;
                                    let _e1102 = global.member[_e1082].member_4;
                                    let _e1106 = global.member[_e1082].member_5;
                                    let _e1107 = (_e1079 % 8u);
                                    let _e1120 = select(select(select(_e1106, _e1102, vec4((_e1107 < 6u))), vec4<f32>(_e1090.x, _e1090.y, bitcast<f32>(_e1094), _e1098), vec4((_e1107 < 4u))), _e1086, vec4((_e1107 < 2u)));
                                    let _e1126 = select(_e1120.xy, _e1120.zw, vec2(((_e1107 & 1u) != 0u)));
                                    let _e1127 = (_e1075 - _e1126);
                                    let _e1128 = (_e1073 - _e1126);
                                    let _e1131 = (_e1073.y >= _e1126.y);
                                    let _e1133 = (_e1073.y < _e1075.y);
                                    let _e1140 = ((_e1127.x * _e1128.y) > (_e1127.y * _e1128.x));
                                    local_21 = _e1126;
                                    phi_4969_ = _e1077;
                                    if ((_e1131 && _e1133) && _e1140) {
                                        phi_4969_ = (_e1077 + 1i);
                                    }
                                    let _e1145 = phi_4969_;
                                    phi_5017_ = _e1145;
                                    if ((!(_e1131) && !(_e1133)) && !(_e1140)) {
                                        phi_5017_ = (_e1145 - 1i);
                                    }
                                    let _e1153 = phi_5017_;
                                    local_22 = _e1153;
                                    continue;
                                } else {
                                    break;
                                }
                                continuing {
                                    let _e1279 = local_21;
                                    phi_5352_ = _e1279;
                                    let _e1282 = local_22;
                                    phi_4968_ = _e1282;
                                    phi_4967_ = (_e1079 + u32(1i));
                                }
                            }
                            let _e1157 = local_7;
                            if ((_e1070 != 0i) && (!(_e979) || (_e1157 != 0i))) {
                                phi_4981_ = 1f;
                                break;
                            }
                        }
                        phi_4981_ = clamp((0.5f + select(-(_e960), _e960, _e956)), 0f, 1f);
                        break;
                    }
                }
                let _e1166 = phi_4981_;
                phi_5008_ = (_e750 * _e1166);
            } else {
                let _e1170 = (_e777.zw * 0.5f);
                let _e1173 = (_e795 - (_e777.xy + _e1170));
                switch i32(0u) {
                    default: {
                        if (_e1173.x < 0f) {
                            phi_4959_ = select(_e781.w, _e781.x, (_e1173.y < 0f));
                            break;
                        }
                        phi_4959_ = select(_e781.z, _e781.y, (_e1173.y < 0f));
                        break;
                    }
                }
                let _e1187 = phi_4959_;
                let _e1191 = ((abs(_e1173) - _e1170) + vec2(_e1187));
                phi_5008_ = (_e750 * clamp((0.5f - (((length(max(_e1191, vec2<f32>(0f, 0f))) + min(max(_e1191.x, _e1191.y), 0f)) - _e1187) * (_e773 * _e744))), 0f, 1f));
            }
            let _e1205 = phi_5008_;
            local_12 = _e1205;
            continue;
        } else {
            break;
        }
        continuing {
            let _e1238 = local_12;
            phi_4958_ = _e1238;
            let _e1241 = local_13;
            phi_4957_ = _e1241;
            phi_4956_ = (_e754 + u32(1i));
        }
    }
    let _e1209 = local_8;
    global_17 = (_e735 * ((clamp((0.5f - (((length(max(_e96, vec2<f32>(0f, 0f))) + min(max(_e96.x, _e96.y), 0f)) - _e92) * _e68)), 0f, 1f) * _e737) * _e1209));
    return;
}

@fragment
fn ps_main(@builtin(position) param: vec4<f32>, @location(0) param_1: vec2<f32>, @location(1) @interpolate(flat) param_2: vec4<f32>, @location(2) @interpolate(flat) param_3: vec4<f32>, @location(3) @interpolate(flat) param_4: vec4<f32>, @location(4) @interpolate(flat) param_5: vec4<f32>, @location(5) @interpolate(flat) param_6: vec4<f32>, @location(6) @interpolate(flat) param_7: vec4<f32>, @location(7) @interpolate(flat) param_8: vec4<u32>, @location(8) @interpolate(flat) param_9: vec2<f32>, @location(9) @interpolate(flat) param_10: vec4<f32>, @location(10) @interpolate(flat) param_11: vec3<f32>, @location(11) @interpolate(flat) param_12: vec4<f32>, @location(12) @interpolate(flat) param_13: vec4<f32>, @location(13) @interpolate(flat) param_14: vec4<f32>) -> @location(0) vec4<f32> {
    global_2 = param;
    global_3 = param_1;
    global_4 = param_2;
    global_5 = param_3;
    global_6 = param_4;
    global_7 = param_5;
    global_8 = param_6;
    global_9 = param_7;
    global_10 = param_8;
    global_11 = param_9;
    global_12 = param_10;
    global_13 = param_11;
    global_14 = param_12;
    global_15 = param_13;
    global_16 = param_14;
    function_();
    let _e31 = global_17;
    return _e31;
}
