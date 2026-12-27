struct type_5 {
    member: vec2<f32>,
    member_1: f32,
    member_2: u32,
    member_3: vec2<f32>,
    member_4: f32,
    member_5: f32,
}

struct type_6 {
    member: vec4<f32>,
    member_1: vec4<f32>,
    member_2: vec4<u32>,
}

struct type_8 {
    member: array<type_6>,
}

struct VertexOutput {
    @builtin(position) member: vec4<f32>,
    @location(0) @interpolate(flat) member_1: vec4<f32>,
}

@group(1) @binding(0)
var<uniform> global: type_5;
@group(0) @binding(7)
var<storage> global_1: type_8;
var<private> global_2: u32;
var<private> global_3: u32;
var<private> global_4: vec4<f32> = vec4<f32>(0f, 0f, 0f, 1f);
var<private> global_5: vec4<f32>;

fn function_() {
    var local: array<vec2<f32>, 6>;
    var phi_317_: vec4<f32>;

    let _e18 = global_2;
    let _e19 = global_3;
    let _e21 = global.member_2;
    let _e22 = (_e21 & 2147483647u);
    let _e26 = select((_e22 - _e19), (_e22 + _e19), (_e21 == _e22));
    let _e30 = global_1.member[_e26].member;
    let _e34 = global_1.member[_e26].member_1;
    let _e38 = global_1.member[_e26].member_2;
    local = array<vec2<f32>, 6>(vec2<f32>(0f, 0f), vec2<f32>(1f, 0f), vec2<f32>(0f, 1f), vec2<f32>(0f, 1f), vec2<f32>(1f, 0f), vec2<f32>(1f, 1f));
    let _e42 = local[_e18];
    let _e45 = global.member_3;
    let _e47 = global.member_1;
    switch i32(0u) {
        default: {
            let _e54 = f32((_e38.x & 16777215u));
            let _e56 = global.member_4;
            if (_e54 <= _e56) {
                phi_317_ = vec4<f32>(-2f, -2f, 0f, 1f);
                break;
            }
            let _e59 = global.member;
            let _e62 = ((((mix(_e30.xy, _e30.zw, _e42) - round((_e45 * _e47))) / _e59) * 2f) - vec2<f32>(1f, 1f));
            phi_317_ = vec4<f32>(_e62.x, -(_e62.y), (max((65534f - _e54), 0f) * 0.000015259022f), 1f);
            break;
        }
    }
    let _e71 = phi_317_;
    global_4 = _e71;
    global_5 = _e34;
    return;
}

@vertex
fn vs_main(@builtin(vertex_index) param: u32, @builtin(instance_index) param_1: u32) -> VertexOutput {
    global_2 = param;
    global_3 = param_1;
    function_();
    let _e6 = global_4;
    let _e7 = global_5;
    return VertexOutput(_e6, _e7);
}
