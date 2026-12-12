package dev.qinglan.check;

import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import net.minecraft.client.Minecraft;
import net.minecraft.client.Screenshot;
import net.minecraft.client.gui.screens.inventory.CreativeModeInventoryScreen;
import net.minecraft.client.renderer.GameRenderer;
import net.minecraft.world.item.CreativeModeTab;
import net.minecraft.world.item.CreativeModeTabs;
import net.minecraft.world.item.ItemStack;

/** Exercise the real GUI atlas and the variants created lazily for foil items. */
public final class InventoryProbe {
    public static volatile boolean done;
    private static volatile int frames;
    private static volatile boolean capture, saved;
    private static CreativeModeInventoryScreen screen;
    private static Method select;
    private static List<CreativeModeTab> tabs;
    private static int nextFrame=40, tabIndex, row, pages, foils, items;
    private static boolean requested;

    public static void rendered(Minecraft mc,GameRenderer renderer) {
        if(capture && frames+1>=nextFrame){
            capture=false;
            Screenshot.grab(mc.gameDirectory,"inventory-foil.png",renderer.mainRenderTarget(),1,msg->saved=true);
        }
        frames++;
    }
    static void tick(Minecraft mc) {
        if(frames<nextFrame || mc.gui.overlay()!=null || !mc.player.isCreative())return;
        try {
            if(screen==null){
                if(mc.gui.screen()!=null)return;
                if(mc.gui.hud.isHidden())mc.gui.hud.toggle();
                screen=new CreativeModeInventoryScreen(mc.player,mc.level.enabledFeatures(),true);
                mc.gui.setScreen(screen);
                select=CreativeModeInventoryScreen.class.getDeclaredMethod("selectTab",CreativeModeTab.class);
                select.setAccessible(true);
                tabs=new ArrayList<>(CreativeModeTabs.tabs());
                tabs.sort(Comparator.comparingInt(tab->tab.getType()==CreativeModeTab.Type.CATEGORY &&
                    tab.getDisplayItems().stream().anyMatch(ItemStack::hasFoil) ? 0:1));
                if(tabs.size()<10)throw new AssertionError("Missing creative tabs");
            }
            if(mc.gui.screen()!=screen)throw new AssertionError("Creative inventory closed early");
            if(tabIndex==tabs.size()) {
                if(foils==0 || items<1000 || !requested)throw new AssertionError("Creative scan incomplete");
                if(!saved)return;
                System.out.println("INVENTORY_TEST tabs="+tabs.size()+" pages="+pages+" items="+items+" foilSlots="+foils);
                mc.player.closeContainer();
                if(!mc.gui.hud.isHidden())mc.gui.hud.toggle();
                Probe.command("gamemode spectator MetalTest");
                Probe.command("tp MetalTest 15 113 12 35 15");
                done=true;
                return;
            }
            var tab=tabs.get(tabIndex);
            var menu=screen.getMenu();
            boolean grid=tab.getType()==CreativeModeTab.Type.CATEGORY || tab.getType()==CreativeModeTab.Type.SEARCH;
            if(row==0) {
                select.invoke(screen,tab);
                System.out.println("INVENTORY_TAB "+tab.getDisplayName().getString()+" slots="+menu.items.size());
                if(grid)items+=menu.items.size();
            }
            int last=grid?Math.max(0,(menu.items.size()+8)/9-5):0;
            if(row>0)menu.scrollTo((float)row/last);
            pages++;
            nextFrame=frames+5;
            if(grid)for(int slot=0;slot<45;slot++){
                ItemStack stack=menu.getSlot(slot).getItem();
                if(!stack.isEmpty() && stack.hasFoil()){
                    foils++;
                    if(!requested) {
                        System.out.println("INVENTORY_GLINT "+stack.getItem()+" row="+row+" slot="+slot);
                        requested=true;
                        nextFrame=frames+20;
                        capture=true;
                    }
                }
            }
            if(row==last){row=0;tabIndex++;}else row=Math.min(last,row+5);
        } catch(ReflectiveOperationException error) {
            throw new AssertionError(error);
        }
    }
}
