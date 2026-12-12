import java.awt.image.BufferedImage;
import java.nio.file.Path;
import javax.imageio.ImageIO;

/** Contrast of the shadow and sunlit sides of the centre posts in the fixed 70° fixture. */
final class CheckShadows {
    static double luma(BufferedImage img, int x, int y, int r) {
        double sum=0;
        for(int dx=-r;dx<=r;dx++)for(int dy=-1;dy<=1;dy++) {
            int c=img.getRGB(x+dx,y+dy);
            sum+=0.2126*((c>>16)&255)+0.7152*((c>>8)&255)+0.0722*(c&255);
        }
        return sum/(3*(2*r+1));
    }
    static double contrast(BufferedImage img,int offset,int y,int r) {
        int x=img.getWidth()/2;
        return luma(img,x-offset,y,r)-luma(img,x+offset,y,r);
    }
    public static void main(String[] args) throws Exception {
        Path dir=Path.of(args[0]);
        var on=ImageIO.read(dir.resolve("distance-on.png").toFile());
        var off=ImageIO.read(dir.resolve("distance-off.png").toFile());
        int h=on.getHeight();
        if(h!=off.getHeight() || on.getWidth()!=off.getWidth())throw new AssertionError("Different shot sizes");
        // Units are relative to the framebuffer height, independent of the window aspect.
        int[] z={96,128,160}, row={337,301,279}, dx={26,20,16};
        for(int i=0;i<3;i++) {
            int r=Math.max(1,dx[i]*h/3000);
            int x=dx[i]*h/600;
            double strongest=-255;
            for(int y=(row[i]-6)*h/600;y<=(row[i]+6)*h/600;y++) {
                double diff=contrast(on,x,y,r)-contrast(off,x,y,r);
                strongest=Math.max(diff,strongest);
            }
            System.out.printf(java.util.Locale.ROOT,"DISTANCE_TEST z=%d addedLumaContrast=%.2f%n",z[i],strongest);
            if(strongest<24)throw new AssertionError("Missing post shadow at "+z[i]);
        }
    }
}
