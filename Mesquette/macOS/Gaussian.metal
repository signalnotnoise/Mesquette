#include <metal_stdlib>
using namespace metal;

struct Camera {
    float4 right, up, back, center; // w: unused, unused, distance, radius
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
