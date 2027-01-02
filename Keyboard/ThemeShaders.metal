// Theme scene shaders (typewriter/Christmas
// shared renderer). Precompiled into the
// keyboard extension's default.metallib at
// build time so the runtime never loads the
// Metal shader compiler frontend (device
// probe 2026-12-31: build->first frame
// +23MB, surfaces only ~4-5MB of it).
// MetalScene.swift keeps the same source as
// a fallback if the metallib fails to load;
// keep the two in sync.
#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float3 pos [[attribute(0)]];
    float3 normal [[attribute(1)]];
};
struct Instance {
    float4x4 model;
    float4 color;
    float4 params;
    float4 extra;
};
struct Uniforms {
    float4x4 viewProj;
    float4 lightDir;
    float4 fillDir;
    float4 camPos;
    float4 glyphAtlas;
};
struct VertexOut {
    float4 clip [[position]];
    float3 worldPos;
    float3 normal;
    float3 localPos;
    float4 color;
    float4 params;
    float metal;
};

vertex VertexOut twVertex(
    VertexIn in [[stage_in]],
    const device Instance *instances
        [[buffer(1)]],
    constant Uniforms &u [[buffer(2)]],
    uint iid [[instance_id]])
{
    Instance inst = instances[iid];
    float4 world = inst.model
        * float4(in.pos, 1.0);
    VertexOut out;
    out.clip = u.viewProj * world;
    out.worldPos = world.xyz;
    out.localPos = in.pos;
    float3x3 nm = float3x3(
        inst.model[0].xyz, inst.model[1].xyz,
        inst.model[2].xyz);
    out.normal = normalize(nm * in.normal);
    out.color = inst.color;
    out.params = inst.params;
    out.metal = inst.extra.x;
    return out;
}

fragment float4 twFragment(
    VertexOut in [[stage_in]],
    constant Uniforms &u [[buffer(2)]],
    texture2d<float> glyphTex [[texture(0)]])
{
    float alpha = in.color.a;
    if (in.params.z > 5.5) {
        // Glyph disc: sample the atlas cell
        // (index in params.w), tint by
        // material colour, shade lightly by
        // facing so characters wrap the
        // ball instead of floating flat.
        // Back/limb glyph discs face away:
        // discard instead of showing mirrored
        // fragments past the silhouette
        // (user 2027-01-02: one side floral).
        if (dot(normalize(in.normal),
                normalize(u.camPos.xyz
                    - in.worldPos)) <= 0.02) {
            discard_fragment();
        }
        constexpr sampler s(
            filter::linear,
            address::clamp_to_edge);
        float cols = max(u.glyphAtlas.x, 1.0);
        float rows = max(u.glyphAtlas.y, 1.0);
        float idx = floor(in.params.w + 0.5);
        float2 cell = float2(
            fmod(idx, cols), floor(idx / cols));
        float2 uv = (cell + float2(
            in.localPos.x * 0.5 + 0.5,
            0.5 - in.localPos.y * 0.5))
            / float2(cols, rows);
        float a = alpha
            * glyphTex.sample(s, uv).a;
        float3 n = normalize(in.normal);
        float face = 0.55 + 0.45 * max(
            dot(n, normalize(u.lightDir.xyz)),
            0.0);
        return float4(
            in.color.rgb * face * a, a);
    }
    if (in.params.z > 4.5) {
        // Wet melting snow: diffuse clamped
        // near white (never grey), strong
        // wet specular, fresnel pale-blue
        // translucent rim, sparse twinkle
        // drifting with params.w (time+phase).
        float3 n = normalize(in.normal);
        float3 l = normalize(u.lightDir.xyz);
        float3 v = normalize(
            u.camPos.xyz - in.worldPos);
        float diffuse = 0.93 + 0.07
            * max(dot(n, l), 0.0);
        float3 h = normalize(l + v);
        float spec = in.params.x
            * pow(max(dot(n, h), 0.0),
                  in.params.y);
        float fres = pow(1.0 - abs(dot(n, v)),
                         2.0);
        float2 cell = floor(in.worldPos.xy
            * 1.7);
        float hash = fract(sin(dot(cell,
            float2(12.9898, 78.233)))
            * 43758.5453);
        float tw = smoothstep(0.92, 1.0,
            sin(in.params.w * 2.6
                + hash * 39.0) * 0.5 + 0.5)
            * step(0.86, hash);
        float3 rgb = in.color.rgb * diffuse
            + spec + tw * 0.35
            + float3(0.62, 0.80, 1.0)
                * fres * 0.30;
        float a = alpha * (1.0 - fres * 0.35);
        return float4(rgb * a, a);
    }
    if (in.params.z > 3.5) {
        float d = length(in.localPos.xy);
        float a = alpha
            * smoothstep(1.0, 0.92, d);
        return float4(in.color.rgb * a, a);
    }
    if (in.params.z > 2.5) {
        // Point source (bulb in glass):
        // steep power falloff, bright at
        // the source, dead well inside the
        // rim -- contained light, never a
        // washed-out disc (user
        // 2026-12-31). Dither as below.
        float d = length(in.localPos.xy);
        float t = clamp(1.0 - d, 0.0, 1.0);
        float fall = pow(t, 2.1);
        float hash = fract(sin(dot(
            in.clip.xy,
            float2(12.9898, 78.233)))
            * 43758.5453);
        float a = alpha * fall
            + (hash - 0.5) / 255.0;
        a = clamp(a, 0.0, 1.0);
        return float4(in.color.rgb * a, a);
    }
    if (in.params.z > 1.5) {
        // Soft glow disc: plateau centre
        // (uniform through-light, not a
        // ring), smoothstep to zero at the
        // rim. 1/255 dither breaks the
        // concentric 8-bit banding rings
        // seen on device (2026-12-31).
        float d = length(in.localPos.xy);
        float t = clamp(1.0 - d * d, 0.0, 1.0);
        float fall = t * t * (3.0 - 2.0 * t);
        float hash = fract(sin(dot(
            in.clip.xy,
            float2(12.9898, 78.233)))
            * 43758.5453);
        float a = alpha * fall
            + (hash - 0.5) / 255.0;
        a = clamp(a, 0.0, 1.0);
        return float4(in.color.rgb * a, a);
    }
    if (in.params.z > 0.5) {
        return float4(in.color.rgb * alpha,
                      alpha);
    }
    float3 n = normalize(in.normal);
    float3 l = normalize(u.lightDir.xyz);
    float3 fill = normalize(u.fillDir.xyz);
    float3 v = normalize(
        u.camPos.xyz - in.worldPos);
    float diffuse = u.camPos.w
        + u.lightDir.w
            * max(dot(n, l), 0.0)
        + u.fillDir.w
            * max(dot(n, fill), 0.0);
    float3 h = normalize(l + v);
    float spec = in.params.x
        * pow(max(dot(n, h), 0.0),
              in.params.y);
    float3 rgb = in.color.rgb * diffuse
        + spec;
    if (in.metal > 0.001) {
        // Generic metal: analytic environment
        // reflection (dark floor, bright sky,
        // horizon band) tinted by base colour,
        // pack-controlled via material metal
        // 0..1. Diffuse-only silver read as
        // plastic grey on device
        // (2027-01-02).
        float3 r = reflect(-v, n);
        float band = smoothstep(
            -0.85, 0.95, r.y);
        float horizon = pow(
            1.0 - abs(r.y), 6.0) * 0.55;
        float3 env = mix(
            float3(0.10, 0.11, 0.13),
            float3(1.15, 1.16, 1.18), band)
            + horizon;
        float3 metalRgb = in.color.rgb * env
            + spec * 1.2;
        rgb = mix(rgb, metalRgb,
                  clamp(in.metal, 0.0, 1.0));
    }
    return float4(rgb * alpha, alpha);
}
