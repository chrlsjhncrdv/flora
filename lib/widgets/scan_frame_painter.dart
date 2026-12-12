import 'package:flutter/material.dart';

/// Paints a semi-transparent black overlay across the whole canvas with a
/// clear rounded-rect "hole" cut out over [scanRect].
///
/// This is the Flutter equivalent of the SVG `<mask>` trick used in the
/// original React version (a white rect for "show overlay" + a black rect
/// for "clear"). Here we just subtract the scan window from a full-canvas
/// path using [Path.combine].
class ScanOverlayPainter extends CustomPainter {
  /// The scan window to cut out of the scrim.
  final Rect scanRect;
 
  /// Corner radius of the cutout — 16 matches the 1px border drawn around
  /// the scan window elsewhere in CameraScreen, so the two line up exactly.
  final double holeRadius;
 
  /// Color of the dark scrim outside the scan window.
  final Color scrimColor;
 
  const ScanOverlayPainter({
    required this.scanRect,
    this.holeRadius = 16,
    this.scrimColor = const Color(0xB3000000), // ~70% black
  });
 
  @override
  void paint(Canvas canvas, Size size) {
    final outer = Path()..addRect(Rect.fromLTWH(0, 0, size.width, size.height));
    final hole = Path()
      ..addRRect(RRect.fromRectAndRadius(scanRect, Radius.circular(holeRadius)));
 
    final overlay = Path.combine(PathOperation.difference, outer, hole);
 
    canvas.drawPath(overlay, Paint()..color = scrimColor);
  }
 
  @override
  bool shouldRepaint(covariant ScanOverlayPainter oldDelegate) {
    return oldDelegate.scanRect != scanRect ||
        oldDelegate.holeRadius != holeRadius ||
        oldDelegate.scrimColor != scrimColor;
  }
}

/// Paints the four teal L-bracket corners around [scanRect], matching the
/// rounded-corner SVG paths from the original design.
class ScanCornersPainter extends CustomPainter {
  final Rect scanRect;
  final double armLength;
  final double strokeWidth;
  final double cornerRadius;
  final Color color;

  ScanCornersPainter({
    required this.scanRect,
    this.armLength = 28,
    this.strokeWidth = 4,
    this.cornerRadius = 6,
    this.color = const Color(0xFF0891B2), // teal
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // Keep the stroke fully inside the scan rect, same as the original.
    final o = strokeWidth / 2;
    final x = scanRect.left;
    final y = scanRect.top;
    final w = scanRect.width;
    final h = scanRect.height;

    final topLeft = Path()
      ..moveTo(x + o + armLength, y + o)
      ..lineTo(x + o + cornerRadius, y + o)
      ..quadraticBezierTo(x + o, y + o, x + o, y + o + cornerRadius)
      ..lineTo(x + o, y + o + armLength);

    final topRight = Path()
      ..moveTo(x + w - o - armLength, y + o)
      ..lineTo(x + w - o - cornerRadius, y + o)
      ..quadraticBezierTo(x + w - o, y + o, x + w - o, y + o + cornerRadius)
      ..lineTo(x + w - o, y + o + armLength);

    final bottomLeft = Path()
      ..moveTo(x + o, y + h - o - armLength)
      ..lineTo(x + o, y + h - o - cornerRadius)
      ..quadraticBezierTo(x + o, y + h - o, x + o + cornerRadius, y + h - o)
      ..lineTo(x + o + armLength, y + h - o);

    final bottomRight = Path()
      ..moveTo(x + w - o, y + h - o - armLength)
      ..lineTo(x + w - o, y + h - o - cornerRadius)
      ..quadraticBezierTo(
          x + w - o, y + h - o, x + w - o - cornerRadius, y + h - o)
      ..lineTo(x + w - o - armLength, y + h - o);

    canvas
      ..drawPath(topLeft, paint)
      ..drawPath(topRight, paint)
      ..drawPath(bottomLeft, paint)
      ..drawPath(bottomRight, paint);
  }

  @override
  bool shouldRepaint(covariant ScanCornersPainter oldDelegate) {
    return oldDelegate.scanRect != scanRect ||
        oldDelegate.armLength != armLength ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.cornerRadius != cornerRadius ||
        oldDelegate.color != color;
  }
}