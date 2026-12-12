import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../data/local_database.dart';
import '../data/model_repository.dart';
import '../data/species_repository.dart';
import '../utils/forward_route.dart';
import 'home_screen.dart';
import 'library_screen.dart' show speciesThumbnailProvider;

/// The very first screen shown when the app launches.
///
/// Shows the Flora logo while a loading progress bar fills up, then moves
/// on to [HomeScreen]. Ported from a Figma Make React (.tsx) design
/// drawn at a fixed 390x844 reference frame — as with the other screens,
/// every measurement here scales with the *actual* device size instead of
/// being hard-coded, so it holds up on phones smaller or larger than the
/// original design.
///
/// The logo and tagline are baked into the bundled
/// `assets/images/MediFloraLogo.png` image, so there is no separate text to
/// keep in sync with it.
class SplashScreen extends StatefulWidget {
  /// Called once loading finishes. If you provide this, you're responsible
  /// for navigating on to whatever screen should come next — otherwise
  /// SplashScreen replaces itself with [HomeScreen] automatically.
  final VoidCallback? onDone;

  const SplashScreen({super.key, this.onDone});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  /// Shown under the progress bar. Changes once it is clear this is a
  /// first run, because "Loading plant database" for a minute reads as a
  /// hang, while a message that names the actual work reads as progress.
  String _status = 'Loading plant database…';

  // Where each part of the launch ends on the bar. The bar used to run on
  // a timer — to 92% over a few seconds, then wait there however long the
  // downloads took — so on a first run it said almost nothing about how
  // far along they were. It now follows the work itself:
  //
  //   0  → 6%   asking Supabase what has changed
  //   6  → 92%  downloading photos, 3D models and any newer detector,
  //             weighted by size (see SyncProgress)
  //   92 → 99%  preparing the Library's photos (one step per photo)
  //   100%      ready
  static const _checkedAt = 0.06;
  static const _downloadedAt = 0.92;
  static const _preparedAt = 0.99;

  /// Whether the bar is still following the downloads. Turned off once
  /// the screen moves on to preparing photos — after a timeout the
  /// downloads carry on in the background, and their progress must not
  /// pull the bar around after that.
  bool _followingDownloads = true;

  /// The plant sync's last report, and whether its sync() has returned.
  SyncProgress? _sync;
  bool _syncDone = false;

  /// A detector download's weight, once one starts, and whether it ended.
  int _detectorUnits = 0;
  bool _detectorDone = false;

  /// Counts calls to [_moveBar], so a creep queued by an older call can
  /// tell it has been overtaken.
  int _moves = 0;

  @override
  void initState() {
    super.initState();
    // Every move below sets its own duration; this is only a fallback.
    // The bar follows the real work, so there is no minimum time to wait
    // out any more — a launch with nothing to download is over quickly.
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    SpeciesRepository.instance.progress.addListener(_onProgress);
    ModelRepository.instance.downloading.addListener(_onDetectorDownload);
    _loadAndFinish();
  }

  void _onDetectorDownload() {
    if (ModelRepository.instance.downloading.value) {
      _detectorUnits = ModelRepository.downloadUnits;
      _detectorDone = false;
    } else if (_detectorUnits > 0) {
      _detectorDone = true;
    }
    _onProgress();
  }

  /// Moves the bar to how much of the download work is done.
  ///
  /// Storage downloads report no bytes received, so between two finished
  /// files the bar would sit still — for several seconds on a 3D model
  /// over a slow connection, which reads as frozen. Instead it creeps on
  /// towards the next mark while a file downloads, slowing as it goes and
  /// stopping short of it, and catches up when the file is done.
  void _onProgress() {
    if (!mounted || !_followingDownloads) return;

    final latest = SpeciesRepository.instance.progress.value;
    if (latest != null) _sync = latest;
    final sync = _sync;

    final counted = _syncDone || (sync?.counted ?? false);
    if (!counted) {
      // Still asking Supabase what changed: the total isn't known yet.
      _moveBar(_checkedAt / 2,
          creepTo: _checkedAt, creepFor: const Duration(seconds: 6));
      return;
    }

    final syncTotal = sync?.unitsTotal ?? 0;
    final syncDone = _syncDone ? syncTotal : (sync?.unitsDone ?? 0);
    final syncInFlight = _syncDone ? 0 : (sync?.unitsInFlight ?? 0);
    final detectorDone = _detectorDone ? _detectorUnits : 0;
    final detectorInFlight = _detectorDone ? 0 : _detectorUnits;

    final total = syncTotal + _detectorUnits;
    final done = syncDone + detectorDone;
    final inFlight = syncInFlight + detectorInFlight;

    double at(double units) => total == 0
        ? _downloadedAt
        : _checkedAt + (_downloadedAt - _checkedAt) * (units / total);

    _moveBar(
      at(done.toDouble()),
      // 85% of the way to the next mark, never all of it: the bar only
      // reaches a mark when the file is really done.
      creepTo: at(done + inFlight * 0.85),
      // Roughly how long a file of that weight takes on a slow
      // connection — a photo a few seconds, a 3D model about ten.
      creepFor: Duration(seconds: 2 + 2 * inFlight),
    );

    final filesTotal = sync?.filesTotal ?? 0;
    final filesDone = _syncDone ? filesTotal : (sync?.filesDone ?? 0);
    final String status;
    if (filesDone < filesTotal) {
      final current = math.min(filesDone + 1, filesTotal);
      status = 'Downloading photos and 3D models · $current of $filesTotal';
    } else if (_detectorUnits > 0 && !_detectorDone) {
      status = 'Downloading the plant detector…';
    } else {
      status = _status;
    }
    if (status != _status) setState(() => _status = status);
  }

  /// Animates the bar to [to] — never backwards — then, if given, on
  /// towards [creepTo] over [creepFor].
  void _moveBar(double to, {double? creepTo, Duration? creepFor}) {
    final from = _controller.value;
    final target = math.max(to, from);
    final distance = target - from;
    final step = _controller.animateTo(
      target,
      duration: Duration(
        milliseconds: (250 + 1500 * distance).clamp(250, 700).round(),
      ),
      curve: Curves.easeOut,
    );
    final move = ++_moves;
    if (creepTo == null || creepFor == null || creepTo <= target) return;
    step.then((_) {
      // Overtaken by fresher progress: leave the bar to that.
      if (!mounted || move != _moves) return;
      _controller.animateTo(creepTo,
          duration: creepFor, curve: Curves.easeOutCubic);
    });
  }

  Future<void> _loadAndFinish() async {
    final overall = Stopwatch()..start();
    _onProgress();

    // Capped at 8s: on a genuinely bad connection, `sync()`/
    // `checkForUpdate()` already fail safely and keep whatever's already
    // cached (see their own try/catch), but without a cap here a slow or
    // hanging request could strand the user on splash indefinitely. If
    // it times out, the underlying calls just keep running in the
    // background and update the local cache whenever they do finish —
    // this only bounds how long THIS SCREEN waits for them.
    // A first run has to download every species' photo, which takes far
    // longer than a later launch where almost nothing has changed. Eight
    // seconds is right for the second case and much too short for the
    // first: the splash gave up mid-download, handed off to Home, and the
    // Library filled in a few species at a time while the user watched.
    //
    // Detected from the sync watermark, not from whether the catalog is
    // empty. It is never empty by the time this runs — initialize() has
    // already seeded it from the bundled JSON — so an emptiness check said
    // "not a first run" on a brand new install and applied the short cap,
    // which is exactly the bug this was meant to fix.
    //
    // The watermark is also cleared by a database migration, so an app
    // update that forces a full re-pull correctly gets the long budget
    // too.
    //
    // So does a first download that was cut short. The watermark is now
    // saved as soon as the plant text is in, before the photos and 3D
    // models, so on its own it would call the next launch an ordinary one
    // and give the files left to fetch only eight seconds.
    final lastSyncedAt =
        await LocalDatabase.instance.getMeta('plants_last_synced_at');
    final isFirstRun =
        lastSyncedAt == null || SpeciesRepository.instance.hasMissingFiles;
    debugPrint('[splash] lastSyncedAt=$lastSyncedAt firstRun=$isFirstRun');
    final budget =
        isFirstRun ? const Duration(minutes: 3) : const Duration(seconds: 8);

    // A first run saves the whole catalog to the phone — plant records,
    // illnesses, photos and the detection model — so the app works with
    // no signal afterwards. The old message named only the photos, which
    // undersold what was happening and read as if photos were all it was
    // fetching.
    if (isFirstRun && mounted) {
      setState(() => _status = 'Saving plant data for offline use…');
    }

    final sync = Future.wait([
      SpeciesRepository.instance.sync().whenComplete(() {
        _syncDone = true;
        _onProgress();
      }),
      ModelRepository.instance.checkForUpdate(),
    ]).timeout(budget, onTimeout: () => <void>[]);

    await sync;
    debugPrint('[splash] sync done at ${overall.elapsedMilliseconds}ms '
        '(first run: $isFirstRun, budget: ${budget.inSeconds}s)');
    _followingDownloads = false;

    // sync() only gets bytes onto disk — it doesn't decode them. Flutter
    // decodes an image the first time something actually tries to paint
    // it, and that's real, visible work (worse for a full-size camera
    // photo than a small placeholder) that happens fresh every app
    // process launch, regardless of whether the file needed downloading
    // this time — Flutter's in-memory image cache starts empty on every
    // cold start no matter how long the bytes have been sitting on disk.
    // Doing that decode now, while still on this screen, is what stops
    // Library's cards from visibly popping in a moment after the screen
    // has already rendered.
    if (mounted) {
      final species = SpeciesRepository.instance.all;
      debugPrint('[splash] precaching ${species.length} species photos: '
          '${species.map((s) => s.displayImagePath).toList()}');
      setState(() => _status = 'Preparing photos…');
      _moveBar(_downloadedAt);
      var prepared = 0;
      await Future.wait([
        for (final s in species)
          // The Library's thumbnail, not the full-size photo. The decoded
          // size is part of the cache key, so warming full-size copies did
          // nothing for the Library's cards — and 27 of them overflowed
          // the image cache, pushing out the very entries it needed.
          precacheImage(speciesThumbnailProvider(s.displayImagePath), context)
              .catchError((e) {
            debugPrint('[splash] precache FAILED for ${s.displayImagePath}: $e');
          }).whenComplete(() {
            prepared++;
            if (!mounted) return;
            _moveBar(_downloadedAt +
                (_preparedAt - _downloadedAt) * prepared / species.length);
          }),
      ]);
    }
    debugPrint('[splash] precache done at ${overall.elapsedMilliseconds}ms');

    // Everything is genuinely ready, so finish the bar before leaving.
    if (mounted) {
      setState(() => _status = 'Ready');
      _moves++; // nothing left may creep after this
      await _controller.animateTo(1,
          duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
    }

    if (mounted) _finish();
  }

  void _finish() {
    if (widget.onDone != null) {
      widget.onDone!.call();
    } else {
      // Fade into Home. Was 220ms, which is too quick to read as a
      // transition at all — it looked like a cut. 500ms with ease-out
      // starts visibly and settles gently, the pace of a deliberate
      // hand-off rather than a flicker.
      Navigator.of(context).pushReplacement(
        PageRouteBuilder(
          transitionDuration: const Duration(milliseconds: 500),
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (context, animation, secondaryAnimation) =>
              const HomeScreen(),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            return FadeTransition(
              opacity: CurvedAnimation(
                parent: animation,
                curve: Curves.easeOut,
              ),
              // Home's half of the transition into the Library: it swells
              // slightly as the Library grows in on top. Lives here because
              // this is Home's route, and a screen's reaction to being
              // covered is driven by its own route.
              child: recedeTransition(secondaryAnimation, child),
            );
          },
        ),
      );
    }
  }

  @override
  void dispose() {
    SpeciesRepository.instance.progress.removeListener(_onProgress);
    ModelRepository.instance.downloading.removeListener(_onDetectorDownload);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final bottomInset = MediaQuery.of(context).padding.bottom;

    // The logo asset is 384x384px. Keep that aspect ratio while fitting
    // both a width budget and a height budget, so it scales down on short
    // screens instead of ever crowding the progress bar.
    const logoAspect = 1.0; // width / height
    final logoWidthByWidth = size.width * 0.56;
    final logoWidthByHeight = size.height * 0.32 * logoAspect;
    final logoWidth =
        logoWidthByWidth < logoWidthByHeight ? logoWidthByWidth : logoWidthByHeight;
    final clampedLogoWidth = logoWidth.clamp(160.0, 240.0).toDouble();

    return Scaffold(
      backgroundColor: const Color(0xFFFAFDFB),
      body: Stack(
        children: [
          // Soft radial glow behind the logo.
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.25),
                  radius: 0.7,
                  colors: [
                    const Color(0xFF15803D).withValues(alpha: 0.055),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),

          // Centered logo — icon, "Flora" wordmark, and tagline are all
          // baked into this one asset.
          Align(
            alignment: const Alignment(0, -0.14),
            child: Image.asset(
              'assets/images/MediFloraLogo.png',
              width: clampedLogoWidth,
              fit: BoxFit.contain,
            ),
          ),

          // Progress bar + status text.
          Positioned(
            left: 0,
            right: 0,
            bottom: size.height * 0.14 + bottomInset,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 48),
              child: Column(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: SizedBox(
                      height: 6,
                      child: Stack(
                        children: [
                          Container(color: const Color(0xFFE5E7EB)),
                          AnimatedBuilder(
                            animation: _controller,
                            builder: (context, _) => FractionallySizedBox(
                              widthFactor: _controller.value,
                              child: Container(
                                decoration: const BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: [Color(0xFF15803D), Color(0xFF0891B2)],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _status,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 12, color: Color(0xFF9CA3AF)),
                        ),
                      ),
                      const SizedBox(width: 12),
                      // Read off the bar itself, so the number counts up
                      // with it rather than jumping. Rounded down, so it
                      // only says 100% once everything is ready.
                      AnimatedBuilder(
                        animation: _controller,
                        builder: (context, _) => Text(
                          '${(_controller.value * 100).floor()}%',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF15803D),
                            // Equal-width digits, so the label doesn't
                            // wobble as the number changes.
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // Footer.
          Positioned(
            left: 0,
            right: 0,
            bottom: 12 + bottomInset,
            child: const Text(
              'Flora · Partido District, Bicol',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                color: Color(0xFFD1D5DB),
                letterSpacing: 0.02,
              ),
            ),
          ),
        ],
      ),
    );
  }
}