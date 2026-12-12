package dev.qinglan.check.mixin;

import dev.qinglan.check.Probe;
import dev.qinglan.check.InventoryProbe;
import dev.qinglan.metal.MetalRenderer;
import dev.qinglan.metal.WorldPass;
import dev.qinglan.metal.QinglanMetal;
import net.minecraft.client.KeyMapping;
import net.minecraft.client.gui.screens.options.VideoSettingsScreen;
import java.util.concurrent.CompletableFuture;
import net.minecraft.client.Minecraft;
import net.minecraft.client.Screenshot;
import net.minecraft.client.renderer.GameRenderer;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Unique;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

import java.nio.file.Files;
import java.util.concurrent.atomic.AtomicInteger;

@Mixin(GameRenderer.class)
abstract class ProbeMixin {
    @Unique private int probe$stage=-10, probe$frames;
    @Unique private long probe$actors,probe$sun;
    @Unique private final long[] probe$gpus = new long[80];
    @Unique private long probe$baseline;
    @Unique private CompletableFuture<Void> probe$reload;
    @Unique private int probe$width;
    @Unique private String probe$dimension = "minecraft:overworld";
    @Unique private final AtomicInteger probe$captures = new AtomicInteger();

    @Inject(method = "render", at = @At("TAIL"))
    private void probe$frame(CallbackInfo ci) throws Exception {
        Minecraft mc = Minecraft.getInstance();
        GameRenderer r = (GameRenderer)(Object)this;
        if (!r.gameRenderState().shouldRenderLevel || !Probe.positioned || mc.gui.overlay()!=null || mc.level==null) return;
        if (!InventoryProbe.done) { InventoryProbe.rendered(mc,r); return; }
        if (!mc.level.dimension().identifier().toString().equals(probe$dimension)) { probe$frames = 0; return; }
        if (++probe$frames == 15) probe$baseline = MetalRenderer.submittedFrames();
        if(probe$frames>=65 && probe$frames<145)probe$gpus[probe$frames-65]=WorldPass.gpuNanos();
        if(probe$frames < (probe$stage<=-9 || probe$stage==-7 || probe$stage==0 ? 242 : probe$stage<0 ? 146:104))return;
        if(probe$stage>=-6 && probe$stage<=-4) {
            java.util.Arrays.sort(probe$gpus);
            int mode=probe$stage+6;
            System.out.println("FX_TEST mode="+WorldPass.mode()+" "+WorldPass.inputWidth()+"x"+WorldPass.inputHeight()+
                 " -> "+r.mainRenderTarget().width+"x"+r.mainRenderTarget().height+" medianGPU="+probe$gpus[40]/1.e6+
                 "ms p95="+probe$gpus[75]/1.e6+"ms completed="+WorldPass.completed(mode));
            if(mode!=WorldPass.mode() || (mode!=0 && (WorldPass.completed(mode)<75 || WorldPass.inputWidth()>=r.mainRenderTarget().width)))
                throw new AssertionError("MetalFX did not render requested mode "+mode);
        }
        long done = MetalRenderer.completedFrames(), submitted = MetalRenderer.submittedFrames();
        boolean off = probe$stage == -8 || probe$stage == 1 || probe$stage == 3 || probe$stage == 7;
        if (off ? QinglanMetal.active() || submitted != probe$baseline :
                !QinglanMetal.active() || done <= probe$baseline || submitted - done > 6)
            throw new AssertionError("Metal GPU frame check failed at stage " + probe$stage + " frames " + done + "/" + submitted);
        if (probe$stage == 4 && QinglanMetal.natural()) throw new AssertionError("Fast preset not selected");
        var sky = r.gameRenderState().levelRenderState.skyRenderState;
        switch (probe$stage) {
            case -10 -> {
                Probe.command("tp MetalTest 16.5 184 0.5 0 18");
                Probe.command("fill -35 142 80 67 142 172 minecraft:smooth_sandstone");
                for(int z:new int[]{96,128,160}) {
                    for(int x=-15;x<60;x+=31) {
                        Probe.command("fill "+x+" 143 "+z+" "+(x+3)+" 154 "+(z+3)+" minecraft:stone");
                    }
                }
            }
            case -9 -> {probe$capture(mc,r,"distance-on.png");probe$key(mc,"toggle");}
            case -8 -> {
                probe$capture(mc,r,"distance-off.png");probe$key(mc,"toggle");
                for(int z:new int[]{96,128,160})
                    Probe.command("fill -15 143 "+z+" 50 154 "+(z+3)+" air");
                Probe.command("fill -35 142 80 67 142 172 air");
                Probe.command("tp MetalTest 15 113 12 35 15");
            }
            case -7 -> { }
            case -6 -> { probe$capture(mc,r,"fx-0-native.png"); probe$key(mc,"metalfx"); }
            case -5 -> { probe$capture(mc,r,"fx-1-spatial.png"); probe$key(mc,"metalfx"); }
            case -4 -> {
                probe$capture(mc,r,"fx-2-temporal.png"); probe$key(mc,"metalfx");
                Probe.command("fill 4 145 6 28 145 30 minecraft:smooth_sandstone");
                Probe.command("fill 4 146 6 28 151 30 air");
                Probe.command("tp MetalTest 16.5 149 11.5 0 26");
                Probe.command("time set 2600");
                Probe.command("execute unless entity @e[tag=qinglan_cow] run summon cow 15.5 146 19.5 {NoAI:1b,Silent:1b,Tags:[\"qinglan_cow\"]}");
                Probe.command("tp @e[tag=qinglan_cow] 15.5 146 19.5 -45 0");
                probe$actors=WorldPass.actorDraws();
            }
            case -3 -> {
                probe$capture(mc,r,"actor-1.png");
                System.out.println("ACTOR_TEST draws="+(WorldPass.actorDraws()-probe$actors));
                probe$sun=WorldPass.sunUpdates();
                Probe.command("tp @e[tag=qinglan_cow] 18.5 146 19.5 40 0");
                Probe.command("fill 14 146 20 14 149 20 minecraft:stone");
            }
            case -2 -> {
                probe$capture(mc,r,"actor-2.png");
                System.out.println("BLOCK_TEST updates="+(WorldPass.sunUpdates()-probe$sun));
                Probe.command("time set 9200");
                Probe.command("gamerule minecraft:advance_time true");
                probe$sun=WorldPass.sunUpdates();
            }
            case -1 -> {
                probe$capture(mc,r,"actor-3.png");
                System.out.println("SUN_TEST updates="+(WorldPass.sunUpdates()-probe$sun));
                Probe.command("gamerule minecraft:advance_time false");
                Probe.command("time set 2200");
                Probe.command("tp MetalTest 15 113 12 35 15");
                Probe.command("fill 4 145 6 28 151 30 air");
            }
            case 0 -> {
                if (!MetalRenderer.hasVolume()) throw new AssertionError("No world sun volume");
                probe$width = r.mainRenderTarget().width;
                probe$capture(mc,r,"01-day.png");
                probe$key(mc,"toggle");
            }
            case 1 -> {
                probe$capture(mc,r,"02-day-off.png");
                probe$key(mc,"toggle");
                Probe.command("tp MetalTest 15 92 12 170 10");
            }
            case 2 -> { probe$capture(mc,r,"03-forest.png"); probe$key(mc,"toggle"); }
            case 3 -> { probe$capture(mc,r,"04-forest-off.png"); probe$key(mc,"quality"); }
            case 4 -> {
                probe$capture(mc,r,"05-fast.png");
                probe$key(mc,"metalfx");
                probe$key(mc,"quality");
                Probe.command("time set 12200");
                Probe.command("tp MetalTest -24 95 12 90 7");
                mc.execute(() -> mc.getWindow().setWindowed(854,534));
            }
            case 5 -> {
                if (!QinglanMetal.natural() || !MetalRenderer.hasVolume() || r.mainRenderTarget().width == probe$width)
                    throw new AssertionError("Natural preset or resize failed");
                probe$capture(mc,r,"06-sunset.png");
                Probe.command("tp MetalTest -70 65 23 102 5");
                Probe.command("time set 11950");
            }
            case 6 -> { probe$capture(mc,r,"07-water.png"); probe$key(mc,"toggle"); }
            case 7 -> {
                probe$capture(mc,r,"08-water-off.png");
                probe$key(mc,"metalfx");
                probe$key(mc,"toggle");
                Probe.command("tp MetalTest 15 107 12 90 4");
                Probe.command("time set 18000");
                Probe.command("weather thunder");
            }
            case 8 -> {
                probe$capture(mc,r,"09-storm.png");
                probe$dimension = "minecraft:the_nether";
                Probe.command("execute in minecraft:the_nether run tp MetalTest 15 92 12 170 10");
            }
            case 9 -> {
                probe$capture(mc,r,"10-nether.png");
                probe$dimension = "minecraft:the_end";
                Probe.command("execute in minecraft:the_end run tp MetalTest 15 92 12 170 10");
            }
            case 10 -> {
                probe$capture(mc,r,"11-end.png");
                probe$dimension = "minecraft:overworld";
                Probe.command("execute in minecraft:overworld run tp MetalTest 15 116 12 35 15");
                Probe.command("time set 3000");
                Probe.command("weather clear");
                mc.execute(() -> { if (mc.gui.hud.isHidden()) mc.gui.hud.toggle(); });
            }
            case 11 -> {
                Probe.command("setblock 15 115 12 minecraft:stone");
                Probe.command("gamemode creative MetalTest");
                Probe.command("item replace entity MetalTest weapon.mainhand with minecraft:lantern");
            }
            case 12 -> {
                if (!MetalRenderer.hasVolume()) throw new AssertionError("Sun volume not restored");
                if (mc.gui.hud.isHidden()) throw new AssertionError("HUD hidden");
                probe$capture(mc,r,"12-hud.png");
            }
            case 13 -> {
                if (probe$captures.get() < 20) return;
                mc.execute(() -> mc.gui.setScreen(new VideoSettingsScreen(null,mc,mc.options)));
            }
            case 14 -> {
                probe$capture(mc,r,"13-options.png");
                mc.execute(() -> mc.gui.setScreen(null));
            }
            case 15 -> {
                if (probe$captures.get()<21)return;
                mc.execute(() -> probe$reload=mc.reloadResourcePacks());
            }
            case 16 -> {
                if(probe$reload==null || !probe$reload.isDone())return;
                probe$reload.join();
                probe$capture(mc,r,"14-reload.png");
            }
            case 17 -> {
                if (probe$captures.get() < 22) return;
                Probe.pan=true;
                probe$actors=WorldPass.completed(2);
            }
            case 18 -> {
                if (WorldPass.mode()!=2 || WorldPass.completed(2)-probe$actors<90)
                    throw new AssertionError("Temporal pass inactive during camera pan");
                probe$capture(mc,r,"15-pan.png");
                System.out.println("PAN_TEST frames="+(WorldPass.completed(2)-probe$actors)+" ticks="+Probe.panTicks);
                Probe.pan=false;
            }
            case 19 -> {
                if (probe$captures.get() < 23) return;
                String stats=dev.qinglan.metal.MetalBackend.statistics();
                if(!com.mojang.blaze3d.systems.RenderSystem.getDevice().getDeviceInfo().backendName().equals("Metal") || !stats.contains("translationLibraries=[]")) throw new AssertionError(stats);
                Files.writeString(mc.gameDirectory.toPath().resolve("pass.txt"),
                    "PASS Fabric/RenderPearl, native Metal, creative inventory, natural/fast, off/on, resize, weather, dimensions, HUD, settings, resource reload, near and distant shadows and MetalFX.\n"
                    + stats + "\nGPU completed " + done + " of " + submitted + " frames at sample, 24 captures.\n");
                mc.execute(mc::stop);
            }
            default -> {return;}
        }
        System.out.println("METAL_PROBE " + probe$stage + " GPU=" + done + "/" + submitted + " sky=" + sky.skybox
            + " angle=" + sky.sunAngle + " rainBrightness=" + sky.rainBrightness + " volume=" + MetalRenderer.hasVolume());
        probe$stage++;
        probe$frames=0;
    }
    @Unique private void probe$capture(Minecraft mc, GameRenderer r, String file) {
        Screenshot.grab(mc.gameDirectory,file,r.mainRenderTarget(),1, message->probe$captures.incrementAndGet());
    }
    @Unique private static void probe$key(Minecraft mc, String name) {
        mc.execute(() -> KeyMapping.click(KeyMapping.get("key.qinglan_metal." + name).getDefaultKey()));
    }
}
