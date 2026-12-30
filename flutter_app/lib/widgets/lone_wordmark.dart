import 'package:flutter/material.dart';

/// lone 几何字标（与启动图标 & 网页预览 1:1 对齐：L-o-n-e，o 内同心圆金点）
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
    final width = height * (116.0 / 44.0);
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _LoneWordmarkPainter(
          color: color,
          accentColor: accentColor,
        ),
      ),
    );
  }
}

class _LoneWordmarkPainter extends CustomPainter {
  final Color color;
  final Color accentColor;

  const _LoneWordmarkPainter({
    required this.color,
    required this.accentColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 116.0;
    final sy = size.height / 44.0;
    final s = (sx + sy) * 0.5;

    final fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final oStroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.3 * s
      ..isAntiAlias = true;

    final dotFill = Paint()
      ..color = accentColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    // L
    final lPath = Path()
      ..moveTo(4 * sx, 6 * sy)
      ..lineTo(10.2 * sx, 6 * sy)
      ..lineTo(10.2 * sx, 32.2 * sy)
      ..lineTo(23.5 * sx, 32.2 * sy)
      ..lineTo(23.5 * sx, 37.8 * sy)
      ..lineTo(4 * sx, 37.8 * sy)
      ..close();
    canvas.drawPath(lPath, fillPaint);

    // o + mathematically concentric gold dot
    final oCenter = Offset(40.5 * sx, 26.2 * sy);
    canvas.drawCircle(oCenter, 9.0 * s, oStroke);
    canvas.drawCircle(oCenter, 2.6 * s, dotFill);

    // n (geometric rounded top arch)
    final nLeft = Path()
      ..addRect(Rect.fromLTWH(60.5 * sx, 15.0 * sy, 5.8 * sx, 22.8 * sy));
    canvas.drawPath(nLeft, fillPaint);
    final nRight = Path()
      ..addRect(Rect.fromLTWH(76.4 * sx, 24.4 * sy, 6.0 * sx, 13.4 * sy));
    canvas.drawPath(nRight, fillPaint);
    final nArch = Path()
      ..moveTo(63.4 * sx, 24.5 * sy)
      ..cubicTo(63.4 * sx, 17.8 * sy, 67.4 * sx, 14.5 * sy, 72.8 * sx, 14.5 * sy)
      ..cubicTo(78.8 * sx, 14.5 * sy, 82.4 * sx, 18.0 * sy, 82.4 * sx, 24.6 * sy)
      ..lineTo(76.4 * sx, 24.6 * sy)
      ..cubicTo(76.4 * sx, 21.3 * sy, 74.7 * sx, 19.6 * sy, 71.9 * sx, 19.6 * sy)
      ..cubicTo(68.9 * sx, 19.6 * sy, 66.6 * sx, 21.6 * sy, 66.6 * sx, 25.0 * sy)
      ..close();
    canvas.drawPath(nArch, fillPaint);

    // e (open geometric aperture ring + crossbar)
    final eCenter = Offset(100.8 * sx, 26.3 * sy);
    final eStroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.1 * s
      ..strokeCap = StrokeCap.butt
      ..isAntiAlias = true;
    canvas.drawArc(
      Rect.fromCircle(center: eCenter, radius: 9.0 * s),
      -0.02, // slightly open right gap like logo
      5.68,
      false,
      eStroke,
    );
    canvas.drawRect(
      Rect.fromLTWH(92.0 * sx, 23.8 * sy, 18.0 * sx, 4.4 * sy),
      fillPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _LoneWordmarkPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.accentColor != accentColor;
  }
}
