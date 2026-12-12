import 'dart:async';

import 'package:flutter/material.dart';

import '../data/illness.dart';
import '../data/plant_part.dart';
import '../data/viewer_framing.dart';
import '../data/plant_record.dart';
import '../data/species_repository.dart';
import '../utils/forward_route.dart';
import '../utils/species_image.dart';
import '../widgets/pressable.dart';
import 'species_detail_screen.dart';

/// A documented species, as listed in the Library. Kept as a thin,
/// stable-shaped wrapper around [PlantRecord] so any existing code that
/// constructs [LibraryScreen] with an `onPlantSelect` callback keyed on
/// this type doesn't need to change even though the data underneath now
/// comes from Supabase (via [SpeciesRepository]) instead of a hardcoded
/// list.
class Species {
  final String common;
  final String scientific;
  final String status;
  final Color statusColor;
  final Color statusBg;
  final bool sample;
  final String photo;
  final String? modelPath;
  final String traditionalMedicalUse;
  final String plantPartUsed;

  /// herb, shrub, tree or vine.
  final String growthForm;

  /// What the Library's categories are built from.
  final List<Illness> illnesses;

  final List<PlantPart> parts;

  /// Camera framing for the 3D viewer, carried straight from the record.
  final ViewerFraming framing;

  const Species({
    required this.common,
    required this.scientific,
    required this.status,
    required this.statusColor,
    required this.statusBg,
    required this.sample,
    required this.photo,
    this.modelPath,
    this.traditionalMedicalUse = '',
    this.plantPartUsed = '',
    this.growthForm = '',
    this.illnesses = const [],
    this.parts = const [],
    this.framing = ViewerFraming.empty,
  });

  factory Species.fromRecord(PlantRecord record) {
    final (color, bg) = record.statusColors;
    return Species(
      common: record.commonName,
      scientific: record.scientificName,
      status: record.conservationStatus,
      illnesses: record.illnesses,
      traditionalMedicalUse: record.traditionalMedicalUse,
      plantPartUsed: record.plantPartUsed,
      growthForm: record.growthForm,
      statusColor: color,
      statusBg: bg,
      // Every record synced from the real `plants` table is documented
      // content, not a placeholder — `sample` stays reserved for the
      // "detected but not yet in the catalog" case camera_screen.dart
      // already handles separately.
      sample: false,
      photo: record.displayImagePath,
      modelPath: record.displayModelPath,
      parts: record.parts,
      framing: record.framing,
    );
  }
}

/// Species library — search, filter by illness treated, and browse a
/// grid of documented plants. Tapping a card opens [SpeciesDetailScreen]
/// with that species' real info.
///
/// Ported from a Figma Make React (.tsx) design drawn at a fixed 390x844
/// reference frame. The grid adapts its column count to the available
/// width (2 columns on a phone, more on a tablet) instead of being fixed
/// at 2 like the original.
///
/// The catalog itself now comes from [SpeciesRepository] — the same
/// on-device cache `camera_screen.dart`'s scan flow reads from — instead
/// of a hardcoded list, so a species an admin adds in Supabase shows up
/// here (and is scannable) the next time this device syncs, with no app
/// update required. This screen listens for [SpeciesRepository]'s
/// change notifications and rebuilds automatically if a background sync
/// completes while it's open.
class LibraryScreen extends StatefulWidget {
  /// Called when the user taps the "Scan" tab. Defaults to popping back
  /// to whichever screen pushed this one.
  final VoidCallback? onScan;

  /// Called with the tapped species and its photo. Defaults to pushing
  /// [SpeciesDetailScreen] populated with that species' info.
  final void Function(Species species, String photo)? onPlantSelect;

  const LibraryScreen({super.key, this.onScan, this.onPlantSelect});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

/// A species photo decoded at card size rather than full resolution.
///
/// Cards are about 170 logical pixels wide, but were decoding the whole
/// photo. That was slow, and 27 full-size photos overflow Flutter's image
/// cache, so photos scrolled past were thrown away and decoded again on the
/// way back — the pop-in while scrolling. 480 pixels covers a 170-wide card
/// on a ~2.8x screen, so it is no softer on the phone; ResizeImage keeps
/// the aspect ratio when only a width is given.
///
/// Public so the splash screen can warm the same cache entries. The width
/// is part of the cache key, so warming a different size would not help.
ImageProvider speciesThumbnailProvider(String photo) =>
    ResizeImage(speciesImageProvider(photo), width: 480);

class _LibraryScreenState extends State<LibraryScreen>
    with WidgetsBindingObserver {
  // ── Opening skeleton ────────────────────────────────────────────────────
  //
  // Placeholder cards shimmer in the grid while the photos decode, then the
  // real cards fade in over them. Only the grid waits: the header, search
  // and categories need nothing loaded, so they appear straight away.

  // Both start as "not ready" and are corrected in initState from what the
  // image cache actually holds.
  bool _photosReady = false;
  bool _skeletonGone = false;
  bool _preparing = false;

  /// Whether the first screenful of cards rises in one after another.
  ///
  /// Only when the photos are already decoded — when the skeleton is
  /// showing, it is the skeleton that fades into the cards, and a cascade
  /// on top of that would be two entrances at once. And only for cards
  /// built in the first moments on screen ([_cascadeUntil]): cards
  /// reached later by scrolling simply appear, as they should.
  bool _cascadeOnEntry = false;
  DateTime _cascadeUntil = DateTime.now();

  /// Whether every card's thumbnail is decoded and in the image cache
  /// right now.
  ///
  /// Asked of the cache itself rather than remembered in a flag. A flag set
  /// on the first visit went stale: when the app goes into the background,
  /// Android asks it to free memory and Flutter clears its image cache, so
  /// the flag still said "warm" over an empty cache — the skeleton was
  /// skipped and every card showed its bare placeholder while the photos
  /// decoded again.
  ///
  /// A cache key that cannot be worked out synchronously counts as not
  /// cached. Photos on disk resolve synchronously, so in practice this only
  /// errs toward showing the skeleton, never toward skipping it wrongly.
  bool _allThumbnailsCached() {
    final cache = PaintingBinding.instance.imageCache;
    for (final species in _allSpecies) {
      var known = false;
      var ready = false;
      speciesThumbnailProvider(species.photo)
          .obtainKey(ImageConfiguration.empty)
          .then((key) {
        known = true;
        final status = cache.statusForKey(key);
        // Decoded and held — not merely requested. A pending image would
        // still show the bare placeholder.
        ready = !status.pending && (status.keepAlive || status.live);
      });
      if (!known || !ready) return false;
    }
    return true;
  }

  /// Decodes evicted photos again without touching what is on screen.
  ///
  /// Deliberately does NOT bring the skeleton back. Returning to an app,
  /// people expect to be exactly where they left off; a placeholder layout
  /// laid over the specific cards they were looking at is the wrong thing
  /// to show then. Instead each card with a missing photo shimmers in its
  /// own photo area (see _PhotoPlaceholder), in place, and this warms the
  /// rest so the cards further down are ready before they are scrolled to.
  void _rewarmInBackground() {
    if (_preparing || !mounted || _allThumbnailsCached()) return;
    _preparing = true;
    Future.wait([
      for (final s in _allSpecies)
        precacheImage(speciesThumbnailProvider(s.photo), context)
            .catchError((Object _) {}),
    ]).whenComplete(() => _preparing = false);
  }

  bool _syncScheduled = false;

  /// Opportunistic refresh — a cheap no-op if nothing changed upstream,
  /// and safe to ignore offline — but only once the transition into this
  /// screen has finished.
  ///
  /// It used to start in initState, at the first frame of the transition.
  /// A sync fetches, parses, writes to the local database and can download
  /// and resize photos, much of it on the same thread that draws the
  /// animation, and doing that underneath the transition is what made it
  /// stutter. A few hundred milliseconds later costs nothing.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_syncScheduled) return;
    _syncScheduled = true;

    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || animation.status == AnimationStatus.completed) {
      SpeciesRepository.instance.sync();
      return;
    }

    void onStatus(AnimationStatus status) {
      if (status == AnimationStatus.completed) {
        animation.removeStatusListener(onStatus);
        if (mounted) SpeciesRepository.instance.sync();
      }
    }

    animation.addStatusListener(onStatus);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back from the background is exactly when the cache may have
    // been cleared underneath an already-open Library.
    if (state == AppLifecycleState.resumed) _rewarmInBackground();
  }

  /// Long enough for the shimmer to be seen once. Decoding thumbnails can
  /// finish in a few dozen milliseconds, and a skeleton that appears and
  /// vanishes that fast reads as a flicker rather than as loading.
  static const _minSkeletonTime = Duration(milliseconds: 550);

  Future<void> _prepareThumbnails() async {
    if (_preparing) return;
    _preparing = true;
    final watch = Stopwatch()..start();
    final species = _allSpecies;

    await Future.wait([
      for (final s in species)
        precacheImage(speciesThumbnailProvider(s.photo), context)
            .catchError((Object _) {}),
    ]).timeout(const Duration(seconds: 8), onTimeout: () => <void>[]);

    final remaining = _minSkeletonTime - watch.elapsed;
    if (remaining > Duration.zero) await Future.delayed(remaining);

    _preparing = false;
    if (mounted) setState(() => _photosReady = true);
  }

  String _activeFilter = 'All';
  String _query = '';

  @override
  void initState() {
    super.initState();
    SpeciesRepository.instance.addListener(_onCatalogChanged);
    WidgetsBinding.instance.addObserver(this);

    // Already decoded — typically a return visit in the same session — and
    // there is nothing to wait for, so no skeleton at all.
    if (_allThumbnailsCached()) {
      _photosReady = true;
      _skeletonGone = true;
      _cascadeOnEntry = true;
      _cascadeUntil = DateTime.now().add(const Duration(milliseconds: 1100));
    } else {
      // After the first frame, because precacheImage needs a context that
      // is already in the tree.
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _prepareThumbnails());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SpeciesRepository.instance.removeListener(_onCatalogChanged);
    _toastTimer?.cancel();
    super.dispose();
  }

  // The refresh result message. Kept after it fades out rather than
  // cleared, so the fade-out has something to fade — clearing it would
  // make the text vanish instantly instead.
  SyncResult? _toast;
  bool _toastVisible = false;
  Timer? _toastTimer;

  void _showToast(SyncResult result) {
    _toastTimer?.cancel();
    setState(() {
      _toast = result;
      _toastVisible = true;
    });
    _toastTimer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted) setState(() => _toastVisible = false);
    });
  }

  void _onCatalogChanged() {
    if (mounted) setState(() {});
  }

  /// Pull-to-refresh. Always answers, so the gesture never looks like it
  /// did nothing — the common case is that nothing changed, and without a
  /// message that is indistinguishable from the pull being broken.
  Future<void> _onRefresh() async {
    final result = await SpeciesRepository.instance.sync();
    if (!mounted) return;
    _showToast(result);
  }

  /// Species with a photo, A to Z by common name.
  ///
  /// The catalog holds every plant from the source paper, but most have no
  /// picture yet, and a grid of identical grey placeholders is worse than a
  /// short list — it reads as broken rather than as incomplete.
  ///
  /// Only the Library is filtered. A scan still matches a species with no
  /// photo and shows its record, because the result screen displays the
  /// photo the user just took. Hiding it there would turn a documented
  /// plant into "not yet documented", which is a worse lie than a thin
  /// Library.
  ///
  /// Sorted here rather than relying on the repository, whose order is
  /// "most recently updated first" — so the Library reshuffled every time
  /// an admin edited a species. The scientific name breaks ties between
  /// two plants that share a common name.
  List<Species> get _allSpecies {
    final list = SpeciesRepository.instance.all
        .where((record) => record.hasPhoto)
        .map(Species.fromRecord)
        .toList();
    list.sort((a, b) {
      final byCommon =
          a.common.toLowerCase().compareTo(b.common.toLowerCase());
      return byCommon != 0
          ? byCommon
          : a.scientific.toLowerCase().compareTo(b.scientific.toLowerCase());
    });
    return list;
  }

  /// Categories come from the illness catalog, not from the illnesses
  /// that happen to be linked to a plant. An illness with no plants yet
  /// still appears — an empty category is information, whereas a missing
  /// one looks like the app forgot it.
  ///
  /// "All" first, then the illnesses A to Z.
  List<String> get _filters {
    final names = SpeciesRepository.instance.allIllnesses
        .map((i) => i.name)
        .toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return ['All', ...names];
  }

  List<Species> get _visible {
    final query = _query.toLowerCase();
    return _allSpecies.where((s) {
      // Matched against the linked illness rows rather than text. The
      // source paper spells several illnesses two ways, so comparing
      // strings would quietly drop plants from their own category.
      final matchesFilter = _activeFilter == 'All' ||
          s.illnesses.any((i) => i.name == _activeFilter);
      final matchesQuery = query.isEmpty ||
          s.common.toLowerCase().contains(query) ||
          s.scientific.toLowerCase().contains(query);
      return matchesFilter && matchesQuery;
    }).toList();
  }

  void _selectSpecies(Species species) {
    // Leave the search bar before leaving the screen. Otherwise Flutter
    // hands focus back to it on the way back, and the field comes back
    // highlighted (and can pop the keyboard up again).
    FocusManager.instance.primaryFocus?.unfocus();

    if (widget.onPlantSelect != null) {
      widget.onPlantSelect!(species, species.photo);
      return;
    }
    Navigator.of(context).push(
      fadeRoute(
        SpeciesDetailScreen(
          name: species.common,
          scientificName: species.scientific,
          status: species.status,
          statusColor: species.statusColor,
          statusBg: species.statusBg,
          isSample: species.sample,
          traditionalMedicalUse: species.traditionalMedicalUse,
          plantPartUsed: species.plantPartUsed,
          growthForm: species.growthForm,
          illnesses: species.illnesses,
          heroImage: species.photo,
          modelPath: species.modelPath,
          parts: species.parts,
          framing: species.framing,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        _buildPage(context),
        _toastLayer(context),
      ],
    );
  }

  /// A plain fade, in and out. Not a SnackBar: a floating SnackBar brings
  /// Material's own entrance motion with it, which is not a pure fade.
  Widget _toastLayer(BuildContext context) {
    final result = _toast;
    return Positioned(
      left: 16,
      right: 16,
      bottom: 16 + MediaQuery.of(context).padding.bottom,
      // Never blocks a tap on the list beneath it, even mid-fade.
      child: IgnorePointer(
        child: AnimatedOpacity(
          opacity: _toastVisible ? 1 : 0,
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeInOut,
          child: result == null
              ? const SizedBox.shrink()
              : _SyncToast(result: result),
        ),
      ),
    );
  }

  Widget _buildPage(BuildContext context) {
    final visible = _visible;
    final filters = _filters;
    if (!filters.contains(_activeFilter)) _activeFilter = 'All';

    return Scaffold(
      backgroundColor: const Color(0xFFFAFDFB),
      body: SafeArea(
        child: Column(
          children: [
            // ── Header ──────────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Library',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 24,
                      color: Color(0xFF1F2937),
                      height: 1.2,
                    ),
                  ),
                  const SizedBox(height: 3),
                  const Text(
                    'Browse documented species in the Partido District',
                    style: TextStyle(fontSize: 13, color: Color(0xFF9CA3AF)),
                  ),

                  // Search bar.
                  const SizedBox(height: 14),
                  _SearchField(onChanged: (v) => setState(() => _query = v)),

                  // Filter chips.
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 30,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: filters.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 7),
                      itemBuilder: (context, i) {
                        final f = filters[i];
                        final active = f == _activeFilter;
                        return _FilterChip(
                          label: f,
                          active: active,
                          onTap: () => setState(() => _activeFilter = f),
                        );
                      },
                    ),
                  ),

                  // Count row.
                  const SizedBox(height: 14),
                  Text(
                    '${visible.length} species',
                    style: const TextStyle(
                      fontWeight: FontWeight.w500,
                      fontSize: 12,
                      color: Color(0xFF6B7280),
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
              ),
            ),

            // ── Grid / empty state ─────────────────────────────────────
            Expanded(
              // Android stretches a scrollable's whole subtree on
              // overscroll, so pulling to refresh visibly squashed and
              // elongated the plant cards. Removed here, leaving the
              // refresh spinner as the only thing that moves.
              child: ScrollConfiguration(
                behavior: const _NoStretchScrollBehavior(),
                child: RefreshIndicator(
                  onRefresh: _onRefresh,
                  child: visible.isEmpty
                      ? ListView(
                          // ListView (not a bare Center) so pull-to-refresh
                          // still works when the catalog is empty — e.g. a
                          // brand new device that hasn't synced yet.
                          children: const [
                            SizedBox(height: 120),
                            _EmptyState(),
                          ],
                        )
                      : Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final columns = (constraints.maxWidth / 170)
                                  .floor()
                                  .clamp(2, 5);
                              final grid = GridView.builder(
                                // Keeps the scroll position if the grid is
                                // ever rebuilt, rather than returning to the
                                // top.
                                key: const PageStorageKey<String>(
                                    'library-grid'),
                                itemCount: visible.length,
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: columns,
                                  mainAxisSpacing: 12,
                                  crossAxisSpacing: 12,
                                  childAspectRatio: 0.66,
                                ),
                                itemBuilder: (context, i) {
                                  final species = visible[i];
                                  return _CascadeIn(
                                    index: i,
                                    enabled: _cascadeOnEntry &&
                                        i < columns * 3 &&
                                        DateTime.now().isBefore(_cascadeUntil),
                                    child: _PlantCard(
                                      species: species,
                                      onTap: () => _selectSpecies(species),
                                    ),
                                  );
                                },
                              );

                              // Always the same Stack with the grid first,
                              // whether or not the skeleton is showing.
                              // Returning the grid on its own once the
                              // skeleton had gone put it at a different
                              // place in the tree, which Flutter treats as a
                              // new widget — so it was rebuilt from scratch
                              // and lost its scroll position.
                              return Stack(
                                children: [
                                  grid,
                                  if (!_skeletonGone)
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        ignoring: _photosReady,
                                        child: AnimatedOpacity(
                                          opacity: _photosReady ? 0 : 1,
                                          duration: const Duration(
                                              milliseconds: 380),
                                          curve: Curves.easeOut,
                                          onEnd: () {
                                            if (_photosReady && mounted) {
                                              setState(
                                                  () => _skeletonGone = true);
                                            }
                                          },
                                          // As many placeholders as there
                                          // are real cards coming, up to a
                                          // screenful — so the skeleton
                                          // promises exactly what then
                                          // arrives.
                                          child: _SkeletonGrid(
                                            columns: columns,
                                            count: visible.length
                                                .clamp(0, columns * 4),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────── Header pieces ──────────────────────────────

/// The search bar.
///
/// Stateful so it can own its focus. On Android the back button hides the
/// keyboard but leaves the field focused, so the green "focused" border
/// stayed on after the keyboard was gone. Focus is now dropped when the
/// keyboard closes, when the user taps anywhere outside the field, and when
/// they press the keyboard's search key.
class _SearchField extends StatefulWidget {
  final ValueChanged<String> onChanged;

  const _SearchField({required this.onChanged});

  @override
  State<_SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<_SearchField>
    with WidgetsBindingObserver {
  final _focus = FocusNode();
  bool _keyboardWasOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  /// Called whenever the window's insets change — including the keyboard
  /// opening and closing. Read from the platform view rather than
  /// MediaQuery, because the Scaffold removes the keyboard inset from the
  /// MediaQuery its body sees, so inside the page it always reads zero.
  @override
  void didChangeMetrics() {
    final bottom = WidgetsBinding
            .instance.platformDispatcher.implicitView?.viewInsets.bottom ??
        0.0;
    final keyboardOpen = bottom > 0;
    if (_keyboardWasOpen && !keyboardOpen && _focus.hasFocus) {
      _focus.unfocus();
    }
    _keyboardWasOpen = keyboardOpen;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 42,
      child: TextField(
        focusNode: _focus,
        onChanged: widget.onChanged,
        onTapOutside: (_) => _focus.unfocus(),
        // The keyboard's action key becomes "search", and pressing it
        // closes the keyboard and drops focus.
        textInputAction: TextInputAction.search,
        style: const TextStyle(fontSize: 13, color: Color(0xFF1F2937)),
        decoration: InputDecoration(
          hintText: 'Search species…',
          hintStyle: const TextStyle(fontSize: 13, color: Color(0xFF9CA3AF)),
          prefixIcon: const Icon(Icons.search_rounded,
              size: 18, color: Color(0xFF9CA3AF)),
          filled: true,
          fillColor: Colors.white,
          contentPadding: const EdgeInsets.symmetric(vertical: 0),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(999),
            borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(999),
            borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(999),
            borderSide: const BorderSide(color: Color(0xFF15803D)),
          ),
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _FilterChip(
      {required this.label, required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? const Color(0xFF15803D) : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
        side: active
            ? BorderSide.none
            : const BorderSide(color: Color(0xFFD1D5DB)),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w500,
                fontSize: 12,
                color: active ? Colors.white : const Color(0xFF6B7280),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('🌿', style: TextStyle(fontSize: 32)),
          SizedBox(height: 8),
          Text(
            'No species found',
            style: TextStyle(fontSize: 13, color: Color(0xFF9CA3AF)),
          ),
          SizedBox(height: 4),
          Text(
            'Pull down to sync, or check your connection.',
            style: TextStyle(fontSize: 11, color: Color(0xFFD1D5DB)),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────────── Plant card ─────────────────────────────────

class _PlantCard extends StatelessWidget {
  final Species species;
  final VoidCallback onTap;

  const _PlantCard({required this.species, required this.onTap});

  @override
  Widget build(BuildContext context) {
    // The same pressed state as every other button in the app. Replaces an
    // InkWell ripple, which drew beneath the photo and so was hidden over
    // most of the card.
    return Pressable(
      onTap: onTap,
      semanticLabel: species.common,
      // A little less than the buttons' 0.96: a card is much larger, and
      // the same scale moves its edges further.
      pressedScale: 0.97,
      builder: (context, pressed, duration) => AnimatedContainer(
        duration: duration,
        curve: Curves.easeOut,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: pressed
                ? const Color(0xFF86EFAC)
                : const Color(0xFFE5E7EB),
          ),
        ),
        // A faint shade over the whole card, photo included. Black at both
        // ends, so only the opacity animates — animating from
        // Colors.transparent would pass through a dark flash.
        foregroundDecoration: BoxDecoration(
          color: Colors.black.withValues(alpha: pressed ? 0.05 : 0),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Photo. Expanded (not a fixed AspectRatio) so this absorbs
            // whatever space the grid cell has left after the info
            // section below takes what it needs.
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Same soft green as the skeleton, so a card waiting
                  // on its photo matches the loading screen rather than
                  // showing the old cyan.
                  Container(color: const Color(0xFFE6F4EC)),
                  Image(
                    image: speciesThumbnailProvider(species.photo),
                    fit: BoxFit.cover,
                    // A photo that is already decoded appears at once.
                    // One that still has to — a species that arrived in
                    // a refresh after the skeleton — fades in instead of
                    // snapping onto the card. (This used to print a debug
                    // line on every build of every card, which ran in
                    // release builds too.)
                    frameBuilder:
                        (context, child, frame, wasSynchronouslyLoaded) {
                      if (wasSynchronouslyLoaded) return child;
                      final loaded = frame != null;
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          // Shimmers while the photo decodes, then goes
                          // still underneath it — so it costs nothing
                          // once covered.
                          _PhotoPlaceholder(shimmering: !loaded),
                          AnimatedOpacity(
                            opacity: loaded ? 1 : 0,
                            duration: const Duration(milliseconds: 260),
                            curve: Curves.easeOut,
                            child: child,
                          ),
                        ],
                      );
                    },
                  ),
                  if (species.sample)
                    Positioned(
                      top: 7,
                      left: 7,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.38),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          'SAMPLE',
                          style: TextStyle(
                            fontSize: 8,
                            color: Colors.white.withValues(alpha: 0.8),
                            letterSpacing: 0.4,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),

            // Info.
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    species.common,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                      color: Color(0xFF1F2937),
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    species.scientific,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontStyle: FontStyle.italic,
                      fontSize: 11,
                      color: Color(0xFF9CA3AF),
                    ),
                  ),
                  const SizedBox(height: 7),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: species.statusBg,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    // Scales down rather than wrapping, so a long status
                    // such as "Not covered by DAO 2026-20" stays one line
                    // on a narrow phone.
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        species.status,
                        maxLines: 1,
                        style: TextStyle(
                          fontWeight: FontWeight.w500,
                          fontSize: 10,
                          color: species.statusColor,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The message shown after a pull-to-refresh.
class _SyncToast extends StatelessWidget {
  final SyncResult result;

  const _SyncToast({required this.result});

  @override
  Widget build(BuildContext context) {
    final (icon, colour) = result.offline
        ? (Icons.wifi_off_rounded, const Color(0xFFFBBF24))
        : result.failed
            ? (Icons.error_outline_rounded, const Color(0xFFF87171))
            : result.changedAnything
                ? (Icons.check_circle_rounded, const Color(0xFF4ADE80))
                : (Icons.verified_rounded, const Color(0xFF86EFAC));

    // Material, not a bare Container: this layer sits outside the
    // Scaffold, and Text with no Material ancestor renders with Flutter's
    // yellow debug underline.
    return Material(
      color: const Color(0xFF1F2937),
      elevation: 6,
      shadowColor: Colors.black26,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Icon(icon, size: 18, color: colour),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                result.message,
                style: const TextStyle(fontSize: 13, color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Scroll behaviour with Android's overscroll stretch removed.
///
/// The stretch is applied to the scrollable's entire subtree, so a
/// pull-to-refresh distorted every plant card on screen along with the
/// list itself.
class _NoStretchScrollBehavior extends ScrollBehavior {
  const _NoStretchScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}

// ───────────────────────────── Opening skeleton ─────────────────────────────

/// Placeholder cards in the Library's exact grid, shown while the photos
/// decode.
///
/// Same columns, spacing, aspect ratio, corners and border as the real
/// cards, so when they fade in nothing moves — the placeholders simply
/// become plants.
class _SkeletonGrid extends StatefulWidget {
  final int columns;
  final int count;

  const _SkeletonGrid({required this.columns, required this.count});

  @override
  State<_SkeletonGrid> createState() => _SkeletonGridState();
}

class _SkeletonGridState extends State<_SkeletonGrid>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shimmer = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1150),
  )..repeat();

  @override
  void dispose() {
    _shimmer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Opaque, the same colour as the page, so the real grid decoding
    // underneath never shows through half-loaded.
    return ColoredBox(
      color: const Color(0xFFFAFDFB),
      child: AnimatedBuilder(
        animation: _shimmer,
        builder: (context, child) {
          // One highlight sweeping diagonally across the WHOLE grid rather
          // than one per card, so the cards shimmer as a single surface
          // instead of flickering independently.
          final p = -0.35 + _shimmer.value * 1.7;
          return ShaderMask(
            blendMode: BlendMode.srcATop,
            shaderCallback: (bounds) => LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Colors.white.withValues(alpha: 0),
                Colors.white.withValues(alpha: 0.55),
                Colors.white.withValues(alpha: 0),
              ],
              stops: [
                (p - 0.18).clamp(0.0, 1.0),
                p.clamp(0.0, 1.0),
                (p + 0.18).clamp(0.0, 1.0),
              ],
            ).createShader(bounds),
            child: child,
          );
        },
        child: GridView.builder(
          physics: const NeverScrollableScrollPhysics(),
          itemCount: widget.count,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: widget.columns,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 0.66,
          ),
          itemBuilder: (context, i) => const _SkeletonCard(),
        ),
      ),
    );
  }
}

class _SkeletonCard extends StatelessWidget {
  const _SkeletonCard();

  @override
  Widget build(BuildContext context) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Photo area — the soft green the real card uses behind a photo
          // that has not arrived, with a faint leaf, so each placeholder
          // already reads as "a plant goes here".
          Expanded(
            child: Container(
              color: const Color(0xFFE6F4EC),
              alignment: Alignment.center,
              child: Icon(
                Icons.eco_rounded,
                size: 30,
                color: const Color(0xFF15803D).withValues(alpha: 0.16),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _bar(widthFactor: 0.72, height: 12, colour: 0xFFE5E7EB),
                const SizedBox(height: 7),
                _bar(widthFactor: 0.48, height: 10, colour: 0xFFEEF0F2),
                const SizedBox(height: 10),
                _bar(widthFactor: 0.34, height: 14, colour: 0xFFF1F3F5),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static Widget _bar({
    required double widthFactor,
    required double height,
    required int colour,
  }) {
    return FractionallySizedBox(
      widthFactor: widthFactor,
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: Color(colour),
          borderRadius: BorderRadius.circular(height / 2),
        ),
      ),
    );
  }
}

/// A card's photo area while its photo decodes: the skeleton's soft green
/// and faint leaf, with a shimmer sweeping across.
///
/// Per card rather than across the grid, because this is what shows on a
/// return to the app — in place, at whatever scroll position the user left
/// the Library, on exactly the cards whose photos were cleared.
class _PhotoPlaceholder extends StatefulWidget {
  /// False once the photo has arrived and covers this. The shimmer then
  /// stops rather than animating invisibly for as long as the card exists.
  final bool shimmering;

  const _PhotoPlaceholder({required this.shimmering});

  @override
  State<_PhotoPlaceholder> createState() => _PhotoPlaceholderState();
}

class _PhotoPlaceholderState extends State<_PhotoPlaceholder>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shimmer = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1150),
  );

  @override
  void initState() {
    super.initState();
    if (widget.shimmering) _shimmer.repeat();
  }

  @override
  void didUpdateWidget(covariant _PhotoPlaceholder old) {
    super.didUpdateWidget(old);
    if (widget.shimmering && !_shimmer.isAnimating) {
      _shimmer.repeat();
    } else if (!widget.shimmering && _shimmer.isAnimating) {
      _shimmer.stop();
    }
  }

  @override
  void dispose() {
    _shimmer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = Container(
      color: const Color(0xFFE6F4EC),
      alignment: Alignment.center,
      child: Icon(
        Icons.eco_rounded,
        size: 30,
        color: const Color(0xFF15803D).withValues(alpha: 0.16),
      ),
    );

    return AnimatedBuilder(
      animation: _shimmer,
      builder: (context, child) {
        if (!widget.shimmering) return child!;
        final p = -0.35 + _shimmer.value * 1.7;
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) => LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Colors.white.withValues(alpha: 0),
              Colors.white.withValues(alpha: 0.55),
              Colors.white.withValues(alpha: 0),
            ],
            stops: [
              (p - 0.18).clamp(0.0, 1.0),
              p.clamp(0.0, 1.0),
              (p + 0.18).clamp(0.0, 1.0),
            ],
          ).createShader(bounds),
          child: child,
        );
      },
      child: base,
    );
  }
}

/// Rises a card into place after a short delay set by its position, so the
/// first screenful arrives one after another rather than all at once.
///
/// The first card waits until the page transition is under way, so the
/// cards arrive as the page settles rather than competing with it. Whether
/// to animate is decided once, when the card is first built: a card that
/// is rebuilt mid-cascade carries on, and never replays.
class _CascadeIn extends StatefulWidget {
  final int index;
  final bool enabled;
  final Widget child;

  const _CascadeIn({
    required this.index,
    required this.enabled,
    required this.child,
  });

  @override
  State<_CascadeIn> createState() => _CascadeInState();
}

class _CascadeInState extends State<_CascadeIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 340),
  );
  late final Animation<double> _curve =
      CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic);

  Timer? _start;

  @override
  void initState() {
    super.initState();
    if (widget.enabled) {
      // The first card waits until the page itself has finished fading in
      // — forwardRoute's fade ends at 70% of 380ms, about 266ms. Starting
      // earlier put fading cards inside a fading page: an offscreen layer
      // per card inside an offscreen layer for the page, every frame,
      // which is expensive on a phone and was part of the stutter. Once
      // the page is solid it needs no layer of its own, so each card's
      // fade is the only one being drawn.
      // The first card waits until the page transition is under way, so
      // the cards rise in as the page settles rather than competing with
      // its own motion.
      _start = Timer(
        Duration(milliseconds: 140 + widget.index * 45),
        () {
          if (mounted) _controller.forward();
        },
      );
    } else {
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _start?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _curve,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.08),
          end: Offset.zero,
        ).animate(_curve),
        child: widget.child,
      ),
    );
  }
}