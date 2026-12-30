package com.retrocam.app.camera

import android.opengl.GLES30

/**
 * Lone Camera Color System 2.0 — 独立风格 Profile 引擎（MIT 净室实现）。
 *
 * 设计原则：
 *  1. 完全独立于旧 20 个基准 JSON，不污染原有 17 款预设。
 *  2. 严格遵循 Linear sRGB -> Oklab/OkLCh -> Linear sRGB -> H&D C1 软白点肩部 -> sRGB。
 *  3. Oklab 分色相记忆色微调自带肤色保护权重，避免浓郁绿/蓝/红污染人像肤色。
 *  4. Color Density 仅集中作用于中间调（4*L*(1-L)），保留高光纯净与暗部层次。
 *  5. 复用单 Pass 片元着色器，零新增全尺寸中间纹理、零 RAW。
 *
 * 已注册进 camera_registry.dart 的 6 款 Profile 相机（按 registry id 解析，
 * Dart 侧 loadCameraDefinition 会以 registry id 覆盖复用 JSON 内的旧 id）：
 *  - lone_gr_pos     : GR Positive（通透中高反差、纯净红、黄绿、深蓝天空）
 *  - lone_gr_neg     : GR Negative（柔和微褪色、朱红、蓝绿、柔和蓝、自然阴影）
 *  - lone_ccd_vivid  : CCD Vivid（2000s 消费级数码浓郁 RGB 分离与中间调密度）
 *  - lone_ccd_flash  : CCD Flash（直闪影调模拟——推荐搭配闪光灯实拍使用）
 *  - lone_vivid_film : Vivid Film（浓郁反转片，深邃天空蓝与鲜翠绿）
 *  - lone_cinema_color: Cinema Color（冷青暗部、暖肤色高光、长柔肩部）
 */
object LoneColorSystem2 {

    data class StyleProfile2(
        val id: String,
        val displayName: String,
        val expEv: Float,
        val gamma: Float,
        val shoulder: Float,
        val toeLift: Float,
        // Oklab / OkLCh 控制
        val densityBoost: Float,
        val chromaScale: Float,
        val redHueShiftRad: Float,
        val greenHueShiftRad: Float,
        val blueHueShiftRad: Float,
        val redChromaScale: Float,
        val greenChromaScale: Float,
        val blueChromaScale: Float,
        // 阴影冷暖微偏（Linear sRGB 微量）
        val shadowTint: FloatArray,
        val highlightTint: FloatArray,
        // 空间细节（复用单 Pass 轻量化采样）
        val sharpen: Float,
        val bloom: Float,
        val grain: Float
    )

    // 理光 Positive Film 风格参考（Lone 自有命名与独立实现）
    val GR_POSITIVE = StyleProfile2(
        id = "lone_gr_pos",
        displayName = "GR Positive",
        expEv = 0.02f,
        gamma = 1.12f,
        shoulder = 0.36f,
        toeLift = 0.006f,
        densityBoost = 0.24f,
        chromaScale = 1.16f,
        redHueShiftRad = -0.02f,
        greenHueShiftRad = -0.09f,   // 鲜明黄绿倾向
        blueHueShiftRad = 0.03f,
        redChromaScale = 1.14f,
        greenChromaScale = 1.16f,
        blueChromaScale = 1.18f,
        shadowTint = floatArrayOf(-0.002f, 0.000f, 0.004f),
        highlightTint = floatArrayOf(1.010f, 1.002f, 0.992f),
        sharpen = 0.24f,
        bloom = 0.00f,
        grain = 0.04f
    )

    // 理光 Negative Film 风格参考（Lone 自有命名与独立实现）
    val GR_NEGATIVE = StyleProfile2(
        id = "lone_gr_neg",
        displayName = "GR Negative",
        expEv = 0.06f,
        gamma = 0.94f,
        shoulder = 0.56f,
        toeLift = 0.024f,
        densityBoost = 0.08f,
        chromaScale = 0.92f,
        redHueShiftRad = 0.06f,      // 微偏朱红
        greenHueShiftRad = 0.14f,    // 蓝绿倾向
        blueHueShiftRad = -0.04f,
        redChromaScale = 1.04f,
        greenChromaScale = 0.96f,
        blueChromaScale = 0.86f,
        shadowTint = floatArrayOf(0.002f, 0.005f, 0.008f),
        highlightTint = floatArrayOf(1.018f, 1.006f, 0.980f),
        sharpen = 0.08f,
        bloom = 0.04f,
        grain = 0.08f
    )

    // 2000s 消费级浓郁 CCD 风格
    val CCD_VIVID = StyleProfile2(
        id = "lone_ccd_vivid",
        displayName = "CCD Vivid",
        expEv = 0.04f,
        gamma = 1.10f,
        shoulder = 0.30f,
        toeLift = 0.004f,
        densityBoost = 0.22f,
        chromaScale = 1.14f,
        redHueShiftRad = 0.02f,
        greenHueShiftRad = -0.05f,
        blueHueShiftRad = 0.05f,
        redChromaScale = 1.10f,
        greenChromaScale = 1.10f,
        blueChromaScale = 1.16f,
        shadowTint = floatArrayOf(-0.003f, 0.001f, 0.006f),
        highlightTint = floatArrayOf(1.012f, 1.002f, 0.988f),
        sharpen = 0.30f,
        bloom = 0.16f,
        grain = 0.06f
    )

    // 直闪影调模拟（能力边界：推荐搭配闪光灯实拍使用，无法凭空恢复不存在的闪光照明）
    val CCD_FLASH = StyleProfile2(
        id = "lone_ccd_flash",
        displayName = "CCD Flash",
        expEv = 0.10f,
        gamma = 1.18f,
        shoulder = 0.30f,
        toeLift = 0.004f,
        densityBoost = 0.14f,
        chromaScale = 1.06f,
        redHueShiftRad = 0.00f,
        greenHueShiftRad = 0.00f,
        blueHueShiftRad = 0.04f,
        redChromaScale = 1.04f,
        greenChromaScale = 1.02f,
        blueChromaScale = 1.10f,
        shadowTint = floatArrayOf(-0.004f, -0.002f, 0.002f),
        highlightTint = floatArrayOf(1.022f, 1.008f, 0.990f),
        sharpen = 0.26f,
        bloom = 0.26f,
        grain = 0.10f
    )

    // 浓郁反转片风格参考（高饱和深蓝与鲜翠绿，区别于 Ektar 100 偏暖红反差）
    val VIVID_FILM = StyleProfile2(
        id = "lone_vivid_film",
        displayName = "Vivid Film",
        expEv = -0.02f,
        gamma = 1.14f,
        shoulder = 0.34f,
        toeLift = 0.006f,
        densityBoost = 0.26f,
        chromaScale = 1.16f,
        redHueShiftRad = -0.03f,
        greenHueShiftRad = 0.05f,    // 翠绿倾向，与 GR Positive 黄绿拉开
        blueHueShiftRad = 0.06f,     // 深邃天空蓝
        redChromaScale = 1.08f,
        greenChromaScale = 1.18f,
        blueChromaScale = 1.22f,
        shadowTint = floatArrayOf(-0.003f, 0.001f, 0.008f),
        highlightTint = floatArrayOf(1.004f, 1.002f, 0.996f),
        sharpen = 0.14f,
        bloom = 0.00f,
        grain = 0.06f
    )

    // 电影感色彩风格（冷青灰暗部 + 暖肤色高光过渡 + 长柔肩部，非一刀切青橙）
    val CINEMA_COLOR = StyleProfile2(
        id = "lone_cinema_color",
        displayName = "Cinema Color",
        expEv = 0.04f,
        gamma = 1.04f,
        shoulder = 0.54f,
        toeLift = 0.018f,
        densityBoost = 0.16f,
        chromaScale = 1.02f,
        redHueShiftRad = 0.04f,      // 暗暖朱红
        greenHueShiftRad = 0.10f,    // 映画冷绿
        blueHueShiftRad = -0.06f,    // 柔和青蓝
        redChromaScale = 1.06f,
        greenChromaScale = 0.94f,
        blueChromaScale = 1.04f,
        shadowTint = floatArrayOf(-0.004f, 0.006f, 0.012f),
        highlightTint = floatArrayOf(1.024f, 1.008f, 0.972f),
        sharpen = 0.06f,
        bloom = 0.12f,
        grain = 0.12f
    )

    private val CAMERA_TO_PROFILE: Map<String, StyleProfile2> = mapOf(
        "lone_gr_pos" to GR_POSITIVE,
        "lone_gr_neg" to GR_NEGATIVE,
        "lone_ccd_vivid" to CCD_VIVID,
        "lone_ccd_flash" to CCD_FLASH,
        "lone_vivid_film" to VIVID_FILM,
        "lone_cinema_color" to CINEMA_COLOR
    )

    fun resolveProfile(cameraId: String?): StyleProfile2? {
        if (cameraId.isNullOrEmpty()) return null
        return CAMERA_TO_PROFILE[cameraId]
    }

    val GLSL_STAGE: String = """
// ── LoneColorSystem2 (Oklab + Color Density + C1 软白点肩部, MIT 净室实现) ───
uniform float uCs2Enabled;
uniform float uCs2ExpEv;
uniform float uCs2Gamma;
uniform float uCs2Shoulder;
uniform float uCs2ToeLift;
uniform float uCs2DensityBoost;
uniform float uCs2ChromaScale;
uniform vec3  uCs2HueShifts;
uniform vec3  uCs2ChromaScales;
uniform vec3  uCs2ShadowTint;
uniform vec3  uCs2HighlightTint;
uniform float uCs2Sharpen;
uniform float uCs2Bloom;
uniform float uCs2Grain;

vec3 applyColorSystem2Pipeline(
    vec3 srgbInput,
    vec2 uv,
    sampler2D srcTex,
    vec2 texelSize,
    float timeSeed,
    float extraExpEv
) {
    float expGain = pow(2.0, uCs2ExpEv + extraExpEv);
    vec3 lin = loneSrgbToLinear(srgbInput) * expGain;

    // 1. Oklab 分色相记忆色与中间调 Color Density（自带肤色保护）
    lin = loneApplyOklabStyle(
        lin,
        uCs2DensityBoost,
        uCs2ChromaScale,
        uCs2HueShifts,
        uCs2ChromaScales
    );

    // 2. 轻量高光局部 Bloom（仅对极亮部生效，保持短边比例半径）
    if (uCs2Bloom > 0.005) {
        float shortPx = 1.0 / max(max(texelSize.x, texelSize.y), 1e-6);
        float radiusPx = clamp(shortPx * 0.0055, 2.0, 24.0);
        vec3 bAcc = vec3(0.0);
        float wSum = 0.0;
        for (int ix = -1; ix <= 1; ix++) {
            for (int iy = -1; iy <= 1; iy++) {
                vec2 sUv = clamp(uv + vec2(float(ix), float(iy)) * texelSize * radiusPx, 0.0, 1.0);
                vec3 sLin = loneSrgbToLinear(texture(srcTex, sUv).rgb) * expGain;
                float sLum = dot(sLin, vec3(0.2126, 0.7152, 0.0722));
                float t = smoothstep(0.76, 1.0, sLum);
                float w = (ix == 0 && iy == 0) ? 2.0 : 1.0;
                bAcc += sLin * (t * t) * w;
                wSum += w;
            }
        }
        lin += (bAcc / max(wSum, 1.0)) * (uCs2Bloom * 0.34);
    }

    // 3. 复用已验证的 C1 连续软白点肩部 H&D 曲线（保住高光层次不硬截断）
    lin.r = loneHdCurve(lin.r, uCs2Gamma, uCs2Shoulder, uCs2ToeLift);
    lin.g = loneHdCurve(lin.g, uCs2Gamma, uCs2Shoulder, uCs2ToeLift);
    lin.b = loneHdCurve(lin.b, uCs2Gamma, uCs2Shoulder, uCs2ToeLift);

    // 4. 高光/阴影冷暖微调
    lin = clamp(lin * uCs2HighlightTint + uCs2ShadowTint * (vec3(1.0) - lin), 0.0, 1.0);

    // 5. Linear -> sRGB 编码
    vec3 outSrgb = loneLinearToSrgb(lin);

    // 6. 轻量化同源高通锐化（避免曝光/色温偏置渗入）
    if (uCs2Sharpen > 0.005) {
        vec3 rawC = texture(srcTex, uv).rgb;
        vec3 blur = (
            texture(srcTex, clamp(uv + vec2(texelSize.x, 0.0), 0.0, 1.0)).rgb +
            texture(srcTex, clamp(uv - vec2(texelSize.x, 0.0), 0.0, 1.0)).rgb +
            texture(srcTex, clamp(uv + vec2(0.0, texelSize.y), 0.0, 1.0)).rgb +
            texture(srcTex, clamp(uv - vec2(0.0, texelSize.y), 0.0, 1.0)).rgb
        ) * 0.25;
        float detail = dot(rawC - blur, vec3(0.2126, 0.7152, 0.0722));
        outSrgb = clamp(outSrgb + vec3(detail * uCs2Sharpen * 0.90), 0.0, 1.0);
    }

    // 7. 克制细腻颗粒（中间调权重收敛）
    if (uCs2Grain > 0.005) {
        float lum = dot(outSrgb, vec3(0.2126, 0.7152, 0.0722));
        float midW = loneMidtoneGrainWeight(lum);
        float n = loneGrainHash(gl_FragCoord.xy, timeSeed) * (uCs2Grain * 0.065) * midW;
        outSrgb = clamp(outSrgb + vec3(n), 0.0, 1.0);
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
        private var uDensityBoost = -1
        private var uChromaScale = -1
        private var uHueShifts = -1
        private var uChromaScales = -1
        private var uShadowTint = -1
        private var uHighlightTint = -1
        private var uSharpen = -1
        private var uBloom = -1
        private var uGrain = -1

        fun bind(programId: Int) {
            uEnabled = GLES30.glGetUniformLocation(programId, "uCs2Enabled")
            uExpEv = GLES30.glGetUniformLocation(programId, "uCs2ExpEv")
            uGamma = GLES30.glGetUniformLocation(programId, "uCs2Gamma")
            uShoulder = GLES30.glGetUniformLocation(programId, "uCs2Shoulder")
            uToeLift = GLES30.glGetUniformLocation(programId, "uCs2ToeLift")
            uDensityBoost = GLES30.glGetUniformLocation(programId, "uCs2DensityBoost")
            uChromaScale = GLES30.glGetUniformLocation(programId, "uCs2ChromaScale")
            uHueShifts = GLES30.glGetUniformLocation(programId, "uCs2HueShifts")
            uChromaScales = GLES30.glGetUniformLocation(programId, "uCs2ChromaScales")
            uShadowTint = GLES30.glGetUniformLocation(programId, "uCs2ShadowTint")
            uHighlightTint = GLES30.glGetUniformLocation(programId, "uCs2HighlightTint")
            uSharpen = GLES30.glGetUniformLocation(programId, "uCs2Sharpen")
            uBloom = GLES30.glGetUniformLocation(programId, "uCs2Bloom")
            uGrain = GLES30.glGetUniformLocation(programId, "uCs2Grain")
        }

        fun upload(profile: StyleProfile2?) {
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
            GLES30.glUniform1f(uDensityBoost, profile.densityBoost)
            GLES30.glUniform1f(uChromaScale, profile.chromaScale)
            GLES30.glUniform3f(
                uHueShifts,
                profile.redHueShiftRad,
                profile.greenHueShiftRad,
                profile.blueHueShiftRad
            )
            GLES30.glUniform3f(
                uChromaScales,
                profile.redChromaScale,
                profile.greenChromaScale,
                profile.blueChromaScale
            )
            GLES30.glUniform3fv(uShadowTint, 1, profile.shadowTint, 0)
            GLES30.glUniform3fv(uHighlightTint, 1, profile.highlightTint, 0)
            GLES30.glUniform1f(uSharpen, profile.sharpen)
            GLES30.glUniform1f(uBloom, profile.bloom)
            GLES30.glUniform1f(uGrain, profile.grain)
        }
    }
}
