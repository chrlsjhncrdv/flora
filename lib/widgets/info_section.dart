import 'package:flutter/material.dart';

/// The heading shared by every section on the result and detail screens.
///
/// One widget rather than each section drawing its own row. They did drift
/// apart once: Illnesses Treated had a 17px icon in a tinted tile with a
/// 14px bold label, while the sections either side of it used a bare 16px
/// icon and a 13px label — near enough to look like a mistake rather than
/// a choice, and obvious once stacked.
class SectionHeading extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;

  /// Sits after the label — the illness count badge, for instance.
  final Widget? trailing;

  const SectionHeading({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.label,
    this.trailing,
  });

  /// The tile is exactly as wide as the indent any section needs to line
  /// text up with its label, so it is published rather than repeated as a
  /// loose 40 somewhere else.
  static const double tileSize = 30;
  static const double gap = 10;
  static const double indent = tileSize + gap;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: tileSize,
          height: tileSize,
          decoration: BoxDecoration(
            // Derived from the icon's own colour, so a section only ever
            // has to choose one colour and the tile follows.
            color: iconColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(icon, size: 17, color: iconColor),
        ),
        const SizedBox(width: gap),
        Flexible(
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: Color(0xFF1F2937),
            ),
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 8),
          trailing!,
        ],
      ],
    );
  }
}

/// A heading plus a paragraph — "Traditional Medical Use", "Plant Part
/// Used", and so on.
class InfoSection extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final String body;

  const InfoSection({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeading(icon: icon, iconColor: iconColor, label: label),
        const SizedBox(height: 10),
        Text(
          body,
          // Matches the text inside the illness cards, so the two kinds of
          // section read at the same weight down the page.
          style: const TextStyle(
            fontSize: 13,
            height: 1.6,
            color: Color(0xFF4B5563),
          ),
        ),
      ],
    );
  }
}