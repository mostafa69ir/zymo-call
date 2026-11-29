import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Crisp vector-rendered Zymo Call brand mark:
/// Emerald-to-teal rounded squircle with minimalist chat bubble + video camera icon.
class ZymoLogo extends StatelessWidget {
  const ZymoLogo({
    super.key,
    this.size = 36,
    this.withShadow = false,
  });

  final double size;
  final bool withShadow;

  @override
  Widget build(BuildContext context) {
    final radius = size * 0.28;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppTheme.emeraldSoft, AppTheme.emerald, AppTheme.emeraldDark],
        ),
        borderRadius: BorderRadius.circular(radius),
        boxShadow: withShadow
            ? [
                BoxShadow(
                  color: AppTheme.emerald.withValues(alpha: 0.35),
                  blurRadius: size * 0.28,
                  offset: Offset(0, size * 0.1),
                ),
              ]
            : null,
      ),
      child: CustomPaint(
        painter: _ZymoGlyphPainter(),
      ),
    );
  }
}

class _ZymoGlyphPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final whiteFill = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    // Minimalist rounded chat bubble
    final bubbleRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.18, h * 0.20, w * 0.64, h * 0.54),
      Radius.circular(w * 0.18),
    );
    final bubblePath = Path()..addRRect(bubbleRect);

    // Subtle bottom-left speech tail
    bubblePath.moveTo(w * 0.28, h * 0.70);
    bubblePath.lineTo(w * 0.20, h * 0.82);
    bubblePath.lineTo(w * 0.40, h * 0.72);
    bubblePath.close();

    canvas.drawPath(bubblePath, whiteFill);

    // Emerald video camera cutout inside the white bubble
    final glyphPaint = Paint()
      ..color = AppTheme.emeraldDark
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final camBody = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.30, h * 0.36, w * 0.27, h * 0.22),
      Radius.circular(w * 0.055),
    );
    canvas.drawRRect(camBody, glyphPaint);

    final lensTriangle = Path()
      ..moveTo(w * 0.59, h * 0.44)
      ..lineTo(w * 0.71, h * 0.37)
      ..lineTo(w * 0.71, h * 0.57)
      ..lineTo(w * 0.59, h * 0.50)
      ..close();
    canvas.drawPath(lensTriangle, glyphPaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
