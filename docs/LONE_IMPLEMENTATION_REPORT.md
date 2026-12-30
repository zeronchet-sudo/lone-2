# lone 开发改造与上架准备报告（基于 DAZZ Retro Camera）

> 目标产品：**lone**（iOS / Android 双端极简复古静态拍照 App）  
> 核心品类：胶片（Film）/ CCD / 拍立得（Instant）  
> 范围约束：仅做静态照片（已剔除视频录制、音频与位置权限，不新增每相机专属 Shader）

---

## 一、已完成的工程改动总览

### 1. 品牌与极简暗黑 UI（第 2 条）
- `flutter_app/lib/core/lone_config.dart`：新增 `LoneConfig` 品牌常量与三大核心品类定义（`film` / `ccd` / `instant`）。
- `flutter_app/lib/core/theme.dart`：重构为 **深黑 `#0A0A0A` + 暗炭 `#141414` + 米白 `#F2EFE9` + 暖灰 `#8C8881` + 发丝线 `#2A2926`** 的克制摄影风格，无渐变、低圆角。
- `flutter_app/lib/features/shell/lone_shell.dart`：新增极简底部三栏导航容器（**相机 / 作品 / 我的**）。
- `flutter_app/lib/features/profile/profile_screen.dart`：新增「我的」页（品牌状态、已解锁相机管理入口、PRO 订阅入口、基础设置、隐私政策与用户协议弹窗）。
- `flutter_app/lib/router/app_router.dart`：接入 `StatefulShellRoute.indexedStack` 三栏导航，保留 `/camera`、`/settings`、`/subscription` 既有路由兼容。
- `flutter_app/lib/features/subscription/subscription_screen.dart`：重构为 `lone PRO` 极简暗黑订阅页。
- `flutter_app/lib/app.dart`、`Info.plist`、`AndroidManifest.xml`：应用显示名称统一改为 `lone`。

### 2. 三大品类与 6 台原创虚拟相机（第 3 条）
- `tools/generate_lone_cameras.py`：纯数学算法从零生成 6 个 33×33×33 `.cube` 3D LUT（每个 35,941 行，零第三方商标依赖）与 6 份相机 JSON。
- `flutter_app/assets/lut/cameras/lone_*.cube` & `flutter_app/assets/cameras/lone_*.json`：
  - 胶片（Film）：`lone_portra`（PORTRA · FREE）、`lone_gold`（GOLD · PRO）
  - CCD：`lone_ccd_04`（CCD 04 · FREE）、`lone_ccd_pro`（CCD PRO · PRO）
  - 拍立得（Instant）：`lone_inst_sq`（INST SQ · FREE · 1:1 白边）、`lone_inst_mini`（INST MINI · PRO · 3:4 白边）
- `flutter_app/lib/models/camera_registry.dart`：默认注册表已切换为上述 6 台原创相机（优先排列 3 台免费主力机）。

### 3. 高清拍照出片优化组件（第 4 条）
- `flutter_app/lib/features/camera/lone_instant_develop_overlay.dart`：新增拍立得「显影渐亮」UI 动效覆盖层（2.2s 乳剂层渐退动画，**纯 UI 渲染，不阻塞原图保存速度**）。
- `flutter_app/lib/features/camera/lone_output_options.dart`：新增日期水印开关与「高清 / 复古」画质切换状态管理，支持通过 `applyToRenderParams()` 安全合并到 Native GPU 参数 Map（无需改写 Shader）。

### 4. 双管线色彩一致性与防 OOM 核查
- **预览管线**：iOS `MetalRenderer.swift` + `CameraShaders.metal`；Android `CameraGLRenderer.kt`。
- **高清成片管线**：iOS `AVCapturePhotoOutput` → `CaptureProcessor.swift` + `CapturePipeline.metal`；Android `CameraX ImageCapture` → `CaptureGLProcessor.kt`。
- **统一路由与防双重叠加**：`flutter_app/lib/features/camera/capture_pipeline.dart` 通过 `gpuProcessed` 守卫避免暗角、颗粒、色差与 Bloom 在 GPU 和 Canvas 之间二次叠加。
- **已知待真机校准差异**（见原仓库 `docs/Pipeline_Differences.md`）：
  1. 预览含锐化 / 曝光波动 / 显影柔化 / `Tone Curve`，成片 `CaptureGLProcessor.kt` 未包含 `Tone Curve` 与 `Highlight Rolloff 2`。
  2. 预览与成片的噪声算法（高频白噪声 vs 低频 hash）、肤色保护（HSL vs HSV）和暗角衰减（二次 vs `smoothstep`）需按原图分辨率比例真机比对微调。
- **防 OOM 建议**：保持原生 GPU 离屏路径优先（避免大分辨率 Bitmap 回到 Dart 层逐像素解码），拍立得高分辨率白边相纸继续走原生 `composeOverlay` 合成路径。

---

## 二、商业化会员权限表（第 5 条）

代码单一数据源：`flutter_app/lib/services/lone_entitlements.dart`

| 权益项 | 免费版（FREE） | PRO 会员 |
| :--- | :--- | :--- |
| 胶片相机 | `PORTRA` | 全部（含 `GOLD`） |
| CCD 相机 | `CCD 04` | 全部（含 `CCD PRO`） |
| 拍立得相机 | `INST SQ`（1:1 白边） | 全部（含 `INST MINI` 3:4 白边） |
| 基础高清拍照与保存 | ✅ 支持 | ✅ 支持 |
| 日期水印 / 漏光 / 相纸样式 | 基础预设 | 全部解锁 |
| 额外品牌水印 | 默认可配置 | 无额外品牌水印 |
| 付费模式 | 免费 | 月订阅 / 年订阅 / 买断（StoreKit + Google Play Billing） |

---

## 三、隐私与权限检查清单（iOS App Store / Google Play）

| 平台 | 权限项 | 当前状态 | 说明 |
| :--- | :--- | :--- | :--- |
| **iOS** | `NSCameraUsageDescription` | ✅ 已保留并改为 `lone` 静态拍照文案 | 必需 |
| **iOS** | `NSPhotoLibraryUsageDescription` | ✅ 已保留并改为 `lone` 文案 | 作品页读取相册 |
| **iOS** | `NSPhotoLibraryAddUsageDescription` | ✅ 已保留并改为 `lone` 文案 | 保存成片 |
| **iOS** | `NSMicrophoneUsageDescription` | ✅ 已移除 | 静态拍照不需要录音 |
| **iOS** | `NSLocationWhenInUseUsageDescription` | ✅ 已移除 | 最小权限原则 |
| **Android** | `CAMERA` | ✅ 已保留 | 必需 |
| **Android** | `READ_MEDIA_IMAGES` / `READ_MEDIA_VISUAL_USER_SELECTED` | ✅ 已保留 | Android 13/14+ 照片读取 |
| **Android** | `READ_EXTERNAL_STORAGE` (maxSdk 32) / `WRITE_EXTERNAL_STORAGE` (maxSdk 29) | ✅ 已保留 | 兼容旧版系统 |
| **Android** | `com.android.vending.BILLING` | ✅ 已保留 | Google Play 内购 |
| **Android** | `RECORD_AUDIO` / `READ_MEDIA_VIDEO` / `ACCESS_*_LOCATION` | ✅ 已移除 | 最小权限原则 |

---

## 四、商用资产核对表 & 上架前待办清单

### 资产版权状态
- ✅ **代码框架**：MIT License（须在关于/开源许可页保留 `Copyright (c) 2026 DAZZ Team`）。
- ✅ **6 个 `lone_*.cube` LUT**：本项目脚本纯数学生成，无第三方商标或文件。
- ✅ **5 个快门音效（`.wav`）**：原仓库 `generate_shutter_sounds.py` 算法合成，可商用。
- ⚠️ **待替换**：`flutter_app/assets/thumbnails/cameras/*`（当前 6 台相机暂借用原图标）、`assets/samples/*`（原样片）、`assets/frames/*` 及 `assets/textures/artifacts/*`（无来源声明，商业上架前须替换为 `lone` 原创资源）。

### 上架前真机待办清单
1. **本机编译验证**：在 Cursor 打开 `dazz-retro-camera/flutter_app`，执行 `flutter pub get && flutter analyze && flutter run`，验证三栏导航与 6 台相机切换。
2. **真机挂载 UI 组件**：在 `camera_screen.dart` 拍立得成片预览弹层挂载 `LoneInstantDevelopOverlay`，在拍照控制条挂载 `loneOutputOptionsProvider` 的日期水印与高清/复古切换。
3. **接入真实内购 Key**：在 `flutter_app/lib/services/subscription_service.dart` 中填入正式 RevenueCat Apple / Google API Key，将 `SubscriptionService.mock(true)` 切回 `SubscriptionService()`。
4. **替换包名与签名**：将 `com.retrocam.app` / `dazzretro://` 替换为正式 `lone` Bundle ID 与 DeepLink；在 `android/app/build.gradle` 配置正式 Release Keystore 并开启混淆压缩。
5. **替换商店素材与隐私链接**：准备 `lone` 正式 App Icon、启动图、实拍样片、在线隐私政策与用户协议 URL（更新 `profile_screen.dart`）。
6. **真机色彩验收**：优先验收 `PORTRA`、`CCD 04`、`INST SQ` 的预览与成片色差、颗粒度、白边文字清晰度及连续连拍内存占用。
7. **接入崩溃监控（可选）**：接入 Sentry 或 Firebase Crashlytics（记得同步更新隐私标签）。

---

## 五、最新定稿同步记录（全部免费版）
- **全部免费**：6 台虚拟相机（`PORTRA` / `GOLD` / `CCD 04` / `CCD PRO` / `INST SQ` / `INST MINI`）已全部设为 `premium: false`，移除付费限制。
- **定制 `LONE` 字标**：新增 `flutter_app/lib/widgets/lone_wordmark.dart`（含琥珀橙测光点 `O` 与快门横杠 `E`）及 `flutter_app/assets/images/lone_icon.png`（1024×1024 极简图标）。
- **胶片底片边码**：新增 `flutter_app/lib/features/camera/lone_film_rebate_frame.dart`（窄黑边 + 微圆角片窗 + 宽字距暖琥珀金无衬线边码）。
- **全品类多画幅**：胶片/CCD 支持 `3:2` / `4:3` / `1:1` / `16:9`；拍立得支持 `1:1` / `3:4` / `4:3`。
- **柔和拍立得快门声**：重新合成并覆盖 `flutter_app/assets/sounds/shutter_instax.wav`（去掉锯齿波嗡鸣，改为阻尼快门 + 丝滑相纸滑出声）。
