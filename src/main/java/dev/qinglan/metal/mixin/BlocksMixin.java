package dev.qinglan.metal.mixin;

import dev.qinglan.metal.QinglanMetal;
import net.minecraft.client.multiplayer.ClientLevel;
import net.minecraft.core.BlockPos;
import net.minecraft.world.level.block.state.BlockState;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.*;

@Mixin(ClientLevel.class)
abstract class BlocksMixin {
    @Inject(method="setBlocksDirty", at=@At("HEAD"))
    private void changed(BlockPos pos, BlockState before, BlockState after, CallbackInfo ci) {
        QinglanMetal.changed((ClientLevel)(Object)this, pos);
    }

    @Inject(method="setBlock", at=@At("RETURN"))
    private void set(BlockPos pos, BlockState state, int flags, int depth, CallbackInfoReturnable<Boolean> ci) {
        if (ci.getReturnValueZ()) QinglanMetal.changed((ClientLevel)(Object)this, pos);
    }
}
