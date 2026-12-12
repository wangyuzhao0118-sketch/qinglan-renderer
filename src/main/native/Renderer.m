#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <simd/simd.h>
#include <stdatomic.h>
#include <jni.h>

static id<MTLCommandBuffer> lightingCommands(void);

// All resources and pipeline state belong to one Minecraft graphics device.
typedef struct {
    simd_float4x4 clipToWorld;
    simd_float4 camera, origin, sun, fog, screen;
    simd_float4x4 worldToClip;
    simd_float4 shadowParams;
} Frame;
enum { FrameFloats = 56, VolumeWords = 512 * 256, HorizonWords = 512 * 512, ShadowWidth = 3072, ShadowHeight = 128 };
_Static_assert(sizeof(Frame) == FrameFloats * sizeof(float), "Frame ABI mismatch");

@interface QLRenderer : NSObject {
@public
    id<MTLDevice> device;
    id<MTLComputePipelineState> extract, blur, project, projectFar;
    id<MTLRenderPipelineState> composite,actorPipeline;
    id<MTLDepthStencilState> actorDepth;
    id<MTLTexture> actors;
    id<MTLTexture> glow, scratch, shadow[2], radiance, horizon;
    id<MTLBuffer> voxels, heights;
    simd_float2 farSun;
    simd_float3 farOrigin;
    BOOL farValid;
    int angleId[2];
    BOOL shadowValid;
    atomic_bool failed;
    atomic_uint_fast64_t completed;
}
@end
@implementation QLRenderer
@end

#import "Actors.m"

static NSString * const ErrorDomain = @"QinglanMetal";
static NSError *failure(NSString *message) {
    return [NSError errorWithDomain:ErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}

static id<MTLTexture> temporary(id<MTLDevice> gpu, MTLPixelFormat format, NSUInteger width, NSUInteger height, NSString *name) {
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                     width:width height:height mipmapped:NO];
    desc.storageMode = MTLStorageModePrivate;
    desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> texture = [gpu newTextureWithDescriptor:desc];
    texture.label = name;
    return texture;
}

static id<MTLComputePipelineState> compute(id<MTLDevice> gpu, id<MTLLibrary> lib, NSString *name, NSError **error) {
    id<MTLFunction> fn = [lib newFunctionWithName:name];
    if (!fn) {
        *error = failure([@"Missing Metal function " stringByAppendingString:name]);
        return nil;
    }
    return [gpu newComputePipelineStateWithFunction:fn error:error];
}

static QLRenderer *createRenderer(id<MTLDevice> gpu, NSString *source, NSError **error) {
    if (!gpu || ![gpu supportsFamily:MTLGPUFamilyApple7] || !source) {
        *error = failure(@"Apple Silicon, and MSL source are required");
        return nil;
    }
    QLRenderer *r = [QLRenderer new];
    r->device = gpu;
    atomic_init(&r->failed, false);
    atomic_init(&r->completed, 0);
    MTLCompileOptions *options = [MTLCompileOptions new];
    options.languageVersion = MTLLanguageVersion3_1;
    id<MTLLibrary> library = [gpu newLibraryWithSource:source options:options error:error];
    if (!library || !actorPipeline(r,library,error)) return nil;
    r->extract = compute(gpu, library, @"extractGlow", error);
    if (!r->extract) return nil;
    r->blur = compute(gpu, library, @"blurGlow", error);
    if (!r->blur) return nil;
    r->project = compute(gpu, library, @"projectSun", error);
    if (!r->project) return nil;
    r->projectFar = compute(gpu, library, @"projectHorizon", error);
    if (!r->projectFar) return nil;

    MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
    desc.label = @"Qinglan / sunlight and atmosphere";
    desc.vertexFunction = [library newFunctionWithName:@"fullscreen"];
    desc.fragmentFunction = [library newFunctionWithName:@"lightWorld"];
    desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    if (!desc.vertexFunction || !desc.fragmentFunction) {
        *error = failure(@"Missing Metal world shaders");
        return nil;
    }
    r->composite = [gpu newRenderPipelineStateWithDescriptor:desc error:error];
    if (!r->composite) return nil;
    for(int i=0;i<2;i++)
        r->shadow[i] = temporary(gpu, MTLPixelFormatRGBA16Float, ShadowWidth, ShadowHeight, @"Qinglan / caster coordinates");
    r->voxels = [gpu newBufferWithLength:VolumeWords * sizeof(uint32_t) options:MTLResourceStorageModeShared];
    r->heights = [gpu newBufferWithLength:HorizonWords * sizeof(uint32_t) options:MTLResourceStorageModeShared];
    r->horizon = temporary(gpu, MTLPixelFormatRG32Float, 512, 512, @"Qinglan / terrain and canopy");
    if (!r->horizon || !r->heights || !r->shadow[0] || !r->shadow[1] || !r->voxels) {
        *error = failure(@"Could not allocate sunlight resources");
        return nil;
    }
    fprintf(stderr, "[QinglanMetal] %s | MSL 3.1 | 4 compute pipelines + framebuffer fetch\n",
            gpu.name.UTF8String);
    return r;
}

static void dispatch2D(id<MTLComputeCommandEncoder> encoder, id<MTLTexture> target) {
    [encoder dispatchThreads:MTLSizeMake(target.width, target.height, 1)
          threadsPerThreadgroup:MTLSizeMake(16, 8, 1)];
    [encoder endEncoding];
}

#import "SunGrid.m"

static NSString *encode(QLRenderer *r, id<MTLTexture> color, id<MTLTexture> depth, Frame frame) {
    if (atomic_load(&r->failed)) return @"An earlier Metal command failed. See the native log.";
    if (color.device != r->device || depth.device != r->device ||
        color.width != depth.width || color.height != depth.height ||
        color.pixelFormat != MTLPixelFormatRGBA8Unorm || depth.pixelFormat != MTLPixelFormatDepth32Float ||
        color.textureType != MTLTextureType2D || depth.textureType != MTLTextureType2D ||
        (color.usage && (!(color.usage & MTLTextureUsageRenderTarget) || !(color.usage & MTLTextureUsageShaderRead))) ||
        (depth.usage && !(depth.usage & MTLTextureUsageShaderRead))) {
        return @"Unsupported shared texture type, format, usage or extent";
    }
    NSUInteger w = (color.width + 3) / 4, h = (color.height + 3) / 4;
    if (r->glow.width != w || r->glow.height != h) {
        r->glow = temporary(r->device, MTLPixelFormatRGBA16Float, w, h, @"Qinglan / glow");
        r->scratch = temporary(r->device, MTLPixelFormatRGBA16Float, w, h, @"Qinglan / horizontal blur");
        r->radiance = temporary(r->device, MTLPixelFormatRGBA8Unorm, w, h, @"Qinglan / reflection colors");
    }
    if (!r->glow || !r->scratch || !r->radiance) return @"Could not allocate bloom textures";
    id<MTLCommandBuffer> cb = lightingCommands();
    if (!cb) return @"Could not allocate command buffer";
    BOOL sunlight = frame.camera.w > 0 && frame.sun.y > 0.015f && frame.sun.w > 0.001f;
    SunGrid grid={0};
    if(sunlight) {
        grid=prepareGrid(r,cb,&frame);
        if(frame.shadowParams.x>0)prepareHorizon(r,cb,&frame);
    }
    else frame.camera.w=0;
    drawActors(r,cb,&frame);

    id<MTLComputeCommandEncoder> pre = [cb computeCommandEncoder];
    if (!pre) return @"Could not encode bloom extraction";
    [pre setComputePipelineState:r->extract];
    [pre setTexture:color atIndex:0];
    [pre setTexture:r->glow atIndex:1];
    [pre setTexture:r->radiance atIndex:2];
    dispatch2D(pre, r->glow);
    for (int axis = 0; axis < 2; axis++) {
        id<MTLComputeCommandEncoder> b = [cb computeCommandEncoder];
        if (!b) return @"Could not encode bloom blur";
        simd_float2 step = axis == 0 ? simd_make_float2(1.f / w, 0) : simd_make_float2(0, 1.f / h);
        id<MTLTexture> target = axis ? r->glow : r->scratch;
        [b setComputePipelineState:r->blur];
        [b setBytes:&step length:sizeof(step) atIndex:0];
        [b setTexture:axis ? r->scratch : r->glow atIndex:0];
        [b setTexture:target atIndex:1];
        dispatch2D(b, target);
    }
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = color;
    pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> draw = [cb renderCommandEncoderWithDescriptor:pass];
    if (!draw) return @"Could not encode world lighting";
    [draw setRenderPipelineState:r->composite];
    [draw setFragmentBytes:&frame length:sizeof(frame) atIndex:0];
    [draw setFragmentBuffer:r->voxels offset:0 atIndex:1];
    [draw setFragmentBuffer:r->heights offset:0 atIndex:3];
    [draw setFragmentTexture:r->horizon atIndex:6];
    [draw setFragmentTexture:depth atIndex:0];
    [draw setFragmentTexture:r->glow atIndex:1];
    [draw setFragmentBytes:&grid length:sizeof(grid) atIndex:2];
    [draw setFragmentTexture:r->shadow[0] atIndex:2];
    [draw setFragmentTexture:r->shadow[1] atIndex:5];
    [draw setFragmentTexture:r->radiance atIndex:3];
    [draw setFragmentTexture:r->actors atIndex:4];
    [draw drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [draw endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> result) {
        if (result.status == MTLCommandBufferStatusCompleted) {
            atomic_fetch_add(&r->completed, 1);
        } else {
            atomic_store(&r->failed, true);
            fprintf(stderr, "[QinglanMetal] Metal failure: %s\n", result.error.description.UTF8String);
        }
    }];
    return nil;
}

static void failJava(JNIEnv *env, NSString *reason) {
    if (!(*env)->ExceptionCheck(env)) {
        jclass cls = (*env)->FindClass(env, "java/lang/IllegalStateException");
        if (cls) (*env)->ThrowNew(env, cls, reason.UTF8String ?: "Unknown Metal error");
    }
}
#define OBJECT(type, value) ((__bridge type)(void *)(intptr_t)(value))

JNIEXPORT jlong JNICALL Java_dev_qinglan_metal_NativeMetal_open(JNIEnv *env, jclass cls, jlong color,
                                                               jbyteArray shader) {
    (void)cls;
    @autoreleasepool {
        @try {
            if (!shader || !color) {
                failJava(env, @"Missing shader or Metal objects");
                return 0;
            }
            jsize count = (*env)->GetArrayLength(env, shader);
            jbyte *bytes = (*env)->GetByteArrayElements(env, shader, NULL);
            if (!bytes) return 0;
            NSString *source = [[NSString alloc] initWithBytes:bytes length:count encoding:NSUTF8StringEncoding];
            (*env)->ReleaseByteArrayElements(env, shader, bytes, JNI_ABORT);
            NSError *error = nil;
            QLRenderer *r = createRenderer(OBJECT(id<MTLTexture>, color).device, source, &error);
            if (!r) failJava(env, error.localizedDescription);
            return (jlong)(intptr_t)CFBridgingRetain(r);
        } @catch (NSException *ex) {
            failJava(env, ex.reason);
            return 0;
        }
    }
}

JNIEXPORT void JNICALL Java_dev_qinglan_metal_NativeMetal_draw(JNIEnv *env, jclass cls, jlong handle,
                       jlong color, jlong depth, jfloatArray uniforms, jintArray volume, jintArray heights) {
    (void)cls;
    @autoreleasepool {
        @try {
            QLRenderer *r = OBJECT(QLRenderer *, handle);
            Frame frame;
            if (!r || !color || !depth || !uniforms || (*env)->GetArrayLength(env, uniforms) != FrameFloats ||
                (volume && (*env)->GetArrayLength(env, volume) != VolumeWords) ||
                (heights && (*env)->GetArrayLength(env, heights) != HorizonWords)) {
                failJava(env, @"Bad Metal frame arguments");
                return;
            }
            (*env)->GetFloatArrayRegion(env, uniforms, 0, FrameFloats, (float *)&frame);
            if ((*env)->ExceptionCheck(env)) return;
            if (volume) {
                // Publish each changed volume in its own buffer. In-flight command buffers
                // retain older snapshots until their last read, even during a world switch.
                id<MTLBuffer> next = [r->device newBufferWithLength:VolumeWords * sizeof(jint)
                                                            options:MTLResourceStorageModeShared];
                if (!next) { failJava(env, @"Could not update sun volume"); return; }
                (*env)->GetIntArrayRegion(env, volume, 0, VolumeWords, next.contents);
                if ((*env)->ExceptionCheck(env)) return;
                r->voxels = next;
                r->shadowValid = NO;
            }
            if (heights) {
                id<MTLBuffer> next = [r->device newBufferWithLength:HorizonWords * sizeof(jint)
                                                            options:MTLResourceStorageModeShared];
                if (!next) { failJava(env, @"Could not update terrain heights"); return; }
                (*env)->GetIntArrayRegion(env, heights, 0, HorizonWords, next.contents);
                if ((*env)->ExceptionCheck(env)) return;
                r->heights = next;
                r->farValid = NO;
            }
            NSString *error = encode(r, OBJECT(id<MTLTexture>, color), OBJECT(id<MTLTexture>, depth), frame);
            if (error) failJava(env, error);
        } @catch (NSException *ex) {
            failJava(env, ex.reason);
        }
    }
}

JNIEXPORT jlong JNICALL Java_dev_qinglan_metal_NativeMetal_completed(JNIEnv *env, jclass cls, jlong handle) {
    (void)env; (void)cls;
    QLRenderer *r = OBJECT(QLRenderer *, handle);
    return (jlong)atomic_load(&r->completed);
}

JNIEXPORT void JNICALL Java_dev_qinglan_metal_NativeMetal_close(JNIEnv *env, jclass cls, jlong handle) {
    (void)env; (void)cls;
    @autoreleasepool { (void)CFBridgingRelease((void *)(intptr_t)handle); }
}
