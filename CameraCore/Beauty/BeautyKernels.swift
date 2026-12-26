import CoreImage

/// Compiled on the device at first use, so building needs no separate Metal toolchain.
enum BeautyKernels {
    static let skin = kernels["beautySkin"] as? CIColorKernel
    static let skinMatch = kernels["beautySkinMatch"] as? CIColorKernel
    static let lighten = kernels["beautyLighten"] as? CIColorKernel
    static let steady = kernels["beautySteady"] as? CIColorKernel
    static let reshape = kernels["beautyReshape"] as? CIWarpKernel

    private static let kernels: [String: CIKernel] = {
        do {
            return Dictionary(uniqueKeysWithValues: try CIKernel.kernels(withMetalString: source).map { ($0.name, $0) })
        } catch {
            assertionFailure("Beauty kernels failed to compile: \(error)")
            return [:]
        }
    }()

    private static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    static float beautyLuma(float3 c) { return dot(c, float3(0.299, 0.587, 0.114)); }

    // original: the photo. low: blurred photo. reference: average nearby skin, premultiplied by mask.
    // Comparisons are relative to the person's own skin, so no tone is treated as the "right" one.
    [[stitchable]] float4 beautySkin(coreimage::sample_t original, coreimage::sample_t low,
                                     coreimage::sample_t reference, coreimage::sample_t mask,
                                     float smoothAmount) {
        if (mask.r <= 0.001 || reference.a <= 0.001) { return original; }
        float3 o = sqrt(max(original.rgb, 0.0));
        float3 l = sqrt(max(low.rgb, 0.0));
        float3 r = sqrt(max(reference.rgb / reference.a, 0.0));
        float lumaO = max(beautyLuma(o), 0.02);
        float lumaL = max(beautyLuma(l), 0.02);
        float lumaR = max(beautyLuma(r), 0.02);

        // Leave out hair, glasses, beards and teeth: too far from the surrounding skin.
        float lumaGap = abs(lumaL - lumaR) / lumaR;
        float colorGap = length(l / lumaL - r / lumaR);
        float skin = mask.r * (1.0 - smoothstep(0.35, 0.65, lumaGap)) * (1.0 - smoothstep(0.2, 0.45, colorGap));

        // Soften small differences, keep strong edges and a little natural texture.
        float3 detail = o - l;
        float edge = smoothstep(0.10, 0.28, abs(lumaO - lumaL) / lumaL);
        float3 result = l + detail * mix(1.0 - 0.7 * smoothAmount, 1.0, edge);

        // Even out blotches.
        result += (r * (lumaL / lumaR) - l) * 0.2 * smoothAmount;

        result = mix(o, result, skin);
        return float4(result * result, original.a);
    }

    // How much each pixel looks like this person's skin, so their neck and hands match their face.
    // face: average face color, premultiplied by mask. person: anyone in the photo. mask: this face.
    [[stitchable]] float4 beautySkinMatch(coreimage::sample_t low, coreimage::sample_t face,
                                          coreimage::sample_t person, coreimage::sample_t mask, float presence) {
        if (face.a <= 0.0005) { return float4(0.0, 0.0, 0.0, 1.0); }
        float3 l = sqrt(max(low.rgb, 0.0));
        float3 r = sqrt(max(face.rgb / face.a, 0.0));
        float lumaL = max(beautyLuma(l), 0.02), lumaR = max(beautyLuma(r), 0.02);
        float ratio = lumaL / lumaR;
        float brightness = smoothstep(0.35, 0.62, ratio) * (1.0 - smoothstep(1.7, 2.1, ratio));
        float color = 1.0 - smoothstep(0.22, 0.42, length(l / lumaL - r / lumaR));
        return float4(float3(max(person.r, mask.r) * brightness * color * presence), 1.0);
    }

    // Lifts skin along a curve that eases off near white, using blurred brightness so texture stays.
    // Lighter skin is also a little less saturated, so color eases off with it.
    [[stitchable]] float4 beautyLighten(coreimage::sample_t original, coreimage::sample_t low,
                                        coreimage::sample_t skin, float amount) {
        float a = amount * skin.r;
        if (a <= 0.001) { return original; }
        float3 o = sqrt(max(original.rgb, 0.0));
        float luma = clamp(beautyLuma(sqrt(max(low.rgb, 0.0))), 0.02, 1.0);
        float3 result = o * min(pow(luma, 1.0 / (1.0 + 0.9 * a)) / luma, 1.8);
        result = mix(result, float3(beautyLuma(result)), 0.22 * a);
        return float4(result * result, original.a);
    }

    // Small changes in the outline are noise and are averaged away; large ones are movement and show at once.
    [[stitchable]] float4 beautySteady(coreimage::sample_t now, coreimage::sample_t before) {
        float change = abs(now.r - before.r);
        return float4(float3(mix(before.r, now.r, mix(0.3, 1.0, smoothstep(0.12, 0.45, change)))), 1.0);
    }

    static float2 beautyEye(float2 p, float3 eye, float amount) {
        float2 d = p - eye.xy;
        float t = max(0.0, 1.0 - dot(d, d) / (eye.z * eye.z));
        return -d * amount * t * t;
    }

    // axes: origin and "across" direction. size: half widths, chin distance, direction of up.
    [[stitchable]] float2 beautyReshape(float4 axes, float4 size, float2 imageSize, float3 eyeA, float3 eyeB,
                                        float slim, float eyes, coreimage::destination dest) {
        float2 p = dest.coord();
        float2 across = axes.zw;
        float2 up = float2(-across.y, across.x) * size.w;
        float2 d = p - axes.xy;
        float x = dot(d, across);
        float halfWidth = x >= 0.0 ? size.x : size.y;
        float nx = abs(x) / halfWidth;
        float ny = dot(d, up) / size.z;

        float side = smoothstep(0.1, 0.95, nx) * (1.0 - smoothstep(1.0, 1.9, nx));
        float height = smoothstep(-1.5, -0.85, ny) * (1.0 - smoothstep(-0.4, 0.1, ny));
        float2 shift = across * x * slim * side * height;
        shift += beautyEye(p, eyeA, eyes) + beautyEye(p, eyeB, eyes);
        return clamp(p + shift, float2(0.5), imageSize - 0.5);
    }
    """
}
