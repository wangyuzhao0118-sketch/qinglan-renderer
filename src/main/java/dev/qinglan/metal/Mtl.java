package dev.qinglan.metal;

/** Opaque, retained Metal handles. Only resource and pipeline construction may run on workers. */
final class Mtl {
    static native String start();
    static native int initFX(String motion);
    static native boolean configureFX(int mode,long color,long depth,long output);
    static native void resolveFX(long color,long depth,long output,float[] motion,boolean reset);
    static native long fxCompleted(int mode);
    static native long gpuNanos();
    static native void collect(boolean active);
    static native long actorDraws();
    static native long sunUpdates();
    static native long maxBuffer();
    static native void stop();
    static native String stats();
    static native void surface(long layer);
    static native void resize(int w,int h,boolean sync);
    static native boolean acquire();
    static native void present(long source);
    static native void releaseDrawable();
    static native long buffer(long size);
    static native long address(long buffer);
    static native long texture(String name,int format,int w,int h,int layers,int mips,boolean cube,boolean render);
    static native long view(long texture,int base,int count);
    static native long texels(long buffer,long offset,long count,long rowBytes,int format);
    static native long sampler(boolean repeatU,boolean repeatV,boolean linearMin,boolean linearMag,int aniso,float lod);
    static native void release(long resource);
    static native long pipeline(String name,String vertex,String fragment,int[] flags,int[] attributes,int[] strides,int[] colors);
    static native void copyBuffer(long from,long start,long to,long offset,long size);
    static native void transfer(boolean read,long buffer,long offset,int stride,long tex,int mip,int layer,int x,int y,int w,int h);
    static native void copyTexture(long from,long to,int mip,int dx,int dy,int sx,int sy,int w,int h);
    static native void begin(long[] colors,float[] clears,long depth,double z);
    static native void end();
    static native void clear(long color,float r,float g,float b,float a,long depth,double z,int x,int y,int w,int h,int mip);
    static native void scissor(int x,int y,int w,int h);
    static native void use(long pipeline);
    static native void vertex(int slot,long buffer,long offset);
    static native void uniform(int slot,long buffer,long offset);
    static native void image(int slot,long texture,long sampler);
    static native void constants(long address,int size);
    static native void draw(long index,int shift,int count,int instances,int first,int base,int firstInstance);
    static native void indirect(long index,int shift,long commands,long offset,int count);
    static native void timestamp(long result,int index,boolean end);
    static native void submit();
    static native boolean waitFor(long serial,long nanos);
}
