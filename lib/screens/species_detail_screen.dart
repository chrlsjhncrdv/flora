import 'package:flutter/material.dart';

import '../utils/instant_route.dart';
import '../utils/species_image.dart';
import '../widgets/glass_circle_button.dart';
import '../widgets/illness_section.dart';
import '../widgets/info_section.dart';
import '../widgets/pressable.dart';
import '../data/illness.dart';
import '../data/plant_part.dart';
import '../data/viewer_framing.dart';
import 'library_screen.dart' show speciesThumbnailProvider;
import 'viewer_screen.dart';

/// Species detail screen — opened from a card on [LibraryScreen].
///
/// Deliberately a separate screen from [ResultScreen] (not just that
/// screen reused with flags), even though the layout is closely related:
/// same hero-photo-over-rounded-sheet structure, but with no "View 3D
/// Model" CTA and no scan-confidence chip, since library browsing isn't a
/// live scan match. The hero photo is a 4:3 box, and the top-right button
/// is a download action instead of an expand/fullscreen one.
///
/// As with the other screens, nothing here is hard-coded to the original
/// 390x844 Figma frame — the hero sizes off the actual screen width, and
/// the info sections scroll on short screens instead of overflowing.
class SpeciesDetailScreen extends StatefulWidget {
  /// Called when the user taps the back button. Defaults to popping back
  /// to the Library grid if not provided.
  final VoidCallback? onBack;

  /// Called when the user taps the "Scan" tab. Defaults to pushing
  /// [CameraScreen] if not provided.
  final VoidCallback? onScan;

  /// Called when the user taps the "Library" tab while already on this
  /// screen. Defaults to popping back to the Library grid if not provided.
  final VoidCallback? onLibrary;

  final String name;
  final String scientificName;
  final String status;

  /// herb, shrub, tree or vine.
  final String growthForm;
  final Color statusColor;
  final Color statusBg;

  /// True only for a species the model detected but that isn't in the
  /// catalog yet (see `camera_screen.dart`'s "not yet documented"
  /// fallback) — swaps the real copy below for a generic placeholder.
  /// Every species reached from the Library grid should pass `false`
  /// here, since it's in the synced catalog by definition.
  final bool isSample;

  /// Real per-species copy, e.g. from `PlantRecord`/`Species` — shown
  /// as-is when [isSample] is false. Ignored (replaced by a generic
  /// placeholder) when [isSample] is true.
  final String traditionalMedicalUse;
  final String plantPartUsed;

  /// The illnesses this plant treats, each with its own description.
  /// Rendered as separate cards rather than one paragraph, because the
  /// text belongs to the illness and a plant may treat five of them.
  final List<Illness> illnesses;

  final String heroImage;
  final String? modelPath;

  /// Real per-species text for each body-part region shown in the 3D
  /// viewer's Flower/Leaves/Roots buttons — from `PlantRecord`'s
  /// `SpeciesInfo.parts`. Just passed straight through
  /// to `ViewerScreen`; this screen doesn't render them itself.
  /// Labelled regions of the 3D model, passed straight through to
  /// `ViewerScreen`.
  final List<PlantPart> parts;

  /// Camera framing for the 3D viewer, straight from the species row.
  /// Passed through untouched — this screen has no interest in it beyond
  /// handing it to `ViewerScreen`.
  final ViewerFraming framing;

  const SpeciesDetailScreen({
    super.key,
    this.onBack,
    this.onScan,
    this.onLibrary,
    required this.name,
    required this.scientificName,
    required this.status,
    this.growthForm = '',
    required this.statusColor,
    required this.statusBg,
    required this.isSample,
    required this.traditionalMedicalUse,
    required this.plantPartUsed,
    this.illnesses = const [],
    required this.heroImage,
    this.modelPath,
    this.parts = const [],
    this.framing = ViewerFraming.empty,
  });

  @override
  State<SpeciesDetailScreen> createState() => _SpeciesDetailScreenState();
}

class _SpeciesDetailScreenState extends State<SpeciesDetailScreen> {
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
                  image: widget.heroImage,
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
                    isSample: widget.isSample,
                    traditionalMedicalUse: widget.traditionalMedicalUse,
                    plantPartUsed: widget.plantPartUsed,
                    illnesses: widget.illnesses,
                    onViewModel: () {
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
  final String image;
  final VoidCallback onBack;

  const _HeroPhoto({
    required this.height,
    required this.topInset,
    required this.image,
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
            // Thumbnail during the transition, full-size photo after it.
            _HeaderPhoto(image: image),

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
  final bool isSample;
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
    required this.isSample,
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

          // Sections scroll if they don't fit on short screens.
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InfoSection(
                    icon: Icons.local_pharmacy_rounded,
                    iconColor: const Color(0xFF15803D),
                    label: 'Traditional Medical Use',
                    body: isSample
                        ? 'Traditional medical use for this sample species '
                            'hasn\'t been documented yet.'
                        : traditionalMedicalUse,
                  ),
                  const SizedBox(height: 12),
                  IllnessSection(illnesses: isSample ? const [] : illnesses),
                  const SizedBox(height: 12),
                  InfoSection(
                    icon: Icons.spa_rounded,
                    iconColor: const Color(0xFF0B4D26),
                    label: 'Plant Part Used',
                    body: isSample
                        ? 'The plant part used for this sample species '
                            'hasn\'t been documented yet.'
                        : plantPartUsed,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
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

/// The header photo: the thumbnail straight away, the full-size photo once
/// the screen has finished arriving.
///
/// The full-size photo used to start loading the moment the screen opened,
/// so decoding it and getting it onto the screen landed in the middle of
/// the opening transition — a likely cause of the lag going into a
/// species. The thumbnail is already decoded, since the Library just showed
/// it, so it costs nothing during the transition; the full-size one then
/// fades in over it once nothing else is moving.
class _HeaderPhoto extends StatefulWidget {
  final String image;

  const _HeaderPhoto({required this.image});

  @override
  State<_HeaderPhoto> createState() => _HeaderPhotoState();
}

class _HeaderPhotoState extends State<_HeaderPhoto> {
  bool _loadFull = false;
  Animation<double>? _routeAnimation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.animation;
    if (identical(animation, _routeAnimation)) return;

    _routeAnimation?.removeStatusListener(_onRouteStatus);
    _routeAnimation = animation;

    // No route animation, or already finished: nothing to wait for.
    if (animation == null || animation.status == AnimationStatus.completed) {
      _loadFull = true;
    } else {
      animation.addStatusListener(_onRouteStatus);
    }
  }

  void _onRouteStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted && !_loadFull) {
      setState(() => _loadFull = true);
    }
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_onRouteStatus);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Image(
          image: speciesThumbnailProvider(widget.image),
          fit: BoxFit.cover,
        ),
        if (_loadFull)
          Image(
            image: speciesImageProvider(widget.image),
            fit: BoxFit.cover,
            frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
              if (wasSynchronouslyLoaded) return child;
              return AnimatedOpacity(
                opacity: frame == null ? 0 : 1,
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOut,
                child: child,
              );
            },
          ),
      ],
    );
  }
}