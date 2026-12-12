#import <QuartzCore/CAMetalLayer.h>
#import <mach-o/dyld.h>
#import "Renderer.m"

#define JNI(t,n) JNIEXPORT t JNICALL Java_dev_qinglan_metal_Mtl_##n
#define ENV JNIEnv *env __attribute__((unused)), jclass cls __attribute__((unused))
#define TEX(h) OBJECT(id<MTLTexture>,h)
#define BUF(h) OBJECT(id<MTLBuffer>,h)
#define VERTEX_BASE 15

static id<MTLDevice> gpu;
static id<MTLCommandQueue> queue;
static id<MTLCommandBuffer> current;
static id<MTLBlitCommandEncoder> blitter;
static id<MTLRenderCommandEncoder> pass;
static CAMetalLayer *layer;
static id<CAMetalDrawable> drawable;
static id<MTLRenderPipelineState> screen;
static NSCondition *completion;
static uint64_t submitted,done,draws,frames,passes;
static NSString *gpuError;
static NSMutableDictionary<NSString *,id<MTLFunction>> *functions;
static MTLPixelFormat colors[8],depth;
static NSUInteger width,height;
static BOOL skip;
static MTLPrimitiveType topology;
static BOOL fan;
static id<MTLBuffer> fanIndices;

static jlong keep(JNIEnv *env,id obj,NSString *label) {
    if (!obj) { failJava(env,label); return 0; }
    return (jlong)(intptr_t)CFBridgingRetain(obj);
}
static NSString *string(JNIEnv *env,jstring s) {
    if (!s) return @"";
    const jchar *chars=(*env)->GetStringChars(env,s,NULL);
    if (!chars) return @"";
    NSString *out=[[NSString alloc] initWithCharacters:chars length:(NSUInteger)(*env)->GetStringLength(env,s)];
    (*env)->ReleaseStringChars(env,s,chars);
    return out;
}

static id<MTLCommandBuffer> commands(void) {
    if(!current) current=[queue commandBuffer];
    return current;
}
static id<MTLBlitCommandEncoder> blit(void) {
    if(!blitter) blitter=[commands() blitCommandEncoder];
    return blitter;
}
static void endBlit(void) {
    if(blitter){ [blitter endEncoding]; blitter=nil; }
}
static id<MTLCommandBuffer> lightingCommands(void) {
    endBlit();
    return commands();
}
#import "Scale.m"
static atomic_uint_fast64_t lastGPUTime;
JNI(jlong,gpuNanos)(ENV){return atomic_load(&lastGPUTime);}
JNI(void,collect)(ENV,jboolean active){
    if(!casters && active)casters=[NSMutableArray new];
    [casters removeAllObjects];
    collecting=active;
}
JNI(jlong,actorDraws)(ENV){return actorDrawCount;}
JNI(jlong,sunUpdates)(ENV){return sunCount;}
JNI(void,release)(ENV,jlong handle) {
    if(handle) (void)CFBridgingRelease((void *)(intptr_t)handle);
}

static id<MTLLibrary> library(JNIEnv *env,NSString *code,NSString *name) {
    MTLCompileOptions *opt=[MTLCompileOptions new];
    opt.languageVersion=MTLLanguageVersion3_1;
    NSError *err=nil;
    id<MTLLibrary> lib=[gpu newLibraryWithSource:code options:opt error:&err];
    if(!lib)failJava(env,[NSString stringWithFormat:@"%@ Metal compile: %@",name,err.localizedDescription]);
    return lib;
}
static const char *screenShader=
"#include <metal_stdlib>\nusing namespace metal;\n"
"struct V {float4 pos [[position]];float2 uv;};"
"vertex V fullscreen(uint n [[vertex_id]]){float2 uv=float2((n<<1)&2,n&2);return {float4(uv*2-1,0,1),uv};}"
"fragment float4 present(V v [[stage_in]], texture2d<float> src [[texture(0)]]){"
"constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);"
"return float4(src.sample(s,v.uv).rgb,1.0);}";
JNI(jstring,start)(ENV){
    @autoreleasepool {
        gpu=MTLCreateSystemDefaultDevice();
        if(!gpu || ![gpu supportsFamily:MTLGPUFamilyApple7]){
            failJava(env,@"Qinglan requires an Apple Silicon GPU");return NULL;
        }
        queue=[gpu newCommandQueue];
        if(!queue){ failJava(env,@"Could not allocate Metal queue");return NULL; }
        queue.label=@"Qinglan / RenderPearl";
        functions=[NSMutableDictionary new];
        completion=[NSCondition new];
        submitted=done=draws=passes=frames=0;
        gpuError=nil;
        id<MTLLibrary> lib=library(env,@(screenShader),@"Display");
        if(!lib)return NULL;
        MTLRenderPipelineDescriptor *desc=[MTLRenderPipelineDescriptor new];
        desc.vertexFunction=[lib newFunctionWithName:@"fullscreen"];
        desc.fragmentFunction=[lib newFunctionWithName:@"present"];
        desc.colorAttachments[0].pixelFormat=MTLPixelFormatBGRA8Unorm;
        NSError *err=nil;
        screen=[gpu newRenderPipelineStateWithDescriptor:desc error:&err];
        if(!screen){ failJava(env,err.localizedDescription);return NULL; }
        return (*env)->NewStringUTF(env,gpu.name.UTF8String);
    }
}
JNI(jlong,maxBuffer)(ENV) { return gpu.maxBufferLength; }
JNI(jstring,stats)(ENV) {
    @autoreleasepool {
        NSMutableArray *loaded=[NSMutableArray new];
        for(uint32_t i=0;i<_dyld_image_count();i++){
            const char *s=_dyld_get_image_name(i);
            if(!s)continue;
            const char *base=strrchr(s,'/');
            base=base?base+1:s;
            if(strcasestr(base,"moltenvk")||strcasestr(base,"vulkan")||strcasestr(base,"shaderc")||
               strcasestr(base,"spvc")||strcasestr(base,"lwjgl_opengl")||strcasestr(base,"spirv-cross"))
                [loaded addObject:@(base)];
        }
        [completion lock];
        NSString *s=[NSString stringWithFormat:@"GPU=%@, draws=%llu, passes=%llu, presents=%llu, completed=%llu/%llu, translationLibraries=[%@]",
          gpu.name,draws,passes,frames,done,submitted,[loaded componentsJoinedByString:@", "]];
        [completion unlock];
        return (*env)->NewStringUTF(env,s.UTF8String);
    }
}
JNI(void,timestamp)(ENV,jlong result,jint index,jboolean end) {
    @autoreleasepool {
        id<MTLBuffer> output=BUF(result);
        [commands() addCompletedHandler:^(id<MTLCommandBuffer> cb){
            double time=end?cb.GPUEndTime:cb.GPUStartTime;
            ((uint64_t *)output.contents)[index]=(uint64_t)(time*1.0e9);
        }];
    }
}
JNI(void,submit)(ENV) {
    @autoreleasepool {
        endBlit();
        id<MTLCommandBuffer> cb=commands();
        if(!cb){failJava(env,@"Missing Metal command buffer");return;}
        uint64_t number=++submitted;
        [cb addCompletedHandler:^(id<MTLCommandBuffer> finished){
            [completion lock];
            if(finished.status!=MTLCommandBufferStatusCompleted){
                gpuError=finished.error.description?:@"GPU command failed";
                fprintf(stderr,"[Qinglan] GPU error: %s\n",gpuError.UTF8String);
            }
            atomic_store(&lastGPUTime,(uint64_t)((finished.GPUEndTime-finished.GPUStartTime)*1.0e9));
            done=MAX(done,number);
            [completion broadcast];
            [completion unlock];
        }];
        [cb commit]; current=nil;
    }
}
JNI(jboolean,waitFor)(ENV,jlong serial,jlong nanos) {
    @autoreleasepool {
        [completion lock];
        NSDate *limit=nanos>0 ? [NSDate dateWithTimeIntervalSinceNow:nanos/1e9] : nil;
        while(done<(uint64_t)serial && nanos && !gpuError){
            if(nanos<0)[completion wait];
            else if(![completion waitUntilDate:limit])break;
        }
        BOOL complete=done>=(uint64_t)serial;
        NSString *error=gpuError;
        [completion unlock];
        if(error)failJava(env,error);
        return complete;
    }
}
JNI(void,stop)(ENV) {
    @autoreleasepool {
        closeFX();
        casters=nil; collecting=NO;
        queue=nil; functions=nil; fanIndices=nil; drawable=nil; layer=nil;
        screen=nil; completion=nil; gpu=nil;
    }
}
JNI(void,surface)(ENV,jlong address){
    @autoreleasepool {
        drawable=nil;
        layer=OBJECT(CAMetalLayer *,address);
        if(layer) {
            layer.device=gpu;
            layer.pixelFormat=MTLPixelFormatBGRA8Unorm;
            layer.framebufferOnly=YES;
            layer.maximumDrawableCount=3;
            layer.opaque=YES;
        }
    }
}
JNI(void,resize)(ENV,jint w,jint h,jboolean sync){
    @autoreleasepool {
        layer.displaySyncEnabled=sync;
        layer.drawableSize=CGSizeMake(MAX(1,w),MAX(1,h));
    }
}
JNI(jboolean,acquire)(ENV) {
    @autoreleasepool { drawable=[layer nextDrawable]; return drawable!=nil; }
}
JNI(void,present)(ENV,jlong source) {
    @autoreleasepool {
        endBlit();
        MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture=drawable.texture;
        rp.colorAttachments[0].loadAction=MTLLoadActionDontCare;
        rp.colorAttachments[0].storeAction=MTLStoreActionStore;
        id<MTLRenderCommandEncoder> e=[commands() renderCommandEncoderWithDescriptor:rp];
        [e setRenderPipelineState:screen];
        [e setFragmentTexture:TEX(source) atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        [commands() presentDrawable:drawable];
        frames++;
    }
}
JNI(void,releaseDrawable)(ENV){ drawable=nil; }

// RenderPearl 26.3 GpuFormat ordinals. Three-channel formats are vertex-only on Metal.
#define F(x) MTLPixelFormat##x
#define FORMATS(n,s) F(R##n##s),F(RG##n##s),0,F(RGBA##n##s)
#define PAIRS(n,s,t) F(R##n##s),F(R##n##t),F(RG##n##s),F(RG##n##t),0,0,F(RGBA##n##s),F(RGBA##n##t)
static const MTLPixelFormat formats[]={
    PAIRS(8,Unorm,Snorm),PAIRS(16,Unorm,Snorm),PAIRS(8,Uint,Sint),PAIRS(16,Uint,Sint),PAIRS(32,Uint,Sint),
    FORMATS(16,Float),FORMATS(32,Float),F(RGB10A2Unorm),F(RGB10A2Uint),F(RG11B10Float),
    F(Depth32Float),F(Depth32Float_Stencil8),0,F(Depth16Unorm),F(Stencil8)
};
static MTLPixelFormat pixel(jint i) { return (unsigned)i<sizeof(formats)/sizeof(*formats)?formats[i]:0; }

JNI(jlong,buffer)(ENV,jlong size){
    @autoreleasepool {
        return keep(env,[gpu newBufferWithLength:(NSUInteger)size options:MTLResourceStorageModeShared],@"Metal buffer allocation failed");
    }
}
JNI(jlong,address)(ENV,jlong b){ return (jlong)(intptr_t)BUF(b).contents; }
JNI(jlong,texture)(ENV,jstring name,jint f,jint w,jint h,jint layers,jint levels,jboolean cube,jboolean render){
    @autoreleasepool {
        if(!pixel(f) || w<=0 || h<=0 || levels<=0 || layers<=0){
            failJava(env,[NSString stringWithFormat:@"Unsupported Metal texture %@ format %d (%dx%d)",string(env,name),f,w,h]);return 0;
        }
        MTLTextureDescriptor *desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pixel(f) width:w height:h mipmapped:NO];
        desc.textureType=cube?MTLTextureTypeCube:layers>1?MTLTextureType2DArray:MTLTextureType2D;
        desc.arrayLength=cube?1:layers;
        desc.mipmapLevelCount=levels;
        desc.storageMode=MTLStorageModePrivate;
        desc.usage=MTLTextureUsageShaderRead|(render?MTLTextureUsageRenderTarget:0);
        NSString *label=string(env,name);
        if(render && desc.pixelFormat==MTLPixelFormatRGBA8Unorm && [label hasPrefix:@"Main"])
            desc.usage|=MTLTextureUsageShaderWrite;
        id<MTLTexture> t=[gpu newTextureWithDescriptor:desc];
        t.label=label;
        return keep(env,t,@"Metal texture allocation failed");
    }
}
JNI(jlong,view)(ENV,jlong base,jint mip,jint count){
    @autoreleasepool{
        id<MTLTexture> t=TEX(base);
        if(mip!=0 || count!=(int)t.mipmapLevelCount){
            NSUInteger slices=t.textureType==MTLTextureTypeCube?6:t.arrayLength;
            t=[t newTextureViewWithPixelFormat:t.pixelFormat textureType:t.textureType
                       levels:NSMakeRange(mip,count) slices:NSMakeRange(0,slices)];
        }
        return keep(env,t,@"Invalid Metal texture view");
    }
}
JNI(jlong,texels)(ENV,jlong buffer,jlong offset,jlong count,jlong rowBytes,jint f){
    @autoreleasepool{
        MTLTextureDescriptor *desc=[MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:pixel(f) width:count
                             resourceOptions:MTLResourceStorageModeShared usage:MTLTextureUsageShaderRead];
        id<MTLTexture> t=[BUF(buffer) newTextureWithDescriptor:desc offset:offset bytesPerRow:rowBytes];
        return keep(env,t,@"Cannot bind Metal texel buffer");
    }
}
JNI(jlong,sampler)(ENV,jboolean u,jboolean v,jboolean min,jboolean mag,jint aniso,jfloat lod){
    @autoreleasepool {
        MTLSamplerDescriptor *d=[MTLSamplerDescriptor new];
        d.sAddressMode=u?MTLSamplerAddressModeRepeat:MTLSamplerAddressModeClampToEdge;
        d.tAddressMode=v?MTLSamplerAddressModeRepeat:MTLSamplerAddressModeClampToEdge;
        d.minFilter=min?MTLSamplerMinMagFilterLinear:MTLSamplerMinMagFilterNearest;
        d.magFilter=mag?MTLSamplerMinMagFilterLinear:MTLSamplerMinMagFilterNearest;
        d.mipFilter=min?MTLSamplerMipFilterLinear:MTLSamplerMipFilterNearest;
        d.maxAnisotropy=MAX(1,MIN(aniso,16));
        d.lodMaxClamp=MAX(lod,0);
        return keep(env,[gpu newSamplerStateWithDescriptor:d],@"Cannot create Metal sampler");
    }
}
JNI(void,copyBuffer)(ENV,jlong from,jlong start,jlong to,jlong offset,jlong n){
    @autoreleasepool { [blit() copyFromBuffer:BUF(from) sourceOffset:start toBuffer:BUF(to) destinationOffset:offset size:n]; }
}
JNI(void,transfer)(ENV,jboolean read,jlong b,jlong offset,jint stride,jlong t,jint mip,jint slice,jint x,jint y,jint w,jint h){
    @autoreleasepool {
        MTLSize size=MTLSizeMake(w,h,1);
        MTLOrigin origin=MTLOriginMake(x,y,0);
        if(read) [blit() copyFromTexture:TEX(t) sourceSlice:slice sourceLevel:mip sourceOrigin:origin sourceSize:size
                     toBuffer:BUF(b) destinationOffset:offset destinationBytesPerRow:stride destinationBytesPerImage:0];
        else [blit() copyFromBuffer:BUF(b) sourceOffset:offset sourceBytesPerRow:stride sourceBytesPerImage:0 sourceSize:size
                       toTexture:TEX(t) destinationSlice:slice destinationLevel:mip destinationOrigin:origin];
    }
}
JNI(void,copyTexture)(ENV,jlong from,jlong to,jint mip,jint dx,jint dy,jint sx,jint sy,jint w,jint h){
    @autoreleasepool {
        [blit() copyFromTexture:TEX(from) sourceSlice:0 sourceLevel:mip sourceOrigin:MTLOriginMake(sx,sy,0)
                    sourceSize:MTLSizeMake(w,h,1) toTexture:TEX(to) destinationSlice:0 destinationLevel:mip
                    destinationOrigin:MTLOriginMake(dx,dy,0)];
    }
}

static void attach(MTLRenderPassAttachmentDescriptor *a,id<MTLTexture> t,int level,BOOL clear){
    a.texture=t; a.level=level;
    a.loadAction=clear?MTLLoadActionClear:MTLLoadActionLoad;
    a.storeAction=MTLStoreActionStore;
}
static id<MTLTexture> clearTarget(id<MTLTexture> t,int w,int h){
    if(!t)return nil;
    MTLTextureDescriptor *desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:t.pixelFormat width:w height:h mipmapped:NO];
    desc.usage=MTLTextureUsageRenderTarget;
    desc.storageMode=MTLStorageModePrivate;
    return [gpu newTextureWithDescriptor:desc];
}
// Metal load actions affect a whole attachment. For atlas subrectangles clear a small
// scratch target and blit only the requested pixels, leaving adjacent sprites intact.
static void clearRegion(id<MTLTexture> c,MTLClearColor value,id<MTLTexture> d,double z,
                        int x,int y,int w,int h,int mip){
    if(w<=0 || h<=0)return;
    endBlit();
    id<MTLTexture> t=c?:d;
    BOOL region=x||y||w!=MAX(1,(int)t.width>>mip)||h!=MAX(1,(int)t.height>>mip);
    MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
    if(c){
        attach(rp.colorAttachments[0],region?clearTarget(c,w,h):c,region?0:mip,YES);
        rp.colorAttachments[0].clearColor=value;
    }
    if(d){
        attach(rp.depthAttachment,region?clearTarget(d,w,h):d,region?0:mip,YES);
        rp.depthAttachment.clearDepth=z;
    }
    [[commands() renderCommandEncoderWithDescriptor:rp] endEncoding];
    if(region) {
        if(c)[blit() copyFromTexture:rp.colorAttachments[0].texture sourceSlice:0 sourceLevel:0
               sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(w,h,1)
               toTexture:c destinationSlice:0 destinationLevel:mip destinationOrigin:MTLOriginMake(x,y,0)];
        if(d)[blit() copyFromTexture:rp.depthAttachment.texture sourceSlice:0 sourceLevel:0
               sourceOrigin:MTLOriginMake(0,0,0) sourceSize:MTLSizeMake(w,h,1)
               toTexture:d destinationSlice:0 destinationLevel:mip destinationOrigin:MTLOriginMake(x,y,0)];
    }
}
JNI(void,clear)(ENV,jlong color,jfloat r,jfloat g,jfloat b,jfloat a,jlong zbuf,jdouble z,jint x,jint y,jint w,jint h,jint mip){
    @autoreleasepool {
        clearRegion(TEX(color),MTLClearColorMake(r,g,b,a),TEX(zbuf),z,x,y,w,h,mip);
    }
}
JNI(void,begin)(ENV,jlongArray ids,jfloatArray clears,jlong zbuf,jdouble z){
    @autoreleasepool {
        endBlit();
        MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
        int count=(*env)->GetArrayLength(env,ids);
        jlong handles[8]; jfloat v[32];
        if(count>8 || pass){ failJava(env,@"Invalid Metal render pass"); return; }
        (*env)->GetLongArrayRegion(env,ids,0,count,handles);
        (*env)->GetFloatArrayRegion(env,clears,0,count*4,v);
        memset(colors,0,sizeof(colors));
        id<MTLTexture> t=TEX(zbuf);
        depth=t.pixelFormat;
        if(t) {
            attach(rp.depthAttachment,t,0,!isnan(z));
            if(!isnan(z))rp.depthAttachment.clearDepth=z;
        }
        for(int i=0;i<count;i++)if(handles[i]){
            t=TEX(handles[i]); colors[i]=t.pixelFormat;
            float *p=&v[4*i];
            attach(rp.colorAttachments[i],t,0,!isnan(p[0]));
            if(!isnan(p[0]))rp.colorAttachments[i].clearColor=MTLClearColorMake(p[0],p[1],p[2],p[3]);
        }
        width=t.width; height=t.height;
        pass=[commands() renderCommandEncoderWithDescriptor:rp];
        if(!pass){ failJava(env,@"Failed to create Metal render encoder");return; }
        [pass setFrontFacingWinding:MTLWindingClockwise];
        actorVertex=actorProjection=actorTransform=nil; actorSkin=nil; skinSlot=-1;
        passes++;
    }
}
JNI(void,end)(ENV){ [pass endEncoding];pass=nil; }
JNI(void,scissor)(ENV,jint x,jint y,jint w,jint h){
    int x1=MAX(0,x), y1=MAX(0,y);
    int x2=(int)MIN((int64_t)width,(int64_t)x+w), y2=(int)MIN((int64_t)height,(int64_t)y+h);
    skip=x2<=x1 || y2<=y1;
    if(!skip)[pass setScissorRect:(MTLScissorRect){x1,y1,x2-x1,y2-y1}];
}

@interface QLPipeline:NSObject {
@public
    MTLRenderPipelineDescriptor *desc;
    NSMutableDictionary<NSData*,id<MTLRenderPipelineState>> *states;
    id<MTLRenderPipelineState> last;
    MTLPixelFormat previous[9];
    id<MTLDepthStencilState> depthState;
    MTLPrimitiveType primitive;
    MTLCullMode cull;
    MTLTriangleFillMode fill;
    BOOL isFan;
    int skinSlot;
    float bias,slope;
}
@end
@implementation QLPipeline
@end
static id<MTLFunction> function(JNIEnv *env,jstring text,NSString *name){
    NSString *code=string(env,text);
    @synchronized(functions){
        id<MTLFunction> cached=functions[code];
        if(cached)return cached;
    }
    id<MTLLibrary> lib=library(env,code,name);
    if(!lib)return nil;
    id<MTLFunction> result=[lib newFunctionWithName:@"main0"];
    if(!result){failJava(env,[@"No MSL entry point in " stringByAppendingString:name]);return nil;}
    @synchronized(functions){ functions[code]=result; }
    return result;
}
static const MTLVertexFormat attrs[48]={
    [6]=MTLVertexFormatUChar4Normalized,[7]=MTLVertexFormatChar4Normalized,
    [27]=MTLVertexFormatShort2,[37]=MTLVertexFormatInt3,
    [44]=MTLVertexFormatFloat,[45]=MTLVertexFormatFloat2,[46]=MTLVertexFormatFloat3,[47]=MTLVertexFormatFloat4
};
static const MTLPrimitiveType primitives[]={
    MTLPrimitiveTypeTriangle,MTLPrimitiveTypeLine,MTLPrimitiveTypeLineStrip,MTLPrimitiveTypePoint,
    MTLPrimitiveTypeTriangle,MTLPrimitiveTypeTriangleStrip,MTLPrimitiveTypeTriangle,MTLPrimitiveTypeTriangle
};
static const MTLCompareFunction compares[]={
    MTLCompareFunctionAlways,MTLCompareFunctionLess,MTLCompareFunctionLessEqual,MTLCompareFunctionEqual,
    MTLCompareFunctionNotEqual,MTLCompareFunctionGreaterEqual,MTLCompareFunctionGreater,MTLCompareFunctionNever
};
static const MTLBlendFactor factors[]={
    MTLBlendFactorBlendAlpha,MTLBlendFactorBlendColor,MTLBlendFactorDestinationAlpha,MTLBlendFactorDestinationColor,
    MTLBlendFactorOne,MTLBlendFactorOneMinusBlendAlpha,MTLBlendFactorOneMinusBlendColor,MTLBlendFactorOneMinusDestinationAlpha,
    MTLBlendFactorOneMinusDestinationColor,MTLBlendFactorOneMinusSourceAlpha,MTLBlendFactorOneMinusSourceColor,
    MTLBlendFactorSourceAlpha,MTLBlendFactorSourceAlphaSaturated,MTLBlendFactorSourceColor,MTLBlendFactorZero
};
JNI(jlong,pipeline)(ENV,jstring name,jstring vs,jstring fs,jintArray flags,jintArray attributes,jintArray layouts,jintArray targets){
    @autoreleasepool {
        NSString *label=string(env,name);
        jint f[8],a[124],strides[32],target[64];
        int n=(*env)->GetArrayLength(env,attributes), m=(*env)->GetArrayLength(env,targets);
        if(n>124 || n%4 || m>64 || m%8){failJava(env,@"Invalid Metal pipeline descriptor");return 0;}
        (*env)->GetIntArrayRegion(env,flags,0,8,f);
        (*env)->GetIntArrayRegion(env,attributes,0,n,a);
        (*env)->GetIntArrayRegion(env,layouts,0,32,strides);
        (*env)->GetIntArrayRegion(env,targets,0,m,target);
        QLPipeline *p=[QLPipeline new];
        p->states=[NSMutableDictionary new];
        p->desc=[MTLRenderPipelineDescriptor new];
        p->desc.label=label;
        p->desc.vertexFunction=function(env,vs,label);
        if(!p->desc.vertexFunction)return 0;
        p->desc.fragmentFunction=function(env,fs,label);
        if(!p->desc.fragmentFunction)return 0;
        p->primitive=primitives[f[0]];
        p->isFan=f[0]==6;
        p->skinSlot=strides[0]==36 && p->primitive==MTLPrimitiveTypeTriangle ? f[7] : -1;
        p->cull=f[1]?MTLCullModeBack:MTLCullModeNone;
        p->fill=f[2]?MTLTriangleFillModeLines:MTLTriangleFillModeFill;
        MTLDepthStencilDescriptor *d=[MTLDepthStencilDescriptor new];
        d.depthCompareFunction=compares[f[3]];
        d.depthWriteEnabled=f[4];
        p->depthState=[gpu newDepthStencilStateWithDescriptor:d];
        memcpy(&p->slope,f+5,4); memcpy(&p->bias,f+6,4);
        if(n) {
            MTLVertexDescriptor *vd=[MTLVertexDescriptor new];
            for(int i=0;i<n;i+=4){
                int slot=a[i],location=a[i+1],format=a[i+3];
                if((unsigned)slot>=16 || (unsigned)location>=31 || (unsigned)format>=48 || !attrs[format]){
                    failJava(env,[@"Unsupported vertex layout for " stringByAppendingString:label]);return 0;
                }
                vd.attributes[location].format=attrs[format];
                vd.attributes[location].offset=a[i+2];
                vd.attributes[location].bufferIndex=VERTEX_BASE+slot;
                MTLVertexBufferLayoutDescriptor *layout=vd.layouts[VERTEX_BASE+slot];
                layout.stride=strides[2*slot];
                int rate=strides[2*slot+1];
                layout.stepFunction=rate>0?MTLVertexStepFunctionPerInstance:MTLVertexStepFunctionPerVertex;
                layout.stepRate=MAX(rate,1);
            }
            p->desc.vertexDescriptor=vd;
        }
        for(int i=0;i<m;i+=8){
            MTLRenderPipelineColorAttachmentDescriptor *color=p->desc.colorAttachments[i/8];
            color.writeMask=target[i];
            if(target[i+1]){
                color.blendingEnabled=YES;
                color.sourceRGBBlendFactor=factors[target[i+2]]; color.destinationRGBBlendFactor=factors[target[i+3]];
                color.rgbBlendOperation=target[i+4];
                color.sourceAlphaBlendFactor=factors[target[i+5]]; color.destinationAlphaBlendFactor=factors[target[i+6]];
                color.alphaBlendOperation=target[i+7];
            }
        }
        return keep(env,p,@"Pipeline allocation failed");
    }
}
JNI(void,use)(ENV,jlong handle){
    @autoreleasepool {
        QLPipeline *p=OBJECT(QLPipeline *,handle);
        if(!p || !pass){failJava(env,@"Cannot bind pipeline outside Metal pass");return;}
        if(!p->last || p->previous[8]!=depth || memcmp(colors,p->previous,sizeof(colors))){
            memcpy(p->previous,colors,sizeof(colors));p->previous[8]=depth;
            NSData *key=[NSData dataWithBytes:p->previous length:sizeof(p->previous)];
            p->last=p->states[key];
            if(!p->last) {
                for(int i=0;i<8;i++) p->desc.colorAttachments[i].pixelFormat=colors[i];
                p->desc.depthAttachmentPixelFormat=depth;
                NSError *err=nil;
                p->last=[gpu newRenderPipelineStateWithDescriptor:p->desc error:&err];
                if(!p->last){
                    failJava(env,[NSString stringWithFormat:@"%@ Metal pipeline: %@",p->desc.label,err.localizedDescription]);return;
                }
                p->states[key]=p->last;
            }
        }
        [pass setRenderPipelineState:p->last];
        [pass setCullMode:p->cull];
        [pass setTriangleFillMode:p->fill];
        if(depth)[pass setDepthStencilState:p->depthState];
        [pass setDepthBias:p->bias slopeScale:p->slope clamp:0];
        skinSlot=collecting?p->skinSlot:-1;
        topology=p->primitive; fan=p->isFan;
    }
}
JNI(void,vertex)(ENV,jint slot,jlong buffer,jlong offset){
    if(collecting && slot==0){ actorVertex=BUF(buffer); actorVertexOffset=offset; }
    [pass setVertexBuffer:BUF(buffer) offset:offset atIndex:VERTEX_BASE+slot];
}
JNI(void,uniform)(ENV,jint slot,jlong buffer,jlong offset){
    if(collecting && slot==0){ actorProjection=BUF(buffer); actorProjectionOffset=offset; }
    if(collecting && slot==1){ actorTransform=BUF(buffer); actorTransformOffset=offset; }
    [pass setVertexBuffer:BUF(buffer) offset:offset atIndex:slot];
    [pass setFragmentBuffer:BUF(buffer) offset:offset atIndex:slot];
}
JNI(void,image)(ENV,jint slot,jlong texture,jlong sampler){
    if(slot==skinSlot) actorSkin=TEX(texture);
    [pass setVertexTexture:TEX(texture) atIndex:slot];
    [pass setFragmentTexture:TEX(texture) atIndex:slot];
    if(sampler){
        id<MTLSamplerState> s=OBJECT(id<MTLSamplerState>,sampler);
        [pass setVertexSamplerState:s atIndex:slot]; [pass setFragmentSamplerState:s atIndex:slot];
    }
}
JNI(void,constants)(ENV,jlong address,jint length){
    [pass setVertexBytes:(void *)(intptr_t)address length:length atIndex:14];
    [pass setFragmentBytes:(void *)(intptr_t)address length:length atIndex:14];
}
JNI(void,draw)(ENV,jlong index,jint shift,jint count,jint instances,jint first,jint base,jint instance){
    if(skip || count<=0 || instances<=0)return;
    if(skinSlot>=0 && collecting) captureActor(BUF(index),shift,count,instances,first,base,instance);
    if(fan) {
        if(count<3)return;
        if(index){failJava(env,@"Indexed triangle fan is unsupported");return;}
        int n=(count-2)*3;
        if(fanIndices.length<n*sizeof(uint32_t)){
            fanIndices=[gpu newBufferWithLength:n*sizeof(uint32_t) options:MTLResourceStorageModeShared];
            uint32_t *indices=fanIndices.contents;
            for(int i=0;i<count-2;i++){indices[3*i]=0;indices[3*i+1]=i+1;indices[3*i+2]=i+2;}
        }
        [pass drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:n indexType:MTLIndexTypeUInt32
           indexBuffer:fanIndices indexBufferOffset:0 instanceCount:instances baseVertex:first baseInstance:instance];
    } else if(index){
        [pass drawIndexedPrimitives:topology indexCount:count indexType:shift==2?MTLIndexTypeUInt32:MTLIndexTypeUInt16
           indexBuffer:BUF(index) indexBufferOffset:((NSUInteger)first<<shift) instanceCount:instances baseVertex:base baseInstance:instance];
    } else {
        [pass drawPrimitives:topology vertexStart:first vertexCount:count instanceCount:instances baseInstance:instance];
    }
    draws++;
}
JNI(void,indirect)(ENV,jlong index,jint shift,jlong indirect,jlong offset,jint count){
    if(skip)return;
    for(int i=0;i<count;i++){
        if(index)[pass drawIndexedPrimitives:topology indexType:shift==2?MTLIndexTypeUInt32:MTLIndexTypeUInt16
                    indexBuffer:BUF(index) indexBufferOffset:0 indirectBuffer:BUF(indirect)
                    indirectBufferOffset:offset+i*sizeof(MTLDrawIndexedPrimitivesIndirectArguments)];
        else [pass drawPrimitives:topology indirectBuffer:BUF(indirect) indirectBufferOffset:offset+i*sizeof(MTLDrawPrimitivesIndirectArguments)];
        draws++;
    }
}
