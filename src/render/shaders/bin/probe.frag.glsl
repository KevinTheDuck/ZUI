#version 300 es
precision mediump float;
precision highp int;

layout(std140) uniform Box
{
    highp vec2 size;
    highp float time;
    highp float scale;
    highp vec4 params[4];
} _23;

in highp vec2 v0;
layout(location = 0) out highp vec4 _entryPointOutput;

void main()
{
    _entryPointOutput = vec4(v0, _23.params[0].x, 1.0);
}

