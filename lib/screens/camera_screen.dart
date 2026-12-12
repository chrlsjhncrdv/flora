import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart'; // also re-exports kDebugMode/debugPrint
import 'package:image_picker/image_picker.dart';
import 'package:ultralytics_yolo/ultralytics_yolo.dart';

import '../data/model_repository.dart';
import '../data/species_data.dart';
import '../utils/instant_route.dart';
import '../widgets/pressable.dart';
import 'result_screen.dart';

import 'package:flutter/foundation.dart';

/// Plant-scanning camera screen — a real, live `camera` package feed
/// (not a placeholder image), with a "hybrid" capture flow: taking a
/// picture works identically on Android, iOS, and Web.
///
/// CAVEAT: that cross-platform claim covers the camera *capture* only.
/// The actual plant identification below (`ultralytics_yolo`) only ships
/// native inference for Android and iOS — there's no Web implementation,
/// so the detector's `loadModel()` / `predict()` will fail in a browser build
/// even though the preview and shutter work fine there.
///
/// Ported from a Figma Make React (.tsx) design drawn at a fixed 390x844
/// reference frame. Rather than hard-coding those pixel values, every
/// measurement here is derived from the *actual* screen size at build time
/// (via `LayoutBuilder` / `MediaQuery`), so the layout holds up on phones
/// smaller or larger than the original design (iPhone SE, standard phones,
/// large-screen phones, notches, gesture bars, etc).
///
/// Two kinds of elements scale differently, on purpose:
///  - The scan viewfinder + its texts scale *with the screen* (percentages
///    of width/height), since they need to fit the available camera area.
///  - The buttons and bottom nav bar stay a fixed, comfortable touch-target
///    size (this is how most real camera apps behave — chrome doesn't
///    balloon on a taller phone, only the content area does).
///
/// SETUP REQUIRED before this will run:
///  1. Add the `camera` package: `flutter pub add camera`.
///  2. Android: add `<uses-permission android:name="android.permission.CAMERA"/>`
///     to `android/app/src/main/AndroidManifest.xml`, and set
///     `minSdkVersion 21` or higher in `android/app/build.gradle`.
///  3. iOS: add `NSCameraUsageDescription` to `ios/Runner/Info.plist`
///     (a plain string explaining why the app needs the camera).
///  4. Web: camera access requires a secure context — serve over HTTPS,
///     or `localhost` during development.
class CameraScreen extends StatefulWidget {
  /// Called with the captured photo right after the shutter fires — use
  /// this if you want to save/upload/process the raw file yourself.
  /// This fires *in addition to* the automatic navigation to
  /// [ResultScreen] below, not instead of it.
  final void Function(XFile file)? onCapture;

  /// Called when the user switches to the "Library" tab in the bottom nav.
  final VoidCallback? onLibrary;

  const CameraScreen({super.key, this.onCapture, this.onLibrary});

  /// Does the slow, once-per-launch parts of opening the camera ahead of
  /// time, so the first Identify opens as quickly as every later one.
  ///
  /// Two things are only slow the first time after the app starts:
  ///  * Listing the cameras. On Android this is what starts CameraX's
  ///    camera service for the whole app, and it runs partly on the same
  ///    thread that draws Flutter's frames — so on the first open it froze
  ///    the camera's loading animation part-way.
  ///  * Preparing the plant detector (see [_PlantDetector]).
  ///
  /// Called by Home once it has finished appearing. Safe to call any number
  /// of times, and safe if the camera is opened before it finishes: the
  /// camera simply waits for the same work instead of starting it again.
  static Future<void> warmUp() async {
    _PlantDetector.prepare();
    try {
      await _CameraScreenState._listCameras();
    } catch (_) {
      // Not this method's to report. The camera asks again when it opens,
      // and shows the error there if it still fails.
    }
  }

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

// ─────────────────────────────── Plant detector ───────────────────────────────

/// The plant detector (`ultralytics_yolo`), loaded once and kept for the
/// rest of the session rather than once per visit to the camera.
///
/// Each visit used to create and load its own. Loading re-reads the model
/// file's metadata on Android's main thread — which, in current Flutter,
/// is also the thread that draws the app — so every open of the camera
/// paid for it, during the loading animation. And because the plugin keeps
/// one native detector and ignores a second load, a newer model downloaded
/// mid-session was silently never used until the app was restarted.
///
/// Loading also now builds the model itself in the background
/// (`predictorInstance`, which the plugin runs off the main thread). Before,
/// that waited for the first scan and ran on the main thread, so the very
/// first photo froze the screen for a moment longer than every later one.
class _PlantDetector {
  _PlantDetector._();

  static Future<YOLO>? _loading;
  static String? _path;

  /// Whether the current detector's model was built in the background. Only
  /// that kind is ever rebuilt by [reload].
  static bool _builtInBackground = false;

  /// Starts loading if nothing is loaded or loading yet. Does not wait.
  ///
  /// Also asks Supabase whether a newer model has been published. That
  /// used to happen only once, on the splash screen at launch — so if that
  /// one download failed on a weak connection, the phone kept its old
  /// model for the rest of the session with nothing to show for it. When
  /// a newer model finishes downloading, the next [load] picks it up.
  static void prepare() {
    ModelRepository.instance.checkForUpdate().ignore();
    load().ignore();
  }

  /// The detector for the current model, loading it first if needed.
  ///
  /// If the app has switched to a newer model since, the old detector is
  /// released and the new one loaded in its place.
  static Future<YOLO> load() {
    final path = ModelRepository.instance.currentModelPath;
    final loading = _loading;
    if (loading != null && path == _path) return loading;
    return _start(path, inBackground: true);
  }

  /// Throws the detector away and loads it again the plain way — the model
  /// built on first use, as the plugin does by default — for when one built
  /// in the background fails to predict. Null when there is nothing to
  /// rebuild, so a failure that is not about the detector is never retried.
  static Future<YOLO>? reload() {
    if (!_builtInBackground) return null;
    return _start(ModelRepository.instance.currentModelPath,
        inBackground: false);
  }

  static Future<YOLO> _start(String path, {required bool inBackground}) {
    final previous = _loading;
    final future = () async {
      // One at a time. The plugin keeps a single native detector, so the
      // old one has to be gone before the new one can take its place.
      if (previous != null) {
        try {
          await (await previous).dispose();
        } catch (_) {
          // It never loaded, or is already gone. Nothing to release.
        }
      }
      final yolo = YOLO(modelPath: path, task: YOLOTask.detect);
      await yolo.loadModel();
      _builtInBackground = false;
      if (inBackground) {
        try {
          await yolo.predictorInstance();
          _builtInBackground = true;
        } catch (e) {
          // Still usable: the model is then built on the first scan
          // instead, exactly as it was before.
          if (kDebugMode) debugPrint('[detector] background build failed: $e');
        }
      }
      return yolo;
    }();

    _path = path;
    _loading = future;
    // A failed load is forgotten, so the next scan tries again rather than
    // getting the same failure back for the rest of the session.
    future.then<void>((_) {}, onError: (Object _) {
      if (identical(_loading, future)) {
        _loading = null;
        _path = null;
      }
    });
    return future;
  }
}

class _CameraScreenState extends State<CameraScreen> with WidgetsBindingObserver {
  CameraController? _controller;
  String? _errorMessage;
  bool _flashOn = false;
  bool _isCapturing = false;

  /// True while the system gallery is open or a picked image is being
  /// analysed. Separate from [_isCapturing] so the shutter and the gallery
  /// button each disable the other without pretending a photo is being
  /// taken when one isn't.
  bool _isPicking = false;

  final ImagePicker _picker = ImagePicker();

  /// `availableCameras()` is a platform call, and the answer cannot change
  /// while the app is running. Asking once and remembering shortens every
  /// restart after the first.
  static List<CameraDescription>? _cameras;

  /// The question in flight, shared, so Home's warm-up and a camera opened
  /// at the same moment ask once between them rather than twice.
  static Future<List<CameraDescription>>? _camerasLoading;

  static Future<List<CameraDescription>> _listCameras() {
    final known = _cameras;
    if (known != null) return Future.value(known);
    return _camerasLoading ??= availableCameras().then((cameras) {
      _cameras = cameras;
      return cameras;
    }).whenComplete(() => _camerasLoading = null);
  }

  // ── Tap to focus ────────────────────────────────────────────────────────

  /// Where the last tap to focus landed, in this screen's coordinates.
  /// Null when there is no ring to show.
  Offset? _focusPoint;

  /// Bumped on every tap, and used as the ring's key, so each tap starts a
  /// fresh ring rather than moving one that is already fading.
  int _focusTaps = 0;

  // ── Camera loader ───────────────────────────────────────────────────────
  //
  // Covers the screen whenever the camera is starting — the first open,
  // and every return after the app was backgrounded — so the black gap a
  // camera takes to start is never seen.
  //
  // This replaced a blurred "frozen frame" that was shown on returns. It
  // photographed the preview on the way out, but a camera preview is an
  // external video texture, and snapshotting one is not reliable —
  // especially once the camera has been handed back to the system. It
  // often captured plain black, so a return showed black, then the camera.
  // The loader shows the same thing every time, and needs nothing from the
  // camera to do it.

  bool _loaderUp = true;

  /// True once the loader has finished fading and left the tree, so its
  /// animation stops ticking once nobody can see it.
  bool _loaderGone = false;

  /// True once the camera is running and the loader should end. The loader
  /// itself then decides exactly when: at the bottom of the scan line's
  /// pass, as drawn — see [_CameraLoadingOverlay.finishing].
  bool _loaderFinishing = false;

  /// How long the scan line takes to cross the window once. Also the
  /// shortest time the loader shows: a camera that starts in 200ms would
  /// otherwise flash it for a fraction of a second, which reads as a
  /// glitch rather than a loading screen.
  static const _sweepDuration = Duration(milliseconds: 700);

  /// The least time the camera gets between reporting itself ready and
  /// being revealed. "Ready" means started, not yet showing a picture; on a
  /// slow or busy phone the first frames can take a moment more, and
  /// revealing it straight away showed a brief freeze just before the
  /// picture appeared. If the scan line would reach the bottom sooner than
  /// this, it makes one more pass first.
  static const _revealGap = Duration(milliseconds: 250);

  /// If the camera neither starts nor fails, the loader lifts anyway so
  /// the gallery button and the error state underneath stay reachable.
  Timer? _loaderFallback;

  /// Bumped each time the loader is raised. A lowering that was waiting
  /// out the minimum time checks this before acting, so leaving and
  /// returning quickly cannot have an old lowering pull the loader away
  /// from over a camera that has not restarted yet.
  int _loaderGeneration = 0;

  bool get _showLoader => _loaderUp && _errorMessage == null;

  /// True while another screen — the result, and the 3D viewer above it —
  /// is on top of this one.
  ///
  /// The camera is released for that whole time, not held underneath. It
  /// is invisible there anyway, and holding it broke AR: the viewer's AR
  /// button hands off to Google's Scene Viewer, which opens the camera
  /// itself the moment it starts. Android only tells this app it has been
  /// fully backgrounded (paused) AFTER Scene Viewer is already up, so a
  /// camera released then was still taken when Scene Viewer asked for it
  /// — and Scene Viewer closed straight back to the viewer.
  ///
  /// Also stops a return from the background re-opening the camera while
  /// it is still covered, which would break AR the same way on the next
  /// attempt.
  bool _covered = false;

  /// Gives the camera up before another screen goes on top.
  void _coverCamera() {
    _covered = true;
    _raiseLoader();
    _releaseCamera();
    // The torch dies with the controller; the button should agree.
    _flashOn = false;
  }

  /// Takes the camera back once the screen on top has been popped. The
  /// loader raised in [_coverCamera] covers the restart.
  void _uncoverCamera() {
    if (!mounted) return;
    _covered = false;
    if (_controller == null) _initializeCamera();
  }

  void _armLoaderFallback() {
    _loaderFallback?.cancel();
    final generation = _loaderGeneration;
    _loaderFallback = Timer(const Duration(seconds: 12), () {
      if (mounted && _loaderUp && generation == _loaderGeneration) {
        setState(() => _loaderUp = false);
      }
    });
  }

  /// Put the loader back up, instantly — no fade in. It is raised as the
  /// app leaves, so it is already on screen the moment the user returns.
  void _raiseLoader() {
    _loaderGeneration++;
    _loaderFinishing = false;
    _armLoaderFallback();
    if (mounted) {
      setState(() {
        _loaderUp = true;
        _loaderGone = false;
      });
    }
  }

  /// Tells the loader the camera is ready. It lifts at the end of the scan
  /// line's current pass, not the moment the camera is ready — so the line
  /// always finishes on the bottom corners exactly as the camera appears,
  /// rather than being cut off halfway down the window.
  ///
  /// The loader's own animation decides when that is ([_onLoaderFinished]).
  /// This used to work it out here from a stopwatch started when the screen
  /// was created, while the line only starts moving on the screen's first
  /// drawn frame. On a phone that is lagging, that first frame comes late,
  /// so the two disagreed: the stopwatch called the pass finished with the
  /// line still partway down, and it jumped to the bottom as the loader
  /// faded. Asking the animation itself can't disagree with what is drawn.
  void _lowerLoader() {
    if (!_loaderUp) return;
    if (_loaderGone) {
      // Nothing on screen to finish (a retry after an error, where the
      // loader had already faded away).
      _loaderFallback?.cancel();
      _loaderUp = false;
      return;
    }
    setState(() => _loaderFinishing = true);
  }

  /// The loader's scan line has reached the bottom with the camera ready.
  void _onLoaderFinished() {
    if (!mounted || !_loaderUp) return;
    _loaderFallback?.cancel();
    setState(() => _loaderUp = false);
  }

  // On-device plant identification (ultralytics_yolo) lives in
  // [_PlantDetector], shared by every visit to this screen. It is usually
  // already loaded by the time the camera opens — Home starts it — and
  // `_analyse` awaits it, so a shutter tap that lands before it is ready
  // waits for it rather than hitting an unloaded model.

  // "Couldn't identify plant" toast state — see `_flashErrorBanner` and
  // the `AnimatedOpacity` in `build` for how this is shown/hidden.
  bool _showErrorBanner = false;
  Timer? _errorBannerTimer;

  // The plugin's own default (0.25) is tuned for general-purpose,
  // many-class detectors — it's loose enough that a random object can
  // occasionally clear it with a weak, spurious box. Raise it here for a
  // single-purpose detector; tune this if real Dendrobium Phalaenopsis
  // shots start getting rejected too often, or false positives still slip
  // through.
  //
  // Unlike the old snake plant model, this dataset was built with ~20
  // negative/no-plant images (marked Null in Roboflow) mixed in, so the
  // model has actually seen "empty background" as its own thing during
  // training — not just plant-vs-nothing inferred from box coverage. That
  // should make this threshold more meaningful than before, but still
  // re-tune it empirically once real predictions are in: watch the debug
  // log in `_capture` and nudge up/down based on what you see.
  //
  // Lowered 0.70 → 0.60 after on-device testing: real leaves that filled
  // the frame were still being turned away with "Couldn't identify plant".
  // The trade-off is that a non-plant now has a slightly better chance of
  // slipping through, so if that starts happening, 0.65 is the middle
  // ground.
  static const double _confidenceThreshold = 0.60;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _armLoaderFallback();
    _initializeCamera();
    // Already loaded or loading if Home's warm-up ran; otherwise starts now.
    _PlantDetector.prepare();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _loaderFallback?.cancel();
    _controller?.dispose();
    _errorBannerTimer?.cancel();
    super.dispose();
  }

  // Cameras (understandably) don't like running while the app is
  // backgrounded — free the controller on pause and reinitialize a fresh
  // one on resume. Without this, coming back to the app after switching
  // away typically shows a frozen or black preview. The camera plugin
  // stopped handling this automatically as of its 0.5.0 release, so it's
  // on us to do it here.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The resume branch is checked FIRST, and deliberately does not look at
    // the existing controller. The previous version guarded the whole
    // method with `if (_controller == null) return;` — but pausing sets it
    // to null, so on resume that guard returned before ever reaching the
    // resume branch and the camera was never restarted. Pulling down the
    // notification shade and releasing it left a black preview for good.
    switch (state) {
      case AppLifecycleState.resumed:
        if (_controller == null && !_covered) _initializeCamera();

      // Nothing happens here. Android does not take the camera away for a
      // half-pulled notification shade or a passing dialog, and releasing
      // it then was what made those flicker.
      case AppLifecycleState.inactive:
        break;

      // Now the app really is going away and the camera will be taken, so
      // it is given up deliberately rather than held onto and broken. The
      // loader goes up first, so it is what the user sees on return.
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        // Already released and behind another screen: nothing to do, and
        // raising the loader again would restart its timing for nothing.
        if (_covered) break;
        _raiseLoader();
        _releaseCamera();
    }
  }

  void _releaseCamera() {
    final controller = _controller;
    if (controller == null) return;
    // Cleared and rebuilt BEFORE disposing, so the preview stops
    // referencing the controller while it is being torn down.
    _controller = null;
    // A focus ring left over from before would otherwise replay its
    // animation the moment the camera came back.
    _focusPoint = null;
    if (mounted) setState(() {});
    controller.dispose();
  }

  Future<void> _initializeCamera() async {
    setState(() => _errorMessage = null);
    try {
      final cameras = await _listCameras();
      if (!mounted) return;
      if (cameras.isEmpty) {
        setState(() => _errorMessage = 'No camera was found on this device.');
        return;
      }
      final backCamera = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      final controller = CameraController(
        backCamera,
        // 1080p. Briefly dropped to 720p to shorten the black gap while
        // the camera starts, but that gap is now covered by the opening
        // loader and the frozen frame, so the sharper photo on the result
        // screen costs nothing the user can see. The detector still works
        // at 640x640 either way.
        ResolutionPreset.veryHigh,
        enableAudio: false,
      );
      await controller.initialize();
      // Also dropped if another screen went on top while this was
      // starting (e.g. a gallery pick landing mid-restart): keeping it
      // would hold the camera under the result screen and break AR.
      if (!mounted || _covered) {
        controller.dispose();
        return;
      }
      setState(() => _controller = controller);
      _lowerLoader();
    } on CameraException catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = _messageForCameraException(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Could not start the camera.');
    }
  }

  String _messageForCameraException(CameraException e) {
    switch (e.code) {
      case 'CameraAccessDenied':
      case 'CameraAccessDeniedWithoutPrompt':
      case 'CameraAccessRestricted':
        return 'Camera access was denied. Enable it in your device settings to scan plants.';
      default:
        return e.description ?? 'Could not start the camera.';
    }
  }

  /// Focuses and meters at [tap], a point on the screen, the way a phone's
  /// own camera does when you tap the picture.
  ///
  /// Anywhere on the live picture, not only inside the scan window: the
  /// window is a guide for framing, and the leaf you want sharp can be
  /// anywhere in view.
  Future<void> _focusAt(Offset tap, Size screen) async {
    final controller = _controller;
    final previewSize = controller?.value.previewSize;
    if (controller == null ||
        !controller.value.isInitialized ||
        previewSize == null) {
      return;
    }

    // The camera wants the point as a fraction of its whole picture, from
    // 0 to 1 on each axis. The picture is drawn with BoxFit.cover — the
    // sensor's landscape size swapped to portrait, enlarged until it fills
    // the screen, and centred — so part of it hangs off two edges, and the
    // screen position has to be mapped back through that.
    final pictureWidth = previewSize.height;
    final pictureHeight = previewSize.width;
    final scale = math.max(
      screen.width / pictureWidth,
      screen.height / pictureHeight,
    );
    final shownWidth = pictureWidth * scale;
    final shownHeight = pictureHeight * scale;
    final point = Offset(
      ((tap.dx - (screen.width - shownWidth) / 2) / shownWidth)
          .clamp(0.0, 1.0),
      ((tap.dy - (screen.height - shownHeight) / 2) / shownHeight)
          .clamp(0.0, 1.0),
    );

    setState(() {
      _focusPoint = tap;
      _focusTaps++;
    });

    try {
      // Exposure first, then focus: each call starts a new focus action
      // that keeps the other's point, so ending on focus means the lens
      // only has to find focus once. In auto focus mode the camera goes
      // back to focusing on its own a few seconds later.
      if (controller.value.exposurePointSupported) {
        await controller.setExposurePoint(point);
      }
      if (controller.value.focusPointSupported) {
        await controller.setFocusPoint(point);
      }
    } catch (_) {
      // A second tap cancels the first one's focusing, which reports as an
      // error, and a few cameras refuse metering points at all. Neither is
      // worth telling the user about: the camera keeps focusing by itself.
    }
  }

  Future<void> _toggleFlash() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final next = !_flashOn;
    try {
      await controller.setFlashMode(next ? FlashMode.torch : FlashMode.off);
      if (!mounted) return;
      setState(() => _flashOn = next);
    } on CameraException {
      // Not every device (and few browsers, on web) support torch mode —
      // fail quietly rather than crash the capture flow over it.
    }
  }

  Future<void> _capture() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (controller.value.isTakingPicture || _isCapturing || _isPicking) {
      return;
    }

    setState(() => _isCapturing = true);
    try {
      final XFile photo = await controller.takePicture();

      // Let the caller react to the raw file first (save, upload, run
      // inference, etc).
      widget.onCapture?.call(photo);

      // Read the bytes up front so ResultScreen can render them with a
      // plain, synchronous Image.memory — identical on every platform,
      // including web, where a bare file path isn't directly usable by
      // Image.file.
      final bytes = await photo.readAsBytes();
      if (!mounted) return;

      await _analyse(bytes);
    } on CameraException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not take photo: ${e.description ?? e.code}')),
      );
    } catch (e) {
      // Covers model-loading/inference failures (e.g. a bad model asset
      // path, or a native ModelLoadingException/InferenceException) —
      // surfaced explicitly so a broken model can't leave the shutter
      // looking unresponsive with a silently swallowed error.
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't analyze that photo. Please try again.")),
      );
    } finally {
      if (mounted) setState(() => _isCapturing = false);
    }
  }

  /// Opens the system gallery and runs the chosen image through the same
  /// detection path as the shutter.
  ///
  /// Not gated on the camera being ready: if the camera failed to start —
  /// permission refused, hardware in use by another app — picking an
  /// existing photo is exactly the way left to identify a plant, and
  /// disabling it then would remove the fallback precisely when it is
  /// needed.
  Future<void> _pickFromGallery() async {
    if (_isCapturing || _isPicking) return;

    setState(() => _isPicking = true);
    try {
      final XFile? picked = await _picker.pickImage(
        source: ImageSource.gallery,
        // A phone photo can be 12 megapixels; the detector works at
        // 640x640 regardless. Capping here avoids decoding the full-size
        // image into memory for no gain — large enough to keep detail the
        // model can use, small enough not to stall on older devices.
        maxWidth: 1600,
        maxHeight: 1600,
      );

      // Null means the picker was dismissed without choosing. Not an
      // error, and nothing should be shown for it.
      if (picked == null || !mounted) return;

      widget.onCapture?.call(picked);

      final bytes = await picked.readAsBytes();
      if (!mounted) return;

      await _analyse(bytes);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("Couldn't open that image. Please try another."),
        ),
      );
    } finally {
      if (mounted) setState(() => _isPicking = false);
    }
  }

  /// Runs [bytes] through the detector and either opens the result or
  /// flashes the "couldn't identify" pill.
  ///
  /// Shared by the shutter and the gallery so the two can never drift into
  /// treating the same photo differently. Throws on model or inference
  /// failure; each caller reports that in its own words.
  Future<void> _analyse(Uint8List bytes) async {
    // Guard against a shutter tap landing before the detector has finished
    // loading — awaiting an already-done future returns immediately, so
    // this is free in the common case.
    final yolo = await _PlantDetector.load();
    if (!mounted) return;

    // Run the shot through the local model *before* committing to a
    // navigation — this is what keeps a photo of a keyboard, a face, or
    // an empty wall from ever reaching ResultScreen.
    //
    // `predict()` returns a Map (keys like `boxes`, `detections`,
    // `annotatedImage`, etc.), NOT a bare list — the map itself is
    // basically never empty, even with zero hits. `detections` is the
    // typed, YOLOResult-compatible form (confidence, className,
    // normalizedBox), which is what the debug log below needs.
    Map<String, dynamic> result;
    try {
      result = await yolo.predict(bytes,
          confidenceThreshold: _confidenceThreshold);
    } catch (_) {
      // A detector whose model was built in the background is rebuilt once,
      // the plugin's default way, before giving up — so preparing it ahead
      // of time can never be the reason a scan fails. Anything else is
      // rethrown to the caller, which shows the usual message.
      final rebuilt = _PlantDetector.reload();
      if (rebuilt == null) rethrow;
      final fresh = await rebuilt;
      if (!mounted) return;
      result = await fresh.predict(bytes,
          confidenceThreshold: _confidenceThreshold);
    }
    if (!mounted) return;

    final detections = ((result['detections'] as List?) ?? const [])
        .map((d) => YOLOResult.fromMap(d as Map))
        .toList();

    // DEBUG-ONLY diagnostic — never shown to users, and compiled out of
    // release builds by kDebugMode. `plant_model.tflite` was trained on
    // Dendrobium Phalaenopsis with real negative/no-plant examples
    // included, so it should generalize better than the old snake plant
    // model did. Watch this while testing: a well-trained model should
    // show the real plant scoring high at *every* distance/angle, and a
    // random object (mug, hand, wall, etc.) scoring low at every
    // distance too — if you still see the old near/far pattern (score
    // tracking how much of the frame the object fills rather than what
    // it actually is), that's a sign to add more varied-distance shots
    // and retrain.
    if (kDebugMode) {
      if (detections.isEmpty) {
        debugPrint(
          '[scan] nothing \u2265 ${(_confidenceThreshold * 100).toStringAsFixed(0)}% confidence',
        );
      } else {
        for (final d in detections) {
          final coverage =
              (d.normalizedBox.width * d.normalizedBox.height * 100).clamp(0, 100);
          debugPrint(
            '[scan] ${d.className}: ${(d.confidence * 100).toStringAsFixed(1)}% '
            '(box covers ${coverage.toStringAsFixed(0)}% of frame)',
          );
        }
      }
    }

    if (detections.isNotEmpty) {
      // More than one instance in frame (e.g. two plants, or the same
      // plant caught twice) — show whichever one the model is most sure
      // about.
      final best = detections.reduce(
        (a, b) => a.confidence >= b.confidence ? a : b,
      );
      final species = lookupSpecies(best.className);

      _coverCamera();
      Navigator.of(context).push(
        instantRoute(
          species != null
              ? ResultScreen(
                  capturedPhotoBytes: bytes,
                  matchConfidence: best.confidence,
                  name: species.name,
                  scientificName: species.scientificName,
                  status: species.status,
                  statusColor: species.statusColor,
                  statusBg: species.statusBg,
                  traditionalMedicalUse: species.traditionalMedicalUse,
                  plantPartUsed: species.plantPartUsed,
                  growthForm: species.growthForm,
                  illnesses: species.illnesses,
                  isSample: false,
                  modelPath: species.modelPath,
                  parts: species.parts,
                  framing: species.framing,
                )
              : ResultScreen(
                  // The model detected a class species_data.dart doesn't
                  // know about yet — most likely a species trained in
                  // after this file was last updated. Show the real
                  // class name and real confidence instead of silently
                  // falling back to the unrelated Pili demo content,
                  // which would be actively misleading here.
                  capturedPhotoBytes: bytes,
                  matchConfidence: best.confidence,
                  name: best.className,
                  scientificName: 'Not yet documented',
                  status: 'Unverified',
                  statusColor: const Color(0xFF6B7280),
                  statusBg: const Color(0xFFF3F4F6),
                  isSample: true,
                  traditionalMedicalUse:
                      'This species was identified by the model, but '
                      'its details haven\'t been added to the app yet.',
                  plantPartUsed: 'Not yet documented.',
                  modelPath: null,
                ),
        ),
      // Not awaited: _capture would otherwise stay "capturing" for as long
      // as the user is on the result screen.
      ).then((_) => _uncoverCamera());
    } else {
      _flashErrorBanner();
    }
  }

  // Shows the "Couldn't identify plant" pill, then hides it again after 2
  // seconds. Re-triggering (e.g. two failed scans in a row) restarts the
  // timer instead of stacking one up, so the pill can't flicker or get
  // hidden early by an older, already-in-flight timer.
  void _flashErrorBanner() {
    _errorBannerTimer?.cancel();
    setState(() => _showErrorBanner = true);
    _errorBannerTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      setState(() => _showErrorBanner = false);
    });
  }

  /// Opens the scanning guide from the info button.
  ///
  /// A bottom sheet rather than a full screen: it keeps the camera visible
  /// behind it, so it reads as help for what the user is about to do, not
  /// as somewhere they have been sent away to.
  void _showScanGuide() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (context) => const _ScanGuideSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.of(context).padding.top;
    final controller = _controller;
    final isReady = controller != null && controller.value.isInitialized;

    return Scaffold(
      backgroundColor: const Color(0xFF111111),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final height = constraints.maxHeight;

          // ── Scan window geometry ──────────────────────────────────────
          // 80% of screen width, same aspect ratio as the original 312x400
          // window, capped so it can't overflow on short/small screens.
          final scanWidth = width * 0.8;
          final idealScanHeight = scanWidth * (400 / 312);
          final maxScanHeight = height * 0.5;
          final scanHeight =
              idealScanHeight > maxScanHeight ? maxScanHeight : idealScanHeight;
          final scanLeft = (width - scanWidth) / 2;
          final scanTop = height * (168 / 844); // same vertical ratio as design
          final scanRect = Rect.fromLTWH(scanLeft, scanTop, scanWidth, scanHeight);

          return Stack(
            children: [
              // ── Camera feed (or error state) ───────────────────────────
              // While the camera is starting, the loader above covers this;
              // _CameraStatus is what shows if it fails.
              Positioned.fill(
                child: isReady
                    // Tap anywhere on the picture to focus there. Every
                    // layer drawn over the picture ignores touches, and the
                    // buttons sit above it, so a tap that misses a button
                    // always lands here.
                    ? GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (details) => _focusAt(
                          details.localPosition,
                          Size(width, height),
                        ),
                        child: FittedBox(
                          fit: BoxFit.cover,
                          child: SizedBox(
                            // previewSize is reported in the sensor's
                            // native (landscape) orientation, so
                            // width/height are swapped here to fill a
                            // portrait screen without distortion — standard
                            // boilerplate for the camera package.
                            width: controller.value.previewSize!.height,
                            height: controller.value.previewSize!.width,
                            child: CameraPreview(controller),
                          ),
                        ),
                      )
                    : _CameraStatus(
                        errorMessage: _errorMessage,
                        onRetry: _initializeCamera,
                      ),
              ),

              // Keyed, like every layer that comes and goes in this stack.
              // Unkeyed layers are matched by position, so this one
              // appearing mid-stack used to shift every layer after it by
              // one — Flutter then rebuilt them from scratch, and the focus
              // ring replayed its animation each time the shutter was
              // pressed.
              if (_isCapturing)
                Positioned.fromRect(
                  key: const ValueKey('capture-spinner-layer'),
                  rect: scanRect,
                  child: IgnorePointer(
                    child: Center(
                      child: const CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 3,
                      ),
                    ),
                  ),
                ),

              // The scan-frame chrome (dark cutout overlay, corner
              // brackets, instruction text) only makes sense once there's
              // an actual live feed to frame — showing it over a loading
              // spinner or an error message would look broken.
              if (isReady) ...[
                // Dark overlay with a clear "hole" over the scan window.
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _FrameCutoutPainter(frame: scanRect),
                    ),
                  ),
                ),

                // Teal corners — the same painter as the camera loader, at
                // rest, so the frame looks identical in both and nothing
                // changes when the loader fades. The grey 1px border that
                // used to outline the window is gone: the corners alone
                // mark it.
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _FrameCornersPainter(frame: scanRect),
                    ),
                  ),
                ),

                // ── Instruction text above the scan window ──────────────
                // IgnorePointer on both texts: a line of text claims every
                // touch across its full width, so without it a tap to focus
                // on that strip of the picture was swallowed.
                Positioned(
                  top: scanTop - 38,
                  left: 12,
                  right: 12,
                  child: const IgnorePointer(
                    child: Text(
                      'Align the plant within the frame',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontWeight: FontWeight.w500,
                        fontSize: 14,
                        color: Color(0xEBFFFFFF), // ~92% white
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ),

                // ── Helper caption below the scan window ────────────────
                Positioned(
                  top: scanTop + scanHeight + 14,
                  left: 12,
                  right: 12,
                  child: IgnorePointer(
                    child: Text(
                      'Hold steady for best results',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontWeight: FontWeight.w400,
                        fontSize: 12,
                        color: Colors.white.withValues(alpha: 0.52),
                        letterSpacing: 0.3,
                      ),
                    ),
                  ),
                ),

                // ── Focus ring where the picture was tapped ─────────────
                // Keyed for the same reason as the shutter's spinner above:
                // found wherever it sits, so nothing else appearing or
                // disappearing can rebuild it and replay it.
                if (_focusPoint != null)
                  Positioned(
                    key: const ValueKey('focus-ring-layer'),
                    left: _focusPoint!.dx - _FocusRing.box / 2,
                    top: _focusPoint!.dy - _FocusRing.box / 2,
                    child: IgnorePointer(
                      child: _FocusRing(
                        key: ValueKey(_focusTaps),
                        // Gone for good once it has faded, so nothing can
                        // bring an old ring back.
                        onDone: () {
                          if (mounted) setState(() => _focusPoint = null);
                        },
                      ),
                    ),
                  ),
              ],

              // ── Top bar: back + info buttons ──────────────────────────
              Positioned(
                top: topInset,
                left: 0,
                right: 0,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _GlassCircleButton(
                        icon: Icons.arrow_back_ios_new_rounded,
                        // 18, like every back arrow in the app.
                        iconSize: 18,
                        onTap: () => Navigator.maybePop(context),
                      ),
                      _GlassCircleButton(
                        icon: Icons.info_outline_rounded,
                        onTap: _showScanGuide,
                      ),
                    ],
                  ),
                ),
              ),

              // ── Control row: gallery / capture / flash ────────────────
              Positioned(
                left: 0,
                right: 0,
                bottom: 68, // sits just above the bottom nav bar (nudged down from 96)
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Opacity(
                      opacity: (_isCapturing || _isPicking) ? 0.4 : 1,
                      child: _GlassSquareButton(
                        icon: Icons.image_outlined,
                        onTap: (_isCapturing || _isPicking)
                            ? null
                            : _pickFromGallery,
                      ),
                    ),
                    const SizedBox(width: 36),
                    Opacity(
                      opacity: isReady ? 1 : 0.4,
                      child: _CaptureButton(
                        loading: _isCapturing,
                        onTap: (isReady && !_isPicking) ? _capture : null,
                      ),
                    ),
                    const SizedBox(width: 36),
                    _GlassSquareButton(
                      icon: Icons.bolt_rounded,
                      active: _flashOn,
                      onTap: isReady ? _toggleFlash : null,
                    ),
                  ],
                ),
              ),

              // ── "Couldn't identify plant" toast ───────────────────────
              // Sits just above the control row (which starts at
              // bottom: 68) — the button height (72) plus a little
              // breathing room keeps it clear of the capture button.
              Positioned(
                left: 0,
                right: 0,
                bottom: 68 + 72 + 20,
                child: IgnorePointer(
                  // Purely informational — never intercepts taps, even
                  // while fading in/out.
                  child: Center(
                    child: AnimatedOpacity(
                      opacity: _showErrorBanner ? 1 : 0,
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeInOut,
                      child: const _ErrorToastPill(
                        message: "Couldn't identify plant",
                      ),
                    ),
                  ),
                ),
              ),

              // ── Opening loader ──────────────────────────────────────────
              // Last, so it covers the preview AND the controls: the camera
              // appears fully formed rather than as buttons over a black
              // hole. Lifts on its own once the camera is running, or at
              // once if it fails, so the error and the gallery fallback
              // underneath are never hidden.
              if (!_loaderGone)
                Positioned.fill(
                  // The key is what stops the loader restarting. It sits
                  // last in this stack, and the moment the camera becomes
                  // ready the scan-window chrome is inserted before it,
                  // shifting its position. Unkeyed layers are matched by
                  // position, so Flutter took the loader for a different
                  // widget and rebuilt it — corners snapping back to wide,
                  // the scan line jumping back to the top. Keyed, it is
                  // found wherever it moves to.
                  key: const ValueKey('camera-loader-layer'),
                  child: IgnorePointer(
                    ignoring: !_showLoader,
                    child: AnimatedOpacity(
                      opacity: _showLoader ? 1 : 0,
                      duration: const Duration(milliseconds: 420),
                      curve: Curves.easeOut,
                      onEnd: () {
                        if (!_showLoader && mounted) {
                          setState(() => _loaderGone = true);
                        }
                      },
                      // Keyed by generation, so every raise gets a fresh
                      // loader, starting its sweep from the top.
                      child: _CameraLoadingOverlay(
                        key: ValueKey(_loaderGeneration),
                        frame: scanRect,
                        sweeping: _showLoader,
                        finishing: _loaderFinishing,
                        onFinished: _onLoaderFinished,
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

// ───────────────────────────── Camera status ─────────────────────────────

/// Shown in place of the live feed while the camera is starting up, or if
/// it failed to start at all (no camera, permission denied, etc).
class _CameraStatus extends StatelessWidget {
  final String? errorMessage;
  final VoidCallback onRetry;

  const _CameraStatus({required this.errorMessage, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFF111111),
      child: Center(
        child: errorMessage == null
            ? const CircularProgressIndicator(color: Colors.white70)
            : Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.videocam_off_rounded, color: Colors.white54, size: 40),
                    const SizedBox(height: 12),
                    Text(
                      errorMessage!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                    const SizedBox(height: 16),
                    OutlinedButton(
                      onPressed: onRetry,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white38),
                      ),
                      child: const Text('Try again'),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

// ───────────────────────────── Toast ────────────────────────────────────

/// Floating white pill used to tell the user a capture didn't contain a
/// recognizable plant — styled and faded the way a native scanner app's
/// "no match" toast would be.
class _ErrorToastPill extends StatelessWidget {
  final String message;

  const _ErrorToastPill({required this.message});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(30),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.25),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.search_off_rounded,
            color: Color(0xFF111111),
            size: 18,
          ),
          const SizedBox(width: 8),
          Text(
            message,
            style: const TextStyle(
              color: Color(0xFF111111),
              fontSize: 14,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.1,
            ),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────────── Buttons ─────────────────────────────────

/// 40x40 frosted-glass circular icon button (back / info).
class _GlassCircleButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final double iconSize;

  const _GlassCircleButton({
    required this.icon,
    required this.onTap,
    this.iconSize = 20,
  });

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

/// 52x52 frosted-glass rounded-square icon button (gallery / flash).
class _GlassSquareButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final bool active;

  const _GlassSquareButton({
    required this.icon,
    required this.onTap,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final background = active ? const Color(0x2EFDE68A) : const Color(0x2EFFFFFF);
    final border = active ? const Color(0x73FDE68A) : const Color(0x38FFFFFF);
    final iconColor = active ? const Color(0xFFFDE68A) : Colors.white;

    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Material(
          color: background,
          child: InkWell(
            onTap: onTap,
            child: Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                border: Border.all(color: border),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(icon, color: iconColor, size: 22),
            ),
          ),
        ),
      ),
    );
  }
}

/// The green shutter button. It remains disabled while a photo is being
/// captured, while the loading indicator is shown in the camera view.
///
/// Uses the app's shared [Pressable] for the press itself, but only the green
/// centre reacts: held down, it shrinks and turns a darker green while the
/// white ring stays still, the way a phone camera's shutter behaves. The
/// whole button, ring included, still takes the tap.
///
/// It used to be an InkWell, whose ripple is painted on the nearest Material
/// behind it — here the Scaffold, underneath the camera picture — so a press
/// showed nothing.
class _CaptureButton extends StatelessWidget {
  final VoidCallback? onTap;
  final bool loading;

  const _CaptureButton({this.onTap, this.loading = false});

  /// How small the green centre gets while held. Smaller than the 0.96 the
  /// app's other buttons use, because only the 54-pixel centre moves here —
  /// at 0.96 it would shrink by barely a pixel each side and the press would
  /// be hard to see.
  static const double _pressedScale = 0.88;

  Widget _face({required bool pressed, required Duration duration}) {
    return Container(
      width: 72,
      height: 72,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white.withValues(alpha: 0.85), width: 3),
      ),
      // Only the centre scales; the ring above is outside it and stays put.
      child: AnimatedScale(
        scale: pressed ? _pressedScale : 1,
        duration: duration,
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOut,
          width: 54,
          height: 54,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            // The same darker green the app's other green buttons use when held.
            color: pressed ? const Color(0xFF166534) : const Color(0xFF15803D),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF15803D).withValues(alpha: 0.3),
                blurRadius: 0,
                spreadRadius: 2,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tap = loading ? null : onTap;

    // Disabled (camera not ready, or a photo already being taken): drawn the
    // same but not pressable, so it can't look like it reacted to a touch
    // that does nothing.
    if (tap == null) {
      return _face(pressed: false, duration: Duration.zero);
    }

    return Pressable(
      onTap: tap,
      semanticLabel: 'Take photo',
      // 1 = Pressable doesn't shrink the whole button. Only the green centre
      // shrinks, inside _face.
      pressedScale: 1,
      builder: (context, pressed, duration) =>
          _face(pressed: pressed, duration: duration),
    );
  }
}

// ──────────────────────────────── Focus ring ────────────────────────────────

/// The ring shown where the picture was tapped to focus.
///
/// Lands a little wide and pulls in, the way a lens hunts for focus, holds
/// for a moment, then fades. Plays once; a new tap makes a new ring (the
/// screen keys each one by tap count).
class _FocusRing extends StatefulWidget {
  /// The square the ring is drawn in. Larger than the ring itself, so the
  /// wider starting size never reaches the edge of its own canvas.
  static const double box = 96;

  /// Called once the ring has fully faded.
  final VoidCallback? onDone;

  const _FocusRing({super.key, this.onDone});

  @override
  State<_FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<_FocusRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  )
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) widget.onDone?.call();
    })
    ..forward();

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Its own layer, so its frames never repaint the camera chrome around
    // it.
    return RepaintBoundary(
      child: CustomPaint(
        size: const Size.square(_FocusRing.box),
        painter: _FocusRingPainter(clock: _clock),
      ),
    );
  }
}

class _FocusRingPainter extends CustomPainter {
  final Animation<double> clock;

  _FocusRingPainter({required this.clock}) : super(repaint: clock);

  /// Resting radius. 68 across — about a fingertip and a half.
  static const double _radius = 34;

  @override
  void paint(Canvas canvas, Size size) {
    final t = clock.value;
    // Pull in over the first ~quarter of a second.
    final settle = Curves.easeOutCubic.transform((t / 0.22).clamp(0.0, 1.0));
    final radius = _radius * (1.28 - 0.28 * settle);
    // Fully visible until two thirds of the way, then fades out.
    final visible = 1 - ((t - 0.66) / 0.34).clamp(0.0, 1.0);
    if (visible <= 0) return;

    final centre = size.center(Offset.zero);
    // A faint dark edge under the white, so the ring still reads over a
    // bright sky or a white wall.
    canvas.drawCircle(
      centre,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.2
        ..color = Colors.black.withValues(alpha: 0.22 * visible),
    );
    canvas.drawCircle(
      centre,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = Colors.white.withValues(alpha: 0.95 * visible),
    );
    // A small centre dot marks the exact point.
    canvas.drawCircle(
      centre,
      2,
      Paint()..color = Colors.white.withValues(alpha: 0.9 * visible),
    );
  }

  @override
  bool shouldRepaint(_FocusRingPainter old) => old.clock != clock;
}

// ─────────────────────────────── Camera loader ──────────────────────────────

/// Shown whenever the camera is starting.
///
/// Built from the Flora mark — a leaf inside viewfinder brackets — so it
/// reads as a camera getting ready to identify a plant rather than as a
/// generic spinner.
///
/// Its corners come from [_FrameCornersPainter] — the same painter the live
/// camera uses for its scan window, in the same rectangle. The focus-in
/// only varies the spread and opacity, and settles at exactly the live
/// frame's values, so when the loader fades there is nothing to jump.
///
/// Dark, unlike the 3D viewer's loader: it sits over a camera, and a pale
/// screen flashing to a dark live feed would be the jarring cut this
/// exists to remove.
class _CameraLoadingOverlay extends StatefulWidget {
  final Rect frame;

  /// False once the loader is fading. The scan line then stays where it
  /// is — on the bottom corners, normally — instead of starting another
  /// pass that would show through the fade.
  final bool sweeping;

  /// True once the camera is ready. The line stops repeating, finishes the
  /// pass it is on at its normal speed, and then [onFinished] is called —
  /// so the loader ends exactly when the line, as drawn, reaches the
  /// bottom, however late a lagging phone draws it.
  final bool finishing;

  /// Called once, when the last pass reaches the bottom.
  final VoidCallback? onFinished;

  const _CameraLoadingOverlay({
    super.key,
    required this.frame,
    required this.sweeping,
    this.finishing = false,
    this.onFinished,
  });

  @override
  State<_CameraLoadingOverlay> createState() => _CameraLoadingOverlayState();
}

class _CameraLoadingOverlayState extends State<_CameraLoadingOverlay>
    with TickerProviderStateMixin {
  // Separate clocks on purpose. The corners used to share a repeating one,
  // so at the start of every cycle they jumped from locked back to wide
  // and faint — which was the flicker. Now each motion has the clock that
  // suits it.

  /// Once: corners start wide and faint and snap in, then hold.
  late final AnimationController _focus = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  )..forward();

  /// Top to bottom, repeatedly. Once the camera is ready, the pass in
  /// progress is the last one (or the one after — see [_finish]), and the
  /// loader ends when it reaches the bottom.
  late final AnimationController _scan = AnimationController(
    vsync: this,
    duration: _CameraScreenState._sweepDuration,
  )..addStatusListener(_onScanStatus);

  /// Whether the camera's readiness has been acted on. Only once.
  bool _finishStarted = false;

  /// Passes still to run after the current one before ending.
  int _extraPasses = 0;

  /// The leaf's slow breath. Reverses rather than restarting, so there is
  /// no seam in it either.
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  )..repeat(reverse: true);

  @override
  void initState() {
    super.initState();
    if (widget.finishing) {
      _finish();
    } else if (widget.sweeping) {
      _scan.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant _CameraLoadingOverlay old) {
    super.didUpdateWidget(old);
    if (widget.finishing && !_finishStarted) {
      _finish();
    } else if (!widget.sweeping && _scan.isAnimating) {
      // Fading without having finished — the camera failed. The line just
      // stops where it is; there is nothing for it to arrive at.
      _scan.stop();
    } else if (widget.sweeping && !widget.finishing && !_scan.isAnimating) {
      _scan.repeat();
    }
  }

  /// The camera is ready: let the line finish the pass it is on — at its
  /// usual speed, from wherever it is — rather than cutting it short.
  ///
  /// If that pass would end within [_CameraScreenState._revealGap], the
  /// camera has only just started and may not be showing its picture yet,
  /// so the line makes one more full pass before the loader lifts.
  void _finish() {
    _finishStarted = true;
    final sweepMs = _CameraScreenState._sweepDuration.inMilliseconds;
    final remainingMs = (1 - _scan.value) * sweepMs;
    _extraPasses =
        remainingMs < _CameraScreenState._revealGap.inMilliseconds ? 1 : 0;
    _scan.stop();
    // forward() runs from the current position to the bottom, scaling its
    // time to the distance left, so the line keeps exactly the same speed.
    _scan.forward();
  }

  void _onScanStatus(AnimationStatus status) {
    // repeat() never completes, so this only fires for a finishing pass.
    if (status != AnimationStatus.completed || !_finishStarted) return;
    if (_extraPasses > 0) {
      // Rebuilt so the painter knows the coming pass is the last one.
      setState(() => _extraPasses--);
      _scan.forward(from: 0);
      return;
    }
    widget.onFinished?.call();
  }

  @override
  void dispose() {
    _focus.dispose();
    _scan.dispose();
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final frame = widget.frame;

    // Material, not a plain box: this layer sits over everything, and text
    // without a Material ancestor gets Flutter's yellow debug underline.
    return Material(
      color: const Color(0xFF070A09),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          final glowCentre = Alignment(
            (frame.center.dx / size.width) * 2 - 1,
            (frame.center.dy / size.height) * 2 - 1,
          );

          return Stack(
            children: [
              // Lit from the scan window outward, so the eye lands where
              // the plant will go.
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: glowCentre,
                      radius: 0.85,
                      colors: const [Color(0xFF13211A), Color(0xFF070A09)],
                    ),
                  ),
                ),
              ),

              // The same corners the live camera draws, focusing in once.
              //
              // Each moving part sits behind its own RepaintBoundary. Without
              // them every frame repainted the whole loader, full-screen
              // gradient included — while the camera and the detection model
              // are both starting, which is exactly when frames get dropped.
              Positioned.fill(
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                  animation: _focus,
                  builder: (context, _) {
                    final settle = Curves.easeOutBack.transform(_focus.value);
                    return CustomPaint(
                      painter: _FrameCornersPainter(
                        frame: frame,
                        // 1.12 -> exactly 1.0, where it matches the live
                        // frame, and stays there.
                        spread: 1.12 - 0.12 * settle,
                        opacity: 0.45 +
                            0.55 * Curves.easeOut.transform(_focus.value),
                      ),
                    );
                  },
                  ),
                ),
              ),

              Positioned.fill(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _ScanLinePainter(
                      clock: _scan,
                      frame: frame,
                      // On the last pass the line arrives at the bottom at
                      // full strength instead of dipping out, so it is
                      // visibly there as the camera appears.
                      finished: !widget.sweeping ||
                          (_finishStarted && _extraPasses == 0),
                    ),
                  ),
                ),
              ),

              Positioned.fromRect(
                rect: frame,
                child: Center(
                  child: RepaintBoundary(
                    child: AnimatedBuilder(
                    animation: _breath,
                    builder: (context, child) => Opacity(
                      opacity: 0.70 +
                          0.30 * Curves.easeInOut.transform(_breath.value),
                      child: child,
                    ),
                    child: const Icon(
                      Icons.eco_rounded,
                      size: 48,
                      color: Color(0xFF22C55E),
                    ),
                  ),
                  ),
                ),
              ),

              Positioned(
                left: 32,
                right: 32,
                top: frame.bottom + 34,
                child: const Column(
                  children: [
                    Text(
                      'Opening camera',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFF3F4F6),
                        letterSpacing: 0.2,
                      ),
                    ),
                    SizedBox(height: 6),
                    Text(
                      'Point it at a leaf to identify the plant',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: Color(0xFF9CA3AF),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// A scan line crossing the window from the top corners to the bottom
/// corners, the full width of the frame.
///
/// Between passes it dips out over the last few percent and back in over
/// the first few, so the jump from bottom back to top is never seen — that
/// jump, drawn at full strength, was part of what made the motion look
/// jerky. On the final pass ([finished]) it stays at full strength, so it
/// visibly arrives on the bottom corners as the camera appears.
class _ScanLinePainter extends CustomPainter {
  final Animation<double> clock;
  final Rect frame;
  final bool finished;

  _ScanLinePainter({
    required this.clock,
    required this.frame,
    required this.finished,
  }) : super(repaint: clock);

  static const _teal = Color(0xFF0891B2);

  @override
  void paint(Canvas canvas, Size size) {
    final t = clock.value;
    final y = frame.top + frame.height * t;
    // On the final pass only the dip at the bottom is skipped. The fade-in at
    // the top stays, for an extra pass that starts from there.
    final fadeIn = (t / 0.10).clamp(0.0, 1.0);
    final presence =
        finished ? fadeIn : math.min(fadeIn, ((1 - t) / 0.06).clamp(0.0, 1.0));

    // Edge to edge of the frame, matching the corners' outer extent.
    final line = Rect.fromLTRB(frame.left, y - 1, frame.right, y + 1);

    // A faint wake above the line, so it reads as moving down. Clipped to
    // the frame so it never trails above the top corners.
    final wake = Rect.fromLTRB(
        frame.left, math.max(frame.top, y - 40), frame.right, y);
    if (wake.height > 0) {
      canvas.drawRect(
        wake,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              _teal.withValues(alpha: 0),
              _teal.withValues(alpha: 0.14 * presence),
            ],
          ).createShader(wake),
      );
    }

    canvas.drawRect(
      line,
      Paint()..color = _teal.withValues(alpha: 0.85 * presence),
    );
  }

  @override
  bool shouldRepaint(_ScanLinePainter old) =>
      old.frame != frame || old.finished != finished;
}

/// The dark tint around the scan window, with a square-cornered hole.
///
/// Replaces the rounded-cornered cutout the live camera used before. The
/// corners are square so the clear area lines up with the teal corners
/// and the scan line, which are both square to the window.
class _FrameCutoutPainter extends CustomPainter {
  final Rect frame;

  const _FrameCutoutPainter({required this.frame});

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(frame);
    canvas.drawPath(
      path,
      Paint()..color = Colors.black.withValues(alpha: 0.5),
    );
  }

  @override
  bool shouldRepaint(_FrameCutoutPainter old) => old.frame != frame;
}

/// Teal L-shaped corners marking the scan window — the camera screen's
/// frame, used both by the live camera and by its loader.
///
/// One painter for both so they cannot drift apart: the loader animates
/// [spread] and [opacity], and at 1.0 and 1.0 it is exactly what the live
/// camera shows.
class _FrameCornersPainter extends CustomPainter {
  final Rect frame;

  /// 1.0 draws the corners on the window's own edges; above 1.0 pushes
  /// them outward from its centre, which the loader uses for its focus-in.
  final double spread;

  final double opacity;

  const _FrameCornersPainter({
    required this.frame,
    this.spread = 1.0,
    this.opacity = 1.0,
  });

  /// The teal of the brackets in the Flora mark.
  static const _teal = Color(0xFF0891B2);

  @override
  void paint(Canvas canvas, Size size) {
    final box = Rect.fromCenter(
      center: frame.center,
      width: frame.width * spread,
      height: frame.height * spread,
    );

    // Arm length from the window, not the spread box, so the corners keep
    // their length while they move rather than growing with the spread.
    final arm = math.min(frame.width, frame.height) * 0.16;

    final paint = Paint()
      ..color = _teal.withValues(alpha: opacity)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    void corner(Offset p, double dx, double dy) {
      canvas.drawPath(
        Path()
          ..moveTo(p.dx, p.dy + dy * arm)
          ..lineTo(p.dx, p.dy)
          ..lineTo(p.dx + dx * arm, p.dy),
        paint,
      );
    }

    corner(box.topLeft, 1, 1);
    corner(box.topRight, -1, 1);
    corner(box.bottomLeft, 1, -1);
    corner(box.bottomRight, -1, -1);
  }

  @override
  bool shouldRepaint(_FrameCornersPainter old) =>
      old.frame != frame || old.spread != spread || old.opacity != opacity;
}

// ─────────────────────────────── Scanning guide ──────────────────────────────

/// What the info button opens: how to get a clear, accurate match, what
/// Flora can and cannot recognise, and that it is not medical advice.
///
/// Scanning the right part leads the list. Most plants are matched by a
/// leaf, some — calamansi — by their fruit, and the most common reason for
/// a poor result is pointing the camera at a whole herb or shrub from a
/// distance, where no single leaf or fruit fills enough of the frame.
class _ScanGuideSheet extends StatelessWidget {
  const _ScanGuideSheet();

  static const _green = Color(0xFF15803D);
  static const _teal = Color(0xFF0891B2);
  static const _amber = Color(0xFFB45309);
  static const _violet = Color(0xFF7C3AED);

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);

    return ConstrainedBox(
      // Tall enough to show most of the guide at once, short enough that
      // the camera stays visible above it.
      constraints: BoxConstraints(maxHeight: media.size.height * 0.88),
      child: Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(top: 10, bottom: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFFD1D5DB),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 12, 22, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _header(),
                    const SizedBox(height: 22),
                    const _GuideTip(
                      icon: Icons.eco_rounded,
                      colour: _green,
                      title: 'Scan the right part',
                      body: 'Most plants are recognised by a single leaf — '
                          'fill the frame with one, and for herbs and small '
                          'plants move in close rather than scanning the '
                          'whole plant. Some are recognised by their fruit '
                          'instead, like calamansi: scan the fruit up close.',
                    ),
                    const _GuideTip(
                      icon: Icons.wb_sunny_rounded,
                      colour: _amber,
                      title: 'Use good light',
                      body: 'Daylight works best. Avoid dark spots, strong '
                          'shadows, and pointing the camera toward the sun.',
                    ),
                    const _GuideTip(
                      icon: Icons.center_focus_strong_rounded,
                      colour: _teal,
                      title: 'Hold steady and let it focus',
                      body: "Keep the phone still, about a hand's length "
                          'from the plant, and wait for it to look sharp '
                          'before you tap the shutter.',
                    ),
                    const _GuideTip(
                      icon: Icons.crop_free_rounded,
                      colour: _violet,
                      title: 'Keep the background simple',
                      body: 'A plain background helps. Try not to include '
                          'other plants, so Flora knows which one you mean.',
                    ),
                    const _GuideTip(
                      icon: Icons.spa_rounded,
                      colour: _green,
                      title: 'Use it fresh',
                      body: 'Dried, crushed, or cooked leaves and fruit are '
                          'much harder to recognise than fresh ones.',
                    ),
                    const _GuideTip(
                      icon: Icons.photo_library_rounded,
                      colour: _teal,
                      title: 'Or choose a photo',
                      body: 'Tap the gallery button to pick a clear photo of '
                          'a leaf or fruit you have already taken.',
                    ),
                    const SizedBox(height: 6),
                    _note(
                      icon: Icons.percent_rounded,
                      background: const Color(0xFFF3F4F6),
                      iconColour: const Color(0xFF4B5563),
                      title: 'Check the match percentage',
                      body: 'Flora can only recognise the medicinal plants '
                          'it has been trained on, and more are being added. '
                          'A plant outside that list may not be recognised — '
                          'or may be mistaken for one that is. If the match '
                          'is low or the result looks wrong, try another leaf '
                          'or better light.',
                    ),
                    const SizedBox(height: 10),
                    _note(
                      icon: Icons.health_and_safety_rounded,
                      background: const Color(0xFFFFFBEB),
                      iconColour: _amber,
                      title: 'For learning, not treatment',
                      body: 'Flora shares traditional uses recorded from folk '
                          'healers in Partido District. It is not medical '
                          'advice. Always consult a doctor before using any '
                          'plant to treat an illness.',
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding:
                  EdgeInsets.fromLTRB(22, 10, 22, 16 + media.padding.bottom),
              child: Pressable(
                onTap: () => Navigator.of(context).pop(),
                semanticLabel: 'Got it',
                pressedScale: 0.97,
                builder: (context, pressed, duration) => AnimatedContainer(
                  duration: duration,
                  curve: Curves.easeOut,
                  height: 50,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: pressed ? const Color(0xFF166534) : _green,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: const Text(
                    'Got it',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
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

  Widget _header() {
    return Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: _green.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(Icons.document_scanner_rounded,
              size: 22, color: _green),
        ),
        const SizedBox(width: 12),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'How to scan a plant',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1F2937),
                ),
              ),
              SizedBox(height: 2),
              Text(
                'A few tips for a clear, accurate match',
                style: TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _note({
    required IconData icon,
    required Color background,
    required Color iconColour,
    required String title,
    required String body,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 14),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: iconColour),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1F2937),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: const TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: Color(0xFF4B5563),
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

/// One tip: a tinted icon tile, a short title, a sentence or two.
class _GuideTip extends StatelessWidget {
  final IconData icon;
  final Color colour;
  final String title;
  final String body;

  const _GuideTip({
    required this.icon,
    required this.colour,
    required this.title,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: colour.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 19, color: colour),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1F2937),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  body,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: Color(0xFF6B7280),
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