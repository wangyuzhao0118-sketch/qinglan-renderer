package dev.qinglan.metal;

import com.mojang.renderpearl.api.*;
import com.mojang.renderpearl.api.buffers.*;
import com.mojang.renderpearl.api.textures.*;
import com.mojang.renderpearl.api.pipeline.*;
import com.mojang.renderpearl.backend.api.BackendRenderPipeline;
import com.mojang.renderpearl.backend.common.*;
import java.nio.ByteBuffer;
import java.util.*;
import org.lwjgl.system.MemoryUtil;

final class Buffer extends BaseGpuBuffer {
    long handle;
    private final long address;
    private long texels, texelStart, texelCount;
    private GpuFormat texelFormat;
    Buffer(int flags,long size) {
        super(flags,size);
        if(size<0 || size>Mtl.maxBuffer()) throw new IllegalArgumentException("Invalid buffer size "+size);
        handle=Mtl.buffer(Math.max(256,size));
        address=Mtl.address(handle);
    }
    ByteBuffer bytes(long offset,long len) {
        Objects.checkFromIndexSize(offset,len,size());
        if(isClosed()) throw new IllegalStateException("Closed Metal buffer");
        return MemoryUtil.memByteBuffer(address+offset,Math.toIntExact(len));
    }
    long texels(GpuBufferSlice s,GpuFormat format) {
        if(texels==0 || texelStart!=s.offset() || texelCount!=s.length() || texelFormat!=format) {
            if(texels!=0) Mtl.release(texels);
            texels=0;
            texels=Mtl.texels(handle,s.offset(),s.length()/format.blockSize(),s.length(),format.ordinal());
            texelFormat=format; texelStart=s.offset(); texelCount=s.length();
        }
        return texels;
    }
    public GpuBufferSlice.MappedView map(long offset,long len,boolean read,boolean write) {
        return new GpuBufferSlice.MappedView(slice(offset,len),bytes(offset,len),()->{});
    }
    public boolean isClosed(){ return handle==0; }
    public void close(){
        if(texels!=0){ Mtl.release(texels); texels=0; }
        if(handle!=0){ Mtl.release(handle); handle=0; }
    }
}

final class Texture extends BaseGpuTexture {
    long handle;
    Texture(String label,int flags,GpuFormat f,int w,int h,int layers,int mips) {
        super(flags,label==null?"Metal texture":label,f,w,h,layers,mips);
        handle=Mtl.texture(getLabel(),f.ordinal(),w,h,layers,mips,(flags&USAGE_CUBEMAP_COMPATIBLE)!=0,(flags&USAGE_RENDER_ATTACHMENT)!=0);
    }
    public boolean isClosed(){ return handle==0; }
    public void close(){ if(handle!=0){ Mtl.release(handle); handle=0; } }
}

final class View extends BaseGpuTextureView {
    long handle;
    View(Texture texture,int base,int count) {
        super(texture,base,count);
        Objects.checkFromIndexSize(base,count,texture.getMipLevels());
        handle=Mtl.view(texture.handle,base,count);
    }
    public boolean isClosed(){ return handle==0; }
    public void close(){ if(handle!=0){ Mtl.release(handle); handle=0; } }
}

final class Sampler implements GpuSampler {
    private final AddressMode u,v;
    private final FilterMode min,mag;
    private final int samples;
    private final OptionalDouble lod;
    long handle;
    Sampler(AddressMode u,AddressMode v,FilterMode min,FilterMode mag,int samples,OptionalDouble lod) {
        this.u=u; this.v=v; this.min=min; this.mag=mag; this.samples=samples; this.lod=lod;
        handle=Mtl.sampler(u==AddressMode.REPEAT,v==AddressMode.REPEAT,min==FilterMode.LINEAR,mag==FilterMode.LINEAR,
                           samples,(float)lod.orElse(1000));
    }
    public AddressMode getAddressModeU(){ return u; }
    public AddressMode getAddressModeV(){ return v; }
    public FilterMode getMinFilter(){ return min; }
    public FilterMode getMagFilter(){ return mag; }
    public int getMaxAnisotropy(){ return samples; }
    public OptionalDouble getMaxLod(){ return lod; }
    public boolean isClosed(){ return handle==0; }
    public void close(){ if(handle!=0){ Mtl.release(handle); handle=0; } }
}

final class Pipeline implements BackendRenderPipeline {
    long handle;
    final GpuFormat[] texels = new GpuFormat[16];

    Pipeline(RenderPipeline p,Program program,List<BindGroupLayout.UniformDescription> uniforms) {
        for(var u:uniforms) {
            var slot=program.bindings().get(u.name());
            if(slot!=null) texels[slot]=u.gpuFormat();
        }
        var d=p.getDepthStencilState();
        var features=p.getShaderDefines().flags();
        var slots=program.bindings();
        boolean caster="minecraft:core/entity".equals(String.valueOf(p.getShaders().get(ShaderType.VERTEX)))
            && !features.contains("EMISSIVE") && !features.contains("OIT") && !features.contains("GLINT")
            && slots.getOrDefault("Projection",-1)==0 && slots.getOrDefault("DynamicTransforms",-1)==1;
        int[] flags={p.getPrimitiveTopology().ordinal(),p.isCull()?1:0,p.getPolygonMode().ordinal(),
            d==null?0:d.depthTest().ordinal(),d!=null && d.writeDepth()?1:0,
            d==null?0:Float.floatToRawIntBits(d.depthBiasScaleFactor()),
            d==null?0:Float.floatToRawIntBits(d.depthBiasConstant()),
            caster?slots.getOrDefault("Sampler0",-1):-1};
        int[] strides = new int[32];
        for(int i=0;i<p.getVertexFormatBindings().size();i++){
            var f=p.getVertexFormatBinding(i);
            if(f!=null){ strides[2*i]=f.getVertexSize(); strides[2*i+1]=f.getStepRate(); }
        }
        int[] colors = new int[p.getColorTargetStates().size()*8];
        int index=0;
        for(var target:p.getColorTargetStates()) {
            if(target!=null) {
                colors[index]=(target.writeRed()?8:0)|(target.writeGreen()?4:0)|(target.writeBlue()?2:0)|(target.writeAlpha()?1:0);
                if(target.blendFunction().isPresent()){
                    var b=target.blendFunction().get();
                    colors[index+1]=1;
                    equation(colors,index+2,b.color());
                    equation(colors,index+5,b.alpha());
                }
            }
            index+=8;
        }
        handle=Mtl.pipeline(p.getLocation().toString(),program.vertex(),program.fragment(),flags,program.attributes(),strides,colors);
    }
    private static void equation(int[] v,int i,BlendEquation e) {
        v[i]=e.sourceFactor().ordinal(); v[i+1]=e.destFactor().ordinal(); v[i+2]=e.op().ordinal();
    }
    public boolean isClosed(){ return handle==0; }
    public void close(){ if(handle!=0){ Mtl.release(handle); handle=0; } }
}
