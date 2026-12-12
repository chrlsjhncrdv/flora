import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../utils/instant_route.dart';
import '../widgets/glass_circle_button.dart';
import '../widgets/illness_section.dart';
import '../widgets/info_section.dart';
import '../widgets/pressable.dart';
import 'library_screen.dart';
import '../data/illness.dart';
import '../data/plant_part.dart';
import '../data/viewer_framing.dart';
import 'viewer_screen.dart';

/// Scan-result screen — shows what the camera matched, with a hero photo,
/// an info sheet, and a "View 3D Model" call to action.
///
/// Ported from a Figma Make React (.tsx) design drawn at a fixed 390x844
/// reference frame. As with [CameraScreen], nothing here is hard-coded to
/// that frame: the hero photo is a 4:3 box sized off the actual screen
/// width, and the info sections live inside a scroll view so they never
/// overflow on short devices (iPhone SE, small Android phones) — they
/// just become scrollable, while the CTA button always stays pinned at
/// the bottom.
class ResultScreen extends StatefulWidget {
  /// Called when the user taps the back button on the hero photo.
  /// Defaults to popping the current route if not provided.
  final VoidCallback? onBack;

  /// Called when the user taps "View 3D Model".
  final VoidCallback? onViewModel;

  /// Called when the user taps the "Scan" tab while already on this screen.
  /// Defaults to popping back to the camera screen if not provided.
  final VoidCallback? onScan;

  /// Called when the user taps the "Library" tab. Defaults to pushing
  /// [LibraryScreen] if not provided.
  final VoidCallback? onLibrary;

  // ── Species data ──────────────────────────────────────────────────────
  // All of these default to the original curated Pili content, so the
  // existing Camera → Result flow needs zero changes. LibraryScreen fills
  // these in per selected species instead.

  final String name;
  final String scientificName;
  final String status;

  /// herb, shrub, tree or vine.
  final String growthForm;
  final Color statusColor;
  final Color statusBg;

  /// True for placeholder/library-sample species — swaps the curated Pili
  /// description/habitat/ecology text for a generic "not yet documented"
  /// note, since that copy doesn't exist per-species yet.
  final bool isSample;

  final String heroImage;

  /// Model confidence for this match, 0.0–1.0. Drives the "N% match" chip
  /// on the hero photo. Defaults to the app's original hardcoded 97% so
  /// any caller that doesn't pass a real score (e.g. LibraryScreen showing
  /// curated, non-scanned content) keeps its previous appearance exactly.
  final double matchConfidence;

  final String traditionalMedicalUse;
  final String plantPartUsed;

  /// The illnesses this plant treats, each with its own description.
  /// Rendered as separate cards rather than one paragraph, because the
  /// text belongs to the illness and a plant may treat five of them.
  final List<Illness> illnesses;

  /// Path to this species' `.glb` model. Defaults to the bundled Pili
  /// demo model so the original zero-args flow is unchanged. Pass `null`
  /// for a species that hasn't been 3D-modeled yet — ViewerScreen shows a
  /// "coming soon" state instead of trying to load nothing.
  final String? modelPath;

  /// Real per-species text for the 3D viewer's Flower/Leaves/Roots
  /// buttons — from `SpeciesInfo.parts`.
  /// Null falls back to whatever `_modelRegions` has hardcoded for
  /// [modelPath] in `viewer_screen.dart`, same as the original Pili demo
  /// flow (which has no part breakdown in Supabase).
  /// Labelled regions of the 3D model, passed straight through to
  /// `ViewerScreen`.
  final List<PlantPart> parts;

  /// Camera framing for the 3D viewer, straight from the species row.
  /// Passed through untouched — this screen has no interest in it beyond
  /// handing it to `ViewerScreen`.
  final ViewerFraming framing;

  /// Raw bytes of a photo just taken with the camera. When provided, this
  /// takes priority over [heroImage] — the hero shows the actual capture
  /// (via `Image.memory`) instead of a bundled asset. Reading the file as
  /// bytes up front (rather than holding onto the `XFile`/path) keeps this
  /// screen's rendering synchronous and identical across every platform,
  /// including web, where a raw file path isn't something `Image.file` can
  /// use.
  final Uint8List? capturedPhotoBytes;

  const ResultScreen({
    super.key,
    this.onBack,
    this.onViewModel,
    this.onScan,
    this.onLibrary,
    this.name = 'Pili',
    this.scientificName = 'Canarium ovatum',
    this.status = 'Endemic',
    this.growthForm = '',
    this.statusColor = const Color(0xFF0891B2),
    this.statusBg = const Color(0xFFCFFAFE),
    this.isSample = false,
    // Only ever seen in a preview: every real result passes the photo
    // that was just taken, which is shown instead.
    this.heroImage = 'assets/images/photo_placeholder.png',
    this.matchConfidence = 0.97,
    // Placeholder text for the preview constructor only. Real values come
    // from the species record.
    this.traditionalMedicalUse =
        'Prepared by crushing, administered dermally, thrice a day.',
    this.plantPartUsed = 'leaf',
    this.illnesses = const [],
    // Null rather than the bundled Pili path: that asset is referenced in
    // several places but is not listed in pubspec.yaml, so defaulting to
    // it pointed the viewer at a file that does not exist. Null shows the
    // "coming soon" state instead.
    this.modelPath,
    this.parts = const [],
    this.framing = ViewerFraming.empty,
    this.capturedPhotoBytes,
  });

  @override
  State<ResultScreen> createState() => _ResultScreenState();
}

class _ResultScreenState extends State<ResultScreen> {
  static const _sheetOverlap = 20.0; // rounded-corner overlap onto the hero photo

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.of(context).padding.top;
    final size = MediaQuery.of(context).size;

    // Hero is a 4:3 box (width : height), sized off the actual screen
    // width, with a safety clamp for unusually short/wide screens.
    final heroHeight = (size.width * 3 / 4).clamp(200.0, size.height * 0.5).toDouble();

    return Scaffold(
      backgroundColor: const Color(0xFFFAFDFB),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                _HeroPhoto(
                  height: heroHeight,
                  topInset: topInset,
                  sheetOverlap: _sheetOverlap,
                  image: widget.heroImage,
                  capturedPhotoBytes: widget.capturedPhotoBytes,
                  matchConfidence: widget.matchConfidence,
                  onBack: () {
                    widget.onBack?.call();
                    if (widget.onBack == null) Navigator.maybePop(context);
                  },
                ),
                Positioned(
                  top: heroHeight - _sheetOverlap,
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _InfoSheet(
                    name: widget.name,
                    scientificName: widget.scientificName,
                    status: widget.status,
                    growthForm: widget.growthForm,
                    statusColor: widget.statusColor,
                    statusBg: widget.statusBg,
                    traditionalMedicalUse: widget.traditionalMedicalUse,
                    plantPartUsed: widget.plantPartUsed,
                    illnesses: widget.illnesses,
                    onViewModel: () {
                      widget.onViewModel?.call();
                      if (widget.onViewModel == null) {
                        Navigator.of(context).push(
                          instantRoute(
                            ViewerScreen(
                              modelPath: widget.modelPath,
                              name: widget.name,
                              scientificName: widget.scientificName,
                              parts: widget.parts,
                              framing: widget.framing,
                            ),
                          ),
                        );
                      }
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────────── Hero photo ────────────────────────────────

class _HeroPhoto extends StatelessWidget {
  final double height;
  final double topInset;
  final double sheetOverlap;
  final String image;
  final Uint8List? capturedPhotoBytes;
  final double matchConfidence;
  final VoidCallback onBack;

  const _HeroPhoto({
    required this.height,
    required this.topInset,
    required this.sheetOverlap,
    required this.image,
    required this.capturedPhotoBytes,
    required this.matchConfidence,
    required this.onBack,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: const BorderRadius.only(
        bottomLeft: Radius.circular(24),
        bottomRight: Radius.circular(24),
      ),
      child: SizedBox(
        width: double.infinity,
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // The photo this species/scan was matched from — a fresh
            // camera capture if we have one, otherwise a bundled asset
            // (Library samples, or the default demo Pili photo).
            capturedPhotoBytes != null
                ? Image.memory(capturedPhotoBytes!, fit: BoxFit.cover)
                : Image.asset(image, fit: BoxFit.cover),

            // Scrim so the top buttons stay legible over any photo.
            Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x6B000000), Colors.transparent],
                  stops: [0.0, 0.55],
                ),
              ),
            ),

            // Top buttons.
            Positioned(
              top: topInset,
              left: 0,
              right: 0,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    GlassCircleButton.back(onTap: onBack),
                  ],
                ),
              ),
            ),

            // Confidence chip.
            Positioned(
              right: 16,
              bottom: sheetOverlap + 12,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0x6B000000),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        color: Color(0xFF4ADE80),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '${(matchConfidence * 100).round()}% match',
                      style: const TextStyle(
                        fontWeight: FontWeight.w500,
                        fontSize: 11,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────── Info sheet ────────────────────────────────

class _InfoSheet extends StatelessWidget {
  final String name;
  final String scientificName;
  final String status;

  /// herb, shrub, tree or vine.
  final String growthForm;
  final Color statusColor;
  final Color statusBg;
  final String traditionalMedicalUse;
  final String plantPartUsed;

  /// The illnesses this plant treats, each with its own description.
  /// Rendered as separate cards rather than one paragraph, because the
  /// text belongs to the illness and a plant may treat five of them.
  final List<Illness> illnesses;
  final VoidCallback onViewModel;

  const _InfoSheet({
    required this.name,
    required this.scientificName,
    required this.status,
    this.growthForm = '',
    required this.statusColor,
    required this.statusBg,
    required this.traditionalMedicalUse,
    required this.plantPartUsed,
    this.illnesses = const [],
    required this.onViewModel,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFFFAFDFB),
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(24),
          topRight: Radius.circular(24),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Name row. The conservation status pill is pinned to the top
          // right, on the same line as the common name; growth form takes
          // the place it used to occupy beside the scientific name.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 22,
                        color: Color(0xFF1F2937),
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Text(
                          scientificName,
                          style: const TextStyle(
                            fontStyle: FontStyle.italic,
                            fontSize: 13,
                            color: Color(0xFF6B7280),
                          ),
                        ),
                        // Grey rather than coloured: growth form is a
                        // plain fact about the plant, while the status
                        // pill's colour carries meaning. Two coloured
                        // chips side by side would imply the same of
                        // this one.
                        if (growthForm.trim().isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF3F4F6),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              _capitaliseGrowthForm(growthForm),
                              style: const TextStyle(
                                fontWeight: FontWeight.w500,
                                fontSize: 11,
                                color: Color(0xFF6B7280),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              // Nudged down so it reads as level with the common name
              // rather than with the top of its text box.
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 3),
                  decoration: BoxDecoration(
                    color: statusBg,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    status,
                    style: TextStyle(
                      fontWeight: FontWeight.w500,
                      fontSize: 11,
                      color: statusColor,
                    ),
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 14),
          Container(height: 1, color: const Color(0xFFE5E7EB)),
          const SizedBox(height: 12),

          // Sections scroll if they don't fit — keeps the CTA reachable
          // even on short screens.
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InfoSection(
                    // Mortar and pestle: preparation, which is what this
                    // section actually describes.
                    icon: Icons.local_pharmacy_rounded,
                    iconColor: const Color(0xFF15803D),
                    label: 'Traditional Medical Use',
                    body: traditionalMedicalUse,
                  ),
                  const SizedBox(height: 12),
                  IllnessSection(illnesses: illnesses),
                  const SizedBox(height: 12),
                  InfoSection(
                    icon: Icons.spa_rounded,
                    iconColor: const Color(0xFF0B4D26),
                    label: 'Plant Part Used',
                    body: plantPartUsed,
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 20),

          // CTA.
          SizedBox(
            width: double.infinity,
            height: 52,
            // Pressable rather than ElevatedButton. The ElevatedButton's
            // own press ripple is tinted with the theme's primary colour —
            // green — and drawn over this green button, so pressing it
            // showed nothing at all.
            child: Pressable(
              onTap: onViewModel,
              semanticLabel: 'View 3D Model',
              pressedScale: 0.97,
              builder: (context, pressed, duration) => AnimatedContainer(
                duration: duration,
                curve: Curves.easeOut,
                decoration: BoxDecoration(
                  color: pressed
                      ? const Color(0xFF166534)
                      : const Color(0xFF15803D),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.view_in_ar_rounded,
                        color: Colors.white, size: 18),
                    SizedBox(width: 8),
                    Text(
                      'View 3D Model',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                        color: Colors.white,
                        letterSpacing: 0.1,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// "herb" -> "Herb". The source paper records growth form in lower case;
/// it is shown beside a capitalised scientific name, where lower case
/// reads as a typo.
String _capitaliseGrowthForm(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return value;
  return value[0].toUpperCase() + value.substring(1);
}