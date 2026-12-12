package dev.qinglan.metal;

import com.mojang.blaze3d.pipeline.RenderTarget;
import com.mojang.blaze3d.pipeline.TextureTarget;
import com.mojang.renderpearl.api.GpuFormat;
import net.minecraft.client.TextureFilteringMethod;
import net.minecraft.client.renderer.GameRenderer;
import net.minecraft.client.renderer.GlobalSettingsUniform;
import net.minecraft.client.renderer.state.GameRenderState;
import net.minecraft.world.level.dimension.DimensionType;
import net.minecraft.world.phys.Vec3;
import org.joml.Matrix4f;

/** Only the world is downscaled. The main target always belongs to the full-resolution UI. */
public final class WorldPass {
    private static volatile int support;
    private static volatile int currentMode;
    private static volatile int inputWidth, inputHeight;
    private final Matrix4f projection=new Matrix4f(), reference=new Matrix4f(), previous=new Matrix4f();
    private final Matrix4f current=new Matrix4f(), inverse=new Matrix4f(), transform=new Matrix4f();
    private final float[] motion=new float[20];
    private Vec3 lastPosition;
    private Object lastSky, lastFog;
    private long lastTime, lastFrame;
    private float lastFov, lastYaw, lastPitch;
    private int step, mode, lastOutputWidth, lastOutputHeight;
    private long lastWorld;
    private TextureTarget small;
    private RenderTarget active;
    private Thread owner;
    private boolean validHistory;
    private QinglanMetal.Settings lastSettings;

    static void initialize() {
        support=Mtl.initFX(NativeMetal.motion);
        QinglanMetal.LOG.info("MetalFX support, spatial {}, temporal {}",(support&1)!=0,(support&2)!=0);
    }
    public static boolean available(int mode){return mode==0 || (support&mode)!=0;}
    public static int next(int from) {
        int next=(from+1)%3;
        while(next!=0 && (support&next)==0)next=(next+1)%3;
        return next;
    }
    public static int mode(){ return currentMode; }
    public static int inputWidth(){ return inputWidth; }
    public static int inputHeight(){ return inputHeight; }
    public static long completed(int which){ return Mtl.fxCompleted(which); }
    public static long actorDraws(){ return Mtl.actorDraws(); }
    public static long sunUpdates(){ return Mtl.sunUpdates(); }
    public static long gpuNanos(){ return Mtl.gpuNanos(); }
    public RenderTarget override(){ return Thread.currentThread()==owner ? active:null; }
    private static long color(RenderTarget t){ return ((Texture)t.getColorTexture()).handle; }
    private static long depth(RenderTarget t){ return ((Texture)t.getDepthTexture()).handle; }
    private static void globals(GlobalSettingsUniform u,GameRenderState frame,RenderTarget target){
        var opts=frame.optionsRenderState;
        var world=frame.levelRenderState;
        u.update(target.width,target.height,opts.glintStrength,world.gameTime,world.worldPartialTicks,
            opts.menuBackgroundBlurriness,world.cameraRenderState.pos,opts.textureFiltering==TextureFilteringMethod.RGSS);
    }

    public void begin(GameRenderer game,RenderTarget full,GlobalSettingsUniform settings){
        var frame=game.gameRenderState();
        var level=frame.levelRenderState;
        var cam=level.cameraRenderState;
        Mtl.collect(QinglanMetal.active() && QinglanMetal.natural() && !cam.isPanoramicMode &&
            level.skyRenderState.skybox==DimensionType.Skybox.OVERWORLD && Math.cos(level.skyRenderState.sunAngle)>0.015);
        int requested=QinglanMetal.settings.metalFX();
        if((support&requested)==0 || !cam.initialized || cam.isPanoramicMode ||
                full.width<160 || full.height<120) requested=0;
        boolean changed=mode!=requested || lastOutputWidth!=full.width || lastOutputHeight!=full.height;
        if(changed) {
            validHistory=false; step=0;
            lastOutputWidth=full.width; lastOutputHeight=full.height;
            if(small!=null){ small.destroyBuffers(); small=null; }
            mode=requested;
            if(mode!=0) {
                int w=scaled(full.width), h=scaled(full.height);
                small=new TextureTarget("Qinglan world",w,h,GpuFormat.RGBA8_UNORM,GpuFormat.D32_FLOAT);
                if(!Mtl.configureFX(mode,color(small),depth(small),color(full))){
                    QinglanMetal.LOG.warn("Could not create MetalFX mode {} for {}x{}. Keeping native resolution.",mode,full.width,full.height);
                    support &= ~mode;
                    small.destroyBuffers(); small=null; mode=0;
                }
            }
            if(mode==0)Mtl.configureFX(0,0,0,0);
        }
        currentMode=mode;
        inputWidth=mode==0?full.width:small.width;
        inputHeight=mode==0?full.height:small.height;
        if(mode!=0){
            owner=Thread.currentThread();
            active=small;
            globals(settings,frame,small);
        }
    }
    private int scaled(int n){
        // 75% for spatial scaling, 2/3 for temporally accumulated samples.
        return (Math.round(n*(mode==1?0.75f:2f/3f))+1)&~1;
    }
    private static float halton(int i,int base){
        float sum=0, weight=1f/base;
        for(;i>0;i/=base,weight/=base)sum+=(i%base)*weight;
        return sum-0.5f;
    }
    public Matrix4f projection(Matrix4f original) {
        reference.set(original);
        projection.set(original);
        if(mode==2) {
            int i=(step++&15)+1;
            motion[16]=halton(i,2); motion[17]=halton(i,3);
            // A positive subpixel sample offset moves the clip-space geometry the other way.
            projection.translateLocal(-2*motion[16]/small.width,-2*motion[17]/small.height,0);
        }
        return projection;
    }
    public void finish(GameRenderer game,RenderTarget full,GlobalSettingsUniform settings){
        try {
            MetalRenderer.render(game,projection);
            if(active==null)return;
            var state=game.gameRenderState();
            var level=state.levelRenderState;
            var cam=level.cameraRenderState;
            Vec3 pos=cam.pos;
            var sky=level.skyRenderState.skybox;
            long now=System.nanoTime();
            boolean reset=!validHistory || lastWorld!=QinglanMetal.worldRevision ||
                level.shouldResetSkyRenderer || now-lastFrame>240_000_000L || level.gameTime<lastTime ||
                level.gameTime-lastTime>6 || lastSky!=sky || lastFog!=cam.fogType || pos.distanceToSqr(lastPosition)>9 ||
                Math.abs(lastFov-reference.m11())>0.12f || Math.abs(lastPitch-cam.xRot)>28 ||
                Math.abs(lastYaw-cam.yRot)>38 || lastSettings!=QinglanMetal.settings;
            if(mode==2) {
                current.set(reference).mul(cam.viewRotationMatrix);
                if(reset) transform.identity();
                else {
                    Vec3 delta=pos.subtract(lastPosition);
                    transform.set(previous).translate((float)delta.x,(float)delta.y,(float)delta.z)
                             .mul(current.invert(inverse));
                    if(!transform.isFinite()){ reset=true; transform.identity(); }
                }
                transform.get(motion);
                previous.set(current);
                lastPosition=pos; lastFrame=now; lastSky=sky; lastFog=cam.fogType; lastTime=level.gameTime;
                lastYaw=cam.yRot; lastPitch=cam.xRot; lastFov=reference.m11();
                lastSettings=QinglanMetal.settings; lastWorld=QinglanMetal.worldRevision;
                validHistory=true;
            }
            Mtl.resolveFX(color(small),depth(small),color(full),motion,reset);
            motion[18]=motion[16]; motion[19]=motion[17];
        } finally {
            Mtl.collect(false);
            if(active!=null) {
                active=null; owner=null;
                globals(settings,game.gameRenderState(),full);
            }
        }
    }
    public void close(){
        if(small!=null){ small.destroyBuffers(); small=null; }
        validHistory=false;
    }
}
