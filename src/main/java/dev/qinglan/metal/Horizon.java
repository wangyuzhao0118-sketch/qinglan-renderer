package dev.qinglan.metal;

import net.minecraft.client.multiplayer.ClientLevel;
import net.minecraft.core.BlockPos;
import net.minecraft.tags.FluidTags;
import net.minecraft.world.level.chunk.LevelChunk;
import net.minecraft.world.level.chunk.status.ChunkStatus;
import net.minecraft.world.level.levelgen.Heightmap;
import java.util.Arrays;
import java.util.Comparator;
import java.util.stream.IntStream;

/** Rolling 512 x 512 column surface. Reads only heightmaps already sent to the client. */
final class Horizon {
    private static final int SIDE=32;
    private record Tile(int x,int z) {
        int distance() { return (x*2+1)*(x*2+1)+(z*2+1)*(z*2+1); }
    }
    private static final Tile[] ORDER=IntStream.range(0,SIDE*SIDE)
        .mapToObj(i->new Tile((i&31)-16,(i>>5)-16))
        .sorted(Comparator.comparingInt(Tile::distance)).toArray(Tile[]::new);
    private final long[] keys=new long[SIDE*SIDE];
    private final boolean[] loaded=new boolean[SIDE*SIDE];
    private final boolean[] dirty=new boolean[SIDE*SIDE];
    private final int[] data=new int[512*512];
    private int[] published;
    private int cursor;

    void reset(){
        published=null;
        Arrays.fill(data,0); Arrays.fill(loaded,false); Arrays.fill(dirty,false);
        cursor=0;
    }
    void changed(BlockPos p){
        dirty[((p.getX()>>4)&31)|(((p.getZ()>>4)&31)<<5)]=true;
    }
    private void clear(int base){
        for(int row=0;row<16;row++,base+=512)Arrays.fill(data,base,base+16,0);
    }
    int[] scan(ClientLevel level,int cx,int cz,int range){
        int fills=56, refresh=28;
        boolean updated=published==null;
        int radius=Math.min(16,range+2);
        for(int i=0;i<ORDER.length;i++){
            Tile t=ORDER[i];
            int x=cx+t.x,z=cz+t.z;
            int slot=(x&31)|((z&31)<<5),base=((z&31)<<13)|((x&31)<<4);
            long key=((long)x<<32)|(z&0xffffffffL);
            boolean outside=t.x < -radius || t.x>=radius || t.z < -radius || t.z>=radius;
            if(loaded[slot] && (outside || keys[slot]!=key)){
                clear(base); loaded[slot]=false; updated=true;
            }
            if(outside)continue;
            if(loaded[slot]){
                if(!dirty[slot] && ((i-cursor)&1023)>=24)continue;
                if(refresh<=0)continue;
            }else if(fills<=0)continue;
            LevelChunk chunk=level.getChunkSource().getChunk(x,z,ChunkStatus.FULL,false);
            if(chunk==null || !chunk.hasPrimedHeightmap(Heightmap.Types.MOTION_BLOCKING)){
                if(loaded[slot]){clear(base);loaded[slot]=false;updated=true;}
                continue;
            }
            if(loaded[slot])refresh--;else fills--;
            updated |= read(chunk,base);
            keys[slot]=key; dirty[slot]=false; loaded[slot]=true;
        }
        cursor=(cursor+24)&1023;
        if(updated)published=data.clone();
        return published;
    }
    private boolean read(LevelChunk chunk,int base){
        var top=chunk.getOrCreateHeightmapUnprimed(Heightmap.Types.MOTION_BLOCKING);
        var ground=chunk.hasPrimedHeightmap(Heightmap.Types.MOTION_BLOCKING_NO_LEAVES)
                ? chunk.getOrCreateHeightmapUnprimed(Heightmap.Types.MOTION_BLOCKING_NO_LEAVES):top;
        boolean changed=false;
        for(int z=0;z<16;z++,base+=512)for(int x=0;x<16;x++){
            int upper=top.getFirstAvailable(x,z);
            int lower=ground.getFirstAvailable(x,z);
            // Bit 31 identifies a water receiver. Zero is reserved for missing columns.
            int packed=(lower+8192)|((upper+8192)<<16);
            int section=chunk.getSectionIndex(lower-1);
            if(section>=0 && section<chunk.getSections().length &&
               chunk.getSection(section).getBlockState(x,(lower-1)&15,z).getFluidState().is(FluidTags.WATER))
                packed|=Integer.MIN_VALUE;
            if(data[base+x]!=packed){data[base+x]=packed; changed=true;}
        }
        return changed;
    }
}
