package dev.qinglan.metal;

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.mojang.blaze3d.platform.InputConstants;
import net.fabricmc.api.ClientModInitializer;
import net.fabricmc.fabric.api.client.event.lifecycle.v1.ClientTickEvents;
import net.fabricmc.fabric.api.client.keymapping.v1.KeyMappingHelper;
import net.fabricmc.loader.api.FabricLoader;
import net.minecraft.client.KeyMapping;
import net.minecraft.network.chat.Component;
import net.minecraft.resources.Identifier;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;

public final class QinglanMetal implements ClientModInitializer {
    static final Logger LOG = LoggerFactory.getLogger("QinglanMetal");
    private static final Path CONFIG = FabricLoader.getInstance().getConfigDir().resolve("qinglan-metal.json");
    private static final Gson JSON = new GsonBuilder().setPrettyPrinting().create();
    static volatile Settings settings = new Settings(true, true, 0);
    static volatile boolean unavailable;
    static volatile long worldRevision;
    private net.minecraft.client.multiplayer.ClientLevel lastWorld;
    static final SunVolume volume = new SunVolume();

    record Settings(boolean enabled, boolean natural, int metalFX) {
        Settings { if(metalFX<0 || metalFX>2)metalFX=0; }
    }

    @Override public void onInitializeClient() {
        if (Files.isRegularFile(CONFIG)) {
            try {
                var saved = JSON.fromJson(Files.readString(CONFIG), Settings.class);
                if (saved != null) settings = saved;
            } catch (Exception error) {
                LOG.warn("Cannot read settings. Using defaults.", error);
            }
        } else save();

        var category = KeyMapping.Category.register(Identifier.fromNamespaceAndPath("qinglan_metal", "controls"));
        var toggle = KeyMappingHelper.registerKeyMapping(new KeyMapping("key.qinglan_metal.toggle", InputConstants.KEY_K, category));
        var quality = KeyMappingHelper.registerKeyMapping(new KeyMapping("key.qinglan_metal.quality", InputConstants.KEY_J, category));
        var fx = KeyMappingHelper.registerKeyMapping(new KeyMapping("key.qinglan_metal.metalfx", InputConstants.KEY_U, category));
        ClientTickEvents.END_CLIENT_TICK.register(mc -> {
            if(mc.level != lastWorld) {
                lastWorld=mc.level;
                worldRevision++;
            }
            var before = settings;
            if(!WorldPass.available(settings.metalFX))settings=new Settings(settings.enabled,settings.natural,0);
            while (toggle.consumeClick()) settings = new Settings(!settings.enabled, settings.natural, settings.metalFX);
            while (quality.consumeClick()) settings = new Settings(true, !settings.natural, settings.metalFX);
            while (fx.consumeClick()) settings = new Settings(settings.enabled,settings.natural,WorldPass.next(settings.metalFX));
            if (!settings.equals(before)) {
                save();
                String key = unavailable ? "unavailable" : !settings.enabled ? "off" : settings.natural ? "natural" : "fast";
                if(settings.metalFX != before.metalFX) key="fx."+settings.metalFX;
                if (mc.player != null) mc.player.sendOverlayMessage(Component.translatable("qinglan_metal." + key));
                LOG.info("Renderer setting {}", key);
            }
            if (!unavailable && settings.enabled && settings.natural) volume.tick(mc);
            else volume.reset();
        });
    }

    private static void save() {
        try {
            Files.createDirectories(CONFIG.getParent());
            Path tmp = Files.createTempFile(CONFIG.getParent(), "qinglan-metal", ".tmp");
            Files.writeString(tmp, JSON.toJson(settings) + "\n");
            Files.move(tmp, CONFIG, StandardCopyOption.REPLACE_EXISTING);
        } catch (IOException ex) {
            LOG.warn("Could not save Qinglan Metal controls", ex);
        }
    }

    public static void changed(net.minecraft.client.multiplayer.ClientLevel level, net.minecraft.core.BlockPos pos) {
        volume.changed(level,pos);
    }
    public static boolean active() { return !unavailable && settings.enabled; }
    public static boolean natural() { return settings.natural; }
}
