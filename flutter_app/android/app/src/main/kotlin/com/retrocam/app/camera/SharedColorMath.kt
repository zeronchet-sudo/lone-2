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
"""
}
