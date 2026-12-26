#version 300 es

out vec2 v0;

void main()
{
    vec2 _84 = vec2(float((uint(gl_VertexID) << uint(1)) & 2u), float(uint(gl_VertexID) & 2u));
    gl_Position = vec4((_84 * 2.0) - vec2(1.0), 0.0, 1.0);
    v0 = _84;
}

