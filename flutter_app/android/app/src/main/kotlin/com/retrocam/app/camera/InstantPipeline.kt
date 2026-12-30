package com.retrocam.app.camera

import android.opengl.GLES30

/**
 * Phase 3: 独立拍立得/即时显影成像管线（MIT 净室实现）。
 *
 * 重点模拟即时显影体系的化学显影响应与光学特征（而非普通胶片加白框）：
 *   sRGB -> Linear -> 窄宽容度曝光 -> 即时染料色彩偏移矩阵
 *   -> 轻度显影柔化 -> 奶白高趾部 H&D 曲线 -> 化学显影边缘暗角/微暖偏色
 *   -> Linear -> sRGB -> 细微染料云颗粒
 *
 * 注意：绝不添加任何外圈白底/白边，保留干净满幅输出。
 *
 * 覆盖 lone 的全部 4 款即时成像相机：
 *   lone_inst_sq   -> instax_square (Instax Square：通透柔粉、轻盈高光)
 *   lone_inst_mini -> instax_mini   (Instax Mini：清冷青白、利落中调)
 *   inst_c         -> polaroid_600  (Polaroid 600：奶油暖高光、复古青灰暗部)
 *   inst_sqc       -> sx70          (Polaroid SX-70：暖金琥珀、浓郁复古暗角)
 */
object InstantPipeline {

    data class InstantProfile(
        val id: String,
        val displayName: String,
        val expEv: Float,
        val gamma: Float,
        val shoulder: Float,
        val toeLift: Float,
        val softness: Float,
        val vignette: Float,
        val chemWarmCorner: Float,
        val grain: Float,
        val matrixRowMajor: FloatArray,
        val shadowTint: FloatArray,
        val highlightTint: FloatArray
    )

    val INSTAX_SQUARE = InstantProfile(
        id = "instax_square",
        displayName = "Instax Square",
        expEv = 0.22f,
        gamma = 0.94f,
        shoulder = 0.34f,
        toeLift = 0.018f,
        softness = 0.06f,
        vignette = 0.14f,
        chemWarmCorner = 0.015f,
        grain = 0.10f,
        matrixRowMajor = floatArrayOf(
            1.06f,  0.01f,  0.02f,
           -0.02f,  0.97f,  0.02f,
            0.02f,  0.02f,  1.04f
        ),
        shadowTint = floatArrayOf(0.012f, 0.004f, 0.018f),
        highlightTint = floatArrayOf(1.055f, 0.975f, 1.025f)
    )

    val INSTAX_MINI = InstantProfile(
        id = "instax_mini",
        displayName = "Instax Mini",
        expEv = 0.16f,
        gamma = 1.04f,
        shoulder = 0.28f,
        toeLift = 0.014f,
        softness = 0.05f,
        vignette = 0.12f,
        chemWarmCorner = 0.008f,
        grain = 0.11f,
        matrixRowMajor = floatArrayOf(
            0.91f,  0.00f,  0.04f,
           -0.01f,  1.06f,  0.03f,
            0.02f,  0.05f,  1.14f
        ),
        shadowTint = floatArrayOf(-0.002f, 0.014f, 0.026f),
        highlightTint = floatArrayOf(0.935f, 1.025f, 1.075f)
    )

    val POLAROID_600 = InstantProfile(
        id = "polaroid_600",
        displayName = "Polaroid 600",
        expEv = 0.06f,
        gamma = 1.10f,
        shoulder = 0.38f,
        toeLift = 0.022f,
        softness = 0.09f,
        vignette = 0.30f,
        chemWarmCorner = 0.045f,
        grain = 0.12f,
        matrixRowMajor = floatArrayOf(
            1.09f,  0.02f, -0.02f,
           -0.01f,  1.02f,  0.01f,
           -0.02f,  0.03f,  0.89f
        ),
        shadowTint = floatArrayOf(0.000f, 0.016f, 0.020f),
        highlightTint = floatArrayOf(1.075f, 1.020f, 0.895f)
    )

    val SX70 = InstantProfile(
        id = "sx70",
        displayName = "SX-70",
        expEv = -0.06f,
        gamma = 1.22f,
        shoulder = 0.42f,
        toeLift = 0.018f,
        softness = 0.10f,
        vignette = 0.38f,
        chemWarmCorner = 0.068f,
        grain = 0.13f,
        matrixRowMajor = floatArrayOf(
            1.16f,  0.03f, -0.03f,
           -0.01f,  1.00f, -0.01f,
           -0.04f,  0.02f,  0.78f
        ),
        shadowTint = floatArrayOf(0.012f, 0.008f, 0.000f),
        highlightTint = floatArrayOf(1.110f, 0.985f, 0.810f)
    )

    private val CAMERA_TO_PROFILE: Map<String, InstantProfile> = mapOf(
        "lone_inst_sq"   to INSTAX_SQUARE,
        "lone_inst_mini" to INSTAX_MINI,
        "inst_c"         to POLAROID_600,
        "inst_sqc"       to SX70
    )

    fun resolveProfile(cameraId: String?): InstantProfile? {
        if (cameraId.isNullOrEmpty()) return null
        return CAMERA_TO_PROFILE[cameraId]
    }

    val GLSL_STAGE: String = """
// ── InstantPipeline (Phase 3 独立拍立得即时显影管线, MIT 净室实现) ───────────
uniform float uInstantPipelineEnabled;
uniform float uInstantExpEv;
uniform float uInstantGamma;
uniform float uInstantShoulder;
uniform float uInstantToeLift;
uniform float uInstantSoftness;
uniform float uInstantVignette;
uniform float uInstantWarmCorner;
uniform float uInstantGrain;
uniform mat3  uInstantMatrix;
uniform vec3  uInstantShadowTint;
uniform vec3  uInstantHighlightTint;

vec3 applyInstantLinearPipeline(
    vec3 srgbInput,
    vec2 uv,
    sampler2D srcTex,
    vec2 texelSize,
    float timeSeed,
    float extraExpEv
) {
    // 1. 轻度化学显影柔化（即时相纸扩散层特征）
    vec3 baseSrgb = srgbInput;
    if (uInstantSoftness > 0.005) {
        vec3 soft = (
            texture(srcTex, clamp(uv + vec2( texelSize.x * 1.4, 0.0), 0.0, 1.0)).rgb +
            texture(srcTex, clamp(uv + vec2(-texelSize.x * 1.4, 0.0), 0.0, 1.0)).rgb +
            texture(srcTex, clamp(uv + vec2(0.0,  texelSize.y * 1.4), 0.0, 1.0)).rgb +
            texture(srcTex, clamp(uv + vec2(0.0, -texelSize.y * 1.4), 0.0, 1.0)).rgb
        ) * 0.25;
        vec3 rawCenter = texture(srcTex, uv).rgb;
        baseSrgb = clamp(srgbInput + (soft - rawCenter) * (uInstantSoftness * 0.45), 0.0, 1.0);
    }

    // 2. sRGB -> 线性光空间 + 窄宽容度曝光
    vec3 lin = loneSrgbToLinear(baseSrgb) * pow(2.0, uInstantExpEv + extraExpEv);

    // 3. 即时染料色彩偏移矩阵
    lin = max(vec3(0.0), uInstantMatrix * lin);

    // 4. 高趾部（奶白暗部底色）+ 柔和肩部 H&D 曲线
    lin.r = loneHdCurve(lin.r, uInstantGamma, uInstantShoulder, uInstantToeLift);
    lin.g = loneHdCurve(lin.g, uInstantGamma, uInstantShoulder, uInstantToeLift);
    lin.b = loneHdCurve(lin.b, uInstantGamma, uInstantShoulder, uInstantToeLift);

    // 5. 即时相纸暗部/高光色调
    lin = clamp(lin * uInstantHighlightTint + uInstantShadowTint * (vec3(1.0) - lin), 0.0, 1.0);

    // 6. 滚轴化学显影边缘暗角 + 角落微暖偏色
    vec2 centered = uv - vec2(0.5);
    float dist2 = dot(centered, centered);
    float vig = clamp(1.0 - dist2 * uInstantVignette * 2.1, 0.55, 1.0);
    lin *= vig;
    float cornerW = smoothstep(0.10, 0.48, dist2) * uInstantWarmCorner;
    lin = clamp(lin + vec3(cornerW * 1.0, cornerW * 0.55, -cornerW * 0.25), 0.0, 1.0);

    // 7. Linear -> sRGB 编码
    vec3 outSrgb = loneLinearToSrgb(lin);

    // 8. 细微染料云颗粒
    if (uInstantGrain > 0.005) {
        float lum = dot(outSrgb, vec3(0.2126, 0.7152, 0.0722));
        float midW = loneMidtoneGrainWeight(lum);
        float n0 = loneGrainHash(gl_FragCoord.xy, timeSeed) * (uInstantGrain * 0.065) * midW;
        outSrgb = clamp(outSrgb + vec3(n0), 0.0, 1.0);
    }

    return outSrgb;
}
"""

    class UniformHandles {
        private var uEnabled = -1
        private var uExpEv = -1
        private var uGamma = -1
        private var uShoulder = -1
        private var uToeLift = -1
        private var uSoftness = -1
        private var uVignette = -1
        private var uWarmCorner = -1
        private var uGrain = -1
        private var uMatrix = -1
        private var uShadowTint = -1
        private var uHighlightTint = -1

        fun bind(programId: Int) {
            uEnabled = GLES30.glGetUniformLocation(programId, "uInstantPipelineEnabled")
            uExpEv = GLES30.glGetUniformLocation(programId, "uInstantExpEv")
            uGamma = GLES30.glGetUniformLocation(programId, "uInstantGamma")
            uShoulder = GLES30.glGetUniformLocation(programId, "uInstantShoulder")
            uToeLift = GLES30.glGetUniformLocation(programId, "uInstantToeLift")
            uSoftness = GLES30.glGetUniformLocation(programId, "uInstantSoftness")
            uVignette = GLES30.glGetUniformLocation(programId, "uInstantVignette")
            uWarmCorner = GLES30.glGetUniformLocation(programId, "uInstantWarmCorner")
            uGrain = GLES30.glGetUniformLocation(programId, "uInstantGrain")
            uMatrix = GLES30.glGetUniformLocation(programId, "uInstantMatrix")
            uShadowTint = GLES30.glGetUniformLocation(programId, "uInstantShadowTint")
            uHighlightTint = GLES30.glGetUniformLocation(programId, "uInstantHighlightTint")
        }

        fun upload(profile: InstantProfile?) {
            if (uEnabled < 0) return
            if (profile == null) {
                GLES30.glUniform1f(uEnabled, 0.0f)
                return
            }
            GLES30.glUniform1f(uEnabled, 1.0f)
            GLES30.glUniform1f(uExpEv, profile.expEv)
            GLES30.glUniform1f(uGamma, profile.gamma)
            GLES30.glUniform1f(uShoulder, profile.shoulder)
            GLES30.glUniform1f(uToeLift, profile.toeLift)
            GLES30.glUniform1f(uSoftness, profile.softness)
            GLES30.glUniform1f(uVignette, profile.vignette)
            GLES30.glUniform1f(uWarmCorner, profile.chemWarmCorner)
            GLES30.glUniform1f(uGrain, profile.grain)
            val m = profile.matrixRowMajor
            val colMajor = floatArrayOf(
                m[0], m[3], m[6],
                m[1], m[4], m[7],
                m[2], m[5], m[8]
            )
            GLES30.glUniformMatrix3fv(uMatrix, 1, false, colMajor, 0)
            GLES30.glUniform3fv(uShadowTint, 1, profile.shadowTint, 0)
            GLES30.glUniform3fv(uHighlightTint, 1, profile.highlightTint, 0)
        }
    }
}
