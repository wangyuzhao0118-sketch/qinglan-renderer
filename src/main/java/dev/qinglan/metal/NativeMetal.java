package dev.qinglan.metal;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;

final class NativeMetal {
    static byte[] source;
    static String motion;

    private static InputStream resource(String file) throws IOException {
        var stream = NativeMetal.class.getResourceAsStream("/metal/" + file);
        if (stream == null) throw new IOException("Missing Metal resource " + file);
        return stream;
    }

    static synchronized void load() throws IOException {
        if(source != null)return;
        // A private temporary file avoids stale or user-replaced JNI binaries in the instance.
        try (var shader = resource("Qinglan.metal"); var vectors = resource("Motion.metal"); var binary = resource("libQinglanMetal.dylib")) {
            var bytes = shader.readAllBytes();
            motion = new String(vectors.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8);
            Path path = Files.createTempFile("qinglan-metal-", ".dylib");
            path.toFile().deleteOnExit();
            Files.copy(binary, path, StandardCopyOption.REPLACE_EXISTING);
            System.load(path.toAbsolutePath().toString());
            source = bytes;
        }
    }

    static native long open(long color, byte[] metalSource);
    static native void draw(long handle, long color, long depth, float[] frame, int[] newVolume, int[] heights);
    static native long completed(long handle);
    static native void close(long handle);
}
