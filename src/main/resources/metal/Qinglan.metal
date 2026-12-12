#include <metal_stdlib>
using namespace metal;

// clipToWorld reconstructs coordinates relative to the camera, including view bob.
// The game keeps Y increasing upwards in memory and flips on presentation.
#define QL_STABLE_GRID 1
struct SunGrid { float4 samples[2]; };
struct Frame {
    float4x4 clipToWorld;
    float4 camera; // xyz relative to the centre of the block window, w = has sun atlas
    float4 origin; // centre (XZ modulo 512, Y absolute), w = wave phase
    float4 sun;    // xy direction to sun, z = overworld air, w = clear weather
    float4 fog;    // rgb, render distance
    float4 screen; // inverse dimensions, projected scale, natural preset
    float4x4 worldToClip;
    float4 shadowParams; // range, animated casters, world centre XY
};
constexpr sampler bilinear(coord::normalized, address::clamp_to_edge, filter::linear);
constant float3 luma = float3(0.2126, 0.7152, 0.0722);

kernel void extractGlow(texture2d<half> color [[texture(0)]],
                        texture2d<half, access::write> out [[texture(1)]],
                        texture2d<half, access::write> radiance [[texture(2)]],
                        uint2 pixel [[thread_position_in_grid]]) {
    float2 scale = 1.0f / float2(out.get_width(), out.get_height());
    float2 uv = (float2(pixel) + 0.5f) * scale;
    float2 d = scale * 0.25f;
    half3 sum = color.sample(bilinear, uv + d).rgb + color.sample(bilinear, uv - d).rgb
              + color.sample(bilinear, uv + float2(d.x, -d.y)).rgb
              + color.sample(bilinear, uv + float2(-d.x, d.y)).rgb;
    half3 c = sum * 0.25h;
    radiance.write(half4(c, 1.0h), pixel);
    half bright = max(dot(c, half3(luma)), max(c.r, c.g) * 0.84h);
    out.write(half4(c * smoothstep(0.68h, 1.0h, bright), 1.0h), pixel);
}

kernel void blurGlow(texture2d<half> input [[texture(0)]],
                     texture2d<half, access::write> out [[texture(1)]],
                     constant float2& stepUV [[buffer(0)]],
                     uint2 pixel [[thread_position_in_grid]]) {
    float2 uv = (float2(pixel) + 0.5f) / float2(out.get_width(), out.get_height());
    half3 c = input.sample(bilinear, uv).rgb * 0.227028h;
    float2 a = stepUV * 1.384615f, b = stepUV * 3.230769f;
    c += (input.sample(bilinear, uv + a).rgb + input.sample(bilinear, uv - a).rgb) * 0.316216h;
    c += (input.sample(bilinear, uv + b).rgb + input.sample(bilinear, uv - b).rgb) * 0.070270h;
    out.write(half4(c, 1.0h), pixel);
}

// Each word holds 16 adjacent X cells, inside a ring of 8 x 8 x 8 chunk sections.
// 0 = clear, 1 = opaque full block, 2 = foliage, 3 = water.
inline uint material(device const uint* cells, int3 p, int3 origin) {
    uint3 q = uint3(p + origin) & 127u;
    uint section = (q.x >> 4) | ((q.z >> 4) << 3) | ((q.y >> 4) << 6);
    uint index = (section << 8) | ((q.y & 15u) << 4) | (q.z & 15u);
    return (cells[index] >> ((q.x & 15u) * 2u)) & 3u;
}

// The overworld sun follows the XY plane. One independent grid traversal per
// light-space column resolves *all* receivers in it, including offscreen casters.
// Sixteen rays per block across the light, one per Z slice along the invariant axis.
kernel void projectSun(constant Frame& f [[buffer(0)]], device const uint* cells [[buffer(1)]],
                       constant float4& grid [[buffer(2)]],
                       texture2d<half, access::write> atlas [[texture(0)]],
                       uint2 pixel [[thread_position_in_grid]]) {
    float2 d = grid.xy;
    float u = (float(pixel.x) + 0.5f - 1536.0f - grid.z) * 0.0625f;
    float2 p = float2(d.y, -d.x) * u;
    // The camera uses reverse Z. Here larger depth means closer to the sun.
    float2 safeD = copysign(max(abs(d), float2(0.000001f)), d);
    float2 t0 = (-64.0f - p) / safeD, t1 = (64.0f - p) / safeD;
    float2 farSide = min(t0, t1), nearSide = max(t0, t1);
    float enter = min(nearSide.x, nearSide.y);
    float leave = max(farSide.x, farSide.y);
    float4 hits = float4(-128.0f);
    if (enter > leave) {
        int z = int(pixel.y) - 64;
        int2 cell = clamp(int2(floor(p + d * (enter - 0.0001f))), int2(-64), int2(63));
        int2 stride = select(int2(1), int2(-1), safeD > 0.0f);
        float2 edge = float2(cell) + select(float2(0), float2(1), stride > 0);
        float2 next = (edge - p) / safeD;
        float2 delta = abs(1.0f / safeD);
        for (int i = 0; i < 256 && enter >= leave; ++i) {
            uint kind = material(cells, int3(cell,z), int3(f.origin.xyz));
            if (kind == 1u) { hits.xy = float2(cell)+0.5f; break; }
            if (kind == 2u && hits.w < -100.0f) hits.zw = float2(cell)+0.5f;
            if (next.x > next.y) {
                enter = next.x;
                next.x -= delta.x;
                cell.x += stride.x;
            } else {
                enter = next.y;
                next.y -= delta.y;
                cell.y += stride.y;
            }
            if (any(cell < -64) || any(cell >= 64)) break;
        }
    }
    atlas.write(half4(hits), pixel);
}

// X advances away from the sun. The running maximum is the silhouette at
// the incoming face of each column, in units of height * abs(sun.x).
// Store it before adding this column so a flat surface cannot shadow itself.
inline uint terrainIndex(int2 world) {
    uint2 ij=uint2(world) & 511u;
    return (ij.y<<9) | ij.x;
}
kernel void projectHorizon(constant Frame& f [[buffer(0)]],device const uint* heights [[buffer(1)]],
                           texture2d<float,access::write> out [[texture(0)]],
                           uint row [[thread_position_in_grid]]) {
    int2 corner=int2(f.origin.xz)-256;
    float2 ridge=float2(-100000.0f);
    for(int i=0;i<512;i++) {
        int x=f.sun.x>=0.0f?511-i:i;
        uint packed=heights[terrainIndex(corner+int2(x,row))];
        out.write(float4(ridge,0,0),uint2(x,row));
        ridge-=f.sun.y;
        if(packed) {
            float2 tops=float2(packed&65535u,(packed>>16)&32767u)-8192.0f-f.origin.y;
            ridge=max(ridge,tops*abs(f.sun.x));
        }
    }
}
inline float terrainRow(texture2d<float> map,uint2 index,float receiver,float blur) {
    float2 mask=smoothstep(float2(0.02f),float2(blur),map.read(index).xy-receiver);
    return max(mask.x,0.65f*mask.y);
}
inline float farShadow(constant Frame& f,texture2d<float> map,float3 pos,float dist,int skip=0) {
    float toward=f.sun.x>=0.0f?1.0f-fract(pos.x):fract(pos.x);
    float receiver=pos.y*abs(f.sun.x)+(toward+float(skip))*f.sun.y;
    float z=pos.z+255.5f;
    uint2 index=uint2(floor(pos.x)+256.0f+(f.sun.x>=0.0f?skip:-skip),z);
    float blur=0.21f+0.36f*smoothstep(48.0f,200.0f,dist);
    return mix(terrainRow(map,index,receiver,blur),
               terrainRow(map,index+uint2(0,1),receiver,blur),smoothstep(0.08f,0.92f,fract(z)));
}

// The actor pass reuses pose-transformed vertices and the same diffuse alpha cutouts.
// Its 64-block light-space window moves in texel increments instead of following
// fractional camera movements, so a stationary mob has a stationary silhouette.
struct ActorIn { float3 xyz [[attribute(0)]]; float2 uv [[attribute(1)]]; };
struct ActorOut { float4 clip [[position]]; float2 uv; };
inline float3 actorCoord(constant Frame& f, float3 p) {
    float2 u = float2(f.sun.y, -f.sun.x);
    float2 centre = float2(dot(f.camera.xy,u),f.camera.z);
    float2 offset = centre - round(centre*24.0f)/24.0f;
    return float3((float2(dot(p.xy,u),p.z) + offset)/64.0f + 0.5f,
                  dot(p.xy,f.sun.xy)/192.0f + 0.5f);
}
vertex ActorOut actorVertex(ActorIn v [[stage_in]], constant float4x4& proj [[buffer(1)]],
                            constant float4x4& model [[buffer(2)]], constant Frame& f [[buffer(3)]]) {
    float4 p=f.clipToWorld*(proj*(model*float4(v.xyz,1.0f)));
    float3 coord=actorCoord(f,p.xyz/p.w);
    return {float4(coord.x*2-1,1-coord.y*2,coord.z,1),v.uv};
}
fragment void actorCutout(ActorOut v [[stage_in]],texture2d<half> skin [[texture(0)]]) {
    constexpr sampler point(address::repeat,filter::nearest);
    if(skin.sample(point,v.uv,level(0)).a < 0.25h) discard_fragment();
}
inline float actorShade(constant Frame& f, depth2d<float> map, float3 p) {
    float3 coord=actorCoord(f,p);
    float edge=max(abs(coord.x-0.5f),abs(coord.y-0.5f));
    if(edge>=0.5f) return 0.0f;
    constexpr sampler pcf(coord::normalized,address::clamp_to_edge,filter::linear,compare_func::less);
    float z=coord.z+0.026f/192.0f;
    float s=map.sample_compare(pcf,coord.xy,z,int2(0,0))*2.0f;
    s+=map.sample_compare(pcf,coord.xy,z,int2(1,0))+map.sample_compare(pcf,coord.xy,z,int2(-1,0));
    s+=map.sample_compare(pcf,coord.xy,z,int2(0,1))+map.sample_compare(pcf,coord.xy,z,int2(0,-1));
    return (s/6.0f)*(1.0f-smoothstep(0.405f,0.495f,edge));
}

// Each hit stores the centre of a unit square. Integrate the union of its
// projected intervals over a soft pixel footprint. Adjacent blocks share a
// continuous edge, even when the DDA chooses a different cell on the next ray.
inline float2 interval(float2 centre, float2 p, float2 d, float radius) {
    float2 delta=centre-p;
    float halfWidth=0.5f*(abs(d.x)+d.y);
    float u=dot(delta,float2(d.y,-d.x));
    float2 edges=smoothstep(float2(-radius),float2(radius),u+float2(-halfWidth,halfWidth));
    // Exit faces behind the receiver cannot cast. Comparing faces directly
    // avoids striping from comparing a neighbouring ray's sloped depth.
    float2 toward=delta*float2(copysign(1.0f,d.x),1)+0.5f;
    if(centre.y < -100.0f || toward.y<=0 || (toward.x<=0 && abs(d.x)>0.001f))return 0.0f;
    return edges;
}
inline float span(float2 a,float2 b) {
    float overlap=max(0.0f,min(a.y,b.y)-max(a.x,b.x));
    return saturate(a.y-a.x+b.y-b.x-overlap);
}
inline float2 rowCover(texture2d<half> atlas,int row,int2 xs,float2 pos,float2 light,
                       float radius,float2 leafOffset) {
    float4 left=float4(atlas.read(uint2(xs.x,row)));
    float4 right=float4(atlas.read(uint2(xs.y,row)));
    float shade=span(interval(left.xy,pos,light,radius),interval(right.xy,pos,light,radius));
    float leaf=0;
    if(max(left.w,right.w)>-100.0f) {
        float2 foliage=pos+leafOffset;
        leaf=span(interval(left.zw,foliage,light,radius*1.25f),interval(right.zw,foliage,light,radius*1.25f));
    }
    return float2(shade,leaf);
}
inline float2 gridCoverage(texture2d<half> atlas,float4 sampleGrid,float3 pos,float2 light,
                            float radius,float2 leafOffset) {
    float u=dot(pos.xy,float2(sampleGrid.y,-sampleGrid.x))*16.0f+1535.5f+sampleGrid.z;
    float v=pos.z+63.5f;
    float margin=radius*16.0f+1.65f;
    int2 xs=clamp(int2(round(u+float2(-margin,margin))),0,3071);
    float zWidth=radius*1.22f;
    float w=smoothstep(0.5f-zWidth,0.5f+zWidth,fract(v));
    int row=int(floor(v));
    if(w>=1.0f)return rowCover(atlas,row+1,xs,pos.xy,light,radius,leafOffset);
    float2 nearZ=rowCover(atlas,row,xs,pos.xy,light,radius,leafOffset);
    if(w<=0.0f)return nearZ;
    return mix(nearZ,rowCover(atlas,row+1,xs,pos.xy,light,radius,leafOffset),w);
}
inline float stableShadow(constant Frame& f,texture2d<half> a,texture2d<half> b,
                          constant SunGrid& grid,float3 pos,float3 normal,float dist) {
    float2 light=f.sun.xy;
    float3 cell=pos+f.origin.xyz;
    float t=f.origin.w*0.00613592315f;
    float breeze=sin(dot(cell.xz,float2(0.39269908f,0.24543693f))+t*356.0f);
    float gust=sin(cell.z*0.49087385f-t*211.0f+breeze);
    float2 leafOffset=float2(light.y,-light.x)*(0.024f*breeze+0.012f*gust);
    float radius=0.078f+0.080f*smoothstep(9.0f,53.0f,dist)
                  +0.025f*(1.0f-saturate(dot(normal.xy,light)));
    float2 vis=gridCoverage(a,grid.samples[0],pos,light,radius,leafOffset)*grid.samples[0].w+
               gridCoverage(b,grid.samples[1],pos,light,radius,leafOffset)*grid.samples[1].w;
    // Only modulate leaf transmission, never displace an opaque shadow.
    float speckle=sin(4.9087385f*cell.x+2.9452431f*cell.z+0.88f*breeze)
                 *sin(6.2831853f*cell.z-3.1415927f*cell.x+gust);
    return max(vis.x,vis.y*(0.655f+0.068f*speckle+0.024f*breeze));
}

inline float landShadow(constant Frame& f,texture2d<half> atlas,texture2d<half> next,
                        constant SunGrid& grid,texture2d<float> terrain,float3 receiver,
                        float3 n,float dist,float nearWeight) {
    float local=nearWeight>0.0f?stableShadow(f,atlas,next,grid,receiver,n,dist):0.0f;
    if(f.shadowParams.x<=0.0f)return local*nearWeight;
    float remote=nearWeight<1.0f?farShadow(f,terrain,receiver,dist):0.0f;
    if(nearWeight>0.0f && local<1.0f) {
        // A low sun can project an off-window ridge onto our feet. Continue the
        // ray through the distant surface, beyond the near geometry. The overlap
        // is independent of the ring's origin, including on chunk crossings.
        float shift=max(1.0f,clamp(48.0f-dist,4.0f,40.0f)*abs(f.sun.x));
        int i=int(shift);
        float ridge=mix(farShadow(f,terrain,receiver,dist,i),
                        farShadow(f,terrain,receiver,dist,i+1),fract(shift));
        local=max(local,ridge);
    }
    return mix(remote,local,nearWeight);
}

inline float3 positionAt(constant Frame& f, float2 uv, float depth) {
    float4 q = f.clipToWorld * float4(uv * 2.0f - 1.0f, depth, 1.0f);
    return q.xyz / max(q.w, 1e-7f);
}

inline float3 neighbour(constant Frame& f, depth2d<float> depth, int2 pixel) {
    int2 q = clamp(pixel, int2(0), int2(depth.get_width(), depth.get_height()) - 1);
    return positionAt(f, (float2(q) + 0.5f) * f.screen.xy, depth.read(uint2(q)));
}

inline float3 surfaceNormal(constant Frame& f, depth2d<float> depth, int2 pixel, float3 p) {
    // Select derivatives from the continuous side at block silhouettes.
    float3 a = p - neighbour(f,depth,pixel-int2(1,0)), b = neighbour(f,depth,pixel+int2(1,0)) - p;
    float3 c = p - neighbour(f,depth,pixel-int2(0,1)), d = neighbour(f,depth,pixel+int2(0,1)) - p;
    float3 n = cross(dot(a,a) < dot(b,b) ? a : b, dot(c,c) < dot(d,d) ? c : d);
    float n2 = dot(n,n);
    return n2 < 1e-16f ? float3(0,1,0) : n * (dot(n,p) > 0 ? -rsqrt(n2) : rsqrt(n2));
}

constant float2 taps[8] = {
    {0.27,0.06}, {-0.19,0.31}, {-0.17,-0.48}, {0.52,0.25},
    {-0.64,0.18}, {0.39,-0.66}, {0.21,0.83}, {-0.81,-0.46}
};
inline float occlusion(constant Frame& f, depth2d<float> depth, int2 pixel, float3 p, float3 n, float dist) {
    float radius = clamp(0.66f * f.screen.z / max(dist, 0.25f), 2.0f, 42.0f);
    float sum = 0.0f;
    for (uint i = 0; i < 8; ++i) {
        float3 delta = neighbour(f,depth,pixel + int2(round(taps[i] * radius))) - p;
        float d2 = max(dot(delta, delta), 0.00005f);
        sum += saturate(dot(delta,n) * rsqrt(d2) - 0.11f) * saturate(1.0f - d2 * 1.6f);
    }
    return min(sum * 0.215f, 0.29f) * (1.0f - smoothstep(24.0f, 56.0f, dist));
}

// Short single-scattering integral. Sample the same world-space sun map as the
// surface, so sunlight through foliage is hidden when the ray enters a building.
inline float airShadow(texture2d<half> atlas,float4 grid,float3 q) {
    float2 lookup=float2(dot(q.xy,float2(grid.y,-grid.x))*16.0f+1536.0f+grid.z,q.z+64.0f);
    float4 cells=float4(atlas.read(uint2(clamp(lookup,float2(0),float2(3071,127)))));
    float a=dot(cells.xy-q.xy,grid.xy),b=dot(cells.zw-q.xy,grid.xy);
    return max(cells.y<-100?0.0f:smoothstep(-0.3f,0.3f,a),cells.w<-100?0.0f:0.65f*smoothstep(-0.3f,0.3f,b));
}
inline float shafts(constant Frame& f,texture2d<half> atlas,texture2d<half> next,
                    constant SunGrid& grid,float3 ray,float dist) {
    float delta = min(dist, 40.0f) / 10.0f;
    float sum = 0.0f;
    for (int i = 0; i < 10; i++) {
        float3 q = f.camera.xyz + ray * ((float(i) + 0.5f) * delta);
        sum += 1.0f - airShadow(atlas,grid.samples[0],q)*grid.samples[0].w
                    - airShadow(next,grid.samples[1],q)*grid.samples[1].w;
    }
    return sum * delta * 0.025f;
}

// Wrap the wind field with the block window so neither a chunk crossing nor
// negative world coordinates introduce a seam in the surface normals.
inline float2 windNode(int2 cell, uint mask) {
    uint2 grid = uint2(cell) & mask;
    uint h = grid.x * 0x9e3779b1u + grid.y * 0x85ebca77u;
    h = (h ^ (h >> 16u)) * 0x7feb352du;
    h = (h ^ (h >> 15u)) * 0x846ca68bu;
    h ^= h >> 16u;
    return float2(h & 65535u, h >> 16u) * (2.0f / 65535.0f) - 1.0f;
}

inline float2 swell(float2 p, uint mask) {
    int2 cell = int2(floor(p));
    float2 u = smoothstep(0.0f, 1.0f, fract(p));
    float2 a = mix(windNode(cell,mask), windNode(cell + int2(1,0),mask), u.x);
    float2 b = mix(windNode(cell + int2(0,1),mask), windNode(cell + int2(1,1),mask), u.x);
    return mix(a, b, u.y);
}

// March only on visible water. All samples come from the depth attachment and
// the low-resolution colour already collected by the bloom pass.
inline float3 reflectScene(constant Frame& f, depth2d<float> depth, texture2d<half> radiance,
                           float3 p, float3 direction, float3 skyLight) {
    float4 base = f.worldToClip * float4(p + float3(0,0.045f,0), 1.0f);
    float4 delta = f.worldToClip * float4(direction, 0.0f);
    float travel = 0.22f;
    float lo = 0.0f;
    for (int i = 0; i < 15; ++i) {
        float4 q = base + delta * travel;
        if (q.w <= 0.05f) break;
        float3 ndc = q.xyz / q.w;
        float2 uv = ndc.xy * 0.5f + 0.5f;
        if (any(uv <= 0.001f) || any(uv >= 0.999f)) break;
        float sampleZ = depth.read(uint2(uv / f.screen.xy));
        if (sampleZ > ndc.z) {
            float hi = travel;
            for (int j = 0; j < 4; ++j) {
                float mid = (lo + hi) * 0.5f;
                q = base + delta * mid;
                ndc = q.xyz / q.w;
                uv = ndc.xy * 0.5f + 0.5f;
                sampleZ = depth.read(uint2(uv / f.screen.xy));
                if (sampleZ > ndc.z) hi = mid;
                else lo = mid;
            }
            // Reject silhouettes with an unrelated foreground surface.
            float3 hit = positionAt(f, uv, sampleZ);
            float separation = length(hit - (p + direction * hi));
            float2 edge = min(uv, 1.0f - uv);
            float confidence = smoothstep(0.0f, 0.08f, min(edge.x, edge.y))
                * (1.0f - smoothstep(0.6f, 2.0f, separation));
            return mix(skyLight, float3(radiance.sample(bilinear, uv).rgb), confidence);
        }
        lo = travel;
        travel = travel * 1.36f + 0.16f;
    }
    return skyLight;
}

vertex float4 fullscreen(uint id [[vertex_id]]) {
    return float4(id == 1 ? 3.0f : -1.0f, id == 2 ? 3.0f : -1.0f, 0.0f, 1.0f);
}

// On Apple GPUs the input colour comes from tile memory via framebuffer fetch.
// The attachment is never sampled while bound for output. Preserve alpha for HUD.
fragment half4 lightWorld(float4 position [[position]], half4 scene [[color(0)]],
                          constant Frame& f [[buffer(0)]], device const uint* cells [[buffer(1)]],
                          depth2d<float> depth [[texture(0)]], texture2d<half> glow [[texture(1)]],
                          texture2d<half> atlas [[texture(2)]], texture2d<half> radiance [[texture(3)]],
                          depth2d<float> actorMap [[texture(4)]],texture2d<half> next [[texture(5)]],
                          constant SunGrid& grid [[buffer(2)]],device const uint* heights [[buffer(3)]],
                          texture2d<float> terrain [[texture(6)]]) {
    int2 pixel = int2(position.xy);
    float2 uv = position.xy * f.screen.xy;
    float z = depth.read(uint2(pixel));
    float3 p = positionAt(f, uv, z);
    float dist = max(length(p), 0.001f);
    float3 ray = p / dist;
    float3 light = float3(f.sun.xy, 0.0f);
    float facing = saturate(dot(ray, light));
    float daylight = smoothstep(-0.08f, 0.23f, light.y) * f.sun.w;
    float dusk = 1.0f - smoothstep(0.07f, 0.74f, light.y);
    float twilight = (1.0f - smoothstep(0.04f, 0.46f, abs(light.y))) * f.sun.w;
    float night = (1.0f - smoothstep(-0.38f, 0.05f, light.y)) * f.sun.z;
    float3 warmth = mix(float3(1.0f, 0.92f, 0.75f), float3(1.0f, 0.60f, 0.29f), dusk);
    float3 color = float3(scene.rgb);
    float y = dot(color, luma);
    bool sunMap = f.camera.w > 0.5f;
    // Match the CPU's horizon cutoff without a one-frame jump at dawn or dusk.
    float sunFade=smoothstep(0.015f,0.095f,light.y);
    bool natural = f.screen.w > 0.5f;
    bool sky = z <= 1e-7f;
    if (!sky) {
        float range=f.shadowParams.x>0.0f?f.shadowParams.x:56.0f;
        float view=max(length(p.xz),abs(p.y));
        if (natural && view<range) {
            float3 n = surfaceNormal(f, depth, pixel, p);
            float ao = dist<56.0f ? occlusion(f, depth, pixel, p, n, dist) : 0.0f;
            float3 q = p + f.camera.xyz;
            float fade = 1.0f - smoothstep(range*0.79f, range, view);
            float shade = 0.0f;
            float sun = saturate(dot(n, light));
            if (sunMap && all(abs(q.xz)<254.0f)) {
                // Both maps use the same world-space sun. Crossfade visibility,
                // keeping precise volumes around the camera and terrain beyond.
                float3 receiver=q+n*0.036f;
                float edge=max(max(abs(q.x),abs(q.y)),abs(q.z));
                float nearWeight=(1.0f-smoothstep(32.0f,52.0f,dist))*(1.0f-smoothstep(52.0f,61.0f,edge));
                shade=landShadow(f,atlas,next,grid,terrain,receiver,n,dist,nearWeight);
                if (f.shadowParams.y>0.5f && sun>0.01f && dist<42.0f)
                    shade=max(shade,actorShade(f,actorMap,p+n*0.035f)*(1.0f-smoothstep(30.0f,42.0f,dist)));
                shade*=sunFade;
                float water=0.0f;
                if (n.y>0.85f) {
                    if(nearWeight>0.0f && material(cells,int3(floor(q-n*0.06f)),int3(f.origin.xyz))==3u)
                        water=nearWeight;
                    if(nearWeight<1.0f && f.shadowParams.x>0.0f) {
                        uint column=heights[terrainIndex(int2(floor(q.xz))+int2(f.origin.xz))];
                        if((column>>31)!=0 && abs(q.y+f.origin.y-(float(column&65535u)-8192.0f))<0.4f)
                            water+=1.0f-nearWeight;
                    }
                }
                water*=sunFade;
                if(water>0.0f) {
                    float2 wave = q.xz + f.origin.xz;
                    float t = f.origin.w;
                    float2 drift = swell(wave + float2(-0.50f,0.25f)*t, 127u);
                    float2 ripple = swell(wave * float2(4,2) + float2(1.5f,-0.5f)*t + drift, 255u);
                    ripple += 0.66f * swell(wave * float2(8,4) - float2(2,1)*t + drift*1.5f, 511u);
                    ripple += drift * 0.45f;
                    float3 reflected = reflect(ray, normalize(n + float3(ripple.x,0,ripple.y)*0.035f));
                    float specular = pow(saturate(dot(reflected, light)), 126.0f);
                    float fresnel = 0.15f + 0.61f * pow(1.0f-saturate(-ray.y), 3.0f);
                    float3 skyLight = mix(f.fog.rgb * float3(0.82f,0.97f,1.0f), warmth, twilight*0.70f);
                    float ssr=1.0f-smoothstep(54.0f,96.0f,dist);
                    float3 pond=skyLight;
                    if(ssr>0.0f)pond=mix(skyLight,reflectScene(f,depth,radiance,p,reflected,skyLight),ssr);
                    color *= mix(float3(1.0f), float3(0.70f,1.12f,0.96f), fade*water);
                    color = mix(color, pond, fresnel * water * daylight * fade * (1.0f-0.50f*shade));
                    color += warmth * (specular * water * daylight * fade * (1.0f-shade) * 0.99f);
                    ao *= 1.0f-0.75f*water;
                    sun *= 1.0f-0.65f*water;
                }
            }
            float exposure = daylight * fade * smoothstep(0.045f, 0.34f, y);
            float3 diffuse = warmth * (0.34f + 0.18f*dusk) * sun * (1.0f - shade);
            // Keep pale terrain texture detail visible between moving shadows.
            diffuse *= 1.0f - 0.85f*smoothstep(0.52f,0.84f,y);
            float3 cool = float3(0.42f, 0.32f, 0.15f) * (0.22f*(1.0f-sun) + 0.86f*shade);
            color *= 1.0f + (diffuse - cool) * exposure;
            color *= 1.0f - ao * fade * float3(1.0f,0.98f,0.91f);
        }
        float haze = (1.0f - exp(-dist / (f.fog.w * 0.67f))) * f.sun.z;
        float3 air = mix(f.fog.rgb, float3(1.0f,0.57f,0.33f), twilight * (0.3f + 0.50f*facing));
        color = mix(color, air, haze * (0.035f + 0.10f * daylight + twilight*0.13f));
    } else {
        // Retain the game's sky, weather, moon, stars and texture packs.
        float horizon = pow(saturate(1.0f - abs(ray.y)), 4.0f);
        float3 skyTint = mix(float3(0.65f, 0.91f, 1.02f), float3(1.12f,1.04f,1.00f), horizon);
        color *= mix(float3(1.0f), skyTint, daylight);
        float3 sunset = mix(float3(0.49f,0.46f,0.71f), float3(1.0f,0.61f,0.38f),
                            saturate(horizon + facing * 0.55f));
        color = mix(color, sunset, twilight * (0.36f + 0.43f * facing) * smoothstep(0.07f,0.55f,y));
        color += warmth * daylight * (0.28f * pow(facing, 18.0f) + 0.41f * pow(facing, 240.0f));
        color += float3(0.015f,0.033f,0.060f) * night * (0.45f + horizon);
    }
    if (sunMap && facing > 0.40f && dist > 1.0f) {
        float beams = shafts(f, atlas, next, grid, ray, dist) * pow(facing, 5.0f);
        color += warmth * beams * daylight * sunFade * (0.14f + 0.13f * dusk) * saturate(1.0f-color);
    }
    float3 bloom = float3(glow.sample(bilinear, uv).rgb);
    color += bloom * 0.32f * saturate(1.0f - color);
    // Lift moonlit midtones, preserve unlit black and the brightest lamp pixels.
    float toe = (1.0f - smoothstep(0.03f, 0.42f, y)) * night;
    color += toe * color * float3(0.70f,0.76f,0.84f);
    color = mix(float3(dot(color, luma)), color, 1.05f - 0.25f*toe);
    color *= mix(float3(1.0f), float3(1.023f,1.007f,0.982f), daylight);
    color = saturate(color);
    color = mix(color, color * color * (3.0f - 2.0f * color), 0.102f);
    return half4(half3(color), scene.a);
}
