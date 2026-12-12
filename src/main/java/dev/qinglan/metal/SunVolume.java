package dev.qinglan.metal;

import net.minecraft.client.Minecraft;
import net.minecraft.client.multiplayer.ClientLevel;
import net.minecraft.tags.BlockTags;
import net.minecraft.tags.FluidTags;
import net.minecraft.world.level.chunk.LevelChunkSection;
import net.minecraft.world.level.chunk.status.ChunkStatus;
import net.minecraft.world.level.dimension.DimensionType;

import java.util.Arrays;
import java.util.Comparator;
import java.util.stream.IntStream;

/** Client-thread, bounded 128³ ring of two-bit cells. Never asks the server to load chunks. */
final class SunVolume {
    record Snapshot(int cx, int cy, int cz, int[] words, int[] heights, int range) {}
    volatile Snapshot snapshot;

    private record Offset(int x, int y, int z) {
        int distance() { return sq(x * 2 + 1) + sq(y * 2 + 1) + sq(z * 2 + 1); }
        private static int sq(int n) { return n * n; }
    }
    private static final Offset[] NEAR_FIRST = IntStream.range(0, 512)
        .mapToObj(i -> new Offset((i & 7) - 4, (i >> 6) - 4, ((i >> 3) & 7) - 4))
        .sorted(Comparator.comparingInt(Offset::distance)).toArray(Offset[]::new);
    private final int[] cells = new int[512 * 256];
    private final long[] positions = new long[512];
    private final boolean[] valid = new boolean[512];
    private final boolean[] dirty = new boolean[512];
    private ClientLevel level;
    private final Horizon horizon=new Horizon();

    void changed(ClientLevel source, net.minecraft.core.BlockPos pos) {
        var centre = snapshot;
        if (source != level || centre == null) return;
        horizon.changed(pos);
        int x=pos.getX(), y=pos.getY(), z=pos.getZ();
        if (Math.abs(x-centre.cx())>64 || Math.abs(y-centre.cy())>64 || Math.abs(z-centre.cz())>64) return;
        dirty[((x>>4)&7) | (((z>>4)&7)<<3) | (((y>>4)&7)<<6)] = true;
    }
    private int cursor;

    void reset() {
        if (level == null) return;
        horizon.reset();
        snapshot = null;
        level = null;
        cursor = 0;
        Arrays.fill(valid, false);
        Arrays.fill(dirty, false);
        Arrays.fill(cells, 0);
    }

    // Use a dead band around chunk transitions, so walking on a boundary
    // cannot switch the whole lighting volume back and forth each tick.
    private static int centre(int pos,int previous) {
        return Math.abs(pos-previous)<=10 ? previous>>4:(pos+8)>>4;
    }

    void tick(Minecraft mc) {
        if (mc.level != level) reset();
        var camera = mc.getCameraEntity();
        if (mc.level == null || camera == null || mc.level.dimensionType().skybox() != DimensionType.Skybox.OVERWORLD)
            return;
        level = mc.level;
        var pos = camera.blockPosition();
        int cx = (pos.getX() + 8) >> 4, cy = (pos.getY() + 8) >> 4, cz = (pos.getZ() + 8) >> 4;
        Snapshot old=snapshot;
        if(old!=null) {
            cx=centre(pos.getX(),old.cx);cy=centre(pos.getY(),old.cy);cz=centre(pos.getZ(),old.cz);
        }
        int range=Math.max(2,mc.options.getEffectiveRenderDistance());
        int[] heights=horizon.scan(level,cx,cz,range);
        boolean moved=old==null || old.cx!=cx*16 || old.cy!=cy*16 || old.cz!=cz*16;
        boolean changed=moved;
        // Discard stale slots immediately on movement. Fill nearest first, refresh the
        // central eight sections on every tick and amortize the remainder over 21 ticks.
        int budget = 32, edits = 24;
        for (int i = 0; i < NEAR_FIRST.length; i++) {
            Offset o = NEAR_FIRST[i];
            int x = cx + o.x, y = cy + o.y, z = cz + o.z;
            int slot = (x & 7) | ((z & 7) << 3) | ((y & 7) << 6);
            long key = ((long)x << 42) | ((long)(z & 0x3fffff) << 20) | (y & 0xfffff);
            if (valid[slot] && positions[slot] != key) {
                Arrays.fill(cells, slot * 256, slot * 256 + 256, 0);
                valid[slot] = false;
                changed = true;
            }
            // Newly placed and broken blocks bypass the rolling rescan, with bounded work for bulk edits.
            if (dirty[slot] && edits > 0) edits--;
            else {
                if (valid[slot] && i >= 8 && (i < cursor + 8 || i >= cursor + 32)) continue;
                if (budget <= 0) continue;
                budget--;
            }
            dirty[slot] = false;
            var chunk = level.getChunkSource().getChunk(x, z, ChunkStatus.FULL, false);
            int index = level.getSectionIndexFromSectionY(y);
            LevelChunkSection section = chunk == null || index < 0 || index >= chunk.getSections().length
                ? null : chunk.getSection(index);
            changed |= refresh(slot * 256, section);
            positions[slot] = key;
            valid[slot] = true;
        }
        cursor = (cursor + 24) % 504;
        // The render thread only sees immutable, complete snapshots, including after teleportation.
        if(changed || old.heights!=heights || range!=old.range)
            snapshot=new Snapshot(cx*16,cy*16,cz*16,changed?cells.clone():old.words,heights,range);
    }

    private boolean refresh(int base, LevelChunkSection section) {
        boolean changed = false;
        boolean empty = section == null || section.hasOnlyAir();
        for (int row = 0; row < 256; row++) {
            int word = 0;
            if (!empty) {
                for (int x = 0; x < 16; x++) {
                    var state = section.getBlockState(x, row >> 4, row & 15);
                    if (state.isAir()) continue;
                    int material = state.isSolidRender() ? 1 : state.is(BlockTags.LEAVES) ? 2
                        : state.getFluidState().is(FluidTags.WATER) ? 3 : 0;
                    word |= material << (2 * x);
                }
            }
            if (cells[base + row] != word) {
                cells[base + row] = word;
                changed = true;
            }
        }
        return changed;
    }
}
