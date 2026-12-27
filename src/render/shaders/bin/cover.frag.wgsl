var<private> global: vec4<f32>;
var<private> global_1: vec4<f32>;

fn function_() {
    let _e2 = global;
    global_1 = _e2;
    return;
}

@fragment
fn ps_main(@location(0) @interpolate(flat) param: vec4<f32>) -> @location(0) vec4<f32> {
    global = param;
    function_();
    let _e3 = global_1;
    return _e3;
}
