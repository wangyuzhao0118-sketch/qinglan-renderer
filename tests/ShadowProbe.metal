
// Sample a row of fixed receivers under a six-block post as daylight advances.
kernel void probeEdge(constant Frame& f [[buffer(0)]],device float* values [[buffer(1)]],
                      texture2d<half> a [[texture(0)]],
#ifdef QL_STABLE_GRID
                      texture2d<half> b [[texture(1)]],constant SunGrid& grid [[buffer(2)]],
#endif
                      uint i [[thread_position_in_grid]]) {
    float3 p=float3(-6.5f+(i+0.5f)/64.0f,0.071f,0.5f);
#ifdef QL_STABLE_GRID
    values[i]=stableShadow(f,a,b,grid,p+f.camera.xyz,float3(0,1,0),8.0f);
#else
    values[i]=shadowAt(f,a,p);
#endif
}

#ifdef QL_STABLE_GRID
kernel void probeHorizon(constant Frame& f [[buffer(0)]],device float* values [[buffer(1)]],
                          texture2d<float> map [[texture(0)]],uint i [[thread_position_in_grid]]) {
    float z=float(int(i)*32+64)+0.5f;
    values[i]=farShadow(f,map,float3(0.5f,0.06f,z)+f.camera.xyz,z);
}
#endif

#ifdef QL_STABLE_GRID
kernel void probeLowSun(constant Frame& f [[buffer(0)]],device float* values [[buffer(1)]],
                        texture2d<half> a [[texture(0)]],texture2d<half> b [[texture(1)]],
                        constant SunGrid& grid [[buffer(2)]],texture2d<float> map [[texture(2)]],
                        uint i [[thread_position_in_grid]]) {
    float3 p=float3(0.5f,0.06f,0.5f+float(i&1u))+f.camera.xyz;
    float dist=8.0f+float(i>>1)*0.25f;
    values[i]=landShadow(f,a,b,grid,map,p,float3(0,1,0),dist,1.0f-smoothstep(32.0f,52.0f,dist));
}
#endif
