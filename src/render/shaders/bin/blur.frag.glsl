#version 300 es
precision mediump float;
precision highp int;

layout(std140) uniform Blur
{
    highp vec2 _step;
    highp float sigma;
    highp float blur_pad;
} _22;

uniform highp sampler2D source;

in highp vec2 v0;
layout(location = 0) out highp vec4 _entryPointOutput;

void main()
{
    int _133 = int(ceil(3.0 * _22.sigma));
    highp vec4 _203;
    highp float _204;
    _204 = 1.0;
    _203 = texture(source, v0);
    for (int _202 = 1; _202 <= _133; )
    {
        highp float _156 = exp(float(-(_202 * _202)) / ((2.0 * _22.sigma) * _22.sigma));
        highp vec2 _164 = _22._step * float(_202);
        _204 += (2.0 * _156);
        _203 += ((texture(source, v0 + _164) + texture(source, v0 - _164)) * _156);
        _202++;
        continue;
    }
    _entryPointOutput = _203 / vec4(_204);
}

