package dev.qinglan.metal.mixin;

import com.mojang.renderpearl.api.device.GpuBackend;
import dev.qinglan.metal.MetalBackend;
import net.minecraft.client.PreferredGraphicsApi;
import net.minecraft.network.chat.Component;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.*;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

@Mixin(PreferredGraphicsApi.class)
abstract class ApiMixin {
    @Inject(method="getBackendsToTry", at=@At("HEAD"), cancellable=true)
    private void metal(CallbackInfoReturnable<GpuBackend[]> ci) {
        ci.setReturnValue(new GpuBackend[]{new MetalBackend()});
    }
    @Inject(method="caption", at=@At("HEAD"), cancellable=true)
    private void name(CallbackInfoReturnable<Component> ci) {
        ci.setReturnValue(Component.literal("Metal · 清岚"));
    }
}
