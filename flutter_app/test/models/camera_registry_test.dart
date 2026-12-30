import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:retro_cam/models/camera_registry.dart';

/// registry / 资源完整性回归测试。
///
/// 重点覆盖两类易回归问题：
///  1. 复用既有 JSON 的别名相机（如 lone_gr_pos 复用 lone_portra.json）加载后，
///     CameraDefinition.id 必须等于 registry id，否则原生管线 profile 会解析失败。
///  2. registry 中引用的相机 JSON / 图标资源必须真实存在（避免选择器出现空图标）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) async {
      final key = const StringCodec().decodeMessage(message);
      if (key == null) return null;
      final file = File(key);
      if (!file.existsSync()) return null;
      return ByteData.sublistView(Uint8List.fromList(await file.readAsBytes()));
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null);
    clearCameraCache();
  });

  test('别名相机加载后 CameraDefinition.id 必须等于 registry id', () async {
    const aliasIds = [
      'lone_gr_pos',
      'lone_gr_neg',
      'lone_vivid_film',
      'lone_cinema_color',
      'lone_ccd_vivid',
      'lone_ccd_flash',
    ];
    for (final id in aliasIds) {
      final camera = await loadCameraDefinition(id);
      expect(
        camera.id,
        id,
        reason: '$id 复用了其他相机的 JSON，但 id 必须使用 registry id，'
            '否则原生 Color System 2.0 profile 无法解析',
      );
      expect(camera.defaultLook, isNotNull);
      expect(camera.modules.lenses, isNotEmpty);
    }
  });

  test('全部相机条目可加载且 id 与条目一致', () async {
    for (final entry in kAllCameras) {
      final camera = await loadCameraDefinition(entry.id);
      expect(camera.id, entry.id, reason: '${entry.id} 加载后的 id 不一致');
    }
  });

  test('registry id 唯一且顺序表覆盖全部相机', () {
    final ids = kAllCameras.map((e) => e.id).toList();
    expect(ids.toSet().length, ids.length, reason: '存在重复的相机 id');
    expect(
      kDefaultCameraOrder.toSet(),
      ids.toSet(),
      reason: 'kDefaultCameraOrder 必须与 kAllCameras 一一对应',
    );
  });

  test('registry 引用的相机 JSON 与图标资源必须存在', () {
    for (final entry in kAllCameras) {
      expect(
        File(entry.assetPath).existsSync(),
        isTrue,
        reason: '${entry.id} 的相机 JSON 不存在: ${entry.assetPath}',
      );
      final icon = entry.iconPath;
      if (icon != null) {
        final file = File(icon);
        final png = File('${icon.replaceAll(RegExp(r'\.(jpg|jpeg|png)$'), '.png')}');
        expect(
          file.existsSync() || png.existsSync(),
          isTrue,
          reason: '${entry.id} 的图标资源不存在: $icon',
        );
      }
    }
  });
}
