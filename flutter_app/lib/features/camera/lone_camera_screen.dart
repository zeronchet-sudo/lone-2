import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../../core/lone_config.dart';
import '../../core/theme.dart';
import '../../models/camera_registry.dart';
import '../../router/app_router.dart';
import '../../services/camera_service.dart';
import 'package:photo_manager/photo_manager.dart';
import '../../services/shutter_sound_service.dart';
import '../../widgets/lone_wordmark.dart';
import '../settings/guide_lines_provider.dart';
import 'camera_notifier.dart';
import 'capture_pipeline.dart';
import 'lone_watermark_renderer.dart';
import '../gallery/gallery_screen.dart';

/// lone 极简主拍摄界面（与 lone-camera.html 预览 1:1 对齐）
/// 底层完整复用原生 CameraX/AVFoundation 预览与 CapturePipeline + LoneWatermarkRenderer 导出。
class LoneCameraScreen extends ConsumerStatefulWidget {
  final String? initialCameraId;

  const LoneCameraScreen({super.key, this.initialCameraId});

  @override
  ConsumerState<LoneCameraScreen> createState() => _LoneCameraScreenState();
}

class _LoneCameraScreenState extends ConsumerState<LoneCameraScreen>
    with WidgetsBindingObserver {
  String _selectedCategory = 'film';
  bool _showFlash = false;
  bool _screenFlashActive = false;
  static const MethodChannel _screenFlashChannel =
      MethodChannel('com.retrocam.app/camera_control');
  String? _developingPhotoPath;
  Uint8List? _developingPhotoBytes;
  Timer? _developDismissTimer;
  int _countdown = 0;
  Timer? _countdownTimer;
  Offset? _focusPoint;
  int _focusSeq = 0;
  Timer? _focusTimer;
  Timer? _latestRefreshTimer;
  bool _isLoadingLatest = false;
  bool _importing = false;
  bool _resuming = false;
  bool _deckOpen = false;
  double _filterDragOffset = 0.0;
  String _paperStyle = 'white';
  double _ev = 0.0;
  double _flipTurns = 0.0;
  int _deviceQuarter = 0;
  AssetEntity? _lastAsset;
  Uint8List? _lastThumbBytes;
  StreamSubscription<AccelerometerEvent>? _accelSub;

  static const _ratioOrderByCategory = <String, List<String>>{
    'film': ['ratio_4_3', 'ratio_1_1'],
    'ccd': ['ratio_4_3', 'ratio_3_2'],
    'instant': ['ratio_1_1', 'ratio_3_4', 'ratio_4_3'],
    'nikon': ['ratio_4_3', 'ratio_1_1'],
  };

  static const _defaultZoomStops = <(String, double)>[
    ('1×', 1.00),
    ('1.5×', 1.50),
    ('2×', 2.00),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startOrientationListener();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  void _startOrientationListener() {
    _accelSub = accelerometerEventStream(
      samplingPeriod: const Duration(milliseconds: 220),
    ).listen((AccelerometerEvent event) {
      // 仰拍/俯拍保护：手机接近水平（重力主要在 Z 轴）时锁定当前方向，防止竖拍床顶/桌面时误切横屏
      if (event.z.abs() > 7.5) return;
      final absX = event.x.abs();
      final absY = event.y.abs();
      const double kPrimaryThreshold = 5.5;
      const double kDominanceRatio = 2.0;
      int newQuarter;
      if (absY > absX && absY > kPrimaryThreshold && absY > absX * kDominanceRatio) {
        newQuarter = event.y > 0 ? 0 : 2;
      } else if (absX > absY && absX > kPrimaryThreshold && absX > absY * kDominanceRatio) {
        newQuarter = event.x > 0 ? 3 : 1;
      } else {
        return;
      }
      if (newQuarter != _deviceQuarter && mounted) {
        setState(() => _deviceQuarter = newQuarter);
      }
    }, onError: (_) {});
  }

  @override
  void dispose() {
    _accelSub?.cancel();
    _countdownTimer?.cancel();
    _focusTimer?.cancel();
    _latestRefreshTimer?.cancel();
    _developDismissTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _bootstrap() async {
    if (!mounted) return;
    final camNotifier = ref.read(cameraAppProvider.notifier);
    await camNotifier.initialize(
      initialCameraId: widget.initialCameraId ?? 'lone_portra',
    );
    if (!mounted) return;
    final activeId = ref.read(cameraAppProvider).activeCameraId;
    final entry = kAllCameras.where((c) => c.id == activeId).firstOrNull;
    if (entry != null) {
      setState(() => _selectedCategory = entry.category);
    }
    await _ensurePermissionAndInitPreview();
    unawaited(_loadLatestAsset());
  }

  Future<List<AssetEntity>> _queryLoneAssets({int limit = 100}) async {
    final allPaths = await PhotoManager.getAssetPathList(
      type: RequestType.image,
      onlyAll: false,
    );
    if (allPaths.isEmpty) return const [];

    // 与 GalleryScreen 完全一致：仅合并名字含 LONE / DAZZ 的专属相册，绝不读取手机相册里的无关照片
    final matchedPaths = <AssetPathEntity>[];
    for (final p in allPaths) {
      if (p.isAll) continue;
      final upper = p.name.toUpperCase();
      if (upper == 'LONE' ||
          upper == 'DAZZ' ||
          upper.endsWith('/LONE') ||
          upper.endsWith('/DAZZ') ||
          upper.contains('LONE') ||
          upper.contains('DAZZ')) {
        matchedPaths.add(p);
      }
    }

    final seenIds = <String>{};
    final merged = <AssetEntity>[];
    for (final mp in matchedPaths) {
      final count = await mp.assetCountAsync;
      if (count <= 0) continue;
      final list = await mp.getAssetListRange(
        start: 0,
        end: count.clamp(0, 5000),
      );
      for (final a in list) {
        if (seenIds.add(a.id)) merged.add(a);
      }
    }

    if (merged.isEmpty) {
      final rootPath =
          allPaths.firstWhere((p) => p.isAll, orElse: () => allPaths.first);
      final rootCount = await rootPath.assetCountAsync;
      final rootAssets = await rootPath.getAssetListRange(
        start: 0,
        end: rootCount.clamp(0, 5000),
      );
      for (final a in rootAssets) {
        final title = (a.title ?? '').toLowerCase();
        if (title.startsWith('lone_') ||
            title.contains('lone') ||
            title.startsWith('dazz_') ||
            title.contains('dazz')) {
          if (seenIds.add(a.id)) merged.add(a);
        }
      }
    }

    merged.sort((a, b) => b.createDateTime.compareTo(a.createDateTime));
    return merged.take(limit).toList();
  }

  void _scheduleLatestAssetRefresh() {
    _latestRefreshTimer?.cancel();
    _latestRefreshTimer = Timer(const Duration(milliseconds: 450), () {
      if (mounted) unawaited(_loadLatestAsset());
    });
  }

  Future<void> _loadLatestAsset() async {
    if (_isLoadingLatest) return;
    _isLoadingLatest = true;
    try {
      final recent = await _queryLoneAssets(limit: 1);
      if (recent.isEmpty || !mounted) {
        if (mounted && (_lastAsset != null || _lastThumbBytes != null)) {
          setState(() {
            _lastAsset = null;
            _lastThumbBytes = null;
          });
        }
        return;
      }
      final asset = recent.first;
      final thumb = await asset.thumbnailDataWithSize(
        const ThumbnailSize.square(160),
        quality: 80,
      );
      if (!mounted) return;
      setState(() {
        _lastAsset = asset;
        _lastThumbBytes = thumb;
      });
    } catch (_) {
    } finally {
      _isLoadingLatest = false;
    }
  }

  Future<void> _openLatestPhotoDetail() async {
    HapticFeedback.selectionClick();
    try {
      final recent = await _queryLoneAssets(limit: 100);
      if (recent.isNotEmpty && mounted) {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => PhotoDetailPage(
              asset: recent.first,
              allAssets: recent,
            ),
          ),
        );
        if (mounted) unawaited(_loadLatestAsset());
        return;
      }
    } catch (_) {}
    final fallback = _lastAsset;
    if (fallback != null && mounted) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PhotoDetailPage(
            asset: fallback,
            allAssets: [fallback],
          ),
        ),
      );
      if (mounted) unawaited(_loadLatestAsset());
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const GalleryScreen(),
      ),
    );
    if (mounted) unawaited(_loadLatestAsset());
  }

  Future<void> _ensurePermissionAndInitPreview() async {
    if (!mounted) return;
    final status = await Permission.camera.request();
    if (!status.isGranted || !mounted) return;
    final state = ref.read(cameraAppProvider);
    final svc = ref.read(cameraServiceProvider.notifier);
    await svc.initCamera(resolution: state.previewResolutionTag);
    if (!mounted) return;
    await ref
        .read(cameraAppProvider.notifier)
        .resyncLifecycleTransaction(reason: 'loneScreenInit');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      _resumePreview();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      ref.read(cameraServiceProvider.notifier).stopPreview();
    }
  }

  Future<void> _resumePreview() async {
    if (!mounted || _resuming) return;
    _resuming = true;
    final camState = ref.read(cameraAppProvider);
    final svc = ref.read(cameraServiceProvider.notifier);
    try {
      // 借鉴 CamerAwesome 状态机：切回页面先解绑旧 Surface，再短暂等待后重新初始化，避免黑屏
      await svc
          .stopPreview()
          .timeout(const Duration(milliseconds: 800), onTimeout: () {});
      await Future<void>.delayed(const Duration(milliseconds: 120));
      if (!mounted) return;
      await svc
          .initCamera(resolution: camState.previewResolutionTag)
          .timeout(const Duration(seconds: 3), onTimeout: () {});
      if (!mounted) return;
      await ref
          .read(cameraAppProvider.notifier)
          .resyncLifecycleTransaction(reason: 'loneResume');
    } catch (_) {} finally {
      _resuming = false;
    }
  }

  double _ratioAspect(String? ratioId, String category) {
    switch (ratioId) {
      case 'ratio_3_2':
        return 3 / 2;
      case 'ratio_4_3':
        return 4 / 3;
      case 'ratio_1_1':
        return 1.0;
      case 'ratio_16_9':
        return 16 / 9;
      case 'ratio_3_4':
        return 3 / 4;
      default:
        return category == 'instant' ? 1.0 : 4 / 3;
    }
  }

  String _ratioLabel(String? ratioId, String category) {
    switch (ratioId) {
      case 'ratio_3_2':
        return '3:2';
      case 'ratio_4_3':
        return '4:3';
      case 'ratio_1_1':
        return '1:1';
      case 'ratio_16_9':
        return '16:9';
      case 'ratio_3_4':
        return '3:4';
      default:
        return category == 'instant' ? '1:1' : '4:3';
    }
  }

  String _qualityLabel(int level) => switch (level) {
        0 => '标清',
        1 => '清晰',
        _ => '高清',
      };

  String _soundLabel(String category, bool enabled) {
    if (!enabled) return '静音';
    return switch (category) {
      'ccd' => '电子音',
      'instant' => '吐纸声',
      _ => '机械声',
    };
  }

  Future<void> _cycleRatio(CameraAppState st) async {
    HapticFeedback.selectionClick();
    final entry = kAllCameras.where((c) => c.id == st.activeCameraId).firstOrNull;
    final category = entry?.category ?? _selectedCategory;
    final list = _ratioOrderByCategory[category] ?? ['ratio_4_3', 'ratio_1_1'];
    final idx = list.indexOf(st.activeRatioId ?? list.first);
    final next = list[(idx + 1) % list.length];
    await ref.read(cameraAppProvider.notifier).selectRatioAndSync(next);
  }

  void _toggleWatermark(CameraAppState st) {
    HapticFeedback.selectionClick();
    final notifier = ref.read(cameraAppProvider.notifier);
    final wmOn = (st.activeWatermarkId ?? '').isNotEmpty &&
        st.activeWatermarkId != 'none';
    if (wmOn) {
      notifier.selectWatermark('none');
    } else {
      final presetId = st.camera?.defaultSelection.watermarkPresetId ?? 'date_amber';
      notifier.selectWatermark(presetId == 'none' ? 'date_amber' : presetId);
    }
  }

  Future<void> _onShutterPressed(CameraAppState st) async {
    if (st.isTakingPhoto || _countdown > 0) return;
    if (st.timerSeconds > 0) {
      setState(() => _countdown = st.timerSeconds);
      _countdownTimer?.cancel();
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) {
          t.cancel();
          return;
        }
        if (_countdown <= 1) {
          t.cancel();
          setState(() => _countdown = 0);
          _captureNow(st);
        } else {
          setState(() => _countdown--);
        }
      });
      return;
    }
    await _captureNow(st);
  }

  void _onTapToFocus(double nx, double ny) {
    final x = nx.clamp(0.0, 1.0);
    final y = ny.clamp(0.0, 1.0);
    HapticFeedback.selectionClick();
    _focusTimer?.cancel();
    setState(() {
      _focusPoint = Offset(x, y);
      _focusSeq++;
    });
    unawaited(ref.read(cameraServiceProvider.notifier).setFocus(x, y));
    _focusTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _focusPoint = null);
    });
  }

  Future<void> _setScreenBrightness(double value) async {
    try {
      await _screenFlashChannel.invokeMethod('setScreenBrightness', {'brightness': value});
    } catch (_) {}
  }

  Future<void> _captureNow(CameraAppState st) async {
    HapticFeedback.mediumImpact();
    final useScreenFlash = st.isFrontCamera && st.flashMode == 'on';
    if (useScreenFlash) {
      if (mounted) setState(() => _screenFlashActive = true);
      await _setScreenBrightness(1.0);
      await Future.delayed(const Duration(milliseconds: 320));
    } else {
      setState(() => _showFlash = true);
      Future.delayed(const Duration(milliseconds: 110), () {
        if (mounted) setState(() => _showFlash = false);
      });
    }
    if (st.shutterSoundEnabled) {
      unawaited(ShutterSoundService.instance.play(st.activeCameraId));
    }

    final activeEntry = kAllCameras
        .where((c) => c.id == st.activeCameraId)
        .firstOrNull;
    final isInstant = activeEntry?.category == 'instant';

    final result = await (() async {
      try {
        return await ref.read(cameraAppProvider.notifier).takePhoto(deviceQuarter: _deviceQuarter);
      } finally {
        if (useScreenFlash) {
          await _setScreenBrightness(-1.0);
          if (mounted) setState(() => _screenFlashActive = false);
        }
      }
    })();
    if (!mounted) return;
    if (result != null) {
      GalleryScreen.invalidateCache();
      _scheduleLatestAssetRefresh();
      if (isInstant) {
        _developDismissTimer?.cancel();
        setState(() {
          _developingPhotoPath = result.path;
          _developingPhotoBytes = result.previewBytes;
        });
        _developDismissTimer = Timer(const Duration(milliseconds: 3800), () {
          if (mounted) {
            setState(() {
              _developingPhotoPath = null;
              _developingPhotoBytes = null;
            });
          }
        });
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            '已保存至相册',
            style: TextStyle(color: AppTheme.primaryColor, fontSize: 12),
          ),
          backgroundColor: AppTheme.surfaceColor,
          duration: const Duration(milliseconds: 1100),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
            side: const BorderSide(color: AppTheme.hairlineColor, width: 0.6),
          ),
        ),
      );
    }
  }

  Future<void> _importAndDevelop(CameraAppState st) async {
    if (_importing || st.camera == null) return;
    setState(() => _importing = true);
    try {
      final picker = ImagePicker();
      final file = await picker.pickImage(source: ImageSource.gallery);
      if (file == null || !mounted) return;
      final wmOn = (st.activeWatermarkId ?? '').isNotEmpty &&
          st.activeWatermarkId != 'none';
      final pipeline = CapturePipeline(camera: st.camera!);
      final res = await pipeline.process(
        imagePath: file.path,
        selectedRatioId: st.activeRatioId ?? 'ratio_4_3',
        selectedFrameId: 'none',
        selectedWatermarkId: wmOn ? (st.activeWatermarkId ?? 'date_amber') : 'none',
        maxDimension: CapturePipeline.kMaxDimHigh,
        jpegQuality: CapturePipeline.kJpegQualityHigh,
      );
      if (res != null) {
        await PhotoManager.editor.saveImage(res.bytes, filename: 'lone_${DateTime.now().millisecondsSinceEpoch}.jpg');
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('已导入并处理保存至相册'),
            duration: Duration(milliseconds: 1400),
          ),
        );
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  void _selectCategory(String category) {
    HapticFeedback.selectionClick();
    setState(() => _selectedCategory = category);
    final list = camerasByCategory(category);
    if (list.isNotEmpty) {
      final activeId = ref.read(cameraAppProvider).activeCameraId;
      if (!list.any((c) => c.id == activeId)) {
        ref.read(cameraAppProvider.notifier).switchToCamera(list.first.id);
      }
    }
  }

  static const List<(String id, String label, Color color)> _paperOptions = [
    ('white', '暖白', Color(0xFFFAF8F4)),
    ('cream', '米黄', Color(0xFFEFE6D5)),
    ('black', '黑边', Color(0xFF161616)),
    ('gray', '雾灰', Color(0xFFDCDAD5)),
    ('sage', '鼠尾草', Color(0xFFCFD7CE)),
    ('frosted', '毛玻璃', Color(0xFFE7ECEF)),
  ];

  void _setHardwareZoom(double z) {
    HapticFeedback.selectionClick();
    ref.read(cameraAppProvider.notifier).setZoom(z);
    // 直接下发原生 CameraX setZoomRatio，避免节流定时器吞掉点击或切镜后状态不一致
    unawaited(ref.read(cameraServiceProvider.notifier).setZoom(z));
  }

  void _setHardwareEv(double value) {
    final next = ((value.clamp(-2.0, 2.0)) * 10).round() / 10;
    if ((next - _ev).abs() < 0.01) return;
    setState(() => _ev = next);
    ref.read(cameraAppProvider.notifier).setExposure(next);
  }

  void _showRatioPicker(CameraAppState st, String category) {
    final ratios = _ratioOrderByCategory[category] ?? _ratioOrderByCategory['film']!;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141414),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '选择画面比例',
                style: TextStyle(
                  color: AppTheme.primaryColor,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: ratios.map((rid) {
                  final active = st.activeRatioId == rid;
                  final label = _ratioLabel(rid, category);
                  return GestureDetector(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      ref.read(cameraAppProvider.notifier).selectRatioAndSync(rid);
                      Navigator.of(ctx).pop();
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 18, vertical: 10),
                      decoration: BoxDecoration(
                        color: active
                            ? const Color(0xFF23201B)
                            : const Color(0xFF1C1C1C),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: active
                              ? AppTheme.accentColor
                              : AppTheme.hairlineColor,
                        ),
                      ),
                      child: Text(
                        label,
                        style: TextStyle(
                          color: active
                              ? AppTheme.accentColor
                              : AppTheme.primaryColor,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showBeautySheet(CameraAppState st) {
    HapticFeedback.selectionClick();
    final notifier = ref.read(cameraAppProvider.notifier);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surfaceColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        side: BorderSide(color: AppTheme.hairlineColor, width: 0.6),
      ),
      builder: (ctx) {
        double value = st.beautyStrength;
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            void apply(double v) {
              setSheetState(() => value = v);
              notifier.setBeautyStrength(v);
            }
            final presets = <(String, double)>[
              ('关', 0.0),
              ('轻', 0.30),
              ('柔', 0.55),
              ('强', 0.80),
            ];
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          '美颜磨皮',
                          style: TextStyle(
                            color: AppTheme.primaryColor,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.6,
                          ),
                        ),
                        Text(
                          '${(value * 100).round()}%',
                          style: const TextStyle(
                            color: AppTheme.accentColor,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: presets.map((p) {
                        final active = (value - p.$2).abs() < 0.04;
                        return Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: GestureDetector(
                              onTap: () {
                                HapticFeedback.selectionClick();
                                apply(p.$2);
                              },
                              child: Container(
                                height: 36,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: active
                                      ? AppTheme.primaryColor
                                      : AppTheme.backgroundColor,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: active
                                        ? AppTheme.primaryColor
                                        : AppTheme.hairlineColor,
                                    width: 0.8,
                                  ),
                                ),
                                child: Text(
                                  p.$1,
                                  style: TextStyle(
                                    color: active
                                        ? AppTheme.backgroundColor
                                        : AppTheme.primaryColor,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),
                    SliderTheme(
                      data: SliderTheme.of(ctx).copyWith(
                        activeTrackColor: AppTheme.accentColor,
                        inactiveTrackColor: AppTheme.hairlineColor,
                        thumbColor: AppTheme.primaryColor,
                        overlayColor: const Color(0x22D9B99B),
                      ),
                      child: Slider(
                        value: value,
                        min: 0.0,
                        max: 1.0,
                        onChanged: apply,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showWatermarkSheet(CameraAppState st, bool wmOn) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141414),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '水印与画框',
                style: TextStyle(
                  color: AppTheme.primaryColor,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        ref
                            .read(cameraAppProvider.notifier)
                            .selectWatermark('date_amber');
                        Navigator.of(ctx).pop();
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        decoration: BoxDecoration(
                          color: wmOn
                              ? const Color(0xFF23201B)
                              : const Color(0xFF1C1C1C),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: wmOn
                                ? AppTheme.accentColor
                                : AppTheme.hairlineColor,
                          ),
                        ),
                        child: Center(
                          child: Text(
                            '开启水印 / 边标',
                            style: TextStyle(
                              color: wmOn
                                  ? AppTheme.accentColor
                                  : AppTheme.primaryColor,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: GestureDetector(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        ref
                            .read(cameraAppProvider.notifier)
                            .selectWatermark('none');
                        Navigator.of(ctx).pop();
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        decoration: BoxDecoration(
                          color: !wmOn
                              ? const Color(0xFF23201B)
                              : const Color(0xFF1C1C1C),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: !wmOn
                                ? AppTheme.accentColor
                                : AppTheme.hairlineColor,
                          ),
                        ),
                        child: Center(
                          child: Text(
                            '关闭水印',
                            style: TextStyle(
                              color: !wmOn
                                  ? AppTheme.accentColor
                                  : AppTheme.primaryColor,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (_selectedCategory == 'instant') ...[
                const SizedBox(height: 16),
                const Text(
                  '拍立得相纸颜色',
                  style: TextStyle(color: AppTheme.warmGray, fontSize: 12.5),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _paperOptions.map((opt) {
                    final (id, label, color) = opt;
                    final active = _paperStyle == id;
                    return GestureDetector(
                      onTap: () {
                        _selectPaperStyle(id);
                        Navigator.of(ctx).pop();
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: active
                              ? const Color(0xFF23201B)
                              : const Color(0xFF1C1C1C),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: active
                                ? AppTheme.accentColor
                                : AppTheme.hairlineColor,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: color,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: const Color(0x66FFFFFF),
                                  width: 0.7,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              label,
                              style: TextStyle(
                                color: active
                                    ? AppTheme.accentColor
                                    : AppTheme.primaryColor,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _selectPaperStyle(String style) {
    HapticFeedback.selectionClick();
    LoneWatermarkRenderer.instantPaperStyle = style;
    setState(() => _paperStyle = style);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(loneCameraResumeTickProvider, (prev, next) {
      if (!mounted || prev == next) return;
      _resumePreview();
    });

    final st = ref.watch(cameraAppProvider);
    final camSvc = ref.watch(cameraServiceProvider);
    final notifier = ref.read(cameraAppProvider.notifier);

    final activeEntry = kAllCameras
        .where((c) => c.id == st.activeCameraId)
        .firstOrNull ??
        kAllCameras.first;
    final category = activeEntry.category;
    final categoryCameras = camerasByCategory(_selectedCategory);
    final wmOn = (st.activeWatermarkId ?? '').isNotEmpty &&
        st.activeWatermarkId != 'none';
    final rawAspect = _ratioAspect(st.activeRatioId, category);
    // 以占满竖屏取景框面积为第一目标：长边永远贴合手机长边（4:3→3:4，3:2→2:3，1:1 保持不变）
    // 横拍成片仍由 deviceQuarter 控制正置输出，预览水印随手机方向原地旋转 90°。
    final aspect = rawAspect > 1.0 ? 1.0 / rawAspect : rawAspect;

    final categoryLabel = switch (category) {
      'ccd' => 'CCD',
      'instant' => '拍立得',
      'nikon' => '尼康云创',
      _ => '胶片',
    };

    return Scaffold(
      backgroundColor: AppTheme.backgroundColor,
      body: Stack(
        children: [
          SafeArea(
        bottom: false,
        child: Column(
          children: [
            // ── 1. 顶部极简图标栏（与网页预览 1:1 对齐：LONE | 闪光灯 · 定时 · 画幅 · 翻转）──
            Container(
              height: 46,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              color: AppTheme.backgroundColor,
              child: Row(
                children: [
                  const LoneWordmark(height: 19),
                  const Spacer(),
                  _TopIconButton(
                    icon: st.flashMode == 'on'
                        ? Icons.flash_on_outlined
                        : st.flashMode == 'auto'
                            ? Icons.flash_auto_outlined
                            : Icons.flash_off_outlined,
                    active: st.flashMode != 'off',
                    onTap: () {
                      HapticFeedback.selectionClick();
                      notifier.cycleFlash();
                    },
                  ),
                  const SizedBox(width: 14),
                  _TopIconButton(
                    icon: Icons.timer_outlined,
                    badge: st.timerSeconds > 0 ? '${st.timerSeconds}s' : null,
                    active: st.timerSeconds > 0,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      notifier.cycleTimer();
                    },
                  ),
                  if (category != 'instant') ...[
                    const SizedBox(width: 14),
                    _TopActionText(
                      label: _ratioLabel(st.activeRatioId, category),
                      onTap: () => _showRatioPicker(st, category),
                    ),
                  ],
                  const SizedBox(width: 14),
                  GestureDetector(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _flipTurns += 0.5);
                      notifier.flipCamera();
                    },
                    child: AnimatedRotation(
                      turns: _flipTurns,
                      duration: const Duration(milliseconds: 340),
                      curve: Curves.easeOutCubic,
                      child: const SizedBox(
                        width: 32,
                        height: 32,
                        child: Center(
                          child: Icon(
                            Icons.flip_camera_ios_outlined,
                            size: 19,
                            color: AppTheme.primaryColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // ── 1b. 无边框次级信息条（滤镜名 · 分类  |  • 水印   美颜）──
            Container(
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              color: AppTheme.backgroundColor,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${activeEntry.name} · $categoryLabel',
                      style: const TextStyle(
                        color: Color(0x94F5F5F7),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        letterSpacing: 0.1,
                        height: 1.0,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  GestureDetector(
                    onTap: () => _showWatermarkSheet(st, wmOn),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: wmOn
                                  ? const Color(0xFFFFD966)
                                  : const Color(0x47FFFFFF),
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '水印',
                            style: TextStyle(
                              color: wmOn
                                  ? const Color(0xFFFFD966)
                                  : const Color(0x8FF5F5F7),
                              fontSize: 11.5,
                              fontWeight: wmOn ? FontWeight.w600 : FontWeight.w500,
                              height: 1.0,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  GestureDetector(
                    onTap: () => _showBeautySheet(st),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                      child: Text(
                        st.beautyStrength > 0.01
                            ? '美颜 ${(st.beautyStrength * 100).round()}%'
                            : '美颜',
                        style: TextStyle(
                          color: st.beautyStrength > 0.01
                              ? const Color(0xFFFFD966)
                              : const Color(0x8FF5F5F7),
                          fontSize: 11.5,
                          fontWeight: st.beautyStrength > 0.01
                              ? FontWeight.w600
                              : FontWeight.w500,
                          height: 1.0,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      final cur = ref.read(guideLinesProvider);
                      ref.read(guideLinesProvider.notifier).state = !cur;
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                      child: Text(
                        '辅助线',
                        style: TextStyle(
                          color: ref.watch(guideLinesProvider)
                              ? const Color(0xFFFFD966)
                              : const Color(0x8FF5F5F7),
                          fontSize: 11.5,
                          fontWeight: ref.watch(guideLinesProvider)
                              ? FontWeight.w600
                              : FontWeight.w500,
                          height: 1.0,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // ── 2. 中央取景框（带真实分类片边/白边/CCD 日期实时叠加） ──
            Expanded(
              child: Container(
                width: double.infinity,
                color: AppTheme.backgroundColor,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Column(
                  children: [
                    Expanded(
                      child: Center(
                        child: _LoneFramedViewfinder(
                          cameraId: activeEntry.id,
                          category: category,
                          aspectRatio: aspect,
                          sourceAspectRatio: camSvc.previewSourceAspectRatio,
                          paperStyle: _paperStyle,
                          deviceQuarter: _deviceQuarter,
                          showWatermark: wmOn,
                          showFlash: _showFlash,
                          countdown: _countdown,
                          textureId: camSvc.isReady ? camSvc.textureId : null,
                          showGrid: ref.watch(guideLinesProvider),
                          ev: _ev,
                          onEvChanged: (v) {
                            _focusTimer?.cancel();
                            _setHardwareEv(v);
                          },
                          onEvDragEnd: () {
                            _focusTimer?.cancel();
                            _focusTimer = Timer(const Duration(milliseconds: 950), () {
                              if (mounted) setState(() => _focusPoint = null);
                            });
                          },
                          focusPoint: _focusPoint,
                          focusSeq: _focusSeq,
                          onTapToFocus: camSvc.isReady ? _onTapToFocus : null,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Container(
                        height: 34,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: const Color(0xCC111111),
                          borderRadius: BorderRadius.circular(99),
                          border: Border.all(
                            color: const Color(0x28F2EFE9),
                            width: 0.7,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final (label, z) in _defaultZoomStops)
                              GestureDetector(
                                onTap: () => _setHardwareZoom(z),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 9, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: (st.zoomLevel - z).abs() < 0.05
                                        ? const Color(0xFF2E2A24)
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                  child: Text(
                                    label,
                                    style: TextStyle(
                                      color: (st.zoomLevel - z).abs() < 0.05
                                          ? AppTheme.accentColor
                                          : AppTheme.warmGray,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),


                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // ── 6. 快门行：作品 | 双环快门 | 音效 ──
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  GestureDetector(
                    onTap: _openLatestPhotoDetail,
                    child: Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        color: const Color(0xFF18181B),
                        border: Border.all(
                          color: const Color(0xFF2E2E33),
                          width: 0.9,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: _lastThumbBytes != null
                          ? Image.memory(
                              _lastThumbBytes!,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                            )
                          : const Center(
                              child: Icon(
                                Icons.photo_outlined,
                                size: 20,
                                color: AppTheme.warmGray,
                              ),
                            ),
                    ),
                  ),
                  GestureDetector(
                    onTap: () => _onShutterPressed(st),
                    child: Container(
                      width: 68,
                      height: 68,
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: AppTheme.primaryColor,
                          width: 1.8,
                        ),
                      ),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 100),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: st.isTakingPhoto
                              ? AppTheme.accentColor
                              : AppTheme.primaryColor,
                        ),
                      ),
                    ),
                  ),
                  GestureDetector(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _deckOpen = !_deckOpen);
                    },
                    child: Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        color: const Color(0xFF18181B),
                        border: Border.all(
                          color: _deckOpen
                              ? AppTheme.accentColor
                              : const Color(0xFF2E2E33),
                          width: 0.9,
                        ),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          CustomPaint(
                            size: const Size(19, 19),
                            painter: _LoneFilterVennPainter(active: _deckOpen),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            _deckOpen ? '收起' : '滤镜',
                            style: TextStyle(
                              color: _deckOpen
                                  ? AppTheme.accentColor
                                  : AppTheme.primaryColor,
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
          ),
          // ── 前置自拍奶油暖白羽化环形补光框（中央透明不遮脸，180ms 渐亮 / 220ms 渐暗） ──
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: _screenFlashActive ? 1.0 : 0.0,
                duration: Duration(milliseconds: _screenFlashActive ? 180 : 220),
                curve: Curves.easeOutCubic,
                child: const CustomPaint(
                  painter: _SoftRingFlashPainter(),
                ),
              ),
            ),
          ),
          // ── 底部双列卡片滤镜弹窗（Stack 覆盖，绝不挤压取景框高度 → 彻底消除闪黑） ──
          if (_deckOpen)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() { _deckOpen = false; _filterDragOffset = 0.0; }),
                child: const ColoredBox(color: Color(0x5C000000)),
              ),
            ),
          if (_deckOpen)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Transform.translate(
                offset: Offset(0, _filterDragOffset),
                child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.62,
                ),
                child: Container(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    10,
                    16,
                    20 + MediaQuery.of(context).padding.bottom,
                  ),
                  decoration: const BoxDecoration(
                    color: Color(0xF21C1C1E),
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(28),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Color(0x99000000),
                        blurRadius: 40,
                        offset: Offset(0, -12),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onVerticalDragUpdate: (d) {
                          if (d.delta.dy > 0 || _filterDragOffset > 0) {
                            setState(() {
                              _filterDragOffset =
                                  (_filterDragOffset + d.delta.dy).clamp(0.0, 420.0);
                            });
                          }
                        },
                        onVerticalDragEnd: (d) {
                          final v = d.primaryVelocity ?? 0.0;
                          if (_filterDragOffset > 70.0 || v > 420.0) {
                            setState(() {
                              _deckOpen = false;
                              _filterDragOffset = 0.0;
                            });
                          } else {
                            setState(() => _filterDragOffset = 0.0);
                          }
                        },
                        onVerticalDragCancel: () =>
                            setState(() => _filterDragOffset = 0.0),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Center(
                              child: Container(
                                width: 36,
                                height: 4,
                                margin: const EdgeInsets.only(top: 2, bottom: 10),
                                decoration: BoxDecoration(
                                  color: const Color(0x59FFFFFF),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text(
                                  '滤镜',
                                  style: TextStyle(
                                    color: Color(0xFFF5F5F7),
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => setState(() {
                                    _deckOpen = false;
                                    _filterDragOffset = 0.0;
                                  }),
                                  child: const Padding(
                                    padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                    child: Text(
                                      '完成',
                                      style: TextStyle(
                                        color: Color(0xFFFFD966),
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        decoration: const BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: Color(0x17FFFFFF),
                              width: 0.8,
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            _CategoryTab(
                              label: '胶片',
                              active: _selectedCategory == 'film',
                              onTap: () => _selectCategory('film'),
                            ),
                            const SizedBox(width: 18),
                            _CategoryTab(
                              label: 'CCD',
                              active: _selectedCategory == 'ccd',
                              onTap: () => _selectCategory('ccd'),
                            ),
                            const SizedBox(width: 18),
                            _CategoryTab(
                              label: '拍立得',
                              active: _selectedCategory == 'instant',
                              onTap: () => _selectCategory('instant'),
                            ),
                            const SizedBox(width: 18),
                            _CategoryTab(
                              label: '尼康云创',
                              active: _selectedCategory == 'nikon',
                              onTap: () => _selectCategory('nikon'),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Flexible(
                        child: GridView.builder(
                          shrinkWrap: true,
                          padding: EdgeInsets.zero,
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            crossAxisSpacing: 8,
                            mainAxisSpacing: 8,
                            childAspectRatio: 2.35,
                          ),
                          itemCount: categoryCameras.length,
                          itemBuilder: (context, i) {
                            final camEntry = categoryCameras[i];
                            return _LoneCameraCard(
                              entry: camEntry,
                              isActive: st.activeCameraId == camEntry.id,
                              subtitle: _cameraSubtitle(camEntry),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                notifier.switchToCamera(camEntry.id);
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              ),
            ),
          if (_developingPhotoPath != null)
            Positioned.fill(
              child: _InstantDevelopOverlay(
                imagePath: _developingPhotoPath!,
                previewBytes: _developingPhotoBytes,
                paperStyle: _paperStyle,
                onDismiss: () {
                  _developDismissTimer?.cancel();
                  if (mounted) {
                    setState(() {
                      _developingPhotoPath = null;
                      _developingPhotoBytes = null;
                    });
                  }
                },
              ),
            ),
        ],
      ),
    );
  }

  String _cameraSubtitle(CameraEntry entry) {
    return switch (entry.id) {
      'lone_portra' => '清透自然肤色',
      'lone_gold' => '晴空暖阳街拍',
      'bw_classic' => '高反差黑白银盐',
      'cpm35' => '清冷日常负片',
      'u300' => '暖阳高饱和风光',
      'fisheye' => '超广角创意视角',
      'lone_gr_pos' => '通透浓郁黄绿深蓝',
      'lone_gr_neg' => '柔和微褪色蓝绿',
      'lone_vivid_film' => '反转片深蓝翠绿',
      'lone_cinema_color' => '冷青暗部暖高光',
      'lone_ccd_04' => '冷调千禧数码',
      'lone_ccd_pro' => '通透暖白早期数码',
      'd_classic' => '均衡利落扫街锐度',
      'grd_r' => '高反差高锐度克制',
      'lone_ccd_vivid' => '浓郁老数码 RGB 分离',
      'lone_ccd_flash' => '直闪高反差影调',
      'lone_inst_sq' => '1:1 清透复古相纸',
      'lone_inst_mini' => '竖幅冷青清新相纸',
      'inst_c' => '经典复古暖边',
      'inst_sqc' => '浓郁琥珀暖灰',
      'lone_vitality' => '明亮奶油白与青蓝通透',
      'lone_filmic' => '青灰蓝天与暖赭石高光',
      'lone_clr_portrait' => '清透自然人像肤色',
      'lone_crys_clear' => '冷清青蓝柔和白点',
      'lone_green_soul' => '中性灰轴深翠绿暖肤',
      'lone_neg_cy' => '深暗部砖红深蓝负片',
      'lone_pale_tale' => '明亮奶油淡彩空气感',
      'lone_pink_water' => '柔和粉紫低反差水彩',
      'lone_vibrant_2383' => '暖灰深暗部电影青蓝',
      _ => switch (entry.category) {
          'film' => '胶片',
          'ccd' => 'CCD',
          'instant' => '拍立得',
          'nikon' => '尼康云创',
          _ => entry.category,
        },
    };
  }
}

class _TopActionText extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool activeDot;
  final VoidCallback onTap;

  const _TopActionText({
    required this.label,
    this.icon,
    this.activeDot = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        height: 32,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    Icon(icon, color: AppTheme.primaryColor, size: 14),
                    const SizedBox(width: 4),
                  ],
                  Text(
                    label,
                    style: const TextStyle(
                      color: AppTheme.primaryColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                      height: 1.0,
                    ),
                  ),
                ],
              ),
              if (activeDot)
                Positioned(
                  bottom: 2,
                  child: Container(
                    width: 3,
                    height: 3,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppTheme.accentColor,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopIconButton extends StatelessWidget {
  final IconData icon;
  final String? badge;
  final bool active;
  final VoidCallback onTap;

  const _TopIconButton({
    required this.icon,
    this.badge,
    this.active = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = active ? AppTheme.accentColor : AppTheme.primaryColor;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: SizedBox(
        width: 32,
        height: 32,
        child: Center(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Icon(icon, color: color, size: 19),
              if (badge != null)
                Positioned(
                  right: -6,
                  bottom: -4,
                  child: Text(
                    badge!,
                    style: TextStyle(color: color, fontSize: 8, fontWeight: FontWeight.w700, height: 1.0),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniOutlineBtn extends StatelessWidget {
  final String label;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  const _MiniOutlineBtn({
    required this.label,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          color: const Color(0x14F2EFE9),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: const Color(0x28F2EFE9), width: 0.8),
        ),
        child: Text(
          label,
          style: const TextStyle(
            color: AppTheme.primaryColor,
            fontSize: 13,
            fontWeight: FontWeight.w500,
            letterSpacing: 0.4,
          ),
        ),
      ),
    );
  }
}

class _CategoryTab extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _CategoryTab({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(2, 0, 2, 9),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: active ? const Color(0xFFFFD966) : Colors.transparent,
              width: 2.0,
            ),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? const Color(0xFFFFFFFF) : const Color(0x99FFFFFF),
            fontSize: 13,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _LoneCameraCard extends StatelessWidget {
  final CameraEntry entry;
  final bool isActive;
  final String subtitle;
  final VoidCallback onTap;

  const _LoneCameraCard({
    required this.entry,
    required this.isActive,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: isActive ? const Color(0x2EFFD966) : const Color(0x0FFFFFFF),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isActive ? const Color(0x99FFD966) : const Color(0x12FFFFFF),
            width: 1.0,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.name,
                    style: const TextStyle(
                      color: Color(0xFFF5F5F7),
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      color: Color(0x99FFFFFF),
                      fontSize: 10.5,
                      fontWeight: FontWeight.w400,
                      height: 1.15,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isActive ? const Color(0xFFFFD966) : Colors.transparent,
                border: Border.all(
                  color: isActive ? const Color(0xFFFFD966) : const Color(0x45FFFFFF),
                  width: 1.2,
                ),
              ),
              child: isActive
                  ? const Icon(
                      Icons.check_rounded,
                      size: 12,
                      color: Color(0xFF141414),
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

class _InstantDevelopOverlay extends StatefulWidget {
  final String imagePath;
  final Uint8List? previewBytes;
  final String paperStyle;
  final VoidCallback onDismiss;

  const _InstantDevelopOverlay({
    required this.imagePath,
    this.previewBytes,
    required this.paperStyle,
    required this.onDismiss,
  });

  @override
  State<_InstantDevelopOverlay> createState() => _InstantDevelopOverlayState();
}

class _InstantDevelopOverlayState extends State<_InstantDevelopOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _slide;
  late final Animation<double> _veilOpacity;
  late final Animation<double> _imgOpacity;
  bool _animStarted = false;
  Uint8List? _bytes;
  bool _loadFailed = false;

  String get _cleanPath => widget.imagePath.startsWith('file://')
      ? Uri.parse(widget.imagePath).toFilePath()
      : widget.imagePath;

  void _loadPhotoBytes() {
    if (widget.previewBytes != null && widget.previewBytes!.isNotEmpty) {
      _bytes = widget.previewBytes;
      return;
    }
    try {
      final f = File(_cleanPath);
      if (f.existsSync()) {
        final data = f.readAsBytesSync();
        if (data.isNotEmpty) {
          _bytes = data;
          return;
        }
      }
      _loadFailed = true;
    } catch (_) {
      _loadFailed = true;
    }
  }

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    );
    _slide = CurvedAnimation(
      parent: _ctrl,
      curve: const Interval(0.0, 0.22, curve: Curves.easeOutCubic),
    );
    _veilOpacity = Tween<double>(begin: 0.96, end: 0.0).animate(
      CurvedAnimation(
        parent: _ctrl,
        curve: const Interval(0.10, 0.95, curve: Curves.easeInOut),
      ),
    );
    _imgOpacity = Tween<double>(begin: 0.08, end: 1.0).animate(
      CurvedAnimation(
        parent: _ctrl,
        curve: const Interval(0.10, 0.92, curve: Curves.easeOut),
      ),
    );
    _loadPhotoBytes();
    // 兜底：若 350ms 内帧回调尚未触发，也强制启动动画，避免卡死
    Future.delayed(const Duration(milliseconds: 350), _startAnimOnce);
  }

  void _startAnimOnce() {
    if (!mounted || _animStarted) return;
    _animStarted = true;
    _ctrl.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bg = LoneWatermarkRenderer.instantBgColor(widget.paperStyle);
    return GestureDetector(
      onTap: widget.onDismiss,
      child: Container(
        color: const Color(0xD80A0A0A),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (context, child) {
            final done = _ctrl.value >= 0.96;
            return Transform.translate(
              offset: Offset(0, (1.0 - _slide.value) * 68),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 34),
                      decoration: BoxDecoration(
                        color: bg,
                        borderRadius: BorderRadius.circular(10),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x99000000),
                            blurRadius: 28,
                            offset: Offset(0, 14),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: Stack(
                          children: [
                            Opacity(
                              opacity: _imgOpacity.value,
                              child: _bytes != null
                                  ? Image.memory(
                                      _bytes!,
                                      cacheWidth: 960,
                                      fit: BoxFit.contain,
                                      gaplessPlayback: true,
                                      frameBuilder: (ctx, img, frame, sync) {
                                        if (frame != null || sync) {
                                          WidgetsBinding.instance.addPostFrameCallback(
                                            (_) => _startAnimOnce(),
                                          );
                                        }
                                        return img;
                                      },
                                      errorBuilder: (_, __, ___) => const SizedBox(
                                        width: 220,
                                        height: 220,
                                        child: ColoredBox(
                                          color: Color(0xFF2B2620),
                                          child: Center(
                                            child: Text('已保存至相册', style: TextStyle(color: Color(0xFFD8D4CC), fontSize: 12)),
                                          ),
                                        ),
                                      ),
                                    )
                                  : SizedBox(
                                      width: 220,
                                      height: 220,
                                      child: ColoredBox(
                                        color: const Color(0xFF2B2620),
                                        child: Center(
                                          child: Text(
                                            _loadFailed ? '已保存至相册' : '加载中...',
                                            style: const TextStyle(color: Color(0xFFD8D4CC), fontSize: 12),
                                          ),
                                        ),
                                      ),
                                    ),
                            ),
                            Positioned.fill(
                              child: IgnorePointer(
                                child: Opacity(
                                  opacity: _veilOpacity.value,
                                  child: const ColoredBox(color: Color(0xFF1F1B16)),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    done ? '显影完成 · 已保存至相册' : '正在显影...',
                    style: TextStyle(
                      color: done ? AppTheme.primaryColor : AppTheme.warmGray,
                      fontSize: 12,
                      letterSpacing: 1.4,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _LoneFramedViewfinder extends StatelessWidget {
  final String cameraId;
  final String category;
  final double aspectRatio;
  final double sourceAspectRatio;
  final String paperStyle;
  final int deviceQuarter;
  final bool showWatermark;
  final bool showFlash;
  final int countdown;
  final int? textureId;
  final bool showGrid;
  final double ev;
  final ValueChanged<double>? onEvChanged;
  final VoidCallback? onEvDragEnd;
  final Offset? focusPoint;
  final int focusSeq;
  final void Function(double nx, double ny)? onTapToFocus;

  const _LoneFramedViewfinder({
    required this.cameraId,
    required this.category,
    required this.aspectRatio,
    required this.sourceAspectRatio,
    required this.paperStyle,
    required this.deviceQuarter,
    required this.showWatermark,
    required this.showFlash,
    required this.countdown,
    required this.textureId,
    this.showGrid = false,
    this.ev = 0.0,
    this.onEvChanged,
    this.onEvDragEnd,
    this.focusPoint,
    this.focusSeq = 0,
    this.onTapToFocus,
  });

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final yyyy = now.year.toString();
    final yy = (now.year % 100).toString().padLeft(2, '0');
    final mm = now.month.toString().padLeft(2, '0');
    final dd = now.day.toString().padLeft(2, '0');
    final hh = now.hour.toString().padLeft(2, '0');
    final mi = now.minute.toString().padLeft(2, '0');

    final evDragSpan = 140.0;
    final isLandscapeEv = deviceQuarter == 1 || deviceQuarter == 3;
    final liveView = LayoutBuilder(
      builder: (ctx, box) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: onTapToFocus == null
            ? null
            : (d) {
                if (box.maxWidth <= 0 || box.maxHeight <= 0) return;
                onTapToFocus!(
                  d.localPosition.dx / box.maxWidth,
                  d.localPosition.dy / box.maxHeight,
                );
              },
        onVerticalDragUpdate: (!isLandscapeEv && focusPoint != null && onEvChanged != null)
            ? (d) {
                final deltaEv = -d.delta.dy / evDragSpan * 4.0;
                onEvChanged!((ev + deltaEv).clamp(-2.0, 2.0));
              }
            : null,
        onVerticalDragEnd: (!isLandscapeEv && focusPoint != null)
            ? (_) => onEvDragEnd?.call()
            : null,
        onHorizontalDragUpdate: (isLandscapeEv && focusPoint != null && onEvChanged != null)
            ? (d) {
                final sign = deviceQuarter == 3 ? 1.0 : -1.0;
                final deltaEv = sign * d.delta.dx / evDragSpan * 4.0;
                onEvChanged!((ev + deltaEv).clamp(-2.0, 2.0));
              }
            : null,
        onHorizontalDragEnd: (isLandscapeEv && focusPoint != null)
            ? (_) => onEvDragEnd?.call()
            : null,
        child: Stack(
          fit: StackFit.expand,
          children: [
        if (textureId != null)
          Builder(
            builder: (_) {
              // 使用传感器真实宽高比 previewSourceAspectRatio 渲染 Texture，杜绝拉伸与畸变
              final safeSrc = (sourceAspectRatio.isFinite &&
                      sourceAspectRatio > 0.2 &&
                      sourceAspectRatio < 5.0)
                  ? sourceAspectRatio
                  : aspectRatio;
              return FittedBox(
                fit: BoxFit.cover,
                clipBehavior: Clip.hardEdge,
                child: SizedBox(
                  width: safeSrc >= 1 ? 1080 : 1080 * safeSrc,
                  height: safeSrc >= 1 ? 1080 / safeSrc : 1080,
                  child: Texture(textureId: textureId!),
                ),
              );
            },
          )
        else
          Container(
            color: const Color(0xFF141414),
            child: const Center(
              child: Text(
                '正在开启取景…',
                style: TextStyle(color: AppTheme.warmGray, fontSize: 12),
              ),
            ),
          ),
        // CCD 实时数码日期叠加（随手机横竖握持原地旋转）
        if (category == 'ccd' && showWatermark)
          Positioned(
            right: deviceQuarter == 3 ? null : 12,
            left: deviceQuarter == 3 ? 12 : null,
            bottom: deviceQuarter == 1 ? null : 10,
            top: deviceQuarter == 1 ? 10 : null,
            child: RotatedBox(
              quarterTurns: deviceQuarter == 3 ? 1 : (deviceQuarter == 1 ? 3 : 0),
              child: Text(
                LoneWatermarkRenderer.ccdDateText(cameraId, now),
                style: TextStyle(
                  color: LoneWatermarkRenderer.ccdWatermarkColor(cameraId),
                  fontSize: 12,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.8,
                  shadows: const [
                    Shadow(color: Color(0xE6000000), offset: Offset(1, 1)),
                    Shadow(color: Color(0xE6000000), offset: Offset(-1, -1)),
                  ],
                ),
              ),
            ),
          ),
        if (countdown > 0)
          Center(
            child: Text(
              '$countdown',
              style: const TextStyle(
                color: AppTheme.primaryColor,
                fontSize: 64,
                fontWeight: FontWeight.w300,
              ),
            ),
          ),
        if (showGrid)
          const Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(painter: _RuleOfThirdsPainter()),
            ),
          ),
        if (focusPoint != null)
          _FocusReticleWithEv(
            focusPoint: focusPoint!,
            focusSeq: focusSeq,
            maxWidth: box.maxWidth,
            maxHeight: box.maxHeight,
            deviceQuarter: deviceQuarter,
            ev: ev,
            onEvChanged: onEvChanged,
            onEvDragEnd: onEvDragEnd,
          ),
        if (showFlash) Container(color: Colors.white.withOpacity(0.75)),
          ],
        ),
      ),
    );

    if (category == 'film') {
      final stock = LoneWatermarkRenderer.filmStockLabel(cameraId);
      final fmt = (aspectRatio > 0.9 && aspectRatio < 1.12) ? '120' : '135';
      final isLand = deviceQuarter == 1 || deviceQuarter == 3;
      final qTurns = deviceQuarter == 3 ? 1 : 3;
      return AspectRatio(
        aspectRatio: aspectRatio * 0.94,
        child: Container(
          padding: isLand
              ? const EdgeInsets.symmetric(horizontal: 6, vertical: 8)
              : const EdgeInsets.symmetric(horizontal: 10, vertical: 18),
          decoration: BoxDecoration(
            color: const Color(0xFF050505),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0x28F2EFE9), width: 0.7),
          ),
          child: isLand
              ? Row(
                  children: [
                    SizedBox(
                      width: 18,
                      child: showWatermark
                          ? RotatedBox(
                              quarterTurns: qTurns,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(deviceQuarter == 3 ? '▸ $yy$mm$dd' : stock, style: _rebateStyle),
                                  Text(deviceQuarter == 3 ? '▸ $fmt' : fmt, style: _rebateStyle),
                                ],
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(18),
                        child: liveView,
                      ),
                    ),
                    SizedBox(
                      width: 18,
                      child: showWatermark
                          ? RotatedBox(
                              quarterTurns: qTurns,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(deviceQuarter == 3 ? stock : '▸ $yy$mm$dd', style: _rebateStyle),
                                  Text(deviceQuarter == 3 ? fmt : '▸ $fmt', style: _rebateStyle),
                                ],
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                )
              : Column(
                  children: [
                    SizedBox(
                      height: 16,
                      child: showWatermark
                          ? Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(stock, style: _rebateStyle),
                                Text(fmt, style: _rebateStyle),
                              ],
                            )
                          : const SizedBox.shrink(),
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(18),
                        child: liveView,
                      ),
                    ),
                    SizedBox(
                      height: 16,
                      child: showWatermark
                          ? Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text('▸ $yy$mm$dd', style: _rebateStyle),
                                Text('▸ $fmt', style: _rebateStyle),
                              ],
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
        ),
      );
    }

    if (category == 'instant') {
      final isSq = cameraId == 'lone_inst_sq' || cameraId == 'inst_sqc';
      final camTag =
          cameraId.toUpperCase().replaceAll('LONE_', '').replaceAll('_', ' ');
      final label = isSq ? '$camTag · $yyyy.$mm.$dd' : '$camTag · $yy.$mm.$dd';
      final paperBg = LoneWatermarkRenderer.instantBgColor(paperStyle);
      final paperInk = LoneWatermarkRenderer.instantInkColor(paperStyle);
      return AspectRatio(
        aspectRatio: isSq ? 0.84 : 0.68,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          decoration: BoxDecoration(
            color: paperBg,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            children: [
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: paperStyle == 'black'
                          ? const Color(0x28FFFFFF)
                          : const Color(0x1F000000),
                      width: 0.8,
                    ),
                  ),
                  child: liveView,
                ),
              ),
              SizedBox(
                height: isSq ? 42 : 48,
                child: Center(
                  child: showWatermark
                      ? Text(
                          label,
                          style: TextStyle(
                            color: paperInk,
                            fontSize: 11,
                            fontStyle: isSq ? FontStyle.italic : FontStyle.normal,
                            fontWeight: isSq ? FontWeight.w400 : FontWeight.w300,
                            letterSpacing: 1.2,
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return AspectRatio(
      aspectRatio: aspectRatio,
      child: liveView,
    );
  }

  static const _rebateStyle = TextStyle(
    color: Color(0xFFE5A558),
    fontSize: 9,
    fontWeight: FontWeight.w500,
    letterSpacing: 1.3,
  );
}


/// lone 定制极简翻转镜头图标（双弧形旋转环 + 中心琥珀色光圈点）
class _LoneFlipLensPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width * 0.36;
    final stroke = Paint()
      ..color = AppTheme.primaryColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.55
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final rect = Rect.fromCircle(center: c, radius: r);
    // Upper arc (left -> top -> right)
    canvas.drawArc(rect, -2.55, 2.05, false, stroke);
    // Lower arc (right -> bottom -> left)
    canvas.drawArc(rect, 0.59, 2.05, false, stroke);

    // Subtle directional arrow tips on right & left
    final tipR = Offset(c.dx + r * 0.87, c.dy - r * 0.49);
    final arrowR = Path()
      ..moveTo(tipR.dx - 4.2, tipR.dy - 0.8)
      ..lineTo(tipR.dx + 0.4, tipR.dy + 0.6)
      ..lineTo(tipR.dx - 0.6, tipR.dy - 4.4);
    canvas.drawPath(arrowR, stroke);

    final tipL = Offset(c.dx - r * 0.87, c.dy + r * 0.49);
    final arrowL = Path()
      ..moveTo(tipL.dx + 4.2, tipL.dy + 0.8)
      ..lineTo(tipL.dx - 0.4, tipL.dy - 0.6)
      ..lineTo(tipL.dx + 0.6, tipL.dy + 4.4);
    canvas.drawPath(arrowL, stroke);

    // Center subtle amber lens dot (matches L-O-N-E wordmark accent!)
    canvas.drawCircle(c, 2.3, Paint()..color = AppTheme.accentColor);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _LoneFilterVennPainter extends CustomPainter {
  final bool active;
  const _LoneFilterVennPainter({this.active = false});

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24.0;
    final topPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.65 * s
      ..color = const Color(0xFFFFD966);
    final leftPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 * s
      ..color = active
          ? const Color(0xFFFFD966).withValues(alpha: 0.9)
          : const Color(0xFFF2EFE9).withValues(alpha: 0.9);
    final rightPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 * s
      ..color = active
          ? const Color(0xFFFFD966).withValues(alpha: 0.68)
          : const Color(0xFFF2EFE9).withValues(alpha: 0.62);

    canvas.drawCircle(Offset(12.0 * s, 8.6 * s), 4.6 * s, topPaint);
    canvas.drawCircle(Offset(8.9 * s, 14.2 * s), 4.6 * s, leftPaint);
    canvas.drawCircle(Offset(15.1 * s, 14.2 * s), 4.6 * s, rightPaint);
  }

  @override
  bool shouldRepaint(covariant _LoneFilterVennPainter oldDelegate) =>
      oldDelegate.active != active;
}


class _RuleOfThirdsPainter extends CustomPainter {
  const _RuleOfThirdsPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0x48FFFFFF)
      ..strokeWidth = 0.8;
    final x1 = size.width / 3.0;
    final x2 = size.width * 2.0 / 3.0;
    final y1 = size.height / 3.0;
    final y2 = size.height * 2.0 / 3.0;
    canvas.drawLine(Offset(x1, 0), Offset(x1, size.height), p);
    canvas.drawLine(Offset(x2, 0), Offset(x2, size.height), p);
    canvas.drawLine(Offset(0, y1), Offset(size.width, y1), p);
    canvas.drawLine(Offset(0, y2), Offset(size.width, y2), p);
  }

  @override
  bool shouldRepaint(covariant _RuleOfThirdsPainter oldDelegate) => false;
}

class _CornerBracketPainter extends CustomPainter {
  final Color color;
  const _CornerBracketPainter({this.color = const Color(0xFFFFD966)});

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    const len = 10.0;
    final w = size.width;
    final h = size.height;
    // Top-left
    canvas.drawLine(const Offset(0, len), Offset.zero, p);
    canvas.drawLine(Offset.zero, const Offset(len, 0), p);
    // Top-right
    canvas.drawLine(Offset(w - len, 0), Offset(w, 0), p);
    canvas.drawLine(Offset(w, 0), Offset(w, len), p);
    // Bottom-left
    canvas.drawLine(Offset(0, h - len), Offset(0, h), p);
    canvas.drawLine(Offset(0, h), Offset(len, h), p);
    // Bottom-right
    canvas.drawLine(Offset(w - len, h), Offset(w, h), p);
    canvas.drawLine(Offset(w, h - len), Offset(w, h), p);
    // Center dot
    canvas.drawCircle(
      Offset(w * 0.5, h * 0.5),
      1.8,
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _CornerBracketPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _FocusReticleWithEv extends StatelessWidget {
  final Offset focusPoint;
  final int focusSeq;
  final double maxWidth;
  final double maxHeight;
  final int deviceQuarter;
  final double ev;
  final ValueChanged<double>? onEvChanged;
  final VoidCallback? onEvDragEnd;

  const _FocusReticleWithEv({
    required this.focusPoint,
    required this.focusSeq,
    required this.maxWidth,
    required this.maxHeight,
    required this.deviceQuarter,
    required this.ev,
    this.onEvChanged,
    this.onEvDragEnd,
  });

  @override
  Widget build(BuildContext context) {
    const reticleSize = 48.0;
    const trackH = 78.0;
    const groupW = 114.0;
    final qTurns = deviceQuarter == 3 ? 1 : (deviceQuarter == 1 ? 3 : 0);
    final isLand = deviceQuarter == 1 || deviceQuarter == 3;
    final boxW = isLand ? trackH : groupW;
    final boxH = isLand ? groupW : trackH;

    final rawX = focusPoint.dx * maxWidth;
    final rawY = focusPoint.dy * maxHeight;
    final cx = rawX.clamp(boxW * 0.5 + 4, (maxWidth - boxW * 0.5 - 4).clamp(boxW * 0.5 + 4, maxWidth));
    final cy = rawY.clamp(boxH * 0.5 + 4, (maxHeight - boxH * 0.5 - 4).clamp(boxH * 0.5 + 4, maxHeight));
    final putSliderLeft = !isLand && (cx + reticleSize * 0.5 + 56 > maxWidth);
    final evFraction = ((2.0 - ev.clamp(-2.0, 2.0)) / 4.0);

    final slider = SizedBox(
      width: 24,
      height: trackH,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: 1.5,
            height: trackH,
            decoration: BoxDecoration(
              color: const Color(0x73FFD966),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Positioned(
            top: (evFraction * (trackH - 18)).clamp(0.0, trackH - 18),
            child: const Icon(
              Icons.wb_sunny_rounded,
              size: 16,
              color: Color(0xFFFFD966),
            ),
          ),
        ],
      ),
    );

    final reticle = TweenAnimationBuilder<double>(
      key: ValueKey('focus_$focusSeq'),
      tween: Tween(begin: 1.18, end: 1.0),
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      builder: (_, scale, child) => Transform.scale(scale: scale, child: child),
      child: const SizedBox(
        width: reticleSize,
        height: reticleSize,
        child: CustomPaint(painter: _CornerBracketPainter()),
      ),
    );

    final evLabel = Text(
      '${ev > 0 ? '+' : ''}${ev.toStringAsFixed(1)}',
      style: const TextStyle(
        color: Color(0xFFFFD966),
        fontSize: 10.5,
        fontWeight: FontWeight.w700,
        shadows: [Shadow(color: Color(0xE6000000), blurRadius: 3)],
      ),
    );

    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: putSliderLeft
          ? [evLabel, const SizedBox(width: 4), slider, const SizedBox(width: 6), reticle]
          : [reticle, const SizedBox(width: 6), slider, const SizedBox(width: 4), evLabel],
    );

    return Positioned(
      left: (cx - boxW * 0.5).clamp(4.0, (maxWidth - boxW - 4.0).clamp(4.0, maxWidth)),
      top: (cy - boxH * 0.5).clamp(4.0, (maxHeight - boxH - 4.0).clamp(4.0, maxHeight)),
      child: IgnorePointer(
        child: RotatedBox(
          quarterTurns: qTurns,
          child: content,
        ),
      ),
    );
  }
}

/// 前置自拍奶油暖白羽化环形补光框绘制器（保留中央透明取景窗，四周均匀柔光补面）
class _SoftRingFlashPainter extends CustomPainter {
  const _SoftRingFlashPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final outer = Rect.fromLTWH(0, 0, size.width, size.height);
    final padX = size.width * 0.14;
    final padY = size.height * 0.18;
    final innerRect = Rect.fromLTRB(
      padX,
      padY,
      size.width - padX,
      size.height - padY,
    );
    final radius = Radius.circular(size.width * 0.22);
    final innerRRect = RRect.fromRectAndRadius(innerRect, radius);

    // 1. 外圈高亮度奶油暖白边框（evenOdd 抠空中央取景窗）
    final ringPath = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(outer)
      ..addRRect(innerRRect);
    canvas.drawPath(
      ringPath,
      Paint()..color = const Color(0xF5FFF6E8),
    );

    // 2. 内缘柔和羽化光晕过渡，消除生硬矩形切割感
    final glowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.10
      ..color = const Color(0xB8FFF6E8)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 26);
    canvas.drawRRect(innerRRect, glowPaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
