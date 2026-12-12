package dev.qinglan.metal;

import com.mojang.renderpearl.api.buffers.*;
import com.mojang.renderpearl.api.commands.*;
import com.mojang.renderpearl.api.pipeline.IndexType;
import com.mojang.renderpearl.api.textures.*;
import com.mojang.renderpearl.backend.api.*;
import com.mojang.renderpearl.util.TextureViewAndSampler;
import org.joml.Vector4fc;
import org.lwjgl.PointerBuffer;
import org.lwjgl.system.MemoryUtil;
import java.nio.ByteBuffer;
import java.nio.IntBuffer;
import java.util.*;
import java.util.function.Supplier;

final class Commands implements CommandEncoderBackend,RenderPassBackend {
    private final Arena arena=new Arena();
    private long submitted;
    private final ArrayDeque<Readback> pending=new ArrayDeque<>();
    private record Readback(long serial,Runnable task){}
    private Pipeline pipeline;
    private RenderPass.RenderArea area;
    private int indexShift;
    private long index;
    public TransientMemory transientMemory(){ return arena; }
    public void submit(){
        Mtl.submit();
        arena.retire(++submitted);
        while(!pending.isEmpty() && Mtl.waitFor(pending.peek().serial,0))
            pending.remove().task.run();
    }
    void finish(){
        submit();
        Mtl.waitFor(submitted,-1);
        while(!pending.isEmpty())pending.remove().task.run();
        arena.close();
    }
    public GpuFence createFence(){
        final long serial=submitted+1;
        return new GpuFence(){
            public boolean awaitCompletion(long nanos) {
                if(serial>submitted && nanos!=0)submit();
                return Mtl.waitFor(serial,nanos);
            }
            public void close(){}
        };
    }
    static final class Queries implements GpuQueryPool {
        final Buffer times;
        final long[] serials;
        long lastSerial;
        Queries(int n){ times=new Buffer(GpuBuffer.USAGE_MAP_READ,n*8L); serials=new long[n]; }
        public int size(){ return serials.length; }
        public OptionalLong getValue(int i){
            if(serials[i]==0 || !Mtl.waitFor(serials[i],0))return OptionalLong.empty();
            return OptionalLong.of(times.bytes(i*8L,8).getLong(0));
        }
        public OptionalLong[] getValues(int from,int count){
            var result=new OptionalLong[count];
            for(int i=0;i<count;i++)result[i]=getValue(from+i);
            return result;
        }
        public void close(){ times.close(); }
    }
    public void writeTimestamp(GpuQueryPool pool,int i){
        // Apple GPU times are sampled at command-buffer granularity.
        var q=(Queries)pool;
        Objects.checkIndex(i,q.size());
        long serial=submitted+1;
        Mtl.timestamp(q.times.handle,i,q.lastSerial==serial);
        q.serials[i]=q.lastSerial=serial;
    }
    public RenderPassBackend createRenderPass(RenderPassDescriptor d) {
        area=d.renderArea(); index=0; pipeline=null;
        int n=d.colorAttachments().size();
        long[] colors=new long[n]; float[] clears=new float[n*4];
        for(int i=0;i<n;i++){
            var a=d.colorAttachments().get(i);
            clears[4*i]=Float.NaN;
            if(a==null || a.textureView()==null)continue;
            colors[i]=((View)a.textureView()).handle;
            if(a.clearValue().isPresent()){
                var v=a.clearValue().get();
                clears[4*i]=v.x(); clears[4*i+1]=v.y(); clears[4*i+2]=v.z(); clears[4*i+3]=v.w();
            }
        }
        var depth=d.depthAttachment();
        Mtl.begin(colors,clears,depth==null?0:((View)depth.textureView()).handle,depth==null?Double.NaN:depth.clearValue().orElse(Double.NaN));
        disableScissor();
        return this;
    }
    public void submitRenderPass(){ Mtl.end(); pipeline=null; area=null; }
    public void clearColorTexture(GpuTexture c,Vector4fc v){ clearColorAndDepthTextures(c,v,null,0); }
    public void clearDepthTexture(GpuTexture d,double z){ Mtl.clear(0,0,0,0,0,tex(d),z,0,0,d.getWidth(0),d.getHeight(0),0); }
    public void clearColorAndDepthTextures(GpuTexture c,Vector4fc v,GpuTexture d,double z){
        clearColorAndDepthTextures(c,v,d,z,0,0,c.getWidth(0),c.getHeight(0),0);
    }
    public void clearColorAndDepthTextures(GpuTexture c,Vector4fc v,GpuTexture d,double z,int x,int y,int w,int h,int mip){
        Mtl.clear(tex(c),v.x(),v.y(),v.z(),v.w(),d==null?0:tex(d),z,x,y,w,h,mip);
    }
    static long tex(GpuTexture t){ return ((Texture)t).handle; }
    static long buf(GpuBufferSlice s){ return ((Buffer)s.buffer()).handle; }
    public void writeToBuffer(GpuBufferSlice to,ByteBuffer data) {
        copyToBuffer(arena.uploadStaging(data,4,GpuBuffer.USAGE_COPY_SRC),to);
    }
    public void copyToBuffer(GpuBufferSlice from,GpuBufferSlice to){
        if(from.length()>to.length())throw new IndexOutOfBoundsException("Short buffer copy destination");
        if(from.length()>0) Mtl.copyBuffer(buf(from),from.offset(),buf(to),to.offset(),from.length());
    }
    public void writeToTexture(GpuTexture dst,ByteBuffer bytes,int mip,int layer,int x,int y,int w,int h){
        var src=arena.uploadStaging(bytes,16,GpuBuffer.USAGE_COPY_SRC);
        copyBufferToTexture(src,0,0,w,h,dst,x,y,w,h,mip,layer);
    }
    public void copyBufferToTexture(GpuBufferSlice s,int sx,int sy,int sw,int sh,GpuTexture dst,
                                      int x,int y,int w,int h,int mip,int layer){
        int step=dst.getFormat().blockSize();
        if(w==0||h==0)return;
        long start=((long)sy*sw+sx)*step;
        Objects.checkFromIndexSize(start,((long)(h-1)*sw+w)*step,s.length());
        Mtl.transfer(false,buf(s),s.offset()+start,sw*step,tex(dst),mip,layer,x,y,w,h);
    }
    public void copyTextureToBuffer(GpuTexture src,GpuBuffer dst,long offset,Runnable cb,int mip){
        copyTextureToBuffer(src,dst,offset,cb,mip,0,0,src.getWidth(mip),src.getHeight(mip));
    }
    public void copyTextureToBuffer(GpuTexture src,GpuBuffer dst,long offset,Runnable cb,int mip,int x,int y,int w,int h){
        int stride=src.getFormat().blockSize()*w;
        Objects.checkFromIndexSize(offset,(long)stride*h,dst.size());
        Mtl.transfer(true,((Buffer)dst).handle,offset,stride,tex(src),mip,0,x,y,w,h);
        if(cb!=null)pending.add(new Readback(submitted+1,cb));
    }
    public void copyTextureToTexture(GpuTexture src,GpuTexture dst,int mip,int dx,int dy,int sx,int sy,int w,int h){
        Mtl.copyTexture(tex(src),tex(dst),mip,dx,dy,sx,sy,w,h);
    }
    public void pushDebugGroup(Supplier<String> label){}
    public void popDebugGroup(){}
    public void setPipeline(BackendRenderPipeline p){ pipeline=(Pipeline)p; Mtl.use(pipeline.handle); }
    public void setUniform(int slot,Object arg){
        if(arg instanceof TextureViewAndSampler t){
            Mtl.image(slot,((View)t.view()).handle,((Sampler)t.sampler()).handle);
        } else if(arg instanceof GpuBufferSlice s){
            var format=pipeline.texels[slot];
            if(format==null) Mtl.uniform(slot,buf(s),s.offset());
            else Mtl.image(slot,((Buffer)s.buffer()).texels(s,format),0);
        } else if(arg!=null)throw new IllegalArgumentException("Unexpected Metal resource "+arg);
    }
    public void pushConstants(ByteBuffer data){ Mtl.constants(MemoryUtil.memAddress(data),data.remaining()); }
    public void enableScissor(int x,int y,int w,int h){ Mtl.scissor(x,y,w,h); }
    public void disableScissor(){
        if(area!=null)enableScissor(area.x(),area.y(),area.width(),area.height());
        else enableScissor(0,0,Integer.MAX_VALUE,Integer.MAX_VALUE);
    }
    public void setVertexBuffer(int slot,GpuBufferSlice s){ Mtl.vertex(slot,s==null?0:buf(s),s==null?0:s.offset()); }
    public void setIndexBuffer(GpuBuffer b,IndexType type){ index=b==null?0:((Buffer)b).handle; indexShift=type==IndexType.INT?2:1; }
    public void drawIndexed(int n,int instances,int first,int base,int instance){ Mtl.draw(index,indexShift,n,instances,first,base,instance); }
    public void draw(int n,int instances,int first,int instance){ Mtl.draw(0,0,n,instances,first,0,instance); }
    public void multiDrawIndexed(IntBuffer b,int instances,int instance,int count){
        for(int i=0,j=b.position();i<count;i++,j+=3)drawIndexed(b.get(j+1),instances,b.get(j),b.get(j+2),instance);
    }
    public void multiDrawIndexed(PointerBuffer first,IntBuffer counts,IntBuffer bases,int count){
        for(int i=0;i<count;i++)drawIndexed(counts.get(counts.position()+i),1,(int)(first.get(first.position()+i)>>indexShift),bases.get(bases.position()+i),0);
    }
    public void multiDraw(IntBuffer b,int instances,int instance,int count){
        for(int i=0,j=b.position();i<count;i++,j+=2)draw(b.get(j+1),instances,b.get(j),instance);
    }
    public void multiDraw(IntBuffer first,IntBuffer counts,int count){
        for(int i=0;i<count;i++)draw(counts.get(counts.position()+i),1,first.get(first.position()+i),0);
    }
    public void drawIndexedIndirect(GpuBufferSlice s,int count){ Mtl.indirect(index,indexShift,buf(s),s.offset(),count); }
    public void drawIndirect(GpuBufferSlice s,int count){ Mtl.indirect(0,0,buf(s),s.offset(),count); }
}
