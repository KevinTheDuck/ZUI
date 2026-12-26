#version 300 es
precision mediump float;
precision highp int;

flat in highp vec4 v0;
layout(location = 0) out highp vec4 _entryPointOutput;

void main()
{
    _entryPointOutput = v0;
}

