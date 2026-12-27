struct type_5 {
    member: vec2<f32>,
    member_1: f32,
    member_2: f32,
    member_3: array<vec4<f32>, 4>,
}

@group(3) @binding(0)
var<uniform> global: type_5;
var<private> global_1: vec2<f32>;
var<private> global_2: vec4<f32>;

fn function_() {
    let _e6 = global_1;
    let _e10 = global.member_3[0i][0u];
    global_2 = vec4<f32>(_e6.x, _e6.y, _e10, 1f);
    return;
}

@fragment
fn ps_main(@location(0) param: vec2<f32>) -> @location(0) vec4<f32> {
    global_1 = param;
    function_();
    let _e3 = global_2;
    return _e3;
}
