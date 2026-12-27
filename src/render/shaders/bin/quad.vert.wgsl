struct type_6 {
    member: vec4<f32>,
    member_1: vec4<f32>,
}

struct type_8 {
    member: array<type_6>,
}

struct type_11 {
    member: vec2<f32>,
    member_1: f32,
    member_2: u32,
    member_3: vec2<f32>,
    member_4: f32,
    member_5: f32,
}

struct type_12 {
    member: vec4<f32>,
    member_1: vec4<f32>,
    member_2: vec4<f32>,
    member_3: vec4<f32>,
    member_4: vec4<f32>,
    member_5: vec4<f32>,
    member_6: vec4<f32>,
    member_7: vec4<f32>,
    member_8: vec4<f32>,
    member_9: vec4<u32>,
    member_10: u32,
    member_11: f32,
    member_12: u32,
    member_13: u32,
    member_14: vec4<f32>,
    member_15: vec4<f32>,
}

struct type_14 {
    member: array<type_12>,
}

struct VertexOutput {
    @builtin(position) member: vec4<f32>,
    @location(0) member_1: vec2<f32>,
    @location(1) @interpolate(flat) member_2: vec4<f32>,
    @location(2) @interpolate(flat) member_3: vec4<f32>,
    @location(3) @interpolate(flat) member_4: vec4<f32>,
    @location(4) @interpolate(flat) member_5: vec4<f32>,
    @location(5) @interpolate(flat) member_6: vec4<f32>,
    @location(6) @interpolate(flat) member_7: vec4<f32>,
    @location(7) @interpolate(flat) member_8: vec4<u32>,
    @location(8) @interpolate(flat) member_9: vec2<f32>,
    @location(9) @interpolate(flat) member_10: vec4<f32>,
    @location(10) @interpolate(flat) member_11: vec3<f32>,
    @location(11) @interpolate(flat) member_12: vec4<f32>,
    @location(12) @interpolate(flat) member_13: vec4<f32>,
    @location(13) @interpolate(flat) member_14: vec4<f32>,
}

@group(0) @binding(4)
var<storage> global: type_8;
@group(1) @binding(0)
var<uniform> global_1: type_11;
@group(0) @binding(1)
var<storage> global_2: type_14;
var<private> global_3: u32;
var<private> global_4: u32;
var<private> global_5: vec4<f32> = vec4<f32>(0f, 0f, 0f, 1f);
var<private> global_6: vec2<f32>;
var<private> global_7: vec4<f32>;
var<private> global_8: vec4<f32>;
var<private> global_9: vec4<f32>;
var<private> global_10: vec4<f32>;
var<private> global_11: vec4<f32>;
var<private> global_12: vec4<f32>;
var<private> global_13: vec4<u32>;
var<private> global_14: vec2<f32>;
var<private> global_15: vec4<f32>;
var<private> global_16: vec3<f32>;
var<private> global_17: vec4<f32>;
var<private> global_18: vec4<f32>;
var<private> global_19: vec4<f32>;

fn function_() {
    var local: array<vec2<f32>, 6>;
    var phi_1284_: vec4<f32>;
    var phi_1193_: vec4<f32>;
    var phi_1192_: vec4<f32>;
    var phi_1191_: vec4<f32>;
    var phi_1194_: vec4<f32>;

    let _e38 = global_3;
    let _e39 = global_4;
    let _e41 = global_1.member_2;
    let _e42 = (_e41 + _e39);
    let _e46 = global_2.member[_e42].member;
    let _e50 = global_2.member[_e42].member_1;
    let _e54 = global_2.member[_e42].member_2;
    let _e58 = global_2.member[_e42].member_3;
    let _e62 = global_2.member[_e42].member_4;
    let _e66 = global_2.member[_e42].member_5;
    let _e70 = global_2.member[_e42].member_6;
    let _e74 = global_2.member[_e42].member_7;
    let _e78 = global_2.member[_e42].member_8;
    let _e82 = global_2.member[_e42].member_9;
    let _e86 = global_2.member[_e42].member_10;
    let _e90 = global_2.member[_e42].member_11;
    let _e94 = global_2.member[_e42].member_12;
    let _e98 = global_2.member[_e42].member_13;
    let _e102 = global_2.member[_e42].member_14;
    let _e106 = global_2.member[_e42].member_15;
    let _e111 = global.member[_e82.w].member;
    let _e115 = global.member[_e82.w].member_1;
    let _e117 = global_1.member_1;
    let _e128 = max((_e117 * sqrt(abs(((_e111.x * _e111.w) - (_e111.y * _e111.z))))), 0.000001f);
    let _e131 = (_e46.xy + _e46.zw);
    let _e136 = vec4<f32>(_e46.x, _e46.y, _e131.x, _e131.y);
    let _e144 = (_e136 + ((step(vec4<f32>(0.00390625f, 0.00390625f, 0.00390625f, 0.00390625f), (abs((_e106 - _e136)) * _e128)) / vec4(_e128)) * vec4<f32>(-1f, -1f, 1f, 1f)));
    let _e147 = clamp(_e106, _e144.xyxy, _e144.zwzw);
    phi_1284_ = _e147;
    if ((_e147.z <= _e147.x) || (_e147.w <= _e147.y)) {
        phi_1284_ = _e144.xwxw;
    }
    let _e157 = phi_1284_;
    let _e158 = (_e38 / 6u);
    if (_e158 == 0u) {
        phi_1191_ = vec4<f32>(_e144.x, _e144.y, _e144.z, _e157.y);
    } else {
        if (_e158 == 1u) {
            phi_1192_ = vec4<f32>(_e144.x, _e157.w, _e144.z, _e144.w);
        } else {
            if (_e158 == 2u) {
                phi_1193_ = vec4<f32>(_e144.x, _e157.y, _e157.x, _e157.w);
            } else {
                phi_1193_ = vec4<f32>(_e157.z, _e157.y, _e144.z, _e157.w);
            }
            let _e183 = phi_1193_;
            phi_1192_ = _e183;
        }
        let _e185 = phi_1192_;
        phi_1191_ = _e185;
    }
    let _e187 = phi_1191_;
    local = array<vec2<f32>, 6>(vec2<f32>(0f, 0f), vec2<f32>(1f, 0f), vec2<f32>(0f, 1f), vec2<f32>(0f, 1f), vec2<f32>(1f, 0f), vec2<f32>(1f, 1f));
    let _e192 = local[(_e38 % 6u)];
    let _e193 = mix(_e187.xy, _e187.zw, _e192);
    let _e206 = global_1.member_3;
    switch i32(0u) {
        default: {
            let _e211 = f32((_e94 & 16777215u));
            let _e213 = global_1.member_4;
            if (_e211 <= _e213) {
                phi_1194_ = vec4<f32>(-2f, -2f, 0f, 1f);
                break;
            }
            let _e216 = global_1.member;
            let _e219 = ((((((vec2<f32>(((_e111.x * _e193.x) + (_e111.z * _e193.y)), ((_e111.y * _e193.x) + (_e111.w * _e193.y))) + _e115.xy) - _e206) * _e117) / _e216) * 2f) - vec2<f32>(1f, 1f));
            phi_1194_ = vec4<f32>(_e219.x, -(_e219.y), (max((65534f - _e211), 0f) * 0.000015259022f), 1f);
            break;
        }
    }
    let _e228 = phi_1194_;
    let _e231 = (_e50.xyz * _e50.w);
    let _e238 = (_e54.xyz * _e54.w);
    let _e245 = (_e58.xyz * _e58.w);
    let _e252 = (_e62.xyz * _e62.w);
    let _e259 = (_e66.xyz * _e66.w);
    global_5 = _e228;
    global_6 = _e193;
    global_7 = _e46;
    global_8 = vec4<f32>(_e231.x, _e231.y, _e231.z, _e50.w);
    global_9 = vec4<f32>(_e238.x, _e238.y, _e238.z, _e54.w);
    global_10 = _e70;
    global_11 = _e74;
    global_12 = _e78;
    global_13 = vec4<u32>((_e82.x | (_e98 << u32(16i))), _e82.y, _e82.z, _e86);
    global_14 = vec2<f32>(_e128, _e90);
    global_15 = _e102;
    global_16 = vec3<f32>(_e117, _e206.x, _e206.y);
    global_17 = vec4<f32>(_e245.x, _e245.y, _e245.z, _e58.w);
    global_18 = vec4<f32>(_e252.x, _e252.y, _e252.z, _e62.w);
    global_19 = vec4<f32>(_e259.x, _e259.y, _e259.z, _e66.w);
    return;
}

@vertex
fn vs_main(@builtin(vertex_index) param: u32, @builtin(instance_index) param_1: u32) -> VertexOutput {
    global_3 = param;
    global_4 = param_1;
    function_();
    let _e19 = global_5;
    let _e20 = global_6;
    let _e21 = global_7;
    let _e22 = global_8;
    let _e23 = global_9;
    let _e24 = global_10;
    let _e25 = global_11;
    let _e26 = global_12;
    let _e27 = global_13;
    let _e28 = global_14;
    let _e29 = global_15;
    let _e30 = global_16;
    let _e31 = global_17;
    let _e32 = global_18;
    let _e33 = global_19;
    return VertexOutput(_e19, _e20, _e21, _e22, _e23, _e24, _e25, _e26, _e27, _e28, _e29, _e30, _e31, _e32, _e33);
}
