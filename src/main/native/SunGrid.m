// Cache the *identities* of light-facing blocks at angles bracketing the sun.
// The fragment stage resolves edges at the actual current angle, interpolating
// visibility only. Neither light-space texel indices nor depths are interpolated.
#define QL_STABLE_GRID 1
typedef struct { simd_float4 samples[2]; } SunGrid;
static SunGrid prepareGrid(QLRenderer *r,id<MTLCommandBuffer> cb,const Frame *frame) {
    const double density=1024.0;
    double angle=atan2((double)frame->sun.x,(double)frame->sun.y)*density;
    int bin=(int)floor(angle);
    float t=(float)(angle-bin);
    SunGrid grid={0};
    BOOL updated=NO;
    for(int i=0;i<2;i++){
        int tick=bin+i;
        unsigned k=(unsigned)tick&1u;
        float x=(float)sin(tick/density), y=(float)cos(tick/density);
        // Do the large-coordinate subtraction in double precision, once per grid.
        double centre=(double)frame->shadowParams.z*y-(double)frame->shadowParams.w*x;
        float phase=(float)remainder(centre*16.0,1.0);
        grid.samples[k]=simd_make_float4(x,y,phase,i?t:1.0f-t);
        if(r->shadowValid && r->angleId[k]==tick)continue;
        id<MTLComputeCommandEncoder> sun=[cb computeCommandEncoder];
        sun.label=@"Qinglan / local caster grid";
        [sun setComputePipelineState:r->project];
        [sun setBytes:frame length:sizeof(Frame) atIndex:0];
        [sun setBuffer:r->voxels offset:0 atIndex:1];
        [sun setBytes:&grid.samples[k] length:sizeof(simd_float4) atIndex:2];
        [sun setTexture:r->shadow[k] atIndex:0];
        dispatch2D(sun,r->shadow[k]);
        r->angleId[k]=tick;
        updated=YES;
    }
    if(updated)++sunCount;
    r->shadowValid=YES;
    return grid;
}

// Horizontal rays stay in a single Z row. Rescan only when daylight, the
// ring's origin or a loaded surface changes, even with a moving camera.
static void prepareHorizon(QLRenderer *r,id<MTLCommandBuffer> cb,const Frame *frame) {
    if(r->farValid && simd_all(r->farSun==frame->sun.xy) &&
                      simd_all(r->farOrigin==frame->origin.xyz))return;
    id<MTLComputeCommandEncoder> e=[cb computeCommandEncoder];
    e.label=@"Qinglan / terrain horizon";
    [e setComputePipelineState:r->projectFar];
    [e setBytes:frame length:sizeof(Frame) atIndex:0];
    [e setBuffer:r->heights offset:0 atIndex:1];
    [e setTexture:r->horizon atIndex:0];
    [e dispatchThreads:MTLSizeMake(512,1,1) threadsPerThreadgroup:MTLSizeMake(32,1,1)];
    [e endEncoding];
    r->farOrigin=frame->origin.xyz;
    r->farSun=frame->sun.xy;
    r->farValid=YES;
}
