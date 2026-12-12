package dev.qinglan.metal;

import com.mojang.renderpearl.api.GpuFormat;
import net.minecraft.client.renderer.GameRenderer;
import net.minecraft.world.level.dimension.DimensionType;
import net.minecraft.world.level.material.FogType;
import org.joml.Matrix4f;

import static dev.qinglan.metal.QinglanMetal.LOG;

public final class MetalRenderer {
    private static final Matrix4f inverse = new Matrix4f();
    private static final float[] frame = new float[56]; // see Frame in Qinglan.metal
    private static SunVolume.Snapshot lastVolume;
    private static long context, submitted;

    public static long submittedFrames() { return submitted; }
    public static long completedFrames() { return context == 0 ? 0 : NativeMetal.completed(context); }
    public static boolean hasVolume() { return lastVolume != null; }

    public static void render(GameRenderer renderer, Matrix4f projection) {
        if (!QinglanMetal.active()) return;
        var state = renderer.gameRenderState().levelRenderState;
        var camera = state.cameraRenderState;
        if (!camera.initialized || camera.isPanoramicMode || camera.fogData == null) return;
        var target = renderer.mainRenderTarget();
        try {
            if (!(target.getColorTexture() instanceof Texture c)
                    || !(target.getDepthTexture() instanceof Texture d)
                    || c.getFormat() != GpuFormat.RGBA8_UNORM || d.getFormat() != GpuFormat.D32_FLOAT)
                throw new IllegalStateException("Expected a Metal RGBA8/D32 world target");
            if (c.isClosed() || d.isClosed() || target.width < 1 || target.height < 1) return;
            if (context==0) context=NativeMetal.open(c.handle, NativeMetal.source);

            boolean natural = QinglanMetal.natural();
            var sky = state.skyRenderState;
            boolean air = camera.fogType == FogType.NONE || camera.fogType == FogType.ATMOSPHERIC;
            boolean outside = air && sky.skybox == DimensionType.Skybox.OVERWORLD;
            var volume = natural && outside ? QinglanMetal.volume.snapshot : null;
            inverse.set(projection).mul(camera.viewRotationMatrix).get(frame, 36);
            inverse.invert();
            if (!inverse.isFinite()) return;
            inverse.get(frame);
            if (volume != null) {
                frame[16] = (float)(camera.pos.x - volume.cx());
                frame[17] = (float)(camera.pos.y - volume.cy());
                frame[18] = (float)(camera.pos.z - volume.cz());
                frame[20] = volume.cx() & 511;
                frame[21] = volume.cy();
                frame[22] = volume.cz() & 511;
                if (Math.max(Math.abs(frame[16]), Math.max(Math.abs(frame[17]), Math.abs(frame[18]))) > 32) volume = null;
            }
            frame[19] = volume == null ? 0 : 1;
            frame[23] = ((state.gameTime & 32767L) + state.worldPartialTicks) / 32f;
            frame[24] = (float)-Math.sin(sky.sunAngle);
            frame[25] = (float)Math.cos(sky.sunAngle);
            frame[26] = outside ? 1 : 0;
            frame[27] = outside ? sky.rainBrightness : 0;
            var fog = camera.fogData;
            frame[28] = fog.color.x;
            frame[29] = fog.color.y;
            frame[30] = fog.color.z;
            frame[31] = Math.max(32, fog.renderDistanceEnd);
            frame[32] = 1f / target.width;
            frame[33] = 1f / target.height;
            frame[34] = 0.5f * target.height * Math.abs(projection.m11());
            frame[35] = natural ? 1 : 0;

            if (volume != null) {
                frame[52] = Math.min(232, volume.range()*16);
                frame[54] = volume.cx();
                frame[55] = volume.cy();
            } else frame[52] = 0;
            NativeMetal.draw(context, c.handle, d.handle, frame,
                    volume==null || (lastVolume!=null && volume.words()==lastVolume.words()) ? null : volume.words(),
                    volume==null || (lastVolume!=null && volume.heights()==lastVolume.heights()) ? null : volume.heights());
            submitted++;
            lastVolume = volume;
            if (submitted == 1) LOG.info("Native Metal active, framebuffer fetch on the game command buffer");
        } catch (RuntimeException | LinkageError error) {
            QinglanMetal.unavailable = true;
            LOG.error("Metal lighting disabled for this session. Keeping the original scene.", error);
        }
    }

    static void release() {
        if (context != 0) {
            LOG.info("Metal shutdown, {} frames submitted, {} completed", submitted, completedFrames());
            NativeMetal.close(context);
        }
        lastVolume = null;
        context = submitted = 0;
    }
}
