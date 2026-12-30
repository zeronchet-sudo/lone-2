package com.retrocam.app.camera

import android.opengl.GLES30

/**
 * Phase 1: 独立胶片线性光成像管线（MIT 净室实现）。
 *
 * 与 lone_film_engine_preview.html 中已确认的数学模型完全一致：
 *   sRGB -> Linear -> EV 曝光增益 -> 3×3 染料串色矩阵 -> 红橙光学辉光
 *   -> 分通道 H&D 特性密度曲线 -> 相纸印相色调 -> Linear -> sRGB -> 密度相关银盐颗粒
 *
 * 初期覆盖 5 款经典胶片映射：
 *   lone_portra -> Portra 400
 *   lone_gold   -> Gold 200
 *   cpm35       -> Superia 400
 *   u300        -> Ektar 100
 *   bw_classic  -> Tri-X 400
 */
object FilmPipeline {

    data class FilmStockProfile(
        val id: String,
        val displayName: String,
        val expEv: Float,
        val gamma: Float,
        val shoulder: Float,
        val toeLift: Float,
        val halation: Float,
        val grain: Float,
        /** 行主序 3x3 染料串色矩阵；上传至 GLSL mat3 时会转为列主序。 */
        val matrixRowMajor: FloatArray,
        val channelGamma: FloatArray,
        val paperShadow: FloatArray,
        val paperHighlight: FloatArray,
        val mono: Boolean
    )

    val PORTRA_400 = FilmStockProfile(
        id = "portra_400",
        displayName = "Portra 400",
        expEv = 0.124f,
        gamma = 1.030f,
        shoulder = 0.350f,
        toeLift = 0.007f,
        halation = 0.12f,
        grain = 0.14f,
        matrixRowMajor = floatArrayOf(
            1.033f, 0.013f, -0.010f,
            -0.007f, 1.017f, 0.010f,
            -0.010f, 0.023f, 1.001f
        ),
        channelGamma = floatArrayOf(0.984f, 1.000f, 0.999f),
        paperShadow = floatArrayOf(0.001f, 0.002f, 0.006f),
        paperHighlight = floatArrayOf(1.015f, 1.004f, 0.987f),
        mono = false
    )

    val GOLD_200 = FilmStockProfile(
        id = "gold_200",
        displayName = "Gold 200",
        expEv = 0.074f,
        gamma = 1.103f,
        shoulder = 0.268f,
        toeLift = 0.003f,
        halation = 0.16f,
        grain = 0.18f,
        matrixRowMajor = floatArrayOf(
            1.077f, 0.026f, -0.026f,
            -0.010f, 1.030f, -0.003f,
            -0.026f, 0.007f, 0.951f
        ),
        channelGamma = floatArrayOf(0.974f, 1.000f, 1.024f),
        paperShadow = floatArrayOf(0.003f, 0.001f, 0.001f),
        paperHighlight = floatArrayOf(1.036f, 1.006f, 0.955f),
        mono = false
    )

    val SUPERIA_400 = FilmStockProfile(
        id = "superia_400",
        displayName = "Superia 400",
        expEv = 0.066f,
        gamma = 1.106f,
        shoulder = 0.286f,
        toeLift = 0.005f,
        halation = 0.12f,
        grain = 0.20f,
        matrixRowMajor = floatArrayOf(
            0.990f, -0.033f, 0.026f,
            -0.033f, 1.082f, 0.006f,
            0.020f, 0.006f, 1.057f
        ),
        channelGamma = floatArrayOf(1.018f, 0.974f, 0.987f),
        paperShadow = floatArrayOf(0.000f, 0.005f, 0.010f),
        paperHighlight = floatArrayOf(0.980f, 1.016f, 1.016f),
        mono = false
    )

    val EKTAR_100 = FilmStockProfile(
        id = "ektar_100",
        displayName = "Ektar 100",
        expEv = -0.058f,
        gamma = 1.216f,
        shoulder = 0.248f,
        toeLift = 0.001f,
        halation = 0.10f,
        grain = 0.08f,
        matrixRowMajor = floatArrayOf(
            1.176f, -0.052f, -0.052f,
            -0.039f, 1.112f, -0.039f,
            -0.029f, -0.049f, 1.157f
        ),
        channelGamma = floatArrayOf(0.994f, 1.000f, 1.013f),
        paperShadow = floatArrayOf(0.000f, 0.000f, 0.005f),
        paperHighlight = floatArrayOf(1.018f, 0.997f, 0.981f),
        mono = false
    )

    val TRIX_400 = FilmStockProfile(
        id = "trix_400",
        displayName = "Tri-X 400",
        expEv = 0.020f,
        gamma = 1.305f,
        shoulder = 0.282f,
        toeLift = 0.003f,
        halation = 0.10f,
        grain = 0.42f,
        matrixRowMajor = floatArrayOf(
            0.358f, 0.542f, 0.100f,
            0.358f, 0.542f, 0.100f,
            0.358f, 0.542f, 0.100f
        ),
        channelGamma = floatArrayOf(1.000f, 1.000f, 1.000f),
        paperShadow = floatArrayOf(0.001f, 0.001f, 0.001f),
        paperHighlight = floatArrayOf(1.007f, 1.003f, 0.994f),
        mono = true
    )

    private val CAMERA_TO_PROFILE: Map<String, FilmStockProfile> = mapOf(
        "lone_portra" to PORTRA_400,
        "lone_gold"   to GOLD_200,
        "cpm35"       to SUPERIA_400,
        "u300"        to EKTAR_100,
        "bw_classic"  to TRIX_400
    )

    /**
     * 根据 cameraId 返回对应的独立胶片配置；非 Phase 1 目标相机返回 null（继续走原有管线）。
     */
    fun resolveProfile(cameraId: String?): FilmStockProfile? {
        if (cameraId.isNullOrEmpty()) return null
        return CAMERA_TO_PROFILE[cameraId]
    }

    /**
     * 共享 Uniform 声明与 GLSL ES 3.0 胶片管线阶段函数。
     */
    val GLSL_STAGE: String = """
// ── FilmPipeline (Phase 1 独立胶片线性光管线, MIT 净室实现) ──────────────────
uniform float uFilmPipelineEnabled;
uniform float uFilmExpEv;
uniform float uFilmGamma;
uniform float uFilmShoulder;
uniform float uFilmToeLift;
uniform float uFilmHalation;
uniform float uFilmGrain;
uniform float uFilmMono;
uniform mat3  uFilmMatrix;
uniform vec3  uFilmChannelGamma;
uniform vec3  uFilmPaperShadow;
uniform vec3  uFilmPaperHighlight;

vec3 applyFilmLinearPipeline(
    vec3 srgbInput,
    vec2 uv,
    sampler2D srcTex,
    vec2 texelSize,
    float timeSeed,
    float extraExpEv
) {
    // 1. sRGB -> 线性光空间 + 合并曝光偏移（避免管线入口前过早 clamp 截断高光）
    float totalExpEv = uFilmExpEv + extraExpEv;
    vec3 lin = loneSrgbToLinear(srgbInput) * pow(2.0, totalExpEv);

    // 2. 3×3 染料串色/蒙版矩阵（行主序转列主序上传后直接左乘）
    lin = max(vec3(0.0), uFilmMatrix * lin);

    // 3. 轻量化 9-tap 红橙光学辉光（抬高阈值 + 二次方衰减 + 短边比例半径）
    if (uFilmHalation > 0.005) {
        float shortPx = 1.0 / max(max(texelSize.x, texelSize.y), 1e-6);
        float radiusPx = clamp(shortPx * 0.0055, 2.0, 28.0);
        float expGain = pow(2.0, totalExpEv);
        float hAcc = 0.0;
        float wSum = 0.0;
        for (int ix = -1; ix <= 1; ix++) {
            for (int iy = -1; iy <= 1; iy++) {
                vec2 sUv = clamp(uv + vec2(float(ix), float(iy)) * texelSize * radiusPx, 0.0, 1.0);
                vec3 sLin = loneSrgbToLinear(texture(srcTex, sUv).rgb) * expGain;
                float sLum = dot(sLin, vec3(0.2126, 0.7152, 0.0722));
                float t = smoothstep(0.82, 1.0, sLum);
                float bright = t * t;
                float w = (ix == 0 && iy == 0) ? 2.0 : 1.0;
                hAcc += bright * w;
                wSum += w;
            }
        }
        float h = (hAcc / max(wSum, 1.0)) * (uFilmHalation * 0.42);
        if (uFilmMono > 0.5) {
            lin += vec3(h * 0.45);
        } else {
            lin += vec3(h * 1.0, h * 0.28, h * 0.04);
        }
    }

    // 4. 分通道 H&D 特性密度曲线（趾部 / 线性段 / 渐近肩部）
    lin.r = loneHdCurve(lin.r, uFilmGamma * uFilmChannelGamma.r, uFilmShoulder, uFilmToeLift);
    lin.g = loneHdCurve(lin.g, uFilmGamma * uFilmChannelGamma.g, uFilmShoulder, uFilmToeLift);
    lin.b = loneHdCurve(lin.b, uFilmGamma * uFilmChannelGamma.b, uFilmShoulder, uFilmToeLift);

    // 5. 相纸印相暗部/高光色调响应
    lin = clamp(lin * uFilmPaperHighlight + uFilmPaperShadow * (vec3(1.0) - lin), 0.0, 1.0);

    // 6. Linear -> sRGB 编码
    vec3 outSrgb = loneLinearToSrgb(lin);

    // 7. 密度相关银盐颗粒（中间调最强，高光与深暗部自然收敛）
    if (uFilmGrain > 0.005) {
        float lum = dot(outSrgb, vec3(0.2126, 0.7152, 0.0722));
        float midW = loneMidtoneGrainWeight(lum);
        float n0 = loneGrainHash(gl_FragCoord.xy, timeSeed) * (uFilmGrain * 0.085) * midW;
        if (uFilmMono > 0.5) {
            outSrgb = clamp(outSrgb + vec3(n0), 0.0, 1.0);
        } else {
            float nc = n0 * 0.22;
            outSrgb = clamp(outSrgb + vec3(n0 + nc, n0, n0 - nc), 0.0, 1.0);
        }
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
        private var uHalation = -1
        private var uGrain = -1
        private var uMono = -1
        private var uMatrix = -1
        private var uChannelGamma = -1
        private var uPaperShadow = -1
        private var uPaperHighlight = -1

        fun bind(programId: Int) {
            uEnabled = GLES30.glGetUniformLocation(programId, "uFilmPipelineEnabled")
            uExpEv = GLES30.glGetUniformLocation(programId, "uFilmExpEv")
            uGamma = GLES30.glGetUniformLocation(programId, "uFilmGamma")
            uShoulder = GLES30.glGetUniformLocation(programId, "uFilmShoulder")
            uToeLift = GLES30.glGetUniformLocation(programId, "uFilmToeLift")
            uHalation = GLES30.glGetUniformLocation(programId, "uFilmHalation")
            uGrain = GLES30.glGetUniformLocation(programId, "uFilmGrain")
            uMono = GLES30.glGetUniformLocation(programId, "uFilmMono")
            uMatrix = GLES30.glGetUniformLocation(programId, "uFilmMatrix")
            uChannelGamma = GLES30.glGetUniformLocation(programId, "uFilmChannelGamma")
            uPaperShadow = GLES30.glGetUniformLocation(programId, "uFilmPaperShadow")
            uPaperHighlight = GLES30.glGetUniformLocation(programId, "uFilmPaperHighlight")
        }

        fun upload(profile: FilmStockProfile?) {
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
            GLES30.glUniform1f(uHalation, profile.halation)
            GLES30.glUniform1f(uGrain, profile.grain)
            GLES30.glUniform1f(uMono, if (profile.mono) 1.0f else 0.0f)

            // 行主序 -> GLSL 列主序
            val m = profile.matrixRowMajor
            val colMajor = floatArrayOf(
                m[0], m[3], m[6],
                m[1], m[4], m[7],
                m[2], m[5], m[8]
            )
            GLES30.glUniformMatrix3fv(uMatrix, 1, false, colMajor, 0)
            GLES30.glUniform3fv(uChannelGamma, 1, profile.channelGamma, 0)
            GLES30.glUniform3fv(uPaperShadow, 1, profile.paperShadow, 0)
            GLES30.glUniform3fv(uPaperHighlight, 1, profile.paperHighlight, 0)
        }
    }
}
