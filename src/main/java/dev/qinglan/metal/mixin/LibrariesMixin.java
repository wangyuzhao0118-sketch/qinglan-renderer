package dev.qinglan.metal.mixin;

import com.mojang.blaze3d.platform.NativeLibrariesBootstrap;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.*;
import org.spongepowered.asm.mixin.injection.callback.*;

@Mixin(NativeLibrariesBootstrap.class)
abstract class LibrariesMixin {
    @Inject(method="tryLoadingVulkan",at=@At("HEAD"),cancellable=true)
    private static void skipVulkan(CallbackInfoReturnable<Boolean> ci) { ci.setReturnValue(false); }
    @Inject(method={"loadOpenGL","loadShaderc","loadSpvc","loadVma"},at=@At("HEAD"),cancellable=true)
    private static void skipOtherBackends(CallbackInfo ci) { ci.cancel(); }
}
