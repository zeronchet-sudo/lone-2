package com.retrocam.app.camera

/**
 * 共享色彩管理与基础光学数学库（MIT 净室实现）。
 * 被 Film / CCD / Instant 三条独立管线以及实时预览（CameraGLRenderer）
 * 和最终成片（CaptureGLProcessor）共同复用，保证预览与成片数学一致。
 */
object SharedColorMath {

    enum class PipelineType {
        LEGACY,
        FILM,
        CCD,
        INSTANT
    }

    /**
     * 共享 GLSL ES 3.0 基础函数（使用 lone* 前缀避免与旧着色器符号冲突）。
     */
    val GLSL_HELPERS: String = """
// ── SharedColorMath (MIT 净室实现) ─────────────────────────────────────────
vec3 loneSrgbToLinear(vec3 c) {
    vec3 clamped = clamp(c, 0.0, 1.0);
    vec3 low = clamped / 12.92;
    vec3 high = pow((clamped + vec3(0.055)) / 1.055, vec3(2.4));
    return mix(high, low, step(clamped, vec3(0.04045)));
}

vec3 loneLinearToSrgb(vec3 c) {
    vec3 clamped = clamp(c, 0.0, 1.0);
    vec3 low = clamped * 12.92;
    vec3 high = 1.055 * pow(max(clamped, vec3(0.0)), vec3(1.0 / 2.4)) - vec3(0.055);
    return mix(high, low, step(clamped, vec3(0.0031308)));
}

// H&D 特性密度曲线（线性光域）：趾部抬升 + 乳剂反差 + C1 连续软白点肩部映射
float loneHdCurve(float x, float gammaVal, float shoulder, float toeLift) {
    float v = max(0.0, x);
    float y = pow(v + 1e-6, gammaVal);
    float s = max(0.0, shoulder);
    if (s > 0.001) {
        float k = 1.0 + s * 1.45;
        float invK2 = 1.0 / (k * k);
        float num = y * (1.0 + y * invK2);
        float den = 1.0 + y * s * 0.92;
        float ref = min((1.0 + invK2) / (1.0 + s * 0.92), 1.0);
        y = (num / den) / max(ref, 1e-4);
        if (y > 0.86) {
            float u = (y - 0.86) / 0.14;
            float p = clamp(1.30 - 0.45 * s, 0.95, 1.60);
            y = 0.86 + 0.14 * u / pow(1.0 + pow(u, p), 1.0 / p);
        }
    }
    return clamp(toeLift + y * (1.0 - toeLift), 0.0, 1.0);
}

// 无周期伪随机银盐颗粒噪声
float loneGrainHash(vec2 p, float t) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031 + t * 0.017);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z) - 0.5;
}

// 中间调颗粒权重（中间调最强，极暗与纸白收敛）
float loneMidtoneGrainWeight(float lum) {
    return max(0.15, 4.0 * lum * (1.0 - lum));
}

// ── Color System 2.0 轻量 Oklab / OkLCh 与肤色保护记忆色工具（MIT 净室实现） ──
vec3 loneLinearSrgbToOklab(vec3 c) {
    vec3 v = max(c, vec3(0.0));
    float l = 0.4122214708 * v.r + 0.5363325363 * v.g + 0.0514459929 * v.b;
    float m = 0.2119034982 * v.r + 0.6806995451 * v.g + 0.1073969566 * v.b;
    float s = 0.0883024619 * v.r + 0.2817188376 * v.g + 0.6299787005 * v.b;

    float l_ = pow(max(l, 0.0), 1.0 / 3.0);
    float m_ = pow(max(m, 0.0), 1.0 / 3.0);
    float s_ = pow(max(s, 0.0), 1.0 / 3.0);

    return vec3(
        0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
        1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
        0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
    );
}

vec3 loneOklabToLinearSrgb(vec3 lab) {
    float l_ = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z;
    float m_ = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z;
    float s_ = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z;

    float l = l_ * l_ * l_;
    float m = m_ * m_ * m_;
    float s = s_ * s_ * s_;

    return max(vec3(
        +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
    ), vec3(0.0));
}

float loneHueDistRad(float a, float b) {
    float d = abs(a - b);
    return min(d, 6.28318530718 - d);
}

vec3 loneApplyOklabStyle(
    vec3 linInput,
    float densityBoost,
    float chromaScale,
    vec3 hueShifts,
    vec3 chromaScales
) {
    vec3 lab = loneLinearSrgbToOklab(linInput);
    float L = clamp(lab.x, 0.0, 2.0);
    float C = length(lab.yz);
    if (C < 1e-4) {
        return max(linInput, vec3(0.0));
    }
    float h = atan(lab.z, lab.y);

    // 肤色保护权重（Oklab 色相约 0.92 rad，避免浓郁红/绿/蓝污染肤色）
    float dSkin = loneHueDistRad(h, 0.92);
    float skinProtect = 1.0 - 0.72 * exp(-(dSkin * dSkin) / (0.28 * 0.28));

    // 红(0.45) / 绿(2.45) / 蓝(-1.95) 软分段权重
    float dR = loneHueDistRad(h, 0.45);
    float dG = loneHueDistRad(h, 2.45);
    float dB = loneHueDistRad(h, -1.95);
    float wR = exp(-(dR * dR) / (0.48 * 0.48)) * skinProtect;
    float wG = exp(-(dG * dG) / (0.58 * 0.58)) * skinProtect;
    float wB = exp(-(dB * dB) / (0.58 * 0.58)) * skinProtect;

    // 色相微调
    h += wR * hueShifts.x + wG * hueShifts.y + wB * hueShifts.z;

    // 中间调 Color Density（保护高光与深暗部）
    float midL = clamp(L, 0.0, 1.0);
    float midW = 4.0 * midL * (1.0 - midL);
    float cMult = mix(1.0, chromaScale, 0.45 + 0.55 * skinProtect);
    cMult *= (1.0 + densityBoost * midW * (0.40 + 0.60 * skinProtect));
    cMult *= (1.0 + wR * (chromaScales.x - 1.0) + wG * (chromaScales.y - 1.0) + wB * (chromaScales.z - 1.0));

    float newC = max(0.0, C * cMult);
    // 温和色域软压，防止极高饱和在转回 Linear sRGB 时断层
    newC = newC / (1.0 + max(newC - 0.26, 0.0) * 1.4);

    vec3 outLab = vec3(lab.x, newC * cos(h), newC * sin(h));
    return loneOklabToLinearSrgb(outLab);
}
"""
}
