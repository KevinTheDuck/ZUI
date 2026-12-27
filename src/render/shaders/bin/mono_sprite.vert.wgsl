struct type_6 {
    member: vec4<f32>,
    member_1: vec4<f32>,
}

struct type_8 {
    member: array<type_6>,
}

struct type_9 {
    member: vec2<f32>,
    member_1: f32,
    member_2: u32,
    member_3: vec2<f32>,
    member_4: f32,
    member_5: f32,
}

struct type_10 {
    member: vec4<f32>,
    member_1: vec4<f32>,
    member_2: vec4<f32>,
    member_3: vec4<u32>,
}

struct type_12 {
    member: array<type_10>,
}

struct VertexOutput {
    @builtin(position) member: vec4<f32>,
    @location(0) member_1: vec2<f32>,
    @location(1) @interpolate(flat) member_2: vec4<f32>,
    @location(2) @interpolate(flat) member_3: u32,
    @location(3) @interpolate(flat) member_4: vec3<f32>,
}

@group(0) @binding(4)
var<storage> global: type_8;
@group(1) @binding(0)
var<uniform> global_1: type_9;
@group(0) @binding(2)
var<storage> global_2: type_12;
var<private> global_3: u32;
var<private> global_4: u32;
var<private> global_5: vec4<f32> = vec4<f32>(0f, 0f, 0f, 1f);
var<private> global_6: vec2<f32>;
var<private> global_7: vec4<f32>;
var<private> global_8: u32;
var<private> global_9: vec3<f32>;

fn function_() {
    var local: array<vec2<f32>, 6>;
    var phi_574_: vec4<f32>;

    let _e21 = global_3;
    let _e22 = global_4;
    let _e24 = global_1.member_2;
    let _e25 = (_e24 + _e22);
    let _e29 = global_2.member[_e25].member;
    let _e33 = global_2.member[_e25].member_1;
    let _e37 = global_2.member[_e25].member_2;
    let _e41 = global_2.member[_e25].member_3;
    local = array<vec2<f32>, 6>(vec2<f32>(0f, 0f), vec2<f32>(1f, 0f), vec2<f32>(0f, 1f), vec2<f32>(0f, 1f), vec2<f32>(1f, 0f), vec2<f32>(1f, 1f));
    let _e43 = local[_e21];
    let _e48 = global.member[_e41.x].member;
    let _e52 = global.member[_e41.x].member_1;
    let _e56 = (_e29.xy + (_e43 * _e29.zw));
    let _e74 = global_1.member_3;
    let _e77 = global_1.member_1;
    switch i32(0u) {
        default: {
            let _e81 = f32((_e41.z & 16777215u));
            let _e83 = global_1.member_4;
            if (_e81 <= _e83) {
                phi_574_ = vec4<f32>(-2f, -2f, 0f, 1f);
                break;
            }
            let _e86 = global_1.member;
            let _e89 = ((((((vec2<f32>(((_e48.x * _e56.x) + (_e48.z * _e56.y)), ((_e48.y * _e56.x) + (_e48.w * _e56.y))) + _e52.xy) - _e74) * _e77) / _e86) * 2f) - vec2<f32>(1f, 1f));
            phi_574_ = vec4<f32>(_e89.x, -(_e89.y), (max((65534f - _e81), 0f) * 0.000015259022f), 1f);
            break;
        }
    }
    let _e98 = phi_574_;
    let _e105 = (_e33.xyz * _e33.w);
    global_5 = _e98;
    global_6 = (_e37.xy + (_e43 * _e37.zw));
    global_7 = vec4<f32>(_e105.x, _e105.y, _e105.z, _e33.w);
    global_8 = _e41.y;
    global_9 = vec3<f32>(_e77, _e74.x, _e74.y);
    return;
}

@vertex
fn vs_main(@builtin(vertex_index) param: u32, @builtin(instance_index) param_1: u32) -> VertexOutput {
    global_3 = param;
    global_4 = param_1;
    function_();
    let _e9 = global_5;
    let _e10 = global_6;
    let _e11 = global_7;
    let _e12 = global_8;
    let _e13 = global_9;
    return VertexOutput(_e9, _e10, _e11, _e12, _e13);
}
