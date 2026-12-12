import 'dart:ui';
import 'package:flutter/material.dart';

/// 40x40 frosted-glass circular icon button — used for back / expand /
/// download / close actions on photo overlays across the app.
class GlassCircleButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final double iconSize;

  const GlassCircleButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.iconSize = 20,
  });

  /// The back arrow, at 18 — the size the 3D viewer uses, and with it
  /// every back arrow in the app. The "<" glyph fills more of its box than
  /// most icons, so at 20 it looked bigger than its neighbours.
  const GlassCircleButton.back({super.key, required this.onTap})
      : icon = Icons.arrow_back_ios_new_rounded,
        iconSize = 18;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
        child: Material(
          color: const Color(0x47000000), // rgba(0,0,0,0.28)
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              width: 40,
              height: 40,
              child: Icon(icon, color: Colors.white, size: iconSize),
            ),
          ),
        ),
      ),
    );
  }
}