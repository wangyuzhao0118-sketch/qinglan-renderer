#include <metal_stdlib>
using namespace metal;

struct MotionFrame {
    float4x4 currentToPrevious;
    float4 jitter; // Current and previous sample positions in input pixels
    float2 size;
    uint reset;
};

// The render targets have their origin at the lower left of the scene. All
// offsets below are in texture coordinates, before the final display flip.
kernel void reproject(constant MotionFrame& frame [[buffer(0)]],
                      depth2d<float> depth [[texture(0)]],
                      texture2d<half, access::write> vectors [[texture(1)]],
                      texture2d<half> color [[texture(2)]],
                      texture2d<half> previous [[texture(3)]],
                      texture2d<half, access::write> reactive [[texture(4)]],
                      uint2 p [[thread_position_in_grid]]) {
    float2 uv=(float2(p)+0.5f+frame.jitter.xy)/frame.size;
    float z=depth.read(p);
    // Reverse Z uses depth zero at infinity. Sky velocity therefore only includes rotation.
    float4 clip=frame.currentToPrevious*float4(uv*2-1,z,1);
    float2 last=clip.xy/max(clip.w,1.e-5f)*0.5f+0.5f;
    bool valid=!frame.reset && clip.w>1.e-5f && all(last>=0.0f) && all(last<=1.0f);
    float2 speed=valid ? (last-uv)*frame.size : float2(0);
    vectors.write(half4(half2(speed),0,0),p);
    // A changing surface, mob, particle or reflection may move independently
    // of the camera. Reduce history confidence wherever reprojection disagrees.
    half mask=1.0h;
    if(valid) {
        constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);
        half3 history=previous.sample(s,last-frame.jitter.zw/frame.size,level(0)).rgb;
        half3 mismatch=abs(history-color.read(p).rgb);
        mask=smoothstep(0.055h,0.255h,max(mismatch.r,max(mismatch.g,mismatch.b)));
    }
    reactive.write(half4(mask,0,0,0),p);
}
