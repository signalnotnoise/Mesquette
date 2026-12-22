#include <metal_stdlib>
using namespace metal;

struct FlameVertex {
    float4 position [[position]];
    float2 uv;
    float3 clock;
};

vertex FlameVertex exhaustVertex(uint i [[vertex_id]], constant float4 *params [[buffer(0)]]) {
    const float2 corners[] = {{0,-1},{1,-1},{0,1},{1,-1},{1,1},{0,1}};
    float2 d = params[0].zw;
    float2 side = normalize(float2(-d.y,d.x));
    float2 uv = corners[i];
    float2 pixel = params[0].xy + uv.x*d + uv.y*side*params[1].x;
    return {float4(pixel*params[2].xy + float2(-1,1),0,1),uv,params[1].yzw};
}

fragment float4 exhaustFragment(FlameVertex in [[stage_in]]) {
    float x = in.uv.x, t = in.clock.x, phase = in.clock.y;
    float wave = sin(32*x - 18*t + phase) + .5*sin(57*x - 31*t);
    float y = abs(in.uv.y + .035*x*wave);
    float width = .31*(1-.65*x)*(1+.13*wave);
    float core = exp(-pow(y/width,2.f));
    float diamonds = pow(.5+.5*cos(28*x-6*t+phase),3.f);
    float fade = (1-smoothstep(.1,1.,x)) * smoothstep(0.,.06,x);
    float3 color = mix(float3(.26,.47,1),float3(1,.33,.075),smoothstep(.05,.42,x));
    float3 glow = color*(core*.94 + .32*exp(-6*y*y)) + float3(1,.85,.57)*core*core*(.5+diamonds);
    return float4(glow*fade*in.clock.z,min(in.clock.z,1.f)*fade*min(1.f,core+.26*exp(-6*y*y)));
}
