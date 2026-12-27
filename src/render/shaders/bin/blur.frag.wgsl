struct type_4 {
    member: vec2<f32>,
    member_1: f32,
    member_2: f32,
}

@group(3) @binding(0)
var<uniform> global: type_4;
@group(2) @binding(0)
var global_1: texture_2d<f32>;
@group(2) @binding(1)
var global_2: sampler;
var<private> global_3: vec2<f32>;
var<private> global_4: vec4<f32>;

fn function_() {
    var phi_218_: f32;
    var phi_217_: vec4<f32>;
    var phi_216_: i32;
    var local: f32;
    var local_1: f32;
    var local_2: f32;
    var local_3: f32;
    var local_4: vec4<f32>;

    let _e9 = global_3;
    let _e11 = global.member_1;
    let _e15 = textureSample(global_1, global_2, _e9);
    phi_218_ = 1f;
    phi_217_ = _e15;
    phi_216_ = 1i;
    loop {
        let _e17 = phi_218_;
        let _e19 = phi_217_;
        let _e21 = phi_216_;
        local = _e17;
        local_1 = _e17;
        local_2 = _e17;
        local_3 = _e17;
        local_4 = _e19;
        if (_e21 <= i32(ceil((3f * _e11)))) {
            continue;
        } else {
            break;
        }
        continuing {
            let _e29 = exp((f32(-((_e21 * _e21))) / ((2f * _e11) * _e11)));
            let _e31 = global.member;
            let _e33 = (_e31 * f32(_e21));
            let _e35 = textureSample(global_1, global_2, (_e9 + _e33));
            let _e37 = textureSample(global_1, global_2, (_e9 - _e33));
            phi_218_ = (_e17 + (2f * _e29));
            phi_217_ = (_e19 + ((_e35 + _e37) * _e29));
            phi_216_ = (_e21 + 1i);
        }
    }
    let _e45 = local;
    let _e47 = local_1;
    let _e49 = local_2;
    let _e51 = local_3;
    let _e54 = local_4;
    global_4 = (_e54 / vec4<f32>(_e45, _e47, _e49, _e51));
    return;
}

@fragment
fn ps_main(@location(0) param: vec2<f32>) -> @location(0) vec4<f32> {
    global_3 = param;
    function_();
    let _e3 = global_4;
    return _e3;
}
