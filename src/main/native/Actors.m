// Reuse the live model vertices and alpha cutouts. Retain Metal resources until the
// second draw is encoded, even when a Java buffer or texture view closes in between.
@interface QLActor : NSObject {
@public
    id<MTLBuffer> vertices, indices, projection, transforms;
    id<MTLTexture> skin;
    NSUInteger vertexOffset, projectionOffset, transformsOffset;
    int shift, count, instances, first, base, instance;
}
@end
@implementation QLActor
@end

static NSMutableArray<QLActor *> *casters;
static BOOL collecting;
static int skinSlot=-1;
static __unsafe_unretained id<MTLBuffer> actorVertex, actorProjection, actorTransform;
static __unsafe_unretained id<MTLTexture> actorSkin;
static NSUInteger actorVertexOffset, actorProjectionOffset, actorTransformOffset;
static uint64_t actorDrawCount, sunCount;

static void captureActor(id<MTLBuffer> index,int shift,int count,int instances,int first,int base,int instance) {
    if(!actorSkin || !actorVertex || !actorProjection || !actorTransform || casters.count>=2048)return;
    if(actorSkin.textureType!=MTLTextureType2D)return;
    QLActor *a=[QLActor new];
    a->vertices=actorVertex; a->projection=actorProjection; a->transforms=actorTransform;
    a->indices=index; a->skin=actorSkin;
    a->vertexOffset=actorVertexOffset; a->projectionOffset=actorProjectionOffset; a->transformsOffset=actorTransformOffset;
    a->shift=shift; a->count=count; a->instances=instances; a->first=first; a->base=base; a->instance=instance;
    [casters addObject:a];
}

enum { ActorSize=1536 };
static BOOL actorPipeline(QLRenderer *r,id<MTLLibrary> lib,NSError **error) {
    MTLVertexDescriptor *v=[MTLVertexDescriptor new];
    v.attributes[0].format=MTLVertexFormatFloat3;
    v.attributes[1].format=MTLVertexFormatFloat2;
    v.attributes[1].offset=16;
    v.layouts[0].stride=36;
    MTLRenderPipelineDescriptor *d=[MTLRenderPipelineDescriptor new];
    d.label=@"Qinglan / articulated sunlight";
    d.vertexDescriptor=v;
    d.vertexFunction=[lib newFunctionWithName:@"actorVertex"];
    d.fragmentFunction=[lib newFunctionWithName:@"actorCutout"];
    d.depthAttachmentPixelFormat=MTLPixelFormatDepth32Float;
    r->actorPipeline=[r->device newRenderPipelineStateWithDescriptor:d error:error];
    if(!r->actorPipeline) return NO;
    MTLDepthStencilDescriptor *z=[MTLDepthStencilDescriptor new];
    z.depthCompareFunction=MTLCompareFunctionGreater;
    z.depthWriteEnabled=YES;
    r->actorDepth=[r->device newDepthStencilStateWithDescriptor:z];
    MTLTextureDescriptor *t=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                 width:ActorSize height:ActorSize mipmapped:NO];
    t.storageMode=MTLStorageModePrivate;
    t.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead;
    r->actors=[r->device newTextureWithDescriptor:t];
    r->actors.label=@"Qinglan / animated shadow map";
    return r->actors && r->actorDepth;
}

static void drawActors(QLRenderer *r,id<MTLCommandBuffer> cb,Frame *frame) {
    frame->shadowParams.y=0;
    if(frame->camera.w>0 && casters.count>0) {
        MTLRenderPassDescriptor *rp=[MTLRenderPassDescriptor renderPassDescriptor];
        rp.depthAttachment.texture=r->actors;
        rp.depthAttachment.loadAction=MTLLoadActionClear;
        rp.depthAttachment.storeAction=MTLStoreActionStore;
        rp.depthAttachment.clearDepth=0;
        id<MTLRenderCommandEncoder> e=[cb renderCommandEncoderWithDescriptor:rp];
        e.label=@"Qinglan / moving casters";
        [e setRenderPipelineState:r->actorPipeline];
        [e setDepthStencilState:r->actorDepth];
        [e setVertexBytes:frame length:sizeof(Frame) atIndex:3];
        for(QLActor *a in casters) {
            [e setVertexBuffer:a->vertices offset:a->vertexOffset atIndex:0];
            [e setVertexBuffer:a->projection offset:a->projectionOffset atIndex:1];
            [e setVertexBuffer:a->transforms offset:a->transformsOffset atIndex:2];
            [e setFragmentTexture:a->skin atIndex:0];
            if(a->indices) [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:a->count
                indexType:a->shift==2?MTLIndexTypeUInt32:MTLIndexTypeUInt16 indexBuffer:a->indices
                indexBufferOffset:((NSUInteger)a->first<<a->shift) instanceCount:a->instances
                baseVertex:a->base baseInstance:a->instance];
            else [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:a->first vertexCount:a->count
                         instanceCount:a->instances baseInstance:a->instance];
            actorDrawCount++;
        }
        [e endEncoding];
        frame->shadowParams.y=1;
    }
    [casters removeAllObjects];
}
