package dev.qinglan.metal;

import com.mojang.renderpearl.api.pipeline.*;
import java.util.*;

public record Program(String vertex, String fragment, int[] attributes, Map<String,Integer> bindings) {
    // Post chains are assigned generated locations. Key on their actual shader inputs.
    public static String key(RenderPipeline p) {
        var d = p.getShaderDefines();
        return p.getShaders().get(ShaderType.VERTEX) + "|" + p.getShaders().get(ShaderType.FRAGMENT)
          + "|" + new TreeMap<>(d.values()) + "|" + new TreeSet<>(d.flags())
          + "|" + p.getVertexFormatBindings() + "|" + p.pushConstantSize();
    }
}
