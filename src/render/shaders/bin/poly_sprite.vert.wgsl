struct type_7 {
    member: vec4<f32>,
    member_1: vec4<f32>,
}

struct type_9 {
    member: array<type_7>,
}

struct type_10 {
    member: vec2<f32>,
    member_1: f32,
    member_2: u32,
    member_3: vec2<f32>,
    member_4: f32,
    member_5: f32,
}

struct type_11 {
    member: vec4<f32>,
    member_1: vec4<f32>,
    member_2: vec4<f32>,
    member_3: f32,
    member_4: u32,
    member_5: u32,
    member_6: u32,
    member_7: vec4<u32>,
}

struct type_13 {
    member: array<type_11>,
}

struct VertexOutput {
    @builtin(position) member: vec4<f32>,
    @location(0) member_1: vec2<f32>,
    @location(1) member_2: vec2<f32>,
    @location(2) @interpolate(flat) member_3: vec4<f32>,
    @location(3) @interpolate(flat) member_4: vec4<f32>,
    @location(4) @interpolate(flat) member_5: vec2<f32>,
    @location(5) @interpolate(flat) member_6: vec3<f32>,
    @location(6) @interpolate(flat) member_7: vec3<u32>,
    @location(7) @interpolate(flat) member_8: vec4<f32>,
}

@group(0) @binding(4)
var<storage> global: type_9;
@group(1) @binding(0)
var<uniform> global_1: type_10;
@group(0) @binding(3)
var<storage> global_2: type_13;
var<private> global_3: u32;
var<private> global_4: u32;
var<private> global_5: vec4<f32> = vec4<f32>(0f, 0f, 0f, 1f);
var<private> global_6: vec2<f32>;
var<private> global_7: vec2<f32>;
var<private> global_8: vec4<f32>;
var<private> global_9: vec4<f32>;
var<private> global_10: vec2<f32>;
var<private> global_11: vec3<f32>;
var<private> global_12: vec3<u32>;
var<private> global_13: vec4<f32>;

fn function_() {
    var local: array<vec2<f32>, 6>;
    var phi_778_: vec4<f32>;

    let _e30 = global_3;
    let _e31 = global_4;
    let _e33 = global_1.member_2;
    let _e34 = (_e33 + _e31);
    let _e38 = global_2.member[_e34].member;
    let _e42 = global_2.member[_e34].member_1;
    let _e46 = global_2.member[_e34].member_2;
    let _e50 = global_2.member[_e34].member_3;
    let _e54 = global_2.member[_e34].member_4;
    let _e58 = global_2.member[_e34].member_5;
    let _e62 = global_2.member[_e34].member_6;
    let _e66 = global_2.member[_e34].member_7;
    let _e70 = global.member[_e58].member;
    let _e74 = global.member[_e58].member_1;
    local = array<vec2<f32>, 6>(vec2<f32>(0f, 0f), vec2<f32>(1f, 0f), vec2<f32>(0f, 1f), vec2<f32>(0f, 1f), vec2<f32>(1f, 0f), vec2<f32>(1f, 1f));
    let _e76 = local[_e30];
    let _e78 = global_1.member_1;
    let _e89 = max((_e78 * sqrt(abs(((_e70.x * _e70.w) - (_e70.y * _e70.z))))), 0.000001f);
    let _e92 = ((_e70.y != 0f) || (_e70.z != 0f));
    let _e93 = _e38.zw;
    let _e98 = select(vec2<f32>(0f, 0f), (vec2<f32>(1f, 1f) / (max(_e93, vec2<f32>(0.000001f, 0.000001f)) * _e89)), vec2(_e92));
    let _e102 = ((_e76 * (vec2<f32>(1f, 1f) + (_e98 * 2f))) - _e98);
    let _e105 = (_e38.xy + (_e102 * _e93));
    let _e119 = global_1.member_3;
    switch i32(0u) {
        default: {
            let _e124 = f32((_e66.x & 16777215u));
            let _e126 = global_1.member_4;
            if (_e124 <= _e126) {
                phi_778_ = vec4<f32>(-2f, -2f, 0f, 1f);
                break;
            }
            let _e129 = global_1.member;
            let _e132 = ((((((vec2<f32>(((_e70.x * _e105.x) + (_e70.z * _e105.y)), ((_e70.y * _e105.x) + (_e70.w * _e105.y))) + _e74.xy) - _e119) * _e78) / _e129) * 2f) - vec2<f32>(1f, 1f));
            phi_778_ = vec4<f32>(_e132.x, -(_e132.y), (max((65534f - _e124), 0f) * 0.000015259022f), 1f);
            break;
        }
    }
    let _e141 = phi_778_;
    global_5 = _e141;
    global_6 = _e105;
    global_7 = (_e46.xy + (_e102 * _e46.zw));
    global_8 = _e38;
    global_9 = _e42;
    global_10 = vec2<f32>(_e50, _e89);
    global_11 = vec3<f32>(_e78, _e119.x, _e119.y);
    global_12 = vec3<u32>(_e54, _e62, select(0u, 1u, (_e92 || any((_e42 > vec4<f32>(0f, 0f, 0f, 0f))))));
    global_13 = _e46;
    return;
}

@vertex
fn vs_main(@builtin(vertex_index) param: u32, @builtin(instance_index) param_1: u32) -> VertexOutput {
    global_3 = param;
    global_4 = param_1;
    function_();
    let _e13 = global_5;
    let _e14 = global_6;
    let _e15 = global_7;
    let _e16 = global_8;
    let _e17 = global_9;
    let _e18 = global_10;
    let _e19 = global_11;
    let _e20 = global_12;
    let _e21 = global_13;
    return VertexOutput(_e13, _e14, _e15, _e16, _e17, _e18, _e19, _e20, _e21);
}
