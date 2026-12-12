package dev.qinglan.metal.mixin;

import com.mojang.blaze3d.pipeline.RenderTarget;
import dev.qinglan.metal.WorldPass;
import net.minecraft.client.renderer.GameRenderer;
import net.minecraft.client.renderer.GlobalSettingsUniform;
import org.joml.Matrix4f;
import org.spongepowered.asm.mixin.*;
import org.spongepowered.asm.mixin.injection.*;
import org.spongepowered.asm.mixin.injection.callback.*;

@Mixin(GameRenderer.class)
abstract class WorldMixin {
    @Shadow @Final private RenderTarget mainRenderTarget;
    @Shadow @Final private GlobalSettingsUniform globalSettingsUniform;
    @Unique private final WorldPass qinglan$world = new WorldPass();

    @Inject(method="renderLevel", at=@At("HEAD"))
    private void qinglan$begin(CallbackInfo ci) {
        qinglan$world.begin((GameRenderer)(Object)this,mainRenderTarget,globalSettingsUniform);
    }
    @Inject(method="mainRenderTarget",at=@At("HEAD"),cancellable=true)
    private void qinglan$target(CallbackInfoReturnable<RenderTarget> ci) {
        if(qinglan$world!=null) {
            var target=qinglan$world.override();
            if(target!=null)ci.setReturnValue(target);
        }
    }
    @ModifyArg(method="renderLevel", index=0, at=@At(value="INVOKE",
        target="Lnet/minecraft/client/renderer/ProjectionMatrixBuffer;getBuffer(Lorg/joml/Matrix4f;)Lcom/mojang/renderpearl/api/buffers/GpuBufferSlice;"))
    private Matrix4f qinglan$captureProjection(Matrix4f projection) {
        return qinglan$world.projection(projection);
    }
    @Inject(method="render3dHud", at=@At("HEAD"))
    private void qinglan$finish(CallbackInfo ci) {
        qinglan$world.finish((GameRenderer)(Object)this,mainRenderTarget,globalSettingsUniform);
    }
    @Inject(method="close",at=@At("HEAD"))
    private void qinglan$close(CallbackInfo ci){ qinglan$world.close(); }
}
