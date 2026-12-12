#import <MetalFX/MetalFX.h>
// Exercise the production encoder and MSL independently of the game and its launcher.
#import "../src/main/native/Backend.m"
#include <assert.h>

static void block(QLRenderer *r, int x, int y, int z, uint32_t material) {
    x &= 127; y &= 127; z &= 127;
    uint32_t slot = (x >> 4) | ((z >> 4) << 3) | ((y >> 4) << 6);
    uint32_t *data = r->voxels.contents;
    data[(slot << 8) | ((y & 15) << 4) | (z & 15)] |= material << (2 * (x & 15));
}

#import "Stability.m"
int main(void) {
    @autoreleasepool {
        gpu = MTLCreateSystemDefaultDevice();
        if (!gpu) { fprintf(stderr,"No Metal GPU visible to this process\n"); return 2; }
        BOOL frameInterpolation=NO;
        if (@available(macOS 26.0,*)) frameInterpolation=[MTLFXFrameInterpolatorDescriptor supportsDevice:gpu];
        printf("MetalFX on %s: spatial %d, temporal %d, temporal range %.2f to %.2f, frame interpolation %d\n",gpu.name.UTF8String,
            [MTLFXSpatialScalerDescriptor supportsDevice:gpu],[MTLFXTemporalScalerDescriptor supportsDevice:gpu],
            [MTLFXTemporalScalerDescriptor supportedInputContentMinScaleForDevice:gpu],
            [MTLFXTemporalScalerDescriptor supportedInputContentMaxScaleForDevice:gpu],frameInterpolation);
        NSError *error = nil;
        NSString *source = [NSString stringWithContentsOfFile:@"src/main/resources/metal/Qinglan.metal"
                                                     encoding:NSUTF8StringEncoding error:&error];
        if (!source) { NSLog(@"%@", error); return 1; }
        queue = [gpu newCommandQueue];
        QLRenderer *r = createRenderer(gpu, source, &error);
        if (!r) { NSLog(@"%@", error); return 1; }
        block(r, 0, 2, 0, 1);
        block(r, 0, 7, 0, 2);
        block(r, -3, -4, -1, 1);
        Frame frame = {0};
        frame.clipToWorld = matrix_identity_float4x4;
        frame.worldToClip = matrix_identity_float4x4;
        frame.camera.w = 1;
        frame.sun = simd_make_float4(0,1,1,1);
        frame.fog = simd_make_float4(0.6,0.7,0.9,128);
        for (int i = 0; i < 4; i++) {
            NSUInteger w = i == 0 ? 257 : i == 3 ? 3840 : 320;
            NSUInteger h = i == 0 ? 145 : i == 3 ? 2160 : 180;
            frame.screen = simd_make_float4(1.f/w,1.f/h,100.f,i == 2 ? 0.f : 1.f);
            frame.camera.w = i == 2 ? 0.f : 1.f;
            MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                          width:w height:h mipmapped:NO];
            desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
            desc.storageMode = MTLStorageModeShared;
            id<MTLTexture> color = [gpu newTextureWithDescriptor:desc];
            desc.pixelFormat = MTLPixelFormatDepth32Float;
            desc.storageMode = MTLStorageModePrivate;
            id<MTLTexture> depth = [gpu newTextureWithDescriptor:desc];
            id<MTLCommandBuffer> init = commands();
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = color;
            pass.colorAttachments[0].loadAction = MTLLoadActionClear;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0.4,0.5,0.3,0.8);
            pass.depthAttachment.texture = depth;
            pass.depthAttachment.loadAction = MTLLoadActionClear;
            pass.depthAttachment.storeAction = MTLStoreActionStore;
            pass.depthAttachment.clearDepth = i == 0 || i == 3 ? 0.5 : 0.0;
            [[init renderCommandEncoderWithDescriptor:pass] endEncoding];
            NSString *problem = encode(r,color,depth,frame);
            if (problem) { NSLog(@"%@",problem); return 1; }
            id<MTLBuffer> result = [gpu newBufferWithLength:1024 options:MTLResourceStorageModeShared];
            id<MTLCommandBuffer> finish = commands();
            id<MTLBlitCommandEncoder> read = [finish blitCommandEncoder];
            [read copyFromTexture:r->shadow[0] sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(1488,63,0)
                       sourceSize:MTLSizeMake(64,2,1) toBuffer:result destinationOffset:0
              destinationBytesPerRow:512 destinationBytesPerImage:1024];
            [read endEncoding];
            [finish commit];
            [finish waitUntilCompleted];
            current=nil;
            assert(atomic_load(&r->completed) == (unsigned)i+1);
            assert(finish.status == MTLCommandBufferStatusCompleted);
            assert(!atomic_load(&r->failed));
            __fp16 *hits = result.contents;
            assert(hits[0] == -2.5 && hits[1] == -3.5 && hits[3] == -128);
            assert(hits[256+193] == 2.5 && hits[256+195] == 7.5 && hits[256+189] == -128);
            uint8_t pixel[4];
            [color getBytes:pixel bytesPerRow:4 fromRegion:MTLRegionMake2D(w/2,h/2,1,1) mipmapLevel:0];
            printf("%lux%lu RGBA %u %u %u %u, completions %llu\n",w,h,pixel[0],pixel[1],pixel[2],pixel[3],(unsigned long long)atomic_load(&r->completed));
            assert(pixel[3] == 204 && pixel[0] > 0 && (pixel[0]!=102 || pixel[1]!=128 || pixel[2]!=76));
        }
        MTLTextureDescriptor *desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                         width:64 height:32 mipmapped:NO];
        desc.storageMode=MTLStorageModeShared;
        desc.usage=MTLTextureUsageRenderTarget;
        id<MTLTexture> atlas=[gpu newTextureWithDescriptor:desc];
        clearRegion(atlas,MTLClearColorMake(0,0,1,1),nil,1,0,0,64,32,0);
        clearRegion(atlas,MTLClearColorMake(1,0,0,1),nil,1,8,4,7,17,0);
        endBlit(); [current commit]; [current waitUntilCompleted];
        assert(current.status==MTLCommandBufferStatusCompleted);
        uint8_t pixels[32][64][4];
        [atlas getBytes:pixels bytesPerRow:256 fromRegion:MTLRegionMake2D(0,0,64,32) mipmapLevel:0];
        for(int y=0;y<32;++y) for(int x=0;x<64;++x) {
            BOOL inside=x>=8 && x<15 && y>=4 && y<21;
            assert(pixels[y][x][0]==(inside?255:0) && pixels[y][x][2]==(inside?0:255));
        }
        puts("PASS partial atlas clear");
        current=nil;
        checkStability(r,source);
        puts("PASS native Metal: solid/leaf depths, negative coordinates, odd size, resize, color and alpha, command completion");
    }
    return 0;
}
