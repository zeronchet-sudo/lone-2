package com.retrocam.app.camera

import android.opengl.GLES30

/**
 * Phase 2: 独立老数码相机（CCD）成像管线（MIT 净室实现）。
 *
 * 核心物理特征（与胶片的宽容肩部截然不同）：
 *   sRGB -> Linear -> 曝光 -> 通道饱和/CMYG 风格色彩矩阵
 *   -> 局部 Blooming（高亮溢出泛白）-> 紫边微弱色散
 *   -> 短膝硬高光裁切（Short-knee hard clip）-> Linear -> sRGB
 *   -> 早期 ISP 亮度锐化（Oversharpen）-> 暗部数码传感器噪点
 *
 * 覆盖 lone 的全部 4 款 CCD 相机：
 *   lone_ccd_04  -> ixus_2004      (Canon IXUS 风格：冷青高光、清脆锐化)
 *   lone_ccd_pro -> cybershot_2005 (Sony Cyber-shot 风格：浓郁暖调、红绿饱满)
 *   d_classic    -> finepix_2003   (Fujifilm FinePix 风格：通透肤色、微翡翠)
 *   grd_r        -> exilim_2006    (Casio Exilim 风格：高反差街拍、脆利颗粒)
 */
object CcdPipeline {

    data class CcdProfile(
        val id: String,
        val displayName: String,
        val expEv: Float,
        val contrast: Float,
        val saturation: Float,
        val clipKnee: Float,
        val bloom: Float,
        val purpleFringe: Float,
        val sharpen: Float,
        val noise: Float,
        val matrixRowMajor: FloatArray,
        val shadowBias: FloatArray,
        val highlightTint: FloatArray
    )

    val IXUS_2004 = CcdProfile(
        id = "ixus_2004",
        displayName = "IXUS 2004",
        expEv = 0.081f,
        contrast = 1.080f,
        saturation = 1.109f,
        clipKnee = 0.844f,
        bloom = 0.10f,
        purpleFringe = 0.10f,
        sharpen = 0.30f,
        noise = 0.018f,
        matrixRowMajor = floatArrayOf(
            0.991f, -0.020f, 0.005f,
            -0.020f, 1.047f, 0.015f,
            0.005f, 0.045f, 1.086f
        ),
        shadowBias = floatArrayOf(-0.003f, 0.004f, 0.010f),
        highlightTint = floatArrayOf(0.966f, 1.000f, 1.047f)
    )

    val CYBERSHOT_2005 = CcdProfile(
        id = "cybershot_2005",
        displayName = "Cyber-shot 2005",
        expEv = 0.075f,
        contrast = 1.121f,
        saturation = 1.242f,
        clipKnee = 0.850f,
        bloom = 0.12f,
        purpleFringe = 0.08f,
        sharpen = 0.28f,
        noise = 0.014f,
        matrixRowMajor = floatArrayOf(
            1.093f, -0.020f, -0.013f,
            -0.010f, 1.047f, -0.003f,
            -0.013f, 0.015f, 0.999f
        ),
        shadowBias = floatArrayOf(0.003f, 0.001f, 0.001f),
        highlightTint = floatArrayOf(1.025f, 1.002f, 0.974f)
    )

    val FINEPIX_2003 = CcdProfile(
        id = "finepix_2003",
        displayName = "FinePix 2003",
        expEv = 0.054f,
        contrast = 1.032f,
        saturation = 1.137f,
        clipKnee = 0.873f,
        bloom = 0.08f,
        purpleFringe = 0.08f,
        sharpen = 0.24f,
        noise = 0.018f,
        matrixRowMajor = floatArrayOf(
            1.012f, -0.023f, 0.003f,
            -0.023f, 1.095f, -0.010f,
            0.000f, 0.026f, 1.000f
        ),
        shadowBias = floatArrayOf(-0.002f, 0.006f, 0.004f),
        highlightTint = floatArrayOf(0.984f, 1.020f, 0.996f)
    )

    val EXILIM_2006 = CcdProfile(
        id = "exilim_2006",
        displayName = "Exilim 2006",
        expEv = -0.032f,
        contrast = 1.218f,
        saturation = 1.010f,
        clipKnee = 0.814f,
        bloom = 0.08f,
        purpleFringe = 0.08f,
        sharpen = 0.34f,
        noise = 0.022f,
        matrixRowMajor = floatArrayOf(
            1.054f, -0.040f, 0.000f,
            -0.030f, 1.034f, 0.000f,
            0.013f, 0.000f, 1.040f
        ),
        shadowBias = floatArrayOf(0.000f, 0.000f, 0.003f),
        highlightTint = floatArrayOf(1.012f, 1.003f, 1.011f)
    )

    private val CAMERA_TO_PROFILE: Map<String, CcdProfile> = mapOf(
        "lone_ccd_04"  to IXUS_2004,
        "lone_ccd_pro" to CYBERSHOT_2005,
        "d_classic"    to FINEPIX_2003,
        "grd_r"        to EXILIM_2006
    )

    fun resolveProfile(cameraId: String?): CcdProfile? {
        if (cameraId.isNullOrEmpty()) return null
        return CAMERA_TO_PROFILE[cameraId]
    }

    val GLSL_STAGE: String = """
// ── CcdPipeline (Phase 2 独立老数码 CCD 管线, MIT 净室实现) ──────────────────
uniform float uCcdPipelineEnabled;
uniform float uCcdExpEv;
uniform float uCcdContrast;
uniform float uCcdSaturation;
uniform float uCcdClipKnee;
uniform float uCcdBloom;
uniform float uCcdPurpleFringe;
uniform float uCcdSharpen;
uniform float uCcdNoise;
uniform mat3  uCcdMatrix;
uniform vec3  uCcdShadowBias;
uniform vec3  uCcdHighlightTint;

// 短膝硬高光裁切（典型老 CCD 传感器饱和特征）
vec3 loneCcdHardClip(vec3 c, float knee) {
    vec3 k = vec3(clamp(knee, 0.65, 0.94));
    vec3 over = max(c - k, vec3(0.0));
    vec3 rem = max(vec3(1.0) - k, vec3(0.001));
    // 快速压缩至硬白点，避免平滑的长胶片肩部
    vec3 comp = k + rem * (over / (over + rem * 0.42));
    return clamp(mix(c, comp, step(k, c)), 0.0, 1.0);
}

vec3 applyCcdLinearPipeline(
    vec3 srgbInput,
    vec2 uv,
    sampler2D srcTex,
    vec2 texelSize,
    float timeSeed,
    float extraExpEv
) {
    // 1. sRGB -> Linear + 合并曝光（避免管线入口前过早 clamp 截断高光）
    vec3 lin = loneSrgbToLinear(srgbInput) * pow(2.0, uCcdExpEv + extraExpEv);

    // 2. CCD / CMYG 风格通道串扰矩阵
    lin = max(vec3(0.0), uCcdMatrix * lin);

    // 3. 局部 Blooming（高亮泛白溢出）
    if (uCcdBloom > 0.005) {
        float rPx = 3.5;
        vec3 bAcc = vec3(0.0);
        float wSum = 0.0;
        for (int ix = -1; ix <= 1; ix++) {
            for (int iy = -1; iy <= 1; iy++) {
                if (ix == 0 && iy == 0) continue;
                vec2 sUv = clamp(uv + vec2(float(ix), float(iy)) * texelSize * rPx, 0.0, 1.0);
                vec3 sLin = loneSrgbToLinear(texture(srcTex, sUv).rgb);
                float sLum = dot(sLin, vec3(0.2126, 0.7152, 0.0722));
                float mask = smoothstep(uCcdClipKnee - 0.14, 1.0, sLum);
                float w = (ix == 0 || iy == 0) ? 1.5 : 1.0;
                bAcc += sLin * mask * w;
                wSum += w;
            }
        }
        lin += (bAcc / max(wSum, 1.0)) * (uCcdBloom * 0.55);
    }

    // 4. 高反差边缘微弱紫边（老小底镜头常见像差）
    if (uCcdPurpleFringe > 0.005) {
        float lumC = dot(loneSrgbToLinear(texture(srcTex, uv).rgb), vec3(0.2126, 0.7152, 0.0722));
        float lumR = dot(loneSrgbToLinear(texture(srcTex, clamp(uv + vec2(texelSize.x * 2.0, 0.0), 0.0, 1.0)).rgb), vec3(0.2126, 0.7152, 0.0722));
        float lumL = dot(loneSrgbToLinear(texture(srcTex, clamp(uv - vec2(texelSize.x * 2.0, 0.0), 0.0, 1.0)).rgb), vec3(0.2126, 0.7152, 0.0722));
        float edge = clamp(abs(lumR - lumL) * 4.5, 0.0, 1.0) * smoothstep(0.45, 0.90, max(max(lumC, lumR), lumL));
        float fringe = edge * uCcdPurpleFringe * 0.18;
        lin.r += fringe * 0.85;
        lin.b += fringe * 1.15;
    }

    // 5. 高光偏色 + 暗部偏置 + 短膝硬高光裁切
    lin = clamp(lin * uCcdHighlightTint + uCcdShadowBias * (vec3(1.0) - clamp(lin, 0.0, 1.0)), 0.0, 4.0);
    lin = loneCcdHardClip(lin, uCcdClipKnee);

    // 6. Linear -> sRGB，做早期 ISP 对比度与通道饱和
    vec3 outSrgb = loneLinearToSrgb(lin);
    outSrgb = clamp((outSrgb - vec3(0.5)) * uCcdContrast + vec3(0.5), 0.0, 1.0);
    float luma = dot(outSrgb, vec3(0.2126, 0.7152, 0.0722));
    outSrgb = clamp(mix(vec3(luma), outSrgb, uCcdSaturation), 0.0, 1.0);

    // 7. 早期数码 ISP 亮度过锐化（Oversharpen）
    if (uCcdSharpen > 0.005) {
        vec3 blur = (
            texture(srcTex, clamp(uv + vec2( texelSize.x, 0.0), 0.0, 1.0)).rgb +
            texture(srcTex, clamp(uv + vec2(-texelSize.x, 0.0), 0.0, 1.0)).rgb +
            texture(srcTex, clamp(uv + vec2(0.0,  texelSize.y), 0.0, 1.0)).rgb +
            texture(srcTex, clamp(uv + vec2(0.0, -texelSize.y), 0.0, 1.0)).rgb
        ) * 0.25;
        float detail = dot(texture(srcTex, uv).rgb - blur, vec3(0.2126, 0.7152, 0.0722));
        outSrgb = clamp(outSrgb + vec3(detail * uCcdSharpen * 0.55), 0.0, 1.0);
    }

    // 8. 暗部数码传感器噪点（亮度 + 轻微色度杂点）
    if (uCcdNoise > 0.001) {
        float shadowW = mix(1.0, 0.20, smoothstep(0.05, 0.65, luma));
        float nL = loneGrainHash(gl_FragCoord.xy, timeSeed) * uCcdNoise * shadowW;
        float nR = loneGrainHash(gl_FragCoord.xy + vec2(17.0, 31.0), timeSeed) * uCcdNoise * 0.45 * shadowW;
        float nB = loneGrainHash(gl_FragCoord.xy + vec2(53.0, 11.0), timeSeed) * uCcdNoise * 0.45 * shadowW;
        outSrgb = clamp(outSrgb + vec3(nL + nR, nL, nL + nB), 0.0, 1.0);
    }

    return outSrgb;
}
"""

    class UniformHandles {
        private var uEnabled = -1
        private var uExpEv = -1
        private var uContrast = -1
        private var uSaturation = -1
        private var uClipKnee = -1
        private var uBloom = -1
        private var uPurpleFringe = -1
        private var uSharpen = -1
        private var uNoise = -1
        private var uMatrix = -1
        private var uShadowBias = -1
        private var uHighlightTint = -1

        fun bind(programId: Int) {
            uEnabled = GLES30.glGetUniformLocation(programId, "uCcdPipelineEnabled")
            uExpEv = GLES30.glGetUniformLocation(programId, "uCcdExpEv")
            uContrast = GLES30.glGetUniformLocation(programId, "uCcdContrast")
            uSaturation = GLES30.glGetUniformLocation(programId, "uCcdSaturation")
            uClipKnee = GLES30.glGetUniformLocation(programId, "uCcdClipKnee")
            uBloom = GLES30.glGetUniformLocation(programId, "uCcdBloom")
            uPurpleFringe = GLES30.glGetUniformLocation(programId, "uCcdPurpleFringe")
            uSharpen = GLES30.glGetUniformLocation(programId, "uCcdSharpen")
            uNoise = GLES30.glGetUniformLocation(programId, "uCcdNoise")
            uMatrix = GLES30.glGetUniformLocation(programId, "uCcdMatrix")
            uShadowBias = GLES30.glGetUniformLocation(programId, "uCcdShadowBias")
            uHighlightTint = GLES30.glGetUniformLocation(programId, "uCcdHighlightTint")
        }

        fun upload(profile: CcdProfile?) {
            if (uEnabled < 0) return
            if (profile == null) {
                GLES30.glUniform1f(uEnabled, 0.0f)
                return
            }
            GLES30.glUniform1f(uEnabled, 1.0f)
            GLES30.glUniform1f(uExpEv, profile.expEv)
            GLES30.glUniform1f(uContrast, profile.contrast)
            GLES30.glUniform1f(uSaturation, profile.saturation)
            GLES30.glUniform1f(uClipKnee, profile.clipKnee)
            GLES30.glUniform1f(uBloom, profile.bloom)
            GLES30.glUniform1f(uPurpleFringe, profile.purpleFringe)
            GLES30.glUniform1f(uSharpen, profile.sharpen)
            GLES30.glUniform1f(uNoise, profile.noise)
            val m = profile.matrixRowMajor
            val colMajor = floatArrayOf(
                m[0], m[3], m[6],
                m[1], m[4], m[7],
                m[2], m[5], m[8]
            )
            GLES30.glUniformMatrix3fv(uMatrix, 1, false, colMajor, 0)
            GLES30.glUniform3fv(uShadowBias, 1, profile.shadowBias, 0)
            GLES30.glUniform3fv(uHighlightTint, 1, profile.highlightTint, 0)
        }
    }
}
