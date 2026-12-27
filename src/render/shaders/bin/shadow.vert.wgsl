struct type_7 {
    member: vec4<f32>,
    member_1: vec4<f32>,
}

struct type_9 {
    member: array<type_7>,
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
    member_5: f32,
    member_6: u32,
    member_7: u32,
    member_8: u32,
    member_9: u32,
    member_10: f32,
    member_11: vec2<u32>,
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
    @location(6) @interpolate(flat) member_7: vec2<f32>,
    @location(7) @interpolate(flat) member_8: vec3<f32>,
    @location(8) @interpolate(flat) member_9: vec3<u32>,
    @location(9) @interpolate(flat) member_10: vec4<f32>,
    @location(10) @interpolate(flat) member_11: vec4<f32>,
}

@group(0) @binding(4)
var<storage> global: type_9;
@group(1) @binding(0)
var<uniform> global_1: type_11;
@group(0) @binding(0)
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
var<private> global_12: vec2<f32>;
var<private> global_13: vec3<f32>;
var<private> global_14: vec3<u32>;
var<private> global_15: vec4<f32>;
var<private> global_16: vec4<f32>;

fn function_() {
    var local: array<vec2<f32>, 6>;
    var phi_1376_: vec4<f32>;
    var phi_1284_: vec4<f32>;
    var phi_1283_: vec4<f32>;
    var phi_1282_: vec4<f32>;
    var phi_1285_: vec4<f32>;

    let _e45 = global_3;
    let _e46 = global_4;
    let _e48 = global_1.member_2;
    let _e49 = (_e48 + _e46);
    let _e53 = global_2.member[_e49].member;
    let _e57 = global_2.member[_e49].member_1;
    let _e61 = global_2.member[_e49].member_2;
    let _e65 = global_2.member[_e49].member_3;
    let _e69 = global_2.member[_e49].member_4;
    let _e73 = global_2.member[_e49].member_5;
    let _e77 = global_2.member[_e49].member_6;
    let _e81 = global_2.member[_e49].member_7;
    let _e85 = global_2.member[_e49].member_8;
    let _e89 = global_2.member[_e49].member_9;
    let _e93 = global_2.member[_e49].member_10;
    let _e97 = global.member[_e81].member;
    let _e101 = global.member[_e81].member_1;
    let _e103 = global_1.member_1;
    let _e114 = max((_e103 * sqrt(abs(((_e97.x * _e97.w) - (_e97.y * _e97.z))))), 0.000001f);
    let _e116 = (_e77 != 0u);
    let _e118 = select(_e53, _e61, vec4(_e116));
    let _e120 = (1f / _e114);
    let _e125 = (min(_e53.z, _e53.w) * 0.5f);
    let _e127 = min(_e57, vec4(_e125));
    let _e134 = max((vec4((0.25f * (_e73 * _e73))) + ((_e127 * 0.035157f) * _e127)), vec4<f32>(0.000001f, 0.000001f, 0.000001f, 0.000001f));
    let _e166 = ((_e118.xyxy + vec4<f32>(0f, 0f, _e118.z, _e118.w)) + (vec4<f32>(-1f, -1f, 1f, 1f) * (select(_e93, 0f, _e116) + _e120)));
    let _e169 = clamp(select(((_e61.xyxy + vec4<f32>(0f, 0f, _e61.z, _e61.w)) + (((vec4<f32>(max(_e65.x, _e65.w), max(_e65.x, _e65.y), max(_e65.y, _e65.z), max(_e65.z, _e65.w)) * 0.2928933f) + vec4(_e120)) * vec4<f32>(1f, 1f, -1f, -1f))), vec4<f32>(0f, 0f, 0f, 0f), vec4(((_e116 || (_e97.y != 0f)) || (_e97.z != 0f)))), _e166.xyxy, _e166.zwzw);
    phi_1376_ = _e169;
    if ((_e169.z <= _e169.x) || (_e169.w <= _e169.y)) {
        phi_1376_ = _e166.xwxw;
    }
    let _e179 = phi_1376_;
    let _e180 = (_e45 / 6u);
    if (_e180 == 0u) {
        phi_1282_ = vec4<f32>(_e166.x, _e166.y, _e166.z, _e179.y);
    } else {
        if (_e180 == 1u) {
            phi_1283_ = vec4<f32>(_e166.x, _e179.w, _e166.z, _e166.w);
        } else {
            if (_e180 == 2u) {
                phi_1284_ = vec4<f32>(_e166.x, _e179.y, _e179.x, _e179.w);
            } else {
                phi_1284_ = vec4<f32>(_e179.z, _e179.y, _e166.z, _e179.w);
            }
            let _e205 = phi_1284_;
            phi_1283_ = _e205;
        }
        let _e207 = phi_1283_;
        phi_1282_ = _e207;
    }
    let _e209 = phi_1282_;
    local = array<vec2<f32>, 6>(vec2<f32>(0f, 0f), vec2<f32>(1f, 0f), vec2<f32>(0f, 1f), vec2<f32>(0f, 1f), vec2<f32>(1f, 0f), vec2<f32>(1f, 1f));
    let _e214 = local[(_e45 % 6u)];
    let _e215 = mix(_e209.xy, _e209.zw, _e214);
    let _e228 = global_1.member_3;
    switch i32(0u) {
        default: {
            let _e233 = f32((_e89 & 16777215u));
            let _e235 = global_1.member_4;
            if (_e233 <= _e235) {
                phi_1285_ = vec4<f32>(-2f, -2f, 0f, 1f);
                break;
            }
            let _e238 = global_1.member;
            let _e241 = ((((((vec2<f32>(((_e97.x * _e215.x) + (_e97.z * _e215.y)), ((_e97.y * _e215.x) + (_e97.w * _e215.y))) + _e101.xy) - _e228) * _e103) / _e238) * 2f) - vec2<f32>(1f, 1f));
            phi_1285_ = vec4<f32>(_e241.x, -(_e241.y), (max((65534f - _e233), 0f) * 0.000015259022f), 1f);
            break;
        }
    }
    let _e250 = phi_1285_;
    let _e253 = (_e69.xyz * _e69.w);
    global_5 = _e250;
    global_6 = _e215;
    global_7 = _e53;
    global_8 = _e127;
    global_9 = _e61;
    global_10 = _e65;
    global_11 = vec4<f32>(_e253.x, _e253.y, _e253.z, _e69.w);
    global_12 = vec2<f32>((_e73 * 0.5f), _e114);
    global_13 = vec3<f32>(_e103, _e228.x, _e228.y);
    global_14 = vec3<u32>(_e77, _e85, select(select(2u, 1u, (_e125 < ((_e73 * 1.625f) + (0.5f * max(max(_e127.x, _e127.y), max(_e127.z, _e127.w)))))), 0u, !(all((_e127 <= vec4((_e73 * 1.75f)))))));
    global_15 = (((_e127 * 0.2146018f) * _e127) / (_e134 * 6.2831855f));
    global_16 = (vec4<f32>(0.5f, 0.5f, 0.5f, 0.5f) / _e134);
    return;
}

@vertex
fn vs_main(@builtin(vertex_index) param: u32, @builtin(instance_index) param_1: u32) -> VertexOutput {
    global_3 = param;
    global_4 = param_1;
    function_();
    let _e16 = global_5;
    let _e17 = global_6;
    let _e18 = global_7;
    let _e19 = global_8;
    let _e20 = global_9;
    let _e21 = global_10;
    let _e22 = global_11;
    let _e23 = global_12;
    let _e24 = global_13;
    let _e25 = global_14;
    let _e26 = global_15;
    let _e27 = global_16;
    return VertexOutput(_e16, _e17, _e18, _e19, _e20, _e21, _e22, _e23, _e24, _e25, _e26, _e27);
}
