package dev.qinglan.metal;

import com.mojang.renderpearl.api.buffers.*;
import java.nio.ByteBuffer;
import java.util.*;

/** A page is never reused until the GPU has finished the submission that used it. */
final class Arena implements TransientMemory {
    private static final int PAGE = 2<<20;
    private final ArrayList<Buffer> pages = new ArrayList<>();
    private int page = -1;
    private long cursor,serial;
    private final ArrayDeque<Batch> batches = new ArrayDeque<>();
    private record Batch(long serial,List<Buffer> buffers) {}

    void retire(long submitted){
        batches.add(new Batch(submitted,new ArrayList<>(pages)));
        pages.clear(); page=-1; cursor=0; serial=submitted;
        if(batches.size()>3){
            var batch=batches.remove();
            Mtl.waitFor(batch.serial,-1);
            for(var b:batch.buffers) {
                if(b.size()==PAGE && pages.size()<8) pages.add(b);
                else b.close();
            }
        }
    }
    void close(){
        Mtl.waitFor(serial,-1);
        pages.forEach(Buffer::close);
        batches.forEach(batch->batch.buffers.forEach(Buffer::close));
        batches.clear(); pages.clear();
    }
    private GpuBufferSlice reserve(long size,long align) {
        if(size<0 || size>Integer.MAX_VALUE) throw new IllegalArgumentException("Invalid transient length "+size);
        align=Math.max(1,align);
        long start=(cursor+align-1)/align*align;
        if(page<0 || start+size>pages.get(page).size()){
            page++; start=0;
            if(page>=pages.size() || pages.get(page).size()<size)
                pages.add(page,new Buffer(0x3ff,Math.max(PAGE,size)));
        }
        cursor=start+size;
        return pages.get(page).slice(start,size);
    }
    private GpuBufferSlice alloc(long size,long align,int flags){
        if((flags & (GpuBuffer.USAGE_UNIFORM|GpuBuffer.USAGE_UNIFORM_TEXEL_BUFFER))!=0) align=lcm(align,256);
        else align=lcm(align,4);
        return reserve(size,align);
    }
    private static long lcm(long a,long b) {
        if(a<=1)return b;
        long x=a,y=b;
        while(y!=0){ long z=x%y; x=y; y=z; }
        return a/x*b;
    }
    public ByteBuffer allocateCpu(long n,long a,long min,long element){ return reserve(n,a).map(false,true).data(); }
    public GpuBufferSlice.MappedView allocateStaging(long n,long a,int flags,long min,long elem){ return alloc(n,a,flags).map(false,true); }
    public GpuBufferSlice allocateGpu(long n,long a,int flags,long min,long elem){ return alloc(n,a,flags); }
    public GpuBufferSlice.MappedView allocateGpuMapped(long n,long a,int flags,long min,long elem){ return alloc(n,a,flags).map(false,true); }
    public GpuBufferSlice uploadStaging(List<ByteBuffer> list,long a,int flags,long min,long elem){return uploadGpu(list,a,flags,min,elem);}
    public GpuBufferSlice uploadGpu(List<ByteBuffer> list,long a,int flags,long min,long elem){
        long n=0;
        for(var b:list)n+=b.remaining();
        var slice=alloc(n,a,flags);
        var bytes=((Buffer)slice.buffer()).bytes(slice.offset(),slice.length());
        for(var b:list)bytes.put(b.duplicate());
        return slice;
    }
    public List<GpuBufferSlice> multiUploadStaging(List<ByteBuffer> list,long a,int flags){ return multiUploadGpu(list,a,flags); }
    public List<GpuBufferSlice> multiUploadGpu(List<ByteBuffer> list,long a,int flags){
        var result=new ArrayList<GpuBufferSlice>(list.size());
        for(var data:list)result.add(uploadGpu(data,a,flags));
        return result;
    }
}
