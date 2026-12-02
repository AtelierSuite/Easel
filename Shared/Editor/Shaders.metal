#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Each pixel at full opacity, its colour as it was before being faded:
/// what layers clipped to a base mix with on the canvas, before the base's
/// own transparency is put back over them all.
[[ stitchable ]] half4 opaqueColor(float2 position, half4 color) {
    if (color.a <= 0.0h) {
        return half4(0.0h, 0.0h, 0.0h, 1.0h);
    }
    return half4(color.rgb / color.a, 1.0h);
}

/// A colour, each channel 0...1, looked up in a `ColorCube`. With
/// `nearest`, the nearest of the cube's colours, for filters with hard steps.
static half3 cubeLookUp(float3 color, texture2d<half> cube, float size, float nearest) {
    float3 rgb = clamp(color, 0.0, 1.0) * (size - 1.0);
    float width = size * size;
    if (nearest > 0.5) {
        constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);
        float3 index = round(rgb);
        float2 at = float2((index.b * size + index.r + 0.5) / width, (index.g + 0.5) / size);
        return cube.sample(point, at).rgb;
    }
    float blue = floor(rgb.b);
    float nextBlue = min(blue + 1.0, size - 1.0);
    float along = rgb.b - blue;
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    // Within a slice, red and green are interpolated by the sampler;
    // between slices, by hand.
    float2 lower = float2((blue * size + rgb.r + 0.5) / width, (rgb.g + 0.5) / size);
    float2 upper = float2((nextBlue * size + rgb.r + 0.5) / width, (rgb.g + 0.5) / size);
    return mix(cube.sample(linear, lower).rgb, cube.sample(linear, upper).rgb, half(along));
}

/// Each pixel's colour looked up in a `ColorCube`: what an adjustment
/// layer makes of the layers beneath it, on the canvas, while a stroke is
/// on its way into its mask.
[[ stitchable ]] half4 colorCube(float2 position, half4 color, texture2d<half> cube, float size, float nearest) {
    if (color.a <= 0.0h) {
        return color;
    }
    return half4(cubeLookUp(float3(color.rgb / color.a), cube, size, nearest) * color.a, color.a);
}

// The blend modes SwiftUI has no match for, as `BlendModes` in Swift mixes
// them; the numbers are `BlendModes.Custom`'s.

static float burnChannel(float b, float s) {
    return b >= 1.0 ? 1.0 : s <= 0.0 ? 0.0 : max(1.0 - (1.0 - b) / s, 0.0);
}

static float dodgeChannel(float b, float s) {
    return b <= 0.0 ? 0.0 : s >= 1.0 ? 1.0 : min(b / (1.0 - s), 1.0);
}

static float blendChannel(int mode, float b, float s) {
    switch (mode) {
    case 3: return s <= 0.5 ? burnChannel(b, 2.0 * s) : dodgeChannel(b, 2.0 * s - 1.0);
    case 4: return clamp(b + 2.0 * s - 1.0, 0.0, 1.0);
    case 5: return s <= 0.5 ? min(b, 2.0 * s) : max(b, 2.0 * s - 1.0);
    case 6: return b + s >= 1.0 - 1e-4 ? 1.0 : 0.0;
    case 7: return max(b - s, 0.0);
    case 8: return s <= 0.0 ? (b <= 0.0 ? 0.0 : 1.0) : min(b / s, 1.0);
    default: return s;
    }
}

static float dissolveThreshold(int x, int y) {
    uint hash = uint(x) * 0x8DA6B343u ^ uint(y) * 0xD8163841u;
    hash = (hash ^ (hash >> 13)) * 0x5BD1E995u;
    hash ^= hash >> 15;
    return float(hash & 0xFFFFu) / 65536.0;
}

/// A layer mixed over what is beneath it on the canvas. The view drawn is
/// twice as wide as the canvas's: what is beneath on the left, the layer on
/// the right, so both can be read here; the left half shows the result.
/// `origin` and `scale` place the canvas, so dissolve picks the same
/// pixels as when the picture is exported.
[[ stitchable ]] half4 blendLayers(float2 position, SwiftUI::Layer layer, float width, float mode, float2 origin, float scale) {
    if (position.x >= width) {
        return half4(0.0h);
    }
    float4 below = float4(layer.sample(position));
    float4 above = float4(layer.sample(position + float2(width, 0.0)));
    int kind = int(mode);
    float sa = above.a;
    if (sa <= 0.0) {
        return half4(below);
    }
    float3 s = above.rgb / sa;
    if (kind == 0) {
        float2 pixel = floor((position - origin) / scale);
        if (sa <= dissolveThreshold(int(pixel.x), int(pixel.y))) {
            return half4(below);
        }
        return half4(float4(s, 1.0));
    }
    float ba = below.a;
    float3 b = ba > 0.0 ? below.rgb / ba : float3(0.0);
    float3 mixed = s;
    if (kind == 1) {
        mixed = (b.r + b.g + b.b) <= (s.r + s.g + s.b) ? b : s;
    } else if (kind == 2) {
        mixed = (b.r + b.g + b.b) >= (s.r + s.g + s.b) ? b : s;
    } else {
        mixed = float3(blendChannel(kind, b.r, s.r), blendChannel(kind, b.g, s.g), blendChannel(kind, b.b, s.b));
    }
    float3 result = (1.0 - ba) * sa * s + (1.0 - sa) * ba * b + sa * ba * mixed;
    return half4(float4(clamp(result, 0.0, 1.0), sa + ba * (1.0 - sa)));
}

static float screenChannel(float b, float s) {
    return b + s - b * s;
}

static float hardLightChannel(float b, float s) {
    return s <= 0.5 ? b * 2.0 * s : screenChannel(b, 2.0 * s - 1.0);
}

static float softLightChannel(float b, float s) {
    if (s <= 0.5) {
        return b - (1.0 - 2.0 * s) * b * (1.0 - b);
    }
    float d = b <= 0.25 ? ((16.0 * b - 12.0) * b + 4.0) * b : sqrt(b);
    return b + (2.0 * s - 1.0) * (d - b);
}

static float luminance(float3 c) {
    return dot(c, float3(0.3, 0.59, 0.11));
}

static float3 withLuminance(float3 c, float l) {
    c += l - luminance(c);
    float lum = luminance(c);
    float low = min(c.r, min(c.g, c.b));
    float high = max(c.r, max(c.g, c.b));
    if (low < 0.0) {
        c = lum + (c - lum) * lum / max(lum - low, 1e-6);
    }
    if (high > 1.0) {
        c = lum + (c - lum) * (1.0 - lum) / max(high - lum, 1e-6);
    }
    return c;
}

static float saturationOf(float3 c) {
    return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b));
}

static float3 withSaturation(float3 c, float s) {
    float low = min(c.r, min(c.g, c.b));
    float high = max(c.r, max(c.g, c.b));
    return high > low ? (c - low) * s / (high - low) : float3(0.0);
}

/// `s` mixed over an opaque `b` in a blend mode: below 100 the modes of
/// `BlendModes.Custom`, from 100 those SwiftUI has, as `CanvasView` numbers them.
static float3 blendColors(int mode, float3 b, float3 s) {
    switch (mode) {
    case 1: return (b.r + b.g + b.b) <= (s.r + s.g + s.b) ? b : s;
    case 2: return (b.r + b.g + b.b) >= (s.r + s.g + s.b) ? b : s;
    case 3: case 4: case 5: case 6: case 7: case 8:
        return float3(blendChannel(mode, b.r, s.r), blendChannel(mode, b.g, s.g), blendChannel(mode, b.b, s.b));
    case 101: return b * s;
    case 102: return b + s - b * s;
    case 103: return float3(hardLightChannel(s.r, b.r), hardLightChannel(s.g, b.g), hardLightChannel(s.b, b.b));
    case 104: return min(b, s);
    case 105: return max(b, s);
    case 106: return float3(dodgeChannel(b.r, s.r), dodgeChannel(b.g, s.g), dodgeChannel(b.b, s.b));
    case 107: return float3(burnChannel(b.r, s.r), burnChannel(b.g, s.g), burnChannel(b.b, s.b));
    case 108: return float3(softLightChannel(b.r, s.r), softLightChannel(b.g, s.g), softLightChannel(b.b, s.b));
    case 109: return float3(hardLightChannel(b.r, s.r), hardLightChannel(b.g, s.g), hardLightChannel(b.b, s.b));
    case 110: return abs(b - s);
    case 111: return b + s - 2.0 * b * s;
    case 112: return withLuminance(withSaturation(s, saturationOf(b)), luminance(b));
    case 113: return withLuminance(withSaturation(b, saturationOf(s)), luminance(b));
    case 114: return withLuminance(s, luminance(b));
    case 115: return withLuminance(b, luminance(s));
    case 116: return max(b + s - 1.0, 0.0);
    case 117: return min(b + s, 1.0);
    default: return s;
    }
}

/// What an adjustment layer makes of the layers beneath it, in one pass
/// over them, so what is beneath is drawn only once however many
/// adjustments are stacked. The mask is read from `mask`, which `toMask`
/// (a 2×3 matrix, as `CGAffineTransform` lays it out) places: each point of
/// the view to where it falls on the mask, 0...1 across. As when exporting,
/// the mixing is done on what is beneath made opaque, and its transparency
/// put back after, so the adjustment never makes it more solid.
[[ stitchable ]] half4 adjustLayers(
    float2 position, half4 color, texture2d<half> cube, float size, float nearest,
    texture2d<half> mask, float hasMask, float4 toMask, float2 toMaskOffset,
    float opacity, float mode, float2 origin, float scale
) {
    if (color.a <= 0.0h) {
        return half4(0.0h);
    }
    float strength = opacity;
    if (hasMask > 0.5) {
        float2 at = float2(
            toMask.x * position.x + toMask.z * position.y + toMaskOffset.x,
            toMask.y * position.x + toMask.w * position.y + toMaskOffset.y
        );
        if (at.x < 0.0 || at.y < 0.0 || at.x > 1.0 || at.y > 1.0) {
            strength = 0.0;
        } else {
            constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
            strength *= float(mask.sample(linear, at).a);
        }
    }
    float alpha = float(color.a);
    float3 b = clamp(float3(color.rgb) / alpha, 0.0, 1.0);
    float3 s = float3(cubeLookUp(b, cube, size, nearest));
    int kind = int(mode);
    float3 result;
    if (kind == 0) {
        float2 pixel = floor((position - origin) / scale);
        result = strength > dissolveThreshold(int(pixel.x), int(pixel.y)) ? s : b;
    } else {
        result = mix(b, clamp(blendColors(kind, b, s), 0.0, 1.0), strength);
    }
    return half4(float4(clamp(result, 0.0, 1.0) * alpha, alpha));
}
