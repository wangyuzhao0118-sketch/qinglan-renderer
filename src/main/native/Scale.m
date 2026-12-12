#import <MetalFX/MetalFX.h>

typedef struct {
    simd_float4x4 currentToPrevious;
    simd_float4 jitter;
    simd_float2 size;
    uint32_t reset;
} MotionFrame;

@interface QLScale : NSObject {
@public
    id<MTLFXSpatialScaler> spatial;
    id<MTLFXTemporalScaler> temporal;
    id<MTLTexture> velocity, previous, reactive, output;
    NSUInteger w,h,ow,oh;
    int mode;
}
@end
@implementation QLScale
@end

static QLScale *scaler;
static id<MTLComputePipelineState> motion;
static atomic_uint_fast64_t fxDone[3];
static int supportedFX;
static uint64_t fxSent[3];
static NSUInteger lastInputW,lastInputH,lastOutputW,lastOutputH;

static id<MTLTexture> fxTexture(MTLPixelFormat f,NSUInteger w,NSUInteger h,MTLTextureUsage use) {
    MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
    d.storageMode=MTLStorageModePrivate;
    d.usage=use;
    return [gpu newTextureWithDescriptor:d];
}

JNI(jint,initFX)(ENV,jstring msl) {
    @autoreleasepool {
        supportedFX=0;
        if([MTLFXSpatialScalerDescriptor supportsDevice:gpu])supportedFX|=1;
        if(@available(macOS 14.4,*)){
            if([MTLFXTemporalScalerDescriptor supportsDevice:gpu]){
                NSError *error=nil;
                id<MTLLibrary> lib=[gpu newLibraryWithSource:string(env,msl) options:nil error:&error];
                if(lib)motion=compute(gpu,lib,@"reproject",&error);
                if(motion)supportedFX|=2;
                else fprintf(stderr,"[Qinglan] MetalFX temporal unavailable: %s\n",error.localizedDescription.UTF8String);
            }
        }
        return supportedFX;
    }
}

static QLScale *makeScaler(int mode,id<MTLTexture> src,id<MTLTexture> z,id<MTLTexture> target) {
    QLScale *s=[QLScale new];
    s->mode=mode; s->w=src.width; s->h=src.height; s->ow=target.width; s->oh=target.height;
    MTLTextureUsage inUsage, outUsage;
    if(mode==1) {
        MTLFXSpatialScalerDescriptor *desc=[MTLFXSpatialScalerDescriptor new];
        desc.inputWidth=s->w; desc.inputHeight=s->h; desc.outputWidth=s->ow; desc.outputHeight=s->oh;
        desc.colorTextureFormat=src.pixelFormat; desc.outputTextureFormat=target.pixelFormat;
        desc.colorProcessingMode=MTLFXSpatialScalerColorProcessingModePerceptual;
        s->spatial=[desc newSpatialScalerWithDevice:gpu];
        if(!s->spatial)return nil;
        inUsage=s->spatial.colorTextureUsage; outUsage=s->spatial.outputTextureUsage;
    } else if(@available(macOS 14.4,*)) {
        MTLFXTemporalScalerDescriptor *desc=[MTLFXTemporalScalerDescriptor new];
        desc.inputWidth=s->w; desc.inputHeight=s->h; desc.outputWidth=s->ow; desc.outputHeight=s->oh;
        desc.colorTextureFormat=src.pixelFormat; desc.outputTextureFormat=target.pixelFormat;
        desc.motionTextureFormat=MTLPixelFormatRG16Float; desc.depthTextureFormat=z.pixelFormat;
        desc.reactiveMaskTextureEnabled=YES; desc.reactiveMaskTextureFormat=MTLPixelFormatR8Unorm;
        desc.autoExposureEnabled=NO;
        s->temporal=[desc newTemporalScalerWithDevice:gpu];
        if(!s->temporal || (s->temporal.depthTextureUsage & ~z.usage)) return nil;
        s->temporal.depthReversed=YES; s->temporal.preExposure=1.0f;
        s->temporal.motionVectorScaleX=1; s->temporal.motionVectorScaleY=1;
        inUsage=s->temporal.colorTextureUsage; outUsage=s->temporal.outputTextureUsage;
        MTLTextureUsage maskUsage;
        if(@available(macOS 27.0,*))maskUsage=s->temporal.reactiveMaskTextureUsage;
        else maskUsage=s->temporal.reactiveTextureUsage;
        s->reactive=fxTexture(desc.reactiveMaskTextureFormat,s->w,s->h,maskUsage|MTLTextureUsageShaderWrite);
        s->velocity=fxTexture(desc.motionTextureFormat,s->w,s->h,s->temporal.motionTextureUsage|MTLTextureUsageShaderWrite);
        s->previous=fxTexture(src.pixelFormat,s->w,s->h,MTLTextureUsageShaderRead);
        if(!s->reactive || !s->velocity || !s->previous)return nil;
    } else return nil;
    if(inUsage & ~src.usage)return nil;
    if(outUsage & ~target.usage) {
        s->output=fxTexture(target.pixelFormat,s->ow,s->oh,outUsage|MTLTextureUsageShaderRead);
        if(!s->output)return nil;
    }
    return s;
}
JNI(jboolean,configureFX)(ENV,jint mode,jlong color,jlong z,jlong dest) {
    @autoreleasepool {
        if(mode==0) { scaler=nil;return YES; }
        if(!(supportedFX & mode) || !color || !z || !dest)return NO;
        id<MTLTexture> src=TEX(color), dst=TEX(dest);
        if(scaler && scaler->mode==mode && scaler->w==src.width && scaler->h==src.height &&
               scaler->ow==dst.width && scaler->oh==dst.height)return YES;
        @try {
            scaler=makeScaler(mode,src,TEX(z),dst);
            if(!scaler) return NO;
            lastInputW=src.width; lastInputH=src.height; lastOutputW=dst.width; lastOutputH=dst.height;
            fprintf(stderr,"[Qinglan] MetalFX %s %lux%lu -> %lux%lu, native HUD\n",mode==1?"spatial":"temporal",
                lastInputW,lastInputH,lastOutputW,lastOutputH);
            return YES;
        } @catch(NSException *error) {
            fprintf(stderr,"[Qinglan] MetalFX setup: %s\n",error.reason.UTF8String);
            scaler=nil; return NO;
        }
    }
}
JNI(void,resolveFX)(ENV,jlong color,jlong z,jlong dest,jfloatArray params,jboolean reset) {
    @autoreleasepool {
        endBlit();
        QLScale *s=scaler;
        if(!s){ failJava(env,@"Missing MetalFX scaler"); return; }
        id<MTLTexture> src=TEX(color), dst=s->output?:TEX(dest);
        id<MTLCommandBuffer> cb=commands();
        int mode=s->mode;
        if(mode==1) {
            s->spatial.colorTexture=src;
            s->spatial.inputContentWidth=s->w; s->spatial.inputContentHeight=s->h;
            s->spatial.outputTexture=dst;
            [s->spatial encodeToCommandBuffer:cb];
        } else if(@available(macOS 14.4,*)) {
            MotionFrame f={0};
            (*env)->GetFloatArrayRegion(env,params,0,20,(float *)&f);
            if((*env)->ExceptionCheck(env))return;
            f.size=simd_make_float2(s->w,s->h); f.reset=reset;
            id<MTLComputeCommandEncoder> e=[cb computeCommandEncoder];
            e.label=@"Qinglan / camera motion and history confidence";
            [e setComputePipelineState:motion];
            [e setBytes:&f length:sizeof(f) atIndex:0];
            [e setTexture:TEX(z) atIndex:0]; [e setTexture:s->velocity atIndex:1];
            [e setTexture:src atIndex:2]; [e setTexture:s->previous atIndex:3]; [e setTexture:s->reactive atIndex:4];
            dispatch2D(e,s->velocity);
            [blit() copyFromTexture:src toTexture:s->previous]; endBlit();
            s->temporal.colorTexture=src;
            s->temporal.depthTexture=TEX(z); s->temporal.motionTexture=s->velocity;
            s->temporal.reactiveMaskTexture=s->reactive;
            s->temporal.outputTexture=dst;
            s->temporal.reset=reset;
            s->temporal.jitterOffsetX=f.jitter.x;
            s->temporal.jitterOffsetY=f.jitter.y;
            [s->temporal encodeToCommandBuffer:cb];
        }
        if(s->output){ [blit() copyFromTexture:dst toTexture:TEX(dest)]; endBlit(); }
        fxSent[mode]++;
        [cb addCompletedHandler:^(id<MTLCommandBuffer> finished){
            if(finished.status==MTLCommandBufferStatusCompleted)atomic_fetch_add(&fxDone[mode],1);
        }];
    }
}
JNI(jlong,fxCompleted)(ENV,jint mode){ return mode==1 || mode==2?atomic_load(&fxDone[mode]):0; }
static void closeFX(void){
    scaler=nil;motion=nil;
    fprintf(stderr,"[Qinglan] MetalFX spatial %llu/%llu, temporal %llu/%llu, actor draws %llu, solar updates %llu\n",
            atomic_load(&fxDone[1]),fxSent[1],atomic_load(&fxDone[2]),fxSent[2],actorDrawCount,sunCount);
}
