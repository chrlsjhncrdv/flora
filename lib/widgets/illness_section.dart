import 'package:flutter/material.dart';

import '../data/illness.dart';
import 'info_section.dart';

/// The "Illnesses Treated" block on the result and detail screens.
///
/// Deliberately not an [InfoSection] with joined text. A plant treats
/// several illnesses — Buyo treats five — and each carries its own
/// description of what that illness is. Run together as one paragraph
/// they read as a single condition; as separate cards the reader can see
/// where one ends and the next begins.
class IllnessSection extends StatelessWidget {
  final List<Illness> illnesses;

  const IllnessSection({super.key, required this.illnesses});

  /// Cycled so adjacent cards differ. Colour carries no meaning here — it
  /// is only separation, which is why any illness may take any colour.
  static const _accents = [
    Color(0xFF15803D), // green
    Color(0xFF0891B2), // teal
    Color(0xFF7C3AED), // violet
    Color(0xFFB45309), // amber
  ];

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeading(
          // A bandage reads as "treated" more directly than a cross,
          // which people associate with hospitals rather than remedy.
          icon: Icons.healing_rounded,
          iconColor: const Color(0xFF0891B2),
          label: 'Illnesses Treated',
          trailing: illnesses.isEmpty
              ? null
              : Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF3F4F6),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '${illnesses.length}',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF6B7280),
                    ),
                  ),
                ),
        ),
        const SizedBox(height: 10),
        if (illnesses.isEmpty)
          Padding(
            padding: const EdgeInsets.only(left: SectionHeading.indent, top: 2),
            child: const Text(
              'No illnesses have been documented for this plant yet.',
              style: TextStyle(
                fontSize: 13,
                height: 1.6,
                color: Color(0xFF6B7280),
              ),
            ),
          )
        else
          for (var i = 0; i < illnesses.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _IllnessCard(
                illness: illnesses[i],
                accent: _accents[i % _accents.length],
              ),
            ),
      ],
    );
  }
}

class _IllnessCard extends StatelessWidget {
  final Illness illness;
  final Color accent;

  const _IllnessCard({required this.illness, required this.accent});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 13),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text(
                  illness.name,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ),
              // The paper spells several illnesses two ways. Showing the
              // variant means someone who knows it as "Surep" recognises
              // the entry filed under "Surip".
              if ((illness.alsoKnownAs ?? '').isNotEmpty) ...[
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    'also ${illness.alsoKnownAs}',
                    style: const TextStyle(
                      fontSize: 11,
                      fontStyle: FontStyle.italic,
                      color: Color(0xFF9CA3AF),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (illness.description.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              illness.description,
              style: const TextStyle(
                fontSize: 13,
                height: 1.6,
                color: Color(0xFF4B5563),
              ),
            ),
          ],
        ],
      ),
    );
  }
}