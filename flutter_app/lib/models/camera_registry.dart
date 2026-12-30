// camera_registry.dart
// Central registry for all available lone cameras (29 cameras across Film, CCD, Instant, Nikon Cloud).
// Each camera is loaded from its JSON asset file.

import 'dart:convert';

import 'package:flutter/services.dart';
import 'camera_definition.dart';

/// Metadata for a camera entry in the registry (lightweight, no full parse).
class CameraEntry {
  final String id;
  final String name;
  final String assetPath;
  final String category; // 'film' | 'ccd' | 'instant' | 'nikon'
  final String? focalLengthLabel;
  final bool premium;
  final int sortOrder;

  /// 相机图标 asset 路径（用于相机选择器和快门行）
  final String? iconPath;

  /// 样片图片 asset 路径列表（用于样片页面展示）
  final List<String> samplePhotos;

  /// 相机简短描述
  final String description;

  /// 风格标签
  final List<String> tags;

  const CameraEntry({
    required this.id,
    required this.name,
    required this.assetPath,
    required this.category,
    this.focalLengthLabel,
    this.premium = false,
    this.sortOrder = 0,
    this.iconPath,
    this.samplePhotos = const [],
    this.description = '',
    this.tags = const [],
  });
}

/// lone 默认相机排序（29 台全部免费解锁）
const List<String> kDefaultCameraOrder = [
  'lone_portra',
  'lone_gold',
  'lone_vitality',
  'lone_filmic',
  'lone_clr_portrait',
  'lone_crys_clear',
  'lone_green_soul',
  'lone_neg_cy',
  'lone_pale_tale',
  'lone_pink_water',
  'lone_vibrant_2383',
  'bw_classic',
  'cpm35',
  'u300',
  'fisheye',
  'lone_ccd_04',
  'lone_ccd_pro',
  'd_classic',
  'grd_r',
  'lone_inst_sq',
  'lone_inst_mini',
  'inst_c',
  'inst_sqc',
  'lone_gr_pos',
  'lone_gr_neg',
  'lone_vivid_film',
  'lone_cinema_color',
  'lone_ccd_vivid',
  'lone_ccd_flash',
];

/// Widget / 快捷启动默认相机顺序。
const List<String> kWidgetLaunchCameraOrder = [
  'lone_portra',
  'lone_ccd_04',
  'lone_inst_sq',
  'lone_gold',
  'lone_ccd_pro',
  'lone_inst_mini',
];

/// lone 全量 29 台相机（4 大核心品类：胶片 10 / CCD 6 / 拍立得 4 / 尼康云创 9，全部免费）
/// 注意：部分相机条目（如 lone_gr_pos）复用既有 JSON 资产，但其真实身份以本 registry 的 id 为准。
const List<CameraEntry> kAllCameras = [
  // ── 胶片（Film 10）与尼康云创（Nikon 9）系列 ────────────────────────────────
  CameraEntry(
    id: 'lone_portra',
    name: 'Portra 400',
    assetPath: 'assets/cameras/lone_portra.json',
    category: 'film',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 10,
    iconPath: 'assets/thumbnails/cameras/fqs_icon.jpg',
    description: '清透自然、通透肤色、细腻锐度，日常人像与风景首选。',
    tags: ['胶片', '清透', '自然肤色', '锐利'],
  ),
  CameraEntry(
    id: 'lone_gold',
    name: 'Gold 200',
    assetPath: 'assets/cameras/lone_gold.json',
    category: 'film',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 20,
    iconPath: 'assets/thumbnails/cameras/cpm35_icon.jpg',
    description: '晴空暖阳街拍色调、鲜活色彩与干净胶片质感。',
    tags: ['胶片', '暖金', '街拍', '鲜活'],
  ),
  CameraEntry(
    id: 'lone_vitality',
    name: 'VITALITY',
    assetPath: 'assets/cameras/lone_vitality.json',
    category: 'nikon',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 25,
    iconPath: 'assets/thumbnails/cameras/fqs_icon.jpg',
    description: '复刻尼康云创 VitalityFilm_Pmango：明亮奶油白、青蓝通透与亮肤锐利。',
  ),
  CameraEntry(
    id: 'lone_filmic',
    name: 'FILMIC',
    assetPath: 'assets/cameras/lone_filmic.json',
    category: 'nikon',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 28,
    iconPath: 'assets/thumbnails/cameras/cpm35_icon.jpg',
    description: '复刻尼康云创 Filmic_Fabio：青灰蓝天、暖赭石高光与电影反差。',
  ),
  CameraEntry(
    id: 'lone_clr_portrait',
    name: 'CLR PORT',
    assetPath: 'assets/cameras/lone_clr_portrait.json',
    category: 'nikon',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 29,
    iconPath: 'assets/thumbnails/cameras/fqs_icon.jpg',
    description: '复刻尼康云创 ClrPortrait_Tsakai：清透冷白肤色、柔润高光与通透日系人像。',
  ),
  CameraEntry(
    id: 'lone_crys_clear',
    name: 'CRYS CLEAR',
    assetPath: 'assets/cameras/lone_crys_clear.json',
    category: 'nikon',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 30,
    iconPath: 'assets/thumbnails/cameras/fqs_icon.jpg',
    description: '复刻尼康云创 CRYSClear_Eisuke：冷调青绿、清透青蓝天空与柔和白点。',
  ),
  CameraEntry(
    id: 'lone_green_soul',
    name: 'GREEN SOUL',
    assetPath: 'assets/cameras/lone_green_soul.json',
    category: 'nikon',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 31,
    iconPath: 'assets/thumbnails/cameras/fqs_icon.jpg',
    description: '复刻尼康云创 Green_Soul_Wong：中性灰轴、深翠绿植物与暖金肤色。',
  ),
  CameraEntry(
    id: 'lone_neg_cy',
    name: 'NEG CYAN',
    assetPath: 'assets/cameras/lone_neg_cy.json',
    category: 'nikon',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 32,
    iconPath: 'assets/thumbnails/cameras/fqs_icon.jpg',
    description: '复刻尼康云创 Negative_Cy_01a：压深暗部、中性灰阶、砖红与深邃蓝调。',
  ),
  CameraEntry(
    id: 'lone_pale_tale',
    name: 'PALE TALE',
    assetPath: 'assets/cameras/lone_pale_tale.json',
    category: 'nikon',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 33,
    iconPath: 'assets/thumbnails/cameras/fqs_icon.jpg',
    description: '复刻尼康云创 Pale_Tale_Yuri：提亮中间调、奶油嫩肤与通透淡彩空气感。',
  ),
  CameraEntry(
    id: 'lone_pink_water',
    name: 'PINK WATER',
    assetPath: 'assets/cameras/lone_pink_water.json',
    category: 'nikon',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 34,
    iconPath: 'assets/thumbnails/cameras/fqs_icon.jpg',
    description: '复刻尼康云创 PinkWater_HYEYA：柔和粉紫倾向与低白点水彩雾感。',
  ),
  CameraEntry(
    id: 'lone_vibrant_2383',
    name: 'VIBRANT',
    assetPath: 'assets/cameras/lone_vibrant_2383.json',
    category: 'nikon',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 35,
    iconPath: 'assets/thumbnails/cameras/fqs_icon.jpg',
    description: '复刻尼康云创 Vibrant_Lamoureux：2383 电影感深暗部、暖灰与青蓝高光。',
  ),
  CameraEntry(
    id: 'bw_classic',
    name: 'Tri-X 400',
    assetPath: 'assets/cameras/bw_classic.json',
    category: 'film',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 30,
    iconPath: 'assets/thumbnails/cameras/bw_classic_icon.jpg',
    description: '高反差 Tri-X 400 黑白银盐质感，光影锐利、情绪张力强。',
    tags: ['胶片', '黑白', '高反差', '纪实'],
  ),
  CameraEntry(
    id: 'cpm35',
    name: 'Superia 400',
    assetPath: 'assets/cameras/cpm35.json',
    category: 'film',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 40,
    iconPath: 'assets/thumbnails/cameras/cpm35_icon.jpg',
    description: '经典柯达暖调家用胶片，肤色温润、颗粒自然。',
    tags: ['胶片', '柯达暖调', '日常'],
  ),
  CameraEntry(
    id: 'u300',
    name: 'Ektar 100',
    assetPath: 'assets/cameras/u300.json',
    category: 'film',
    focalLengthLabel: '32mm',
    premium: false,
    sortOrder: 70,
    iconPath: 'assets/thumbnails/cameras/u300_icon.jpg',
    description: '暖阳高饱和旅行胶片，明快通透。',
    tags: ['胶片', '旅行', '明快'],
  ),
  CameraEntry(
    id: 'fisheye',
    name: 'FISHEYE',
    assetPath: 'assets/cameras/fisheye.json',
    category: 'film',
    focalLengthLabel: '10mm',
    premium: false,
    sortOrder: 80,
    iconPath: 'assets/thumbnails/cameras/fisheye_icon.jpg',
    description: '10mm 超广角鱼眼创意视角，复古趣味畸变。',
    tags: ['胶片', '鱼眼', '广角', '创意'],
  ),

  CameraEntry(
    id: 'lone_gr_pos',
    name: 'GR Positive',
    assetPath: 'assets/cameras/lone_portra.json',
    category: 'film',
    premium: false,
    sortOrder: 82,
    iconPath: 'assets/thumbnails/cameras/grd_r_icon.jpg',
    description: '通透中高反差、纯净红、鲜明黄绿与深蓝天空层次。',
    tags: ['胶片', '通透', '浓郁', '街拍'],
  ),
  CameraEntry(
    id: 'lone_gr_neg',
    name: 'GR Negative',
    assetPath: 'assets/cameras/lone_portra.json',
    category: 'film',
    premium: false,
    sortOrder: 84,
    iconPath: 'assets/thumbnails/cameras/grd_r_icon.jpg',
    description: '柔和微褪色质感、朱红倾向、蓝绿植被与自然阴影过渡。',
    tags: ['胶片', '柔和', '微褪色', '日常'],
  ),
  CameraEntry(
    id: 'lone_vivid_film',
    name: 'Vivid Film',
    assetPath: 'assets/cameras/u300.json',
    category: 'film',
    premium: false,
    sortOrder: 86,
    iconPath: 'assets/thumbnails/cameras/u300_icon.jpg',
    description: '反转片浓郁取向，深邃天空蓝与鲜翠绿植层次鲜明。',
    tags: ['胶片', '高饱和', '风光', '鲜明'],
  ),
  CameraEntry(
    id: 'lone_cinema_color',
    name: 'Cinema Color',
    assetPath: 'assets/cameras/lone_portra.json',
    category: 'film',
    premium: false,
    sortOrder: 88,
    iconPath: 'assets/thumbnails/cameras/cpm35_icon.jpg',
    description: '冷青绿暗部与暖肤色高光过渡，长柔肩部电影感影调。',
    tags: ['胶片', '电影感', '冷暖层次'],
  ),

  // ── CCD 系列（CCD, 6 台）──────────────────────────────────────────────────
  CameraEntry(
    id: 'lone_ccd_04',
    name: 'IXUS 2004',
    assetPath: 'assets/cameras/lone_ccd_04.json',
    category: 'ccd',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 110,
    iconPath: 'assets/thumbnails/cameras/ccd_r_icon.jpg',
    description: '冷调高反差千禧数码质感，清晰锐利、直闪氛围出片。',
    tags: ['CCD', '冷调', '高反差', '直闪'],
  ),
  CameraEntry(
    id: 'lone_ccd_pro',
    name: 'Cyber-shot 2005',
    assetPath: 'assets/cameras/lone_ccd_pro.json',
    category: 'ccd',
    focalLengthLabel: '38mm',
    premium: false,
    sortOrder: 120,
    iconPath: 'assets/thumbnails/cameras/d_classic_icon.jpg',
    description: '通透暖白早期专业数码感，层次鲜明、细节扎实。',
    tags: ['CCD', '暖白', '通透', '数码'],
  ),
  CameraEntry(
    id: 'd_classic',
    name: 'FinePix 2003',
    assetPath: 'assets/cameras/d_classic.json',
    category: 'ccd',
    focalLengthLabel: '38mm',
    premium: false,
    sortOrder: 140,
    iconPath: 'assets/thumbnails/cameras/d_classic_icon.jpg',
    description: '均衡利落的经典数码锐度，全天候扫街好用。',
    tags: ['CCD', '锐利', '均衡'],
  ),
  CameraEntry(
    id: 'grd_r',
    name: 'Exilim 2006',
    assetPath: 'assets/cameras/grd_r.json',
    category: 'ccd',
    focalLengthLabel: '28mm',
    premium: false,
    sortOrder: 150,
    iconPath: 'assets/thumbnails/cameras/grd_r_icon.jpg',
    description: '28mm 理光街拍风，低饱和克制色彩与高锐度暗部。',
    tags: ['CCD', '28mm', '街拍', '低饱和'],
  ),

  CameraEntry(
    id: 'lone_ccd_vivid',
    name: 'CCD Vivid',
    assetPath: 'assets/cameras/lone_ccd_pro.json',
    category: 'ccd',
    premium: false,
    sortOrder: 160,
    iconPath: 'assets/thumbnails/cameras/d_classic_icon.jpg',
    description: '千禧消费级浓郁数码色彩，红绿蓝分离鲜明、高亮通透。',
    tags: ['CCD', '浓郁', '高饱和', '复古'],
  ),
  CameraEntry(
    id: 'lone_ccd_flash',
    name: 'CCD Flash',
    assetPath: 'assets/cameras/lone_ccd_04.json',
    category: 'ccd',
    premium: false,
    sortOrder: 165,
    iconPath: 'assets/thumbnails/cameras/ccd_r_icon.jpg',
    description: '直闪影调模拟，推荐搭配闪光灯实拍使用。',
    tags: ['CCD', '直闪', '高反差'],
  ),

  // ── 拍立得系列（Instant, 4 台）──────────────────────────────────────────────
  CameraEntry(
    id: 'lone_inst_sq',
    name: 'Instax Square',
    assetPath: 'assets/cameras/lone_inst_sq.json',
    category: 'instant',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 210,
    iconPath: 'assets/thumbnails/cameras/inst_sq_icon.jpg',
    description: '1:1 正方形经典白边相纸，清透复古、柔和明暗。',
    tags: ['拍立得', '1:1', '白边相纸'],
  ),
  CameraEntry(
    id: 'lone_inst_mini',
    name: 'Instax Mini',
    assetPath: 'assets/cameras/lone_inst_mini.json',
    category: 'instant',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 220,
    iconPath: 'assets/thumbnails/cameras/inst_c_icon.png',
    description: '3:4 竖版拍立得白边相纸，日系清透感。',
    tags: ['拍立得', '3:4', '日系清透'],
  ),
  CameraEntry(
    id: 'inst_c',
    name: 'Polaroid 600',
    assetPath: 'assets/cameras/inst_c.json',
    category: 'instant',
    focalLengthLabel: '60mm',
    premium: false,
    sortOrder: 230,
    iconPath: 'assets/thumbnails/cameras/inst_c_icon.png',
    description: '60mm 暖调宝丽来风格相纸，人像与静物柔和耐看。',
    tags: ['拍立得', '60mm', '暖调'],
  ),
  CameraEntry(
    id: 'inst_sqc',
    name: 'SX-70',
    assetPath: 'assets/cameras/inst_sqc.json',
    category: 'instant',
    focalLengthLabel: '35mm',
    premium: false,
    sortOrder: 240,
    iconPath: 'assets/thumbnails/cameras/inst_sq_icon.jpg',
    description: '方形暖金显影感相纸，对比克制、自然怀旧。',
    tags: ['拍立得', '方形', '暖金'],
  ),
];

/// Returns cameras filtered by category ('film' | 'ccd' | 'instant').
List<CameraEntry> camerasByCategory(String category) {
  return kAllCameras.where((c) => c.category == category).toList();
}

/// Looks up a camera entry by ID. Returns null if not found.
CameraEntry? findCameraEntry(String id) {
  try {
    return kAllCameras.firstWhere((c) => c.id == id);
  } catch (_) {
    return null;
  }
}

/// Cache of already-parsed CameraDefinition objects.
final Map<String, CameraDefinition> _cameraCache = {};

/// Loads and caches a CameraDefinition from its JSON asset file.
Future<CameraDefinition> loadCameraDefinition(String cameraId) async {
  if (_cameraCache.containsKey(cameraId)) {
    return _cameraCache[cameraId]!;
  }
  final entry = findCameraEntry(cameraId);
  if (entry == null) {
    throw ArgumentError('Unknown camera id: $cameraId');
  }
  final jsonStr = await rootBundle.loadString(entry.assetPath);
  final json = jsonDecode(jsonStr) as Map<String, dynamic>;
  // 别名相机（如 lone_gr_pos / lone_vivid_film 复用既有相机 JSON）的真实身份是
  // registry 的 cameraId：若沿用 JSON 内的 id，原生层按 cameraId 解析的
  // Color System 2.0 / 管线 profile 会匹配失败，且切回底图相机时会被误判为已加载。
  if (json['id'] != cameraId) {
    json['id'] = cameraId;
  }
  final def = CameraDefinition.fromJson(json);
  _cameraCache[cameraId] = def;
  return def;
}

/// Clears the in-memory camera definition cache.
void clearCameraCache() {
  _cameraCache.clear();
}

/// Backward-compatible alias for `loadCameraDefinition`.
Future<CameraDefinition> loadCamera(String cameraId) =>
    loadCameraDefinition(cameraId);
