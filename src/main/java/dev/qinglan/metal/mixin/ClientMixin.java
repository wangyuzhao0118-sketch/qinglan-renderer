package dev.qinglan.metal.mixin;

import com.mojang.renderpearl.api.device.BackendCreationException;
import net.minecraft.client.Minecraft;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.*;

@Mixin(Minecraft.class)
abstract class ClientMixin {
    @Redirect(method="<init>", at=@At(value="INVOKE", target="Lcom/mojang/renderpearl/backend/vulkan/VulkanBackend;checkBackendAvailable()Lcom/mojang/renderpearl/api/device/BackendCreationException;"))
    private BackendCreationException skipVulkanProbe() { return null; }
}
