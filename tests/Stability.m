// The same sweep is compiled against the old and new shader for a repeatable comparison.
static void checkStability(QLRenderer *r, NSString *msl) {
    NSError *error=nil;
    NSString *probe=[NSString stringWithContentsOfFile:@"tests/ShadowProbe.metal" encoding:NSUTF8StringEncoding error:&error];
    id<MTLLibrary> lib=[gpu newLibraryWithSource:[msl stringByAppendingString:probe] options:nil error:&error];
    if(!lib) {NSLog(@"%@",error); abort();}
    id<MTLComputePipelineState> pso=compute(gpu,lib,@"probeEdge",&error);
    assert(pso);
    memset(r->voxels.contents,0,r->voxels.length);
    for(int x=-20;x<=20;x++)block(r,x,-1,0,1);
    for(int y=0;y<6;y++)block(r,0,y,0,1);
    r->shadowValid=NO;
    enum {N=384,Frames=128};
    id<MTLBuffer> rows=[gpu newBufferWithLength:N*Frames*4 options:MTLResourceStorageModeShared];
    Frame f={0};
    f.camera.w=1; f.sun.z=f.sun.w=1;
    // The ring origin is a multiple of 128, but the light-space origin changes every frame.
    int origin=525*128;
    for(int k=0;k<Frames;k++) {
        double angle=0.58+k*0.000065;
        f.sun.x=sin(angle); f.sun.y=cos(angle);
        id<MTLCommandBuffer> cb=commands();
#ifdef QL_STABLE_GRID
        f.shadowParams.z=origin;
        SunGrid grid=prepareGrid(r,cb,&f);
        id<MTLComputeCommandEncoder> e=[cb computeCommandEncoder];
        [e setTexture:r->shadow[0] atIndex:0];[e setTexture:r->shadow[1] atIndex:1];
        [e setBytes:&grid length:sizeof(grid) atIndex:2];
#else
        f.shadowParams.x=remainder((double)origin*f.sun.y*16.0,1.0);
        id<MTLComputeCommandEncoder> sun=[cb computeCommandEncoder];
        [sun setComputePipelineState:r->project];
        [sun setBuffer:r->voxels offset:0 atIndex:1];
        [sun setBytes:&f length:sizeof(f) atIndex:0];
        [sun setTexture:r->shadow atIndex:0];
        dispatch2D(sun,r->shadow);
        id<MTLComputeCommandEncoder> e=[cb computeCommandEncoder];
        [e setTexture:r->shadow atIndex:0];
#endif
        [e setComputePipelineState:pso]; [e setBytes:&f length:sizeof(f) atIndex:0];
        [e setBuffer:rows offset:k*N*4 atIndex:1];
        [e dispatchThreads:MTLSizeMake(N,1,1) threadsPerThreadgroup:MTLSizeMake(32,1,1)];
        [e endEncoding];
        if(k%16==15){ [cb commit]; [cb waitUntilCompleted]; assert(cb.status==MTLCommandBufferStatusCompleted);current=nil; }
    }
    float *samples=rows.contents;
    double peak=0, back=0, last=0, start=0, biggest=0;
    int jumps=0;
    for(int k=0;k<Frames;k++) {
        double width=0;
        for(int i=0;i<N;i++){
            int j=k*N+i;
            width+=samples[j]/64.0;
            if(k)peak=fmax(peak,fabs(samples[j]-samples[j-N]));
        }
        assert(width>2 && width<5);
        if(k==0)start=width;
        else {
            if(width<last-0.00001)jumps++;
            back+=fmax(0,last-width);
            biggest=fmax(biggest,fabs(last-width));
        }
        last=width;
    }
    printf("EDGE frames=%d peakCoverageStep=%.6f maxStepBlocks=%.6f reverseSteps=%d reverseSum=%.6f travel=%.6f\n",
          Frames,peak,biggest,jumps,back,last-start);
#ifdef QL_STABLE_GRID
    assert(peak<0.045 && biggest<0.004 && back<0.002 && last-start>0.025);
    // Move the voxel ring by one entire chunk in all three axes, preserving the scene.
    // The sample points remain at exactly the same world coordinates.
    f.origin.xyz=simd_make_float3(16,16,496);
    f.camera.xyz=simd_make_float3(-16,-16,16);
    f.shadowParams.z=origin+16;
    f.shadowParams.w=16;
    r->shadowValid=NO;
    id<MTLCommandBuffer> cb=commands();
    SunGrid grid=prepareGrid(r,cb,&f);
    id<MTLComputeCommandEncoder> e=[cb computeCommandEncoder];
    [e setTexture:r->shadow[0] atIndex:0];[e setTexture:r->shadow[1] atIndex:1];
    [e setBytes:&grid length:sizeof(grid) atIndex:2];
    [e setComputePipelineState:pso];[e setBytes:&f length:sizeof(f) atIndex:0];
    [e setBuffer:rows offset:0 atIndex:1];
    [e dispatchThreads:MTLSizeMake(N,1,1) threadsPerThreadgroup:MTLSizeMake(32,1,1)];
    [e endEncoding];
    [cb commit]; [cb waitUntilCompleted];assert(cb.status==MTLCommandBufferStatusCompleted);current=nil;
    float delta=0;
    for(int i=0;i<N;i++)delta=fmaxf(delta,fabsf(samples[i]-samples[(Frames-1)*N+i]));
    printf("SHIFT xyz=(16,16,-16) maxCoverageDelta=%.6f\n",delta);
    assert(delta<0.001);

    pso=compute(gpu,lib,@"probeHorizon",&error);
    assert(pso);
    uint32_t *h=r->heights.contents;
    for(int j=0;j<HorizonWords;j++)h[j]=8192u | (8192u<<16);
    for(int z=96;z<=160;z+=32)h[z*512+3]=(z==128?8192u:8199u) | (8199u<<16);
    f.sun.xy=simd_make_float2(0.70710678f,0.70710678f);
    for(int j=0;j<3;j++){
        if(j==1){f.origin.xyz=0;f.camera.xyz=0;}
        if(j==2)f.sun.x=-f.sun.x;
        cb=commands();
        prepareHorizon(r,cb,&f);
        e=[cb computeCommandEncoder];
        [e setComputePipelineState:pso];[e setBytes:&f length:sizeof(f) atIndex:0];
        [e setBuffer:rows offset:0 atIndex:1];[e setTexture:r->horizon atIndex:0];
        [e dispatchThreads:MTLSizeMake(5,1,1) threadsPerThreadgroup:MTLSizeMake(5,1,1)];
        [e endEncoding];[cb commit];[cb waitUntilCompleted];assert(cb.status==MTLCommandBufferStatusCompleted);current=nil;
        printf("FAR pass=%d 64=%.2f 96=%.2f 128(leaf)=%.2f 160=%.2f 192=%.2f\n",
               j,samples[0],samples[1],samples[2],samples[3],samples[4]);
        for(int i=0;i<5;i++) {
            float expected=j==2 || i==0 || i==4 ? 0.0f : i==2?0.65f:1.0f;
            assert(fabsf(samples[i]-expected)<1.e-4f);
        }
    }
    // A 9-block post beyond the original 64-block window casts towards
    // the camera at sunrise. The next column is an unobstructed control.
    pso=compute(gpu,lib,@"probeLowSun",&error);
    assert(pso);
    f.shadowParams.x=192;
    memset(r->voxels.contents,0,r->voxels.length);
    for(int j=0;j<HorizonWords;j++)h[j]=8192u|(8192u<<16);
    h[67]=8201u|(8201u<<16);
    f.sun.xy=simd_normalize(simd_make_float2(1.0f,0.1125f));
    for(int j=0;j<2;j++){
        r->shadowValid=NO;r->farValid=NO;
        if(j)for(int y=0;y<9;y++)block(r,67,y,0,1);
        f.origin.x=f.shadowParams.z=j*16;
        f.shadowParams.w=0;
        f.camera.x=-j*16;
        cb=commands();
        grid=prepareGrid(r,cb,&f);
        prepareHorizon(r,cb,&f);
        e=[cb computeCommandEncoder];
        [e setComputePipelineState:pso];[e setBytes:&f length:sizeof(f) atIndex:0];
        [e setTexture:r->shadow[0] atIndex:0];[e setTexture:r->shadow[1] atIndex:1];
        [e setBytes:&grid length:sizeof(grid) atIndex:2];[e setTexture:r->horizon atIndex:2];
        [e setBuffer:rows offset:0 atIndex:1];
        [e dispatchThreads:MTLSizeMake(514,1,1) threadsPerThreadgroup:MTLSizeMake(32,1,1)];
        [e endEncoding];[cb commit];[cb waitUntilCompleted];assert(cb.status==MTLCommandBufferStatusCompleted);current=nil;
        printf("LOW_SUN origin=%d post=%.6f open=%.6f\n",j*16,samples[0],samples[1]);
        for(int i=0;i<514;i+=2)assert(samples[i]>0.999f && samples[i+1]<0.001f);
        puts("PASS near/far blend at 257 distances from 8 to 72 blocks");
    }
#endif
}
