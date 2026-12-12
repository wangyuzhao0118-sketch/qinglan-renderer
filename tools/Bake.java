import com.google.gson.*;
import com.mojang.serialization.JsonOps;
import com.mojang.renderpearl.api.device.*;
import com.mojang.renderpearl.api.pipeline.*;
import com.mojang.renderpearl.backend.api.*;
import com.mojang.renderpearl.backend.api.BackendRenderPipeline.CreateInfo;
import com.mojang.renderpearl.frontend.shaders.PipelineBuilder;
import net.minecraft.client.renderer.*;
import net.minecraft.client.renderer.oit.OitPipelineSet;
import net.minecraft.resources.Identifier;
import java.lang.reflect.*;
import java.nio.*;
import java.nio.file.*;
import java.io.*;
import java.util.*;
import java.util.zip.*;
import org.lwjgl.system.*;
import static org.lwjgl.util.spvc.Spvc.*;
import it.unimi.dsi.fastutil.objects.*;
import dev.qinglan.metal.Program;

public class Bake implements ShaderSource {
    final Map<Identifier,CachedIncludeSource> includes = new HashMap<>();
    static String read(String path) {
        try(var in = Bake.class.getResourceAsStream("/assets/minecraft/shaders/" + path)) {
            if (in == null) throw new IllegalArgumentException(path);
            return new String(in.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8);
        } catch (IOException e) { throw new UncheckedIOException(e); }
    }
    public String getShader(Identifier id, ShaderType t) {
        return read(id.getPath() + (t == ShaderType.VERTEX ? ".vsh" : ".fsh"));
    }
    public CachedIncludeSource getInclude(Identifier id) {
        return includes.computeIfAbsent(id, key -> CachedIncludeSource.create(key,read("include/" + key.getPath())));
    }
    public void close() { includes.values().forEach(CachedIncludeSource::close); }
    static void check(int status) {
        if (status != 0) throw new IllegalStateException("SPIRV-Cross " + status);
    }
    static String metal(SpvModule module) {
        try (var stack = MemoryStack.stackPush()) {
            var ptr = stack.callocPointer(1);
            check(spvc_context_create(ptr));
            long ctx = ptr.get(0);
            try {
                var code = module.spv().duplicate().order(ByteOrder.nativeOrder()).asIntBuffer();
                check(spvc_context_parse_spirv(ctx,code,code.remaining(),ptr));
                check(spvc_context_create_compiler(ctx,SPVC_BACKEND_MSL,ptr.get(0),SPVC_CAPTURE_MODE_TAKE_OWNERSHIP,ptr));
                long compiler = ptr.get(0);
                check(spvc_compiler_create_compiler_options(compiler,ptr));
                long opt = ptr.get(0);
                check(spvc_compiler_options_set_uint(opt, SPVC_COMPILER_OPTION_MSL_VERSION, 30100));
                check(spvc_compiler_options_set_bool(opt, SPVC_COMPILER_OPTION_MSL_ENABLE_DECORATION_BINDING,true));
                check(spvc_compiler_options_set_bool(opt, SPVC_COMPILER_OPTION_MSL_TEXTURE_BUFFER_NATIVE,true));
                check(spvc_compiler_options_set_bool(opt, SPVC_COMPILER_OPTION_FLIP_VERTEX_Y,true));
                check(spvc_compiler_install_compiler_options(compiler,opt));
                check(spvc_compiler_compile(compiler,ptr));
                return MemoryUtil.memUTF8(ptr.get(0));
            } catch (Exception ex) {
                throw new IllegalArgumentException(spvc_context_get_last_error_string(ctx), ex);
            } finally { spvc_context_destroy(ctx); }
        }
    }
    // In 26.3 the registry is keyed by location. ITEM_CUTOUT, ITEM_CUTOUT_GLINT
    // and ITEM_CUTOUT_GLINT_SPECIAL all register as "pipeline/item_cutout".
    // The GUI retains the original objects even after the registry overwrites
    // them. Include every constant, including the three passes inside OIT sets.
    static void includeVariants(List<RenderPipeline> pipelines) throws ReflectiveOperationException {
        Set<RenderPipeline> seen=Collections.newSetFromMap(new IdentityHashMap<>());
        seen.addAll(pipelines);
        for(Field field:RenderPipelines.class.getFields()) {
            if(!Modifier.isStatic(field.getModifiers()))continue;
            List<RenderPipeline> variants;
            if(field.getType()==RenderPipeline.class) {
                variants=List.of((RenderPipeline)field.get(null));
            } else if(field.getType()==OitPipelineSet.class) {
                var set=(OitPipelineSet)field.get(null);
                variants=List.of(set.depthBoundsPipeline(),set.transmittancePipeline(),set.accumulatePipeline());
            } else continue;
            for(var candidate:variants)if(seen.add(candidate)) {
                System.out.println("Including "+field.getName()+" at "+candidate.getLocation());
                pipelines.add(candidate);
            }
        }
    }
    static void checkItemVariants(Map<String,Program> result) {
        for(var p:List.of(RenderPipelines.ITEM_CUTOUT,RenderPipelines.ITEM_CUTOUT_GLINT,
                RenderPipelines.ITEM_CUTOUT_GLINT_SPECIAL,RenderPipelines.ITEM_TRANSLUCENT,
                RenderPipelines.ITEM_TRANSLUCENT_GLINT,RenderPipelines.ITEM_TRANSLUCENT_GLINT_SPECIAL)) {
            if(!result.containsKey(Program.key(p)))
                throw new IllegalStateException("Missing item variant: "+Program.key(p));
        }
    }

    public static void main(String[] args) throws Exception {
        var info = new DeviceInfo("Apple","Apple","macOS",true,"Metal",1,null,
            new DeviceFeatures(true,false,false,false,false,false,true,true),Set.of(),new HintsAndWorkarounds(false,false,false,true),DeviceType.INTEGRATED);
        var backend = (GpuDeviceBackend)Proxy.newProxyInstance(Bake.class.getClassLoader(),
            new Class[]{GpuDeviceBackend.class},(obj,m,a) -> info);
        var active = com.mojang.blaze3d.systems.RenderSystem.class.getDeclaredField("DEVICE");
        active.setAccessible(true);
        active.set(null,Proxy.newProxyInstance(Bake.class.getClassLoader(),new Class[]{GpuDevice.class},(o,m,a)->info));
        Method prepare = PipelineBuilder.class.getDeclaredMethod("generateBackendCreateInfo",RenderPipeline.class,
            ShaderSource.class,ReferenceArrayList.class,Object2IntOpenHashMap.class);
        prepare.setAccessible(true);
        var result = new TreeMap<String,Program>();
        var pipelines = new ArrayList<>(RenderPipelines.requiredPipelines());
        pipelines.addAll(RenderPipelines.optionalPipelines());
        includeVariants(pipelines);
        try(var jar = new ZipFile(args[0])) {
            for (var file : jar.stream().filter(e-> e.getName().matches("assets/minecraft/post_effect/.*[.]json")).toList()) {
                var json = JsonParser.parseReader(new InputStreamReader(jar.getInputStream(file)));
                for(var pass: PostChainConfig.CODEC.parse(JsonOps.INSTANCE,json).getOrThrow().passes()) {
                    var layout = BindGroupLayout.builder();
                    for(var input:pass.inputs())layout.withUniform(input.samplerName()+"Sampler",UniformType.COMBINED_IMAGE_SAMPLER);
                    layout.withUniform("SamplerInfo",UniformType.UNIFORM_BUFFER);
                    for(String key:pass.uniforms().keySet())layout.withUniform(key,UniformType.UNIFORM_BUFFER);
                    pipelines.add(RenderPipeline.builder(RenderPipelines.POST_PROCESSING_SNIPPET)
                        .withLocation("qinglan/bake_"+pipelines.size()).withVertexShader(pass.vertexShaderId())
                        .withFragmentShader(pass.fragmentShaderId()).withBindGroupLayout(layout.build())
                        .withColorTargetState(ColorTargetState.DEFAULT).build());
                }
            }
        }
        try(var builder = new PipelineBuilder(backend); var source = new Bake()) {
            for(var p:pipelines) {
                var modules = new ReferenceArrayList<CreateInfo.Shader>();
                var bindings = new Object2IntOpenHashMap<String>();
                try {
                    var ci = (CreateInfo)prepare.invoke(builder,p,source,modules,bindings);
                    var shaders = new EnumMap<ShaderType,String>(ShaderType.class);
                    for (var s:ci.shaders()) shaders.put(s.module().type(),metal(s.module()));
                    var attrs = ci.attribBindings().stream().flatMapToInt(a->java.util.stream.IntStream.of(
                        a.bufferSlot(),a.location(),a.offset(),a.format().ordinal())).toArray();
                    Program next = new Program(shaders.get(ShaderType.VERTEX),shaders.get(ShaderType.FRAGMENT),attrs,new TreeMap<>(bindings));
                    var prev = result.put(Program.key(p), next);
                    if (prev!=null && (!prev.bindings().equals(next.bindings()) || !Arrays.equals(prev.attributes(),attrs)))
                        throw new IllegalStateException("Ambiguous shader key " + Program.key(p));
                } catch(Throwable t) {
                    System.err.println(p.getLocation()+" "+Program.key(p));
                    throw t;
                } finally { modules.forEach(s -> s.module().close()); }
            }
        }
        checkItemVariants(result);
        Files.writeString(Path.of(args[1]), new GsonBuilder().disableHtmlEscaping().create().toJson(result));
        System.out.println("Baked " + result.size() + " Metal programs for " + pipelines.size() + " pipelines");
    }
}
