# lone

极简暗黑风格复古静态拍照相机 · 纯离线 · 无广告

![platform](https://img.shields.io/badge/platform-Android-3DDC84?style=flat-square)
![cameras](https://img.shields.io/badge/cameras-29-FFD966?style=flat-square)
![engine](https://img.shields.io/badge/engine-OpenGL%20ES%203.0-5586A4?style=flat-square)
![mode](https://img.shields.io/badge/mode-photo%20only%20%7C%20offline-22252A?style=flat-square)
![license](https://img.shields.io/badge/license-MIT-4CAF50?style=flat-square)

---

## 核心特性

### 1. 四类共 29 款复古相机
- **胶片（10）**：`Portra 400`、`Gold 200`、`Tri-X 400`、`Superia 400`、`Ektar 100`、`FISHEYE`、`GR Positive`、`GR Negative`、`Vivid Film`、`Cinema Color`
- **CCD（6）**：`IXUS 2004`、`Cyber-shot 2005`、`FinePix 2003`、`Exilim 2006`、`CCD Vivid`、`CCD Flash`
- **拍立得（4）**：`Instax Square`、`Instax Mini`、`Polaroid 600`、`SX-70`（支持 6 款相纸边框与显影动画）
- **尼康云创（9）**：`VITALITY`（已更新）、`FILMIC`、`CLR PORT`、`CRYS CLEAR`、`GREEN SOUL`、`NEG CYAN`、`PALE TALE`、`PINK WATER`、`VIBRANT`

### 2. 三条独立线性光成像管线（MIT 净室实现）
- **胶片管线（`FilmPipeline`）**：`sRGB -> Linear` → 合并 EV 曝光增益 → `3×3` 染料串色矩阵 → 红橙光学辉光（Halation：`0.82` 高亮阈值 + 二次方衰减 + 短边比例半径）→ 分通道 H&D 特性曲线（保留各款胶片独立 `channelGamma` 与 `shoulder` 差异）→ 相纸印相色调 → 密度相关银盐颗粒。
- **C¹ 连续软白点肩部映射**：`z <= 0.86` 严格保留原有暗部与中间调亮度响应；`z > 0.86` 平滑滚降，保留 `x > 1.0` 超白高光层次与色彩关系，避免正常白点发灰或高光硬截断。
- **CCD / 拍立得独立管线（`CcdPipeline` / `InstantPipeline`）**：各自独立处理紫边抑制、高通锐化、柔化与暗部抬升，保证不同相机家族保留鲜明个性，且预览（`CameraGLRenderer`）与成片（`CaptureGLProcessor`）执行顺序一致。

### 3. 零延迟静态拍照与原生画质
- 采用 `ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY`，减少快门按下瞬间的采集延迟。
- 默认锁定最高输出画质（`JPEG 98` / 原生高分辨率），无画质降档开关。
- 仅专注于**静态拍照**，精简冗余流程与后台联网。

### 4. 极简暗黑交互
- 统一 `1× · 1.5× · 2×` 变焦档位（无焦段标签）。
- 竖拍 / 横拍自适应：**点击对焦后，在取景器任意位置滑动即可调节 EV（`-2.0 ~ +2.0`）**；横握拍摄时，对焦框、小太阳滑块与滑动轴自动跟随机身方向旋转。
- 画幅管理：胶片 / 尼康云创支持 `4:3`、`1:1`（竖拍显示为 `3:4`），CCD 支持 `4:3`、`3:2`，拍立得按机型固定画幅。
- **滤镜**采用底部双列卡片弹窗（`Stack` 覆盖渲染，不挤压取景纹理，支持分类切换与副标题预览）。
- **美颜**：`0%–100%` 连续滑块 + `关 / 轻 30% / 柔 55% / 强 80%` 快捷档位。
- **作品**：暗黑极简相册，支持按 `全部 / 胶片 / CCD / 拍立得 / 尼康云创` 分类筛选与批量管理。
- **前置镜像**：与系统相机一致（预览镜像，成片保存不镜像；后置不镜像）。

### 5. 独立共装标识
- 应用名称：`lone 2`
- 包名：`com.lone.camera.v2`（可与旧版 `com.lone.camera` 并排共存安装）

---

## 技术栈
- **前端**：Flutter（Dark Mode 极简 UI）
- **相机与渲染**：Android CameraX / Camera2 + OpenGL ES 3.0（GLSL 独立多管线）
- **构建**：GitHub Actions 自动编译 Android APK

---

## 开源许可
本项目基于 **MIT License** 开源（保留根目录 `LICENSE` 文件）。  
所有新增成像管线与色彩数学模块均为 MIT 净室实现。
