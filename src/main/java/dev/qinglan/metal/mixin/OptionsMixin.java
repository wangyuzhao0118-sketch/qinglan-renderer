package dev.qinglan.metal.mixin;

import net.minecraft.client.Options;
import net.minecraft.client.PreferredGraphicsApi;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.*;

@Mixin(Options.class)
abstract class OptionsMixin {
    // This instance ships one renderer. Avoid cycling between identical captions.
    @Redirect(method="<init>", at=@At(value="INVOKE",target="Lnet/minecraft/client/PreferredGraphicsApi;values()[Lnet/minecraft/client/PreferredGraphicsApi;"))
    private PreferredGraphicsApi[] onlyMetal() {
        return new PreferredGraphicsApi[]{PreferredGraphicsApi.DEFAULT};
    }
}
