package dev.qinglan.metal;

import com.google.gson.Gson;
import com.google.gson.reflect.TypeToken;
import com.mojang.renderpearl.api.*;
import com.mojang.renderpearl.api.device.*;
import com.mojang.renderpearl.api.commands.*;
import com.mojang.renderpearl.api.buffers.*;
import com.mojang.renderpearl.api.textures.*;
import com.mojang.renderpearl.api.pipeline.*;
import com.mojang.renderpearl.backend.api.*;
import com.mojang.renderpearl.frontend.*;
import it.unimi.dsi.fastutil.objects.*;
import static org.lwjgl.sdl.SDLVideo.*;
import static org.lwjgl.sdl.SDLMetal.*;

import java.io.*;
import java.nio.ByteBuffer;
import java.util.*;
import java.util.function.*;
import java.util.concurrent.*;

public final class MetalBackend implements GpuBackend {
    public String getName() { return "Metal"; }
    public void loadLibrary() {
        if (!System.getProperty("os.name").startsWith("Mac") || !"aarch64".equals(System.getProperty("os.arch")))
            throw new IllegalStateException("Qinglan Renderer requires macOS and an Apple Silicon JDK");
        try { NativeMetal.load(); }
        catch(IOException e) { throw new UncheckedIOException(e); }
    }
    public void unloadLibrary() {}
    public long createWindow(String name, int width, int height, long flags) {
        return SDL_CreateWindow(name, width, height, flags | SDL_WINDOW_METAL);
    }
    public GpuDevice createDevice(GpuDebugOptions debug) { return new Device(new Resources()); }

    // Use RenderPearl validation and command recording, but do not construct its GLSL compiler.
    private static final class Device implements GpuDevice {
        final Resources impl;
        final FrontendCommandEncoder encoder;
        final Map<String,Program> programs;
        Device(Resources impl) {
            this.impl = impl;
            WorldPass.initialize();
            encoder = new FrontendCommandEncoder(null,impl,impl.commands);
            try (var reader = new InputStreamReader(getClass().getResourceAsStream("/metal/vanilla.json"))) {
                programs = new Gson().fromJson(reader, new TypeToken<Map<String,Program>>() {});
            } catch(IOException e) { throw new UncheckedIOException(e); }
            QinglanMetal.LOG.info("{} on {}, {} prebuilt MSL programs",getDeviceInfo().backendName(),getDeviceInfo().name(),programs.size());
        }
        public DeviceInfo getDeviceInfo() { return impl.info; }
        public GpuSurface createSurface(long window, BooleanSupplier minimized) {
            return new FrontendGpuSurface(impl.createSurface(window,minimized));
        }
        public CommandEncoder createCommandEncoder() { return encoder; }
        public GpuSampler createSampler(AddressMode u,AddressMode v,FilterMode min,FilterMode mag,int samples, OptionalDouble lod) {
            return impl.createSampler(u,v,min,mag,samples,lod);
        }
        public GpuTexture createTexture(Supplier<String> label,int flags,GpuFormat format,int w,int h,int layers,int mips) {
            return createTexture(label==null?null:label.get(),flags,format,w,h,layers,mips);
        }
        public GpuTexture createTexture(String label,int flags,GpuFormat format,int w,int h,int layers,int mips) {
            return impl.createTexture(label,flags,format,w,h,layers,mips);
        }
        public GpuTextureView createTextureView(GpuTexture t) { return createTextureView(t,0,t.getMipLevels()); }
        public GpuTextureView createTextureView(GpuTexture t,int base,int count) { return impl.createTextureView(t,base,count); }
        public GpuBuffer createBuffer(Supplier<String> label,int flags,long size) { return impl.createBuffer(label,flags,size); }
        public GpuBuffer createBuffer(Supplier<String> label,int flags,ByteBuffer data) { return impl.createBuffer(label,flags,data); }
        public List<String> getLastDebugMessages() { return impl.getLastDebugMessages(); }
        public boolean isDebuggingEnabled() { return false; }
        public GpuQueryPool createTimestampQueryPool(int n) { return impl.createTimestampQueryPool(n); }
        public void close() { impl.close(); }
        public CompletableFuture<CompiledRenderPipeline.Pending> compilePipeline(RenderPipeline p, ShaderSource ignored, Executor executor) {
            var program = programs.get(Program.key(p));
            if (program == null) throw new IllegalArgumentException("No baked MSL for " + p.getLocation() + " " + Program.key(p));
            var bindings = new Object2IntOpenHashMap<String>(program.bindings());
            bindings.defaultReturnValue(-1);
            var uniforms = BindGroupLayout.flattenUniforms(p.getBindGroupLayouts());
            return CompletableFuture.supplyAsync(() -> {
                var backend = new Pipeline(p,program,uniforms);
                return () -> new FrontendRenderPipeline(p.getLocation().toString(),backend,p.getVertexFormatBindings(),
                    Object2IntMaps.unmodifiable(bindings),uniforms,p.getColorTargetStates(),p.wantsDepthTexture(),p.pushConstantSize());
            },executor);
        }
    }

    private static final class Resources implements GpuDeviceBackend {
        final DeviceInfo info = new DeviceInfo(Mtl.start(),"Apple","MSL 3.1",true,"Metal",1,
            new DeviceLimits(16,256,16384,Mtl.maxBuffer(),1,8,1),
            new DeviceFeatures(true,false,false,false,false,false,true,true),
            Set.of(),new HintsAndWorkarounds(false,false,false,true),DeviceType.INTEGRATED);
        final Commands commands = new Commands();
        public DeviceInfo getDeviceInfo(){ return info; }
        public GpuSurfaceBackend createSurface(long window, BooleanSupplier minimized){ return new Surface(window); }
        public CommandEncoderBackend createCommandEncoder(){ return commands; }
        public GpuSampler createSampler(AddressMode u, AddressMode v, FilterMode min,FilterMode mag,int samples,OptionalDouble lod) {
            return new Sampler(u,v,min,mag,samples,lod);
        }
        public GpuTexture createTexture(String label,int flags,GpuFormat f,int w,int h,int layers,int mips) {
            return new Texture(label,flags,f,w,h,layers,mips);
        }
        public GpuTextureView createTextureView(GpuTexture t,int base,int count){ return new View((Texture)t,base,count); }
        public GpuBuffer createBuffer(Supplier<String> label,int usage,long size) { return new Buffer(usage,size); }
        public GpuBuffer createBuffer(Supplier<String> label,int usage,ByteBuffer data) {
            var b = new Buffer(usage,data.remaining());
            b.bytes(0,data.remaining()).put(data.duplicate());
            return b;
        }
        public List<String> getLastDebugMessages() { return List.of(); }
        public boolean isDebuggingEnabled() { return false; }
        public BackendRenderPipeline.Pending compilePipeline(BackendRenderPipeline.CreateInfo info) {
            throw new UnsupportedOperationException("Only prebuilt Metal programs are supported");
        }
        public GpuQueryPool createTimestampQueryPool(int n) { return new Commands.Queries(n); }
        public long getTimestampCalibrationOffset(){ return 0; }
        public void close(){
            commands.finish();
            MetalRenderer.release();
            QinglanMetal.LOG.info("Metal renderer shutdown, {}", Mtl.stats());
            Mtl.stop();
        }
    }

    private static final class Surface implements GpuSurfaceBackend {
        private long view;
        Surface(long window) {
            view = SDL_Metal_CreateView(window);
            if(view==0) throw new IllegalStateException("SDL failed to attach Metal view");
            Mtl.surface(SDL_Metal_GetLayer(view));
        }
        public void configure(GpuSurface.Configuration config){
            Mtl.resize(config.width(),config.height(),config.presentMode()==GpuSurface.PresentMode.FIFO);
        }
        public boolean isSuboptimal(){ return false; }
        public void acquireNextTexture() throws SurfaceException {
            if(!Mtl.acquire()) throw new SurfaceException("No Metal drawable available");
        }
        public void blitFromTexture(CommandEncoderBackend encoder,GpuTextureView source){ Mtl.present(((View)source).handle); }
        public void present() { Mtl.releaseDrawable(); }
        public Collection<GpuSurface.PresentMode> supportedPresentModes() { return List.of(GpuSurface.PresentMode.FIFO,GpuSurface.PresentMode.IMMEDIATE); }
        public void close(){
            if(view!=0){ Mtl.surface(0); SDL_Metal_DestroyView(view); view=0; }
        }
    }
    public static String statistics() { return Mtl.stats(); }
}
