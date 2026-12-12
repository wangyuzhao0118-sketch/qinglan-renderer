package dev.qinglan.check;

import net.fabricmc.api.ClientModInitializer;
import net.fabricmc.fabric.api.client.event.lifecycle.v1.ClientTickEvents;
import net.minecraft.client.Minecraft;
import net.minecraft.client.gui.screens.TitleScreen;

public final class Probe implements ClientModInitializer {
    private boolean opened;
    private int ticks;
    public static volatile boolean positioned,pan;
    public static volatile int panTicks;

    @Override public void onInitializeClient() {
        ClientTickEvents.END_CLIENT_TICK.register(mc -> {
            if (mc.player != null) {
                mc.mouseHandler.releaseMouse();
                if(pan){ mc.player.turn(6,0); panTicks++; }
            }
            if (!opened && ++ticks >= 100 && mc.isGameLoadFinished() && mc.gui.overlay() == null) {
                opened = true;
                mc.createWorldOpenFlows().openWorld("Metal-Test", () -> mc.gui.setScreen(new TitleScreen()));
            }
            if (!positioned && mc.player != null && mc.getSingleplayerServer() != null) {
                command("gamemode creative MetalTest");
                command("clear MetalTest");
                command("tp MetalTest 15 113 12 35 15");
                command("gamerule minecraft:advance_time false");
                command("gamerule minecraft:advance_weather false");
                command("time set 2200");
                command("weather clear");
                if (!mc.gui.hud.isHidden()) mc.gui.hud.toggle();
                positioned = true;
            } else if(positioned && !InventoryProbe.done && mc.player!=null && mc.level!=null) {
                InventoryProbe.tick(mc);
            }
        });
    }
    public static void command(String cmd) {
        var server = Minecraft.getInstance().getSingleplayerServer();
        if (server != null) server.execute(() -> server.getCommands().performPrefixedCommand(server.createCommandSourceStack(), cmd));
    }
}
