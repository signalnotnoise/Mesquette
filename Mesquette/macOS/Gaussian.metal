#include <metal_stdlib>
using namespace metal;

struct Camera {
    float4 right, up, back, center; // w: water scale, relative waterline, distance, radius
    float4 viewport; // width, height, focal length in pixels, SH coefficient count
};

struct Projected {
    float2 center, axisX, axisY;
    uint bin;
    float opacity;
    float4 rgb;
};

// Real spherical harmonics in the coefficient order used by 3D Gaussian PLY.
static float3 shade(device const packed_float3 *c, uint count, float3 direction) {
    float x = direction.x, y = direction.y, z = direction.z;
    float3 rgb = 0.5f + 0.28209479f * float3(c[0]);
    if (count >= 4) {
        rgb += 0.48860251f * (-y * float3(c[1]) + z * float3(c[2]) - x * float3(c[3]));
    }
    if (count >= 9) {
        rgb += 1.09254843f * (x*y*float3(c[4]) - y*z*float3(c[5]) - x*z*float3(c[7]))
             + 0.31539156f * (3*z*z-1)*float3(c[6]) + 0.54627422f * (x*x-y*y)*float3(c[8]);
    }
    if (count >= 16) {
        rgb += -0.59004359f * y*(3*x*x-y*y)*float3(c[9])
             + 2.89061144f * x*y*z*float3(c[10])
             - 0.45704580f * y*(5*z*z-1)*float3(c[11])
             + 0.37317633f * z*(5*z*z-3)*float3(c[12])
             - 0.45704580f * x*(5*z*z-1)*float3(c[13])
             + 1.44530572f * z*(x*x-y*y)*float3(c[14])
             - 0.59004359f * x*(x*x-3*y*y)*float3(c[15]);
    }
    return saturate(rgb);
}

kernel void projectGaussians(device const packed_float3 *positions [[buffer(0)]],
                             device const packed_float3 *scales [[buffer(1)]],
                             device const float4 *rotations [[buffer(2)]],
                             device const float *opacity [[buffer(3)]],
                             device const packed_float3 *sh [[buffer(4)]],
                             device Projected *out [[buffer(5)]],
                             device atomic_uint *bins [[buffer(6)]],
                             constant Camera &cam [[buffer(7)]],
                             uint i [[thread_position_in_grid]]) {
    float3 p = float3(positions[i]) - cam.center.xyz;
    float z = dot(p, cam.back.xyz);
    float depth = cam.back.w - z;
    out[i].opacity = 0;
    if (!(depth > 0.001f * cam.center.w && opacity[i] > 1.f/255)) return;

    float2 plane = float2(dot(p, cam.right.xyz), dot(p, cam.up.xyz)) / depth;
    float2 pixel = plane * cam.viewport.z;
    // Transform the two perspective Jacobian rows into local ellipsoid space.
    // FLiTo stores unit quaternions in wxyz order. Use the inverse rotation.
    float4 q = rotations[i];
    float3 v = -q.yzw;
    float3 s = float3(scales[i]) * (cam.viewport.z / depth);
    float3 a = cam.right.xyz + plane.x * cam.back.xyz;
    float3 b = cam.up.xyz + plane.y * cam.back.xyz;
    a = s * (a + 2 * cross(v, cross(v, a) + q.x*a));
    b = s * (b + 2 * cross(v, cross(v, b) + q.x*b));
    float xx = dot(a,a) + 0.3f, yy = dot(b,b) + 0.3f, xy = dot(a,b);
    if (any(abs(pixel) > 0.5f * cam.viewport.xy + 3 * sqrt(float2(xx, yy)))) return;

    // Cholesky factor of projected covariance maps a unit disc onto the ellipse.
    float l = sqrt(xx), m = xy / l;
    float2 ndc = 2.f / cam.viewport.xy;
    uint count = uint(cam.viewport.w);
    out[i].center = ndc * pixel;
    out[i].axisX = ndc * float2(l, m);
    out[i].axisY = ndc * float2(0, sqrt(max(0.f, yy-m*m)));
    out[i].rgb = float4(shade(sh + i*count, count, normalize(p - cam.back.w*cam.back.xyz)), 1);
    out[i].opacity = opacity[i];
    if (cam.right.w > 0) {
        float haze = .25f * smoothstep(-.38f,.85f,-z / cam.center.w);
        out[i].rgb.xyz = mix(out[i].rgb.xyz, float3(.64,.59,.72), haze);
        // Feather the waterline in world space, independent of orbit and zoom.
        float elevation = (p.z - cam.up.w) / cam.right.w;
        out[i].opacity *= smoothstep(-.012f, .029f, elevation);
        if (out[i].opacity == 0) return; // Keep bin counts in sync with orderGaussians.
        out[i].rgb.xyz = mix(float3(.045,.2,.28), out[i].rgb.xyz, smoothstep(-.008f,.05f,elevation));
    }
    uint bin = uint(saturate(0.5f + 0.5f*z/cam.center.w) * 65535);
    out[i].bin = bin;
    atomic_fetch_add_explicit(bins + bin, 1u, memory_order_relaxed);
}

// One 256-thread group scans 256 bins per lane. Store the visible instance
// count directly in the indirect draw arguments, avoiding a CPU readback.
kernel void scanGaussians(device uint *bins [[buffer(0)]], device uint *args [[buffer(1)]],
                          uint lane [[thread_index_in_threadgroup]]) {
    threadgroup uint sums[256];
    uint base = lane * 256, sum = 0;
    for (uint j = 0; j < 256; j++) sum += bins[base+j];
    sums[lane] = sum;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint offset = 0;
    for (uint j = 0; j < lane; j++) offset += sums[j];
    for (uint j = 0; j < 256; j++) {
        uint n = bins[base+j];
        bins[base+j] = offset;
        offset += n;
    }
    if (lane == 255) {
        args[0] = 4; args[1] = offset; args[2] = 0; args[3] = 0;
    }
}

kernel void orderGaussians(device const Projected *points [[buffer(0)]],
                           device atomic_uint *bins [[buffer(1)]], device uint *order [[buffer(2)]],
                           uint i [[thread_position_in_grid]]) {
    if (points[i].opacity > 0) {
        uint index = atomic_fetch_add_explicit(bins + points[i].bin, 1u, memory_order_relaxed);
        order[index] = i;
    }
}

struct Raster {
    float4 position [[position]];
    float2 uv;
    float4 color;
};

vertex Raster gaussianVertex(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                             device const Projected *points [[buffer(0)]], device const uint *order [[buffer(1)]]) {
    Projected g = points[order[instance]];
    float2 uv = float2(vertexID & 1, vertexID >> 1) * 6.f - 3.f;
    float2 pos = g.center + uv.x * g.axisX + uv.y * g.axisY;
    return {float4(pos, 0, 1), uv, float4(g.rgb.xyz, g.opacity)};
}

fragment float4 gaussianFragment(Raster in [[stage_in]]) {
    float r2 = dot(in.uv, in.uv);
    if (r2 > 9) discard_fragment();
    float alpha = min(0.99f, in.color.a * exp(-0.5f * r2));
    return float4(in.color.rgb * alpha, alpha);
}

// A fullscreen triangle reconstructs the Z-up world ray, without camera translation.
vertex float4 duskVertex(uint index [[vertex_id]]) {
    return float4(index == 1 ? 3.f : -1.f, index == 2 ? 3.f : -1.f, 0, 1);
}

static float duskHash(float2 p) {
    float3 v = fract(p.xyx * float3(.1031, .1030, .0973));
    v += dot(v, v.yzx + 33.33f);
    return fract((v.x + v.y) * v.z);
}

static float duskNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(duskHash(i), duskHash(i + float2(1,0)), f.x),
               mix(duskHash(i + float2(0,1)), duskHash(i + 1), f.x), f.y);
}

fragment half4 duskSky(float4 pixel [[position]], constant Camera &cam [[buffer(0)]],
                       constant float &time [[buffer(1)]], texture2d<float> city [[texture(0)]],
                       texture2d<float> reflection [[texture(1)]]) {
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    float2 st = pixel.xy / cam.viewport.xy;
    float2 uv = (pixel.xy - .5f * cam.viewport.xy) / cam.viewport.z;
    float3 ray = normalize(uv.x * cam.right.xyz - uv.y * cam.up.xyz - cam.back.xyz);
    float h = ray.z;
    float glow = saturate(dot(ray, normalize(float3(-1, .54, 0))));
    float3 horizon = mix(float3(.58,.42,.65), float3(1,.51,.43), glow * glow);
    float3 sky = mix(horizon, float3(.12,.28,.68), smoothstep(0.f,.35f,h));
    sky = mix(sky, float3(.012,.035,.18), smoothstep(.24f,.74f,h));

    // Sample continuous directions instead of longitude, avoiding a seam at ±pi.
    float2 p = ray.xy * 5 + ray.z * float2(2,28);
    float cloud = .56f*duskNoise(p) + .29f*duskNoise(p*2.1f) + .15f*duskNoise(p*5.2f);
    sky = mix(sky, float3(1,.57,.68), smoothstep(.48f,.84f,cloud) *
              (1 - smoothstep(.1f,.49f,h)) * .66f);
    float3 moon = normalize(float3(-1,-.49,.17));
    float width = 1.f / cam.viewport.z;
    float disc = 1 - smoothstep(.029f-width,.029f+width,distance(ray,moon));
    float shade = smoothstep(.029f-width,.029f+width,distance(ray,normalize(moon+float3(0,-.013,.009))));
    sky += .105f * exp(-24.f * distance(ray,moon));
    sky = mix(sky, float3(1,.96,.82), disc * shade);

    if (h < 0) {
        // Intersect the same horizontal plane for every camera angle.
        float3 eye = cam.back.xyz * (cam.back.w / cam.center.w);
        float depth = max(0.f, eye.z - cam.up.w / cam.center.w) / max(-h, .001f);
        float2 surface = eye.xy + depth * ray.xy;
        // Fade unresolved ripples toward the horizon to prevent shimmer during orbit.
        float visibility = 1 - smoothstep(3.f,14.f,depth);
        float swell = duskNoise(surface * float2(32,9) + time * float2(.55,-.17)) - .5f;
        float chop = duskNoise(surface * float2(95,22) + time * float2(-1.1,.31)) - .5f;
        float ripple = (.64f * swell + .56f * chop) * visibility;
        float3 water = mix(float3(.018,.12,.19), float3(.07,.32,.38), .5f + ripple);
        water = mix(water, horizon, (.46f + .4f*ripple) * exp(14.f*h));
        if (eye.z > cam.up.w / cam.center.w) {
            float2 offset = float2(.014f * chop * visibility, .078f * ripple);
            float4 reflected = reflection.sample(linearClamp, st + offset, level(0));
            float strength = .68f * pow(saturate(1 + h), 1.25f);
            // The transparent splat pass already premultiplied the reflected light.
            water = water * (1 - strength * reflected.a)
                  + strength * reflected.rgb * float3(.85,.94,1);
        }
        sky = mix(water, sky, smoothstep(-.006f,0.f,h));
    }
    float4 foreground = city.read(uint2(pixel.xy));
    return half4(half3(foreground.rgb + sky * (1 - foreground.a)), 1);
}
