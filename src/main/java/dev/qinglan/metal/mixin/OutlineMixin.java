package dev.qinglan.metal.mixin;
import com.mojang.blaze3d.pipeline.RenderTarget;
import net.minecraft.client.renderer.GameRenderer;
import net.minecraft.client.renderer.LevelRenderer;
import org.spongepowered.asm.mixin.*;
import org.spongepowered.asm.mixin.injection.*;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

@Mixin(LevelRenderer.class)
abstract class OutlineMixin {
    @Shadow @Final private RenderTarget entityOutlineTarget;
    @Shadow @Final private GameRenderer gameRenderer;

    @Inject(method="render",at=@At("HEAD"))
    private void qinglan$syncSize(CallbackInfo ci) {
        RenderTarget world=gameRenderer.mainRenderTarget();
        if(world.width!=entityOutlineTarget.width || world.height!=entityOutlineTarget.height)
            entityOutlineTarget.resize(world.width,world.height);
    }
}
