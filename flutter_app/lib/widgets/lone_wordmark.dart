import 'package:flutter/material.dart';

/// lone 品牌字标：直接使用已确认无金线 Logo 裁剪的透明 PNG，
/// 确保相机顶栏与「我的」页面字形、金点位置与桌面启动图标 100% 一致。
class LoneWordmark extends StatelessWidget {
  final double height;
  final Color color;
  final Color accentColor;

  const LoneWordmark({
    super.key,
    this.height = 19,
    this.color = const Color(0xFFF2EFE9),
    this.accentColor = const Color(0xFFE3C06B),
  });

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      'assets/images/lone_wordmark_transparent.png',
      height: height,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      isAntiAlias: true,
    );
  }
}
