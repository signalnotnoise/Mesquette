#include <metal_stdlib>
using namespace metal;

struct FXCamera { float4 right, up, back, center, weather, clock; };

static float fxHash(float3 p) {
    p = fract(p*float3(.1031,.1030,.0973));
    p += dot(p,p.yxz+33.33);
    return fract((p.x+p.y)*p.z);
}
static float vapor(float3 p) {
    float3 b = floor(p), u = fract(p);
    u = u*u*(3-2*u);
    float4 a = float4(fxHash(b),fxHash(b+float3(1,0,0)),fxHash(b+float3(0,1,0)),fxHash(b+float3(1,1,0)));
    b.z += 1;
    float4 c = float4(fxHash(b),fxHash(b+float3(1,0,0)),fxHash(b+float3(0,1,0)),fxHash(b+float3(1,1,0)));
    float4 v = mix(a,c,u.z);
    return mix(mix(v.x,v.y,u.x),mix(v.z,v.w,u.x),u.y);
}
vertex float4 atmosphereVertex(uint i [[vertex_id]]) {
    return float4(i==1 ? 3.f:-1.f,i==2 ? 3.f:-1.f,0,1);
}
static float3 skyRay(float2 pixel, constant FXCamera &c) {
    float2 uv = (pixel-float2(c.right.w,c.up.w)*.5)*float2(1,-1)/c.clock.y;
    return normalize(uv.x*c.right.xyz+uv.y*c.up.xyz-c.back.xyz);
}

static float3 mistColor(constant FXCamera &c) {
    float sun = saturate(.5+.55*cos((c.clock.z-12)*.261799));
    return mix(float3(.13,.18,.29),float3(.81,.87,.93),sun);
}

fragment float4 volumeFragment(float4 pos [[position]], constant FXCamera &c [[buffer(0)]]) {
    float2 size = float2(c.right.w,c.up.w);
    float3 ray = skyRay(pos.xy * size / ceil(size*.5), c);
    float3 eye = c.back.xyz*c.back.w;
    float t = c.clock.x;
    float3 mist = mistColor(c);
    float4 result = 0;
    // Integrate extinction through a moving cloud deck and low ground fog.
    if (c.weather.y+c.weather.z>0) {
        float stepSize = (c.back.w+3)/20;
        float jitter = fxHash(float3(floor(pos.xy),4));
        for (int i=0;i<20;++i) {
            float3 p = eye + ray * ((float(i)+jitter)*stepSize);
            float low = c.weather.y*exp(-abs(p.z+.32)*6);
            float high = c.weather.z*(1-smoothstep(.08,.46,abs(p.z-.88)));
            if (low+high<.005) continue;
            float3 q = (p+float3(.032*t,.012*t,0))*float3(2.2,2.2,4);
            float n = vapor(q)*.68 + vapor(q*2.21)*.23 + vapor(q*5.12)*.09;
            float density = low*(.25+n)*.9 + high*smoothstep(.36,.68,n)*3;
            float alpha = 1-exp(-density*stepSize);
            float3 light = mist*(.72+.32*n+.19*high);
            result += (1-result.a)*alpha*float4(light,1);
        }
    }
    return result;
}

static float4 atmosphere(float2 pixel, constant FXCamera &c, float4 volume) {
    float3 ray = skyRay(pixel,c);
    float3 mist = mistColor(c);
    float t = c.clock.x;
    float horizon = exp(-abs(ray.z)*5);
    float haze = c.weather.x*(.06+.52*horizon)*(1-exp(-c.back.w*.65));
    float4 result = float4(mist*haze,haze);
    result += (1-result.a)*volume;
    if (c.weather.w>0) {
        float cycle = floor(t/8);
        float flash = exp(-abs(fmod(t,8.f)-3.f)*7)*c.weather.w;
        float az = atan2(ray.y,ray.x) + 3.14159;
        float x = az - (cycle==0 ? 0 : 6.283*fxHash(float3(cycle,0,0)));
        x = atan2(sin(x),cos(x));
        x += .09*(vapor(float3(ray.z*13,cycle,3))-.5)+.024*(vapor(float3(ray.z*65,cycle,2))-.5);
        float bolt = exp(-abs(x)*330)*smoothstep(.01,.09,ray.z)*(1-smoothstep(.4,.6,ray.z));
        result.rgb += flash*float3(.65,.78,1)*(.23+bolt);
    }
    return result;
}

fragment float4 atmosphereFragment(float4 pos [[position]], constant FXCamera &c [[buffer(0)]]) {
    return atmosphere(pos.xy, c, float4(0));
}

fragment float4 compositeVolume(float4 pos [[position]], constant FXCamera &c [[buffer(0)]],
                                texture2d<float> volume [[texture(0)]]) {
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = pos.xy / float2(c.right.w,c.up.w);
    return atmosphere(pos.xy, c, volume.sample(linearSampler, uv));
}

struct FXVertex { float4 position [[position]]; float2 uv; float4 color; };
vertex FXVertex particleVertex(uint v [[vertex_id]],uint id [[instance_id]],
                               constant FXCamera &c [[buffer(0)]],constant float4 *data [[buffer(1)]]) {
    const float2 corners[]={{-1,-1},{1,-1},{-1,1},{1,-1},{1,1},{-1,1}};
    float2 uv = corners[v];
    int kind = int(data[0].x);
    float t = c.clock.x;
    float3 seed = float3(float(id),float(kind),kind<2 ? 0.f : data[1].w);
    float3 r = float3(fxHash(seed+11),fxHash(seed+23),fxHash(seed+37));
    float3 p, color;
    float size, opacity;
    if (kind<2) {
        bool rain = kind==0;
        p = r*4-2;
        p.z = fract(r.z-t*(rain ? .84:.09))*4-2;
        p.x += (rain ? -.12*p.z : .08*sin(t*1.3+r.y*50));
        size = rain ? .0016 : .003+.004*r.x;
        opacity = rain ? .36 : .84;
        color = rain ? float3(.65,.78,.95) : float3(.94,.97,1);
    } else {
        float age = fract(r.z+t/data[0].w);
        float seconds = age*data[0].w;
        float f = min(31.999f,32*seconds/data[2].w);
        int k = int(f)+3;
        float4 sample = mix(data[k],data[k+1],fract(f));
        float spread = data[0].z*seconds;
        p = sample.xyz + (data[2].xyz*seconds+(float3(r.xy,fxHash(seed+5))*2-1)*spread)/c.center.w;
        size = data[0].y*sample.w/c.center.w*(kind==2 ? 1+age*2 : 1-age*.6);
        opacity = (kind==2 ? .26 : .95)*(1-age)*(1-age);
        color = data[1].xyz;
    }
    float depth = c.back.w-dot(p,c.back.xyz);
    float2 pixel = float2(dot(p,c.right.xyz),dot(p,c.up.xyz))*c.clock.y/max(depth,.01f);
    float2 offset = uv*clamp(size*c.clock.y/max(depth,.01f),.6f,180.f);
    if (kind==0) { offset.y *= 11; offset.x += offset.y*.12; }
    float2 clip = 2*(pixel+offset)/float2(c.right.w,c.up.w);
    return {float4(clip,depth>.05 ? .5:-1.,1),uv,float4(color,opacity*smoothstep(.05,.35,depth))};
}
fragment float4 particleFragment(FXVertex in [[stage_in]]) {
    float a = in.color.a * exp(-3*dot(in.uv,in.uv));
    return float4(in.color.rgb*a,a);
}
