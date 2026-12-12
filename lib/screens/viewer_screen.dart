import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';
import 'package:android_intent_plus/android_intent.dart' show AndroidIntent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, rootBundle;
import 'package:model_viewer_plus/model_viewer_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;
// model_viewer_plus's `javascriptChannels` param is a documented passthrough
// to the underlying WebView, so the `JavascriptChannel` / `JavaScriptMessage`
// types it expects are the real webview_flutter ones. Importing straight
// from webview_flutter guarantees this resolves regardless of whether
// model_viewer_plus re-exports them.
import 'package:webview_flutter/webview_flutter.dart';

import '../data/plant_part.dart';
import '../data/viewer_framing.dart';

/// Interactive 3D model viewer screen — shown after tapping "View 3D Model"
/// on `ResultScreen`. Model-agnostic: [ViewerScreen.modelPath] /
/// [ViewerScreen.name] / [ViewerScreen.scientificName] are passed in per
/// species, not hardcoded.
///
/// ### Region buttons (not mesh-anchored pins)
/// An earlier version of this screen used real `model-viewer` "hotspots" —
/// DOM pins glued to exact 3D coordinates on the mesh via
/// `data-position`/`data-normal`, calibrated per model by raycasting a
/// reference screenshot. That doesn't generalize: every new species' model
/// would need its own from-scratch raycast calibration before its pins
/// meant anything.
///
/// This version replaces that with a fixed row of native Flutter buttons
/// below the 3D stage (see [ModelRegion] / [_modelRegions]). Tapping one
/// flies the camera to a named framing and opens a bottom sheet — same
/// interaction outcome, but the trigger is 2D UI, not a point on the mesh.
/// That has a real, non-cosmetic benefit: a fixed button can never be
/// *occluded* by rotated geometry the way a mesh-anchored pin can, so the
/// entire per-frame raycast occlusion system the old version needed is
/// simply gone — there's nothing for it to protect against anymore.
///
/// Calibrating a new region is still a hands-on step (see [ModelRegion]'s
/// doc comment) — just a much lighter one: rotate the live model to a good
/// angle and read off the numbers.
///
/// ### Camera control stays WebView-owned
/// `cameraOrbit`/`cameraTarget` are passed to [ModelViewer] once, fixed for
/// the widget's entire lifetime, and never touched again from Dart state.
/// A region tap calls `window.__flyCameraTo(orbit, target)` via
/// `WebViewController.runJavaScript` — a plain JS property write inside the
/// WebView, which `<model-viewer>` animates on its own. If the camera were
/// instead driven by rebuilding [ModelViewer] with new
/// `cameraOrbit`/`cameraTarget` props on every tap, `_activeRegion`'s
/// `setState` could race with (or force a reload of) the WebView's HTML —
/// exactly the kind of bug this architecture avoids. Flutter only owns
/// *which* region is selected (for the sheet); the WebView owns the camera
/// outright.
///
/// ### AR button
/// `_arButtonHtml` slots a styled `<button slot="ar-button">` into the
/// model-viewer light DOM, restyled to match the app's glassmorphism look
/// and repositioned top-right. Its tap is handed to Dart through the
/// `ArLaunch` channel, which opens AR itself — see [_ViewerScreenState._launchAr]
/// for why it no longer goes through model-viewer's own AR launch.
class ViewerScreen extends StatefulWidget {
  /// Called from the back button. Defaults to popping the current route.
  final VoidCallback? onBack;

  /// Called when the user taps the "Scan" tab while already on this screen.
  final VoidCallback? onScan;

  /// Called when the user taps the "Library" tab.
  final VoidCallback? onLibrary;

  /// Path to the `.glb` to display. Null shows a "coming soon" placeholder
  /// instead of the 3D stage — used for species that haven't been modeled
  /// yet. Defaults to the original bundled Pili model.
  final String? modelPath;

  final String name;
  final String scientificName;

  /// Real per-species text for each body-part region, e.g. from
  /// Supplied by the caller from the species row. When non-empty these
  /// take precedence over the compiled-in `_modelRegions` below.
  final List<PlantPart> parts;

  /// Camera framing captured by an admin in the browser framing tool and
  /// stored on the species row. When present these WIN over the hardcoded
  /// maps below — which is the point: a species added after this build
  /// shipped can arrive already framed, instead of falling back to a
  /// generic angle nobody tuned.
  ///
  /// [ViewerFraming.empty] (an older row, or one nobody has framed yet)
  /// falls through to [_defaultFramingByModel] / [_maxRadiusByModel]
  /// exactly as before, so nothing that works today changes.
  final ViewerFraming framing;

  const ViewerScreen({
    super.key,
    this.onBack,
    this.onScan,
    this.onLibrary,
    // Null rather than a bundled Pili path: `assets/models/pili_plant.glb`
    // is referenced all over this file but is NOT in pubspec.yaml's asset
    // list, so defaulting to it meant any caller that omitted modelPath
    // got a model-viewer pointed at a file that does not exist. Null hits
    // the "coming soon" placeholder instead, which is the honest state.
    this.modelPath,
    this.name = 'Pili',
    this.scientificName = 'Canarium ovatum',
    this.parts = const [],
    this.framing = ViewerFraming.empty,
  });

  @override
  State<ViewerScreen> createState() => _ViewerScreenState();
}

// ────────────────────────────── Camera framing ───────────────────────────

/// `model-viewer` `camera-orbit` ("theta phi radius") / `camera-target`
/// ("x y z", model space) pair.
class _CameraFraming {
  final String orbit;
  final String target;
  const _CameraFraming(this.orbit, this.target);
}

/// The view each model opens on, keyed by modelPath. Pili's is untouched
/// from the original hand-tuned value (pot-centered pivot).
///
/// Dendrobium's values are from the real, measured model (including its
/// pot): bbox roughly x[-0.313, 0.263] y[0, 1.123] z[-0.241, 0.204], so
/// ~0.58m wide × 1.12m tall × 0.44m deep, base at y=0.
///
/// `target` (x≈-0.025, z≈-0.019) is the pot's mathematically precise
/// horizontal center, computed directly from that bbox — not a rounded
/// guess. This is what keeps rotation wobble-free: dragging left/right
/// orbits the camera around the vertical line through target.x/target.z,
/// so as long as *that* sits on the plant's true vertical axis, spinning
/// never swings the object off-axis — independent of target.y.
///
/// target.y, however, IS what determines vertical framing:
/// `<model-viewer>` always renders camera-target at the exact center of
/// the viewport, so whatever model-space height target.y points at is
/// the height that lands on the screen's center line. A device
/// screenshot at this framing showed the plant's visible span sitting
/// ~400px above the true center of a 2400px-tall frame (root tips
/// landing almost exactly on the center line, flowers far above it) —
/// because the old target.y≈0.08 was near the pot's base, and the plant
/// is ~1.12m tall, so nearly the entire object rendered above center.
/// target.y≈0.562 fixes that by centering the look-at point on the
/// plant's actual vertical middle instead of its base. Unlike the rest
/// of this file, this specific number is NOT an estimate: it's the exact
/// midpoint of the real mesh's y-bounds (y∈[0.0000, 1.1234]), read
/// straight from `dendrobium_bigibbum.glb` via trimesh — and it confirms
/// the bbox this whole framing block was already estimated from was
/// accurate (x/z center came out within half a millimeter of the values
/// below). If the plant still doesn't look centered on-device, that's
/// more likely a perspective/FOV framing effect than a wrong target.
///
/// `radius` (6.08m) is an estimate, not a device reading — the previous
/// 4.72m value was measured against a too-tight default (screenshot with
/// the flowers nearly touching the header), and the desired zoomed-out
/// default was only available as a second reference screenshot, not a live
/// "log camera" value (that debug button has been removed — see the
/// top-header comment in `_ViewerScreenState.build`). 6.08m was
/// back-calculated by measuring the plant's on-screen extent in both
/// screenshots (both 1080×2400): the old default framed the plant at
/// pixel-height 993 (y 225→1218) and pixel-width 539, the target framing
/// at pixel-height 769 (y 430→1199) and pixel-width 421 — a consistent
/// ~0.78× scale down both axes — then solving the perspective-size
/// equation `tan(halfAngle) = (halfHeight / radius)` for the radius that
/// produces that same 0.78× shrink at this model's 38deg field of view.
/// `target` is untouched: the root tips barely moved between the two
/// screenshots (y1218 vs y1199), consistent with the existing target
/// being an already-good near-the-base pivot that a pure zoom-out
/// naturally shrinks *toward* — only the distance needed to change. If
/// this doesn't land pixel-exact on-device, it's the one number in this
/// file to re-derive from a live reading rather than trust blindly.
///
/// Bumped 6.08m → [_dendrobiumRadius] after on-device feedback that the
/// default still had a little further to zoom out. This constant is now
/// shared with [_maxRadiusByModel] rather than duplicated as a second
/// literal — the two are the same by construction, not by convention, so
/// the default view is *always* exactly the max-zoom-out limit for this
/// model, even if this number gets re-tuned again later. If it still
/// isn't far enough out (or overshoots), just edit this one constant.
const _dendrobiumRadius = '6.3m';

/// This model's fixed `field-of-view`. Shared with [_cameraControlJs]
/// for the same reason [_dendrobiumRadius] is shared with
/// [_maxRadiusByModel]: a second hardcoded `'38deg'` inside the JS
/// template would silently drift from this one the next time either got
/// re-tuned.
///
/// This constant is also the actual fix for "Reset view zooms out, but
/// doesn't really reset": the `CameraDebug` readout (see the doc comment
/// on the `camera-change` listener in [_cameraControlJs]) showed
/// `getCameraOrbit()` reading back *exact* default theta/phi/radius
/// right after a reset, while the plant still rendered larger than the
/// true default — so camera-orbit/camera-target were never the problem.
/// The missing piece: model-viewer's pinch-to-zoom moves camera-orbit's
/// radius *and* field-of-view together — confirmed directly by a
/// model-viewer maintainer ("the default zoom behavior moves the
/// camera-orbit while simultaneously changing field-of-view",
/// github.com/google/model-viewer/discussions/4513) — and nothing in
/// this file was ever resetting field-of-view back afterward. A
/// pinch-zoom left the FOV narrower than 38deg; `flyCameraTo` put
/// orbit/target back exactly on target; the model still rendered too
/// large because the "lens" itself was still zoomed in.
/// `getCameraOrbit()` can't surface this — FOV isn't part of what it
/// reports, only `getFieldOfView()` is — which is why this hid so well
/// behind a readout of orbit alone. Every region tap, including switching
/// directly from one active region to another, reaches `flyCameraTo` and
/// restores the fixed field of view.
const _defaultFieldOfView = '38deg';

/// Keyed on FILENAME, not full path — see [_modelKey].
const Map<String, _CameraFraming> _defaultFramingByModel = {
  'pili_plant.glb': _CameraFraming('0deg 75deg auto', '0m 0.3m 0m'),
  'dendrobium_bigibbum.glb':
      _CameraFraming('0deg 75deg $_dendrobiumRadius', '-0.025m 0.562m -0.019m'),
};
const _fallbackDefaultFraming = _CameraFraming('0deg 75deg auto', '0m 0.3m 0m');

/// The maps above are keyed on bundled asset paths, but at runtime
/// `modelPath` is usually an ABSOLUTE on-device path — the `.glb` that
/// `SpeciesRepository.sync()` downloaded into the app's documents
/// directory. A literal `assets/models/...` key can never match that, so
/// every lookup silently fell through to the fallback: generic framing,
/// generic zoom cap, and an empty region list, which is why the part
/// buttons vanish the moment a model syncs for real.
///
/// Matching on the filename alone fixes that, since the downloaded file
/// keeps the name it had in the bucket.
String _modelKey(String modelPath) =>
    modelPath.split(RegExp(r'[/\\]')).last;

_CameraFraming _defaultFramingFor(String modelPath) =>
    _defaultFramingByModel[_modelKey(modelPath)] ?? _fallbackDefaultFraming;

/// Per-model `max-camera-orbit` radius (the furthest the user can pinch/
/// zoom out). Defaults to [_fallbackMaxRadius] — the original global cap —
/// for any model without its own entry, so Pili's zoom behavior is
/// unchanged. Dendrobium's entry deliberately reuses [_dendrobiumRadius]
/// rather than a second literal: see that constant's doc comment for why.
const Map<String, String> _maxRadiusByModel = {
  'dendrobium_bigibbum.glb': _dendrobiumRadius,
};
const _fallbackMaxRadius = '6.5m';

String _maxRadiusFor(String modelPath) =>
    _maxRadiusByModel[_modelKey(modelPath)] ?? _fallbackMaxRadius;

/// The distance in a `camera-orbit` value ("0deg 70deg 1.8m"), in metres —
/// or null when it is not a plain length, such as "auto" or a percentage,
/// which only model-viewer can resolve.
double? _orbitRadiusInMetres(String orbit) {
  final parts = orbit.trim().split(RegExp(r'\s+'));
  if (parts.length < 3) return null;
  final match = RegExp(r'^(\d*\.?\d+)(mm|cm|m)?$').firstMatch(parts[2]);
  if (match == null) return null;
  final value = double.tryParse(match.group(1)!);
  if (value == null) return null;
  return switch (match.group(2)) {
    'mm' => value / 1000,
    'cm' => value / 100,
    // "m", or no unit at all, which model-viewer also reads as metres.
    _ => value,
  };
}

// ────────────────────────────── Model regions ────────────────────────────

/// A named region of a model, shown as one circular button below the 3D
/// stage. Tapping it flies the camera to [framing] and opens a bottom sheet
/// with [title]/[description].
///
/// Unlike the old mesh-anchored pins, nothing here is raycast against the
/// mesh — [framing] just needs a human to rotate the *live* model to a
/// good-looking angle and copy the numbers down. There's no more in-app
/// readout for this (the header's debug "log camera" crosshair button was
/// removed — see the top-header comment in `_ViewerScreenState.build`), so
/// tuning a region now means reading the values back out some other way —
/// e.g. temporarily reinstating that button, or logging
/// `mv.getCameraOrbit()/getCameraTarget()` from the WebView console —
/// rather than the previous one-tap "rotate, tap, copy" flow.
///
/// The three Dendrobium framings below are starting estimates, not
/// verified-on-device values — pulled back ~40% from an earlier, too-tight
/// pass based on the same real bounding box as [_defaultFramingByModel]
/// (0.58m wide × 1.12m tall × 0.44m deep, base at y=0): roots near y≈0.1
/// (in the pot), leaves around y≈0.45 (lower-middle foliage), flowers
/// around y≈0.9 (the spray near the top). Treat these as a second draft,
/// not a finished calibration.
class ModelRegion {
  final IconData icon;
  final String label;
  final String title;
  final String description;
  final _CameraFraming framing;

  const ModelRegion({
    required this.icon,
    required this.label,
    required this.title,
    required this.description,
    required this.framing,
  });
}

/// Region buttons per model, keyed by modelPath. A model with no entry
/// here — or an empty list — simply shows no button row; the bare
/// rotate/zoom/AR viewer still works fine on its own. Add an entry
/// whenever a new species' model is ready and its framings are tuned.
const Map<String, List<ModelRegion>> _modelRegions = {
  'dendrobium_bigibbum.glb': [
    ModelRegion(
      icon: Icons.local_florist_rounded,
      label: 'Flower',
      title: 'Flower',
      description:
          'Vivid purple-pink to magenta blooms, each with a deeper '
          'magenta, trumpet-shaped lip — the plant\'s most recognizable '
          'feature, arching from the tallest canes.',
      framing: _CameraFraming('0deg 70deg 1.8m', '-0.025m 0.9m -0.019m'),
    ),
    ModelRegion(
      icon: Icons.eco_rounded,
      label: 'Leaves',
      title: 'Leaves',
      description:
          'Narrow, dark green, glossy leaves growing along the upper '
          'portion of each cane-like stem.',
      framing: _CameraFraming('15deg 80deg 1.6m', '-0.025m 0.45m -0.019m'),
    ),
    ModelRegion(
      icon: Icons.spa_rounded,
      label: 'Roots',
      title: 'Roots',
      description:
          'Pale, cylindrical roots anchoring the plant in its pot — '
          'typical of this epiphytic orchid, adapted to absorb moisture '
          'efficiently rather than draw heavily on soil nutrients.',
      framing: _CameraFraming('0deg 95deg 1.6m', '-0.025m 0.1m -0.019m'),
    ),
  ],
};

/// Picks a button icon from a part label. Only ever a nicety — an
/// unrecognised label still gets a perfectly usable generic icon, so an
/// admin naming a part "Pseudobulb" or "Cane" is not a problem.
IconData _iconForLabel(String label) {
  final l = label.toLowerCase();
  if (l.contains('flower') || l.contains('bloom') || l.contains('petal')) {
    return Icons.local_florist_rounded;
  }
  if (l.contains('leaf') || l.contains('leaves') || l.contains('foliage')) {
    return Icons.eco_rounded;
  }
  if (l.contains('root')) return Icons.spa_rounded;
  if (l.contains('stem') || l.contains('cane') || l.contains('trunk')) {
    return Icons.park_rounded;
  }
  if (l.contains('fruit') || l.contains('seed') || l.contains('nut')) {
    return Icons.grass_rounded;
  }
  return Icons.circle_outlined;
}

// ────────────────────────────── WebView plumbing ─────────────────────────

/// The `id` HTML attribute given to the `<model-viewer>` element, so the
/// injected JS below can find it with a plain `getElementById`.
const _modelViewerId = 'plant-model-viewer';

/// How far to lift the footer (instruction text + button row) off the
/// screen's true bottom edge, as a fraction of screen height rather than
/// a fixed pixel count — so it lands in roughly the same visual spot on
/// a small phone and a large one, instead of sitting proportionally
/// lower on taller screens. Originally requested as "15% to 20% upward
/// adjustment" off the flush-bottom position (0.175 was the midpoint of
/// that range). Combined with `safePadding.bottom` (not replacing it) at
/// the call site — see `footerLift` in `build()`.
///
/// Bumped 0.175 → 0.21 after a device screenshot (Roots region open)
/// showed the button row's labels sitting inside the sheet's top edge
/// instead of clearing it: label-text bottom measured at ~75.75% down
/// the screen, sheet top edge at ~74.92% — an ~0.8%-of-screen-height
/// overlap. The new value adds that back plus a small deliberate gap so
/// the row visibly clears the card. Now that every region's sheet shares
/// one fixed height (see `_RegionSheet`'s doc comment — the same
/// "tallest of the three" height that produced this screenshot's
/// overlap), this one number clears the card for every region, not just
/// Roots.
/// Purely a footer concern now — the region sheet no longer factors this
/// in (see the "Region sheet" comment in `build()`): the sheet is pinned
/// to the screen's true bottom independent of wherever the footer sits.
const _kFooterLiftFraction = 0.21;

/// Space under the region button row, between its labels and the bottom
/// of the footer block. Shared with the sheet height below so the two can
/// never drift apart — the sheet's top edge is calculated from it.
const _kRegionRowBottomPadding = 16.0;

/// How far below the region buttons' labels the sheet's top edge stops.
const _kSheetGapBelowButtons = 12.0;

/// How far the "Reset view" button sits off the screen's true bottom
/// edge, as a fraction of screen height — same unit as
/// [_kFooterLiftFraction], but deliberately smaller (~40% of it). Unlike
/// the region row it replaces in the footer, "Reset view" is a single,
/// unambiguous action rather than a row of choices, so it reads better
/// sitting lower/closer to the thumb — just not flush with the true
/// bottom edge (`bottom: 0`), which is why this is still a nonzero lift
/// rather than dropping it entirely.
const _kResetButtonLiftFraction = 0.09;

/// CSS for the custom AR entry point, injected via `relatedCss`. Slotting a
/// styled `<button>` into `slot="ar-button"` (see [_arButtonHtml]) replaces
/// `<model-viewer>`'s own default AR button entirely — this positions it
/// top-right instead of the library's default bottom-right, matching the
/// glassmorphism look `_GlassIconButton` uses.
///
/// [topInset] is the same `MediaQuery.of(context).padding.top` value used by
/// the Flutter header row — the WebView spans the entire screen edge-to-edge
/// with no SafeArea shrinking it, so the shared 16px offset is applied here
/// explicitly to keep the AR button aligned with the header controls.
String _arButtonCss(double topInset) => '''
  .ar-button {
    position: absolute;
    top: ${topInset + 16}px;
    right: 20px;
    width: 40px;
    height: 40px;
    border: none;
    border-radius: 20px;
    padding: 0;
    display: flex;
    align-items: center;
    justify-content: center;
    background: rgba(0, 0, 0, 0.32);
    -webkit-backdrop-filter: blur(8px);
    backdrop-filter: blur(8px);
    cursor: pointer;
  }
  .ar-button svg {
    width: 18px;
    height: 18px;
    fill: none;
    stroke: #ffffff;
    stroke-width: 1.7;
    stroke-linejoin: round;
    stroke-linecap: round;
  }
''';

/// HTML for the custom AR entry point — a single `<button slot="ar-button">`
/// with a hand-drawn cube-outline SVG glyph. Model-agnostic; unrelated to
/// regions.
///
/// The tap is posted to Dart (`ArLaunch`) and stopped right here, before
/// it can bubble up to `<model-viewer>`'s own AR handler — Dart opens AR
/// instead (see [_ViewerScreenState._launchAr]). Only when that channel is
/// missing does the tap fall through to model-viewer's original
/// behaviour, so the button can never end up doing nothing.
const _arButtonHtml = '''
  <button slot="ar-button" class="ar-button" aria-label="View in AR"
      onclick="if (window.ArLaunch) { event.stopImmediatePropagation(); event.preventDefault(); ArLaunch.postMessage('open'); }">
    <svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">
      <path d="M12 2 L21 7 L21 17 L12 22 L3 17 L3 7 Z" />
      <path d="M12 2 L12 12 L3 7" />
      <path d="M12 12 L21 7" />
      <path d="M12 12 L12 22" />
    </svg>
  </button>
''';

/// JS injected via `relatedJs`. Three independent things live here, none
/// of which know about each other:
///
///  1. `flyCameraTo` / `window.__flyCameraTo` / `window.__resetCamera` —
///     the actual camera-motion mechanic. Called directly from Flutter via
///     `runJavaScript` when a region button is tapped or the sheet is
///     closed. There's no more in-WebView click *detection* to trigger
///     this — the trigger is a native Flutter button now, not a DOM
///     element on the model — so this is simpler than the old click-bridge
///     version: no delegated listener, no channel post back to Flutter.
///     `window.__resetCamera` additionally arms a short `resetLockUntil`
///     window (see its doc comment) that the camera-change listener in
///     (3) below uses to re-affirm the glide against any residual drag
///     that sneaks in right after — see that listener's doc comment for
///     why that's needed on top of Flutter's own touch-blocking.
///  2. The `alphaMode`/`alphaCutoff` fix — makes overlapping transparent
///     foliage render as crisp alpha-clip instead of blurry alpha-blend.
///     Completely independent of regions; benefits any model with
///     cutout-style leaf textures. Glass materials (name containing
///     "glass" or "clear", e.g. the clear pot's `mat_pot_clear`) are
///     skipped: they must stay alpha-blended to look see-through.
///  3. Zoom-state reporting — the one thing here that DOES need a channel
///     post back to Flutter, because it's the one thing Dart genuinely
///     can't know any other way: whether the user has manually pinched
///     or two-finger panned away from the default framing, so the footer
///     hint/region buttons
///     can fade out and a "Reset view" button can fade in. Listens for
///     `<model-viewer>`'s own `camera-change` event, filtered to
///     `event.detail.source === 'user-interaction'` so a region tap's own
///     programmatic `flyCameraTo` (source `'none'`) never counts as a
///     "manual zoom" — only a real pinch/drag does. Compares the live
///     radius against whatever radius the camera actually resolved to on
///     load (`DEFAULT_ORBIT` above can be the literal string `'auto'`, so
///     this reads the real resolved number back off the element instead
///     of trying to parse that string). Posts to Flutter only on a
///     true/false *change*, via the `ZoomState` channel registered in
///     `ModelViewer.javascriptChannels` — not on every tick of a drag —
///     so `setState` isn't rebuilding the tree on every animation frame.
///
/// [closestPartRadius] is the closest any part view is framed, in metres
/// (see [_orbitRadiusInMetres]), so the hand-zoom limit set on load never
/// keeps a part from opening as close as it was framed. Null when no part
/// gives a plain distance.
String _cameraControlJs(
  _CameraFraming defaultFraming,
  String fieldOfView,
  double? closestPartRadius,
) => '''
  var DEFAULT_ORBIT = "${defaultFraming.orbit}";
  var DEFAULT_TARGET = "${defaultFraming.target}";
  // See [_defaultFieldOfView]'s doc comment — pinch-zoom moves this
  // alongside camera-orbit's radius, so every place below that resets
  // orbit/target back to default has to reset this back to $fieldOfView
  // too, or the model keeps rendering through whatever "lens" the last
  // pinch left it at even once orbit/target are exactly back on target.
  var DEFAULT_FOV = "$fieldOfView";

  // model-viewer's own default interpolation-decay (50ms) is tuned for
  // live drag-to-rotate: quick and 1:1 under a finger. That's too quick
  // for a big programmatic "fly" (region focus, or flying back home on
  // reset), which is what made those particular moves feel fast and a
  // little jerky rather than a smooth glide. FLY_DECAY is swapped in for
  // the duration of a fly and left there — see flyCameraTo's doc comment
  // for why nothing here reverts it on a timer — then switched back to
  // DRAG_DECAY the moment a real drag/pinch actually starts again (see
  // the camera-change listener below), so ordinary manual dragging never
  // inherits that same slow-motion feel.
  var FLY_DECAY = 180;
  var DRAG_DECAY = 50;

  function flyCameraTo(orbit, target) {
    var mv = document.getElementById('$_modelViewerId');
    if (!mv) return;
    mv.interpolationDecay = FLY_DECAY;
    // A normal region switch should update both goals directly. Clearing
    // the attributes first creates an unnecessary intermediate camera goal,
    // which is visible as a hitch when switching between regions mid-flight.
    // Keep the clear-and-reapply fallback only for a same-goal re-affirmation
    // (for example after a free drag), where model-viewer may otherwise treat
    // the assignment as a no-op. See https://github.com/google/model-viewer/issues/592.
    if (mv.cameraOrbit === orbit && mv.cameraTarget === target) {
      mv.removeAttribute('camera-orbit');
      mv.removeAttribute('camera-target');
    }
    mv.cameraOrbit = orbit;
    mv.cameraTarget = target;
    // Every flyCameraTo caller (region taps as much as resets) wants
    // this model's one fixed field-of-view, never whatever a pinch-zoom
    // left it at — see [_defaultFieldOfView]'s doc comment for why this
    // needs resetting here at all. Unconditional rather than a
    // parameter like orbit/target are, since there's no per-region FOV
    // concept in this file.
    mv.fieldOfView = DEFAULT_FOV;
    // Deliberately nothing here that reverts interpolationDecay back to
    // DRAG_DECAY after some fixed delay. Two earlier attempts both did,
    // on two different timers, and both were visible as a glitch right
    // near the end of the glide instead of a clean finish:
    //   - Forcing `jumpCameraToGoal()` at that mark snapped the last
    //     ~1.8% of remaining distance (the decay curve converges by
    //     *percentage* of what's left, so it's never exactly zero) onto
    //     the screen in a single frame — a hard position jump right as
    //     the camera had been continuously decelerating, which read as
    //     a "flick"/skip at the end.
    //   - Just switching interpolationDecay to DRAG_DECAY at that same
    //     mark (no jump) doesn't move the camera, but it does suddenly
    //     make it converge ~5x faster for whatever fraction was still
    //     left — a sudden re-acceleration right when the glide should be
    //     smoothly slowing down, which is its own visible stutter, just
    //     a softer one than an outright jump.
    // Both bugs came from the same root cause: reverting decay on a
    // fixed clock, independent of whether the glide had actually
    // finished. The fix is to not revert it on a timer at all — leave
    // interpolationDecay at FLY_DECAY and let this exact decay curve
    // keep running, completely uninterrupted, all the way to the
    // (asymptotic, but visually complete within a couple hundred ms)
    // end. It only ever gets switched back to DRAG_DECAY in the
    // camera-change listener below, in response to a real subsequent
    // drag/pinch actually starting — see that listener's doc comment.
  }

  window.__flyCameraTo = function (orbit, target) { flyCameraTo(orbit, target); };

  // How long a reset "holds the line" against any further
  // user-interaction-sourced camera-change events after it fires — see
  // the camera-change listener below. Matches FLY_DECAY * 4, the time
  // flyCameraTo's own animation needs to settle, so the lock always
  // outlives the glide it's protecting.
  var RESET_LOCK_MS = FLY_DECAY * 4;
  var resetLockUntil = 0;

  window.__resetCamera = function () {
    resetLockUntil = Date.now() + RESET_LOCK_MS;
    // Flutter marks the view as back at its default the moment Reset is
    // tapped, without waiting to hear from here. Agreeing with it now means
    // the very next zoom or pan always reports back, so "Reset view" can
    // reappear — rather than depending on that gesture happening to start
    // at the default distance.
    lastReportedDefaultZoom = true;
    flyCameraTo(DEFAULT_ORBIT, DEFAULT_TARGET);
    spinAfterReset();
  };

  // Manual drag/pinch bypasses flyCameraTo entirely — model-viewer's own
  // built-in interaction handling moves the camera directly, with no way
  // for Dart to know it happened. A still-active drag/pinch touch could
  // in principle overwrite a just-applied reset before its animation
  // finished; disabling camera-controls entirely while the sheet is open
  // removes that conflicting input at the source, rather than trying to
  // out-race it — called from Flutter right alongside every
  // flyCameraTo/reset. Worth keeping regardless, but this was never what
  // was actually behind "Reset view doesn't really reset" — that was
  // field-of-view never getting restored after a pinch-zoom, which this
  // couldn't have touched either way. See [_defaultFieldOfView].
  window.__setControlsEnabled = function (enabled) {
    var mv = document.getElementById('$_modelViewerId');
    if (!mv) return;
    mv.cameraControls = enabled;
  };

  // Runs once per model load (not evaluated up front): `<model-viewer>`
  // doesn't populate `.model.materials` until its GLB is fully parsed —
  // before that, `.model` is null. `.setAlphaMode()`/`.setAlphaCutoff()`
  // (not direct property assignment) are what actually reach the
  // underlying three.js material; assigning `.alphaMode = ...` directly is
  // a silent no-op on model-viewer's Scene-Graph API.
  // ── Lighting and shading ──────────────────────────────────────────────
  //
  // Set as JS PROPERTIES rather than through ModelViewer's Dart
  // parameters, because model_viewer_plus writes them into the HTML with
  // a stray brace — the generated tag reads
  //   shadow-intensity="1.0}" shadow-softness="0.8}"
  // which the browser discards, so no shadow renders at all. That is a
  // typo in the package's own template, not in the call site; assigning
  // the properties directly sidesteps it.
  //
  // Why this matters more here than it would for most models: the .glb
  // files carry no textures and no lights — every material is a flat base
  // colour plus a roughness value. With nothing but a neutral environment
  // the result is the washed-out plastic look. A contact shadow and a more
  // directional environment are what give the plant back its form.
  //
  // Shadow strength and sharpness, tuned side by side against renders of
  // the plants:
  //  * Intensity 2.0, not 1.0. model-viewer quietly halves this value
  //    before using it, so 1.0 only ever gave half strength. Set here as a
  //    property it is not capped at 1 (model_viewer_plus's own parameter
  //    would reject anything above 1).
  //  * Softness 0.45, not 0.75. Softness also decides how high up the
  //    plant still casts a shadow: at 0.75 nothing above about 60% of the
  //    plant's height did, which for a plant is most of its leaves. 0.45
  //    reaches most of the way up and keeps the leaf shapes readable.
  // See also letLeavesCastShadows below — the bigger of the two fixes.
  var lightingViewer = document.getElementById('$_modelViewerId');
  if (lightingViewer) {
    lightingViewer.shadowIntensity = 2.0;
    lightingViewer.shadowSoftness = 0.45;
    // 'legacy' is model-viewer's older studio environment: more
    // directional than the 'neutral' default, which suits untextured
    // flat-colour materials. Swap to 'neutral' to compare.
    lightingViewer.environmentImage = 'legacy';
    // Supported from model-viewer 3.x; harmless on older builds.
    lightingViewer.toneMapping = 'neutral';
    lightingViewer.addEventListener('load', function () {
      letLeavesCastShadows(lightingViewer, 0);
    });
  }

  // model-viewer draws its shadow by looking UP at the model from the floor
  // and recording what it sees. That pass only draws surfaces facing it,
  // and a leaf seen from below shows its back — so every leaf whose top
  // faces the sky was skipped, and only the pot cast a shadow. That, not
  // the strength setting, is why the plants' shadows were so faint.
  //
  // This turns on both sides for that one pass. It reaches into
  // model-viewer's internals (there is no setting for it), so every step
  // is checked: if a future model-viewer is built differently, this does
  // nothing and the viewer simply keeps its old, fainter shadow.
  function letLeavesCastShadows(viewer, attempt) {
    try {
      var scene = null;
      Object.getOwnPropertySymbols(viewer).forEach(function (key) {
        var value = viewer[key];
        if (!scene && value && value.isScene &&
            typeof value.queueShadowRender === 'function') {
          scene = value;
        }
      });
      var shadow = scene && scene.shadow;
      if (!shadow || !shadow.depthMaterial) {
        // Created a moment after the model; look again on the next frames.
        if (scene && attempt < 30) {
          requestAnimationFrame(function () {
            letLeavesCastShadows(viewer, attempt + 1);
          });
        }
        return;
      }
      shadow.depthMaterial.side = 2; // both sides (THREE.DoubleSide)
      shadow.depthMaterial.needsUpdate = true;
      scene.queueShadowRender();
      if (typeof scene.queueRender === 'function') scene.queueRender();
    } catch (e) {
      // Leave the shadow as it was.
    }
  }

  // Glass is the one exception. The clear pot (material "mat_pot_clear") is
  // see-through by design: its walls are well under 50% opaque, its rim and
  // thick base a little over. Clipping it at 0.5 deletes the walls (the pot
  // looks invisible) and turns the rim and base into solid plastic. So any
  // material named like glass keeps the alpha blending it ships with.
  function keepsAlphaBlend(material) {
    var name = (material && material.name) || '';
    return /glass|clear/i.test(name);
  }

  var alphaClipViewer = document.getElementById('$_modelViewerId');
  if (alphaClipViewer) {
    alphaClipViewer.addEventListener('load', function () {
      var materials = alphaClipViewer.model && alphaClipViewer.model.materials;
      if (!materials) return;
      materials.forEach(function (material) {
        if (keepsAlphaBlend(material)) return;
        material.setAlphaMode('MASK');
        material.setAlphaCutoff(0.5);
      });
    });
  }

  // ── Keeping the view on the plant ─────────────────────────────────────
  //
  // Zooming in while moving with two fingers could carry the point the
  // camera looks at — the point it zooms toward and turns around — right
  // off the plant: below the pot, or out to one side. model-viewer only
  // keeps that point inside a sphere around the model, and for a tall,
  // narrow plant most of that sphere is empty air. At the closest zoom (5 cm
  // from that point, with the narrowest lens) the screen then showed
  // nothing at all: turning just circled an empty spot, pinching in could
  // go no closer, and a two-finger move shifted it by millimetres — so the
  // viewer looked frozen until "Reset view".
  //
  // Two limits fix it:
  //  1. The look-at point stays inside the plant's own bounding box — the
  //     tight box around the model, not model-viewer's loose sphere.
  //  2. Zooming stops at a quarter of the plant's size away, where a single
  //     flower fills the screen, instead of 5 cm, where the screen showed a
  //     patch a centimetre wide — but never further out than the closest
  //     part view, so every part still opens exactly as it was framed.
  //
  // The zoom limit is set once, on load, and never changed afterwards:
  // model-viewer snaps the camera straight to wherever it is heading
  // whenever this limit changes. Switching it on a part tap or a reset
  // turned their smooth glide into a jump.

  // How close, as a fraction of the plant's largest side.
  var ZOOM_LIMIT_RATIO = 0.25;
  // The closest any part view is framed, in metres, worked out by Flutter
  // from the part framings (null when none gives a plain distance).
  var CLOSEST_PART_RADIUS = $closestPartRadius;
  var plantBoxMin = null;
  var plantBoxMax = null;

  function clampTo(value, low, high) {
    return Math.min(Math.max(value, low), high);
  }

  var keepViewer = document.getElementById('$_modelViewerId');
  if (keepViewer) {
    keepViewer.addEventListener('load', function () {
      var centre = keepViewer.getBoundingBoxCenter();
      var size = keepViewer.getDimensions();
      plantBoxMin = {
        x: centre.x - size.x / 2,
        y: centre.y - size.y / 2,
        z: centre.z - size.z / 2,
      };
      plantBoxMax = {
        x: centre.x + size.x / 2,
        y: centre.y + size.y / 2,
        z: centre.z + size.z / 2,
      };
      // The opening view's own look-at point always counts as on the
      // plant, even if a framing put it just outside the box — otherwise
      // the first touch would tug the whole view sideways.
      var home = keepViewer.getCameraTarget();
      plantBoxMin = {
        x: Math.min(plantBoxMin.x, home.x),
        y: Math.min(plantBoxMin.y, home.y),
        z: Math.min(plantBoxMin.z, home.z),
      };
      plantBoxMax = {
        x: Math.max(plantBoxMax.x, home.x),
        y: Math.max(plantBoxMax.y, home.y),
        z: Math.max(plantBoxMax.z, home.z),
      };

      var largest = Math.max(size.x, size.y, size.z);
      // Never more than half the opening distance, so the limit can't push
      // the camera back from a default view that is already close.
      var limit = Math.min(largest * ZOOM_LIMIT_RATIO,
          keepViewer.getCameraOrbit().radius * 0.5);
      if (CLOSEST_PART_RADIUS !== null) {
        limit = Math.min(limit, CLOSEST_PART_RADIUS);
      }
      // Rounded down, so it can only ever land a hair closer than a part
      // view, never further out. Below the starting 5 cm there is nothing
      // to change. Done here, at load, while the camera is still sitting
      // on its opening view — the snap described above is then invisible.
      limit = Math.floor(limit * 1000) / 1000;
      if (isFinite(limit) && limit > 0.05) {
        keepViewer.minCameraOrbit = 'auto auto ' + limit + 'm';
      }
    });

    keepViewer.addEventListener('camera-change', function (event) {
      if (!plantBoxMin) return;
      // Only the user's own moves are held in. Part views and resets go
      // exactly where they are told.
      if (!event.detail || event.detail.source !== 'user-interaction') return;
      var target = keepViewer.getCameraTarget();
      var x = clampTo(target.x, plantBoxMin.x, plantBoxMax.x);
      var y = clampTo(target.y, plantBoxMin.y, plantBoxMax.y);
      var z = clampTo(target.z, plantBoxMin.z, plantBoxMax.z);
      if (x === target.x && y === target.y && z === target.z) return;
      // Cleared first, the way model-viewer itself re-applies a target:
      // pans move the look-at point without updating this property, so the
      // same string could otherwise be ignored as "unchanged".
      keepViewer.cameraTarget = '';
      keepViewer.cameraTarget =
          x.toFixed(4) + 'm ' + y.toFixed(4) + 'm ' + z.toFixed(4) + 'm';
    });
  }

  // ── Zoom-state reporting (see doc comment above) ──────────────────────
  // ── Load reporting ─────────────────────────────────────────────────────
  //
  // Drives the loading screen on the Flutter side. Until 'load' fires the
  // viewer is an empty canvas, so without this the user landed on a blank
  // screen and watched the model pop in a moment later. Progress is sent
  // in 5% steps rather than on every event — model-viewer fires them far
  // faster than a progress bar needs, and each one crosses into Dart.
  var loadViewer = document.getElementById('$_modelViewerId');
  if (loadViewer) {
    var lastProgressSent = -1;
    loadViewer.addEventListener('progress', function (event) {
      var p = event.detail && event.detail.totalProgress;
      if (typeof p !== 'number') return;
      var stepped = Math.round(p * 20) / 20;
      if (stepped === lastProgressSent) return;
      lastProgressSent = stepped;
      if (window.ModelLoad) window.ModelLoad.postMessage('progress:' + stepped);
    });
    loadViewer.addEventListener('load', function () {
      if (window.ModelLoad) window.ModelLoad.postMessage('loaded');
    });
    loadViewer.addEventListener('error', function (event) {
      // Only a model that could not be loaded is a failure. model-viewer
      // fires this same event when Android takes the 3D graphics context
      // away — after AR, or a while in the background — and it recovers
      // from that on its own. Passing that on would show "This 3D model
      // couldn't be loaded" over a model that had loaded perfectly well.
      var type = event && event.detail && event.detail.type;
      if (type === 'webglcontextlost') return;
      if (window.ModelLoad) window.ModelLoad.postMessage('error');
    });
  }

  var zoomStateViewer = document.getElementById('$_modelViewerId');
  var defaultRadius = null; // resolved on 'load' — see doc comment
  // The point the camera looks at, also read back on 'load'. A two-finger
  // pan moves this without changing the distance, so the distance alone
  // never noticed a pan and "Reset view" never appeared for one.
  var defaultTarget = null;
  var lastReportedDefaultZoom = true;
  var ZOOM_EPSILON_RATIO = 0.02; // 2% of the default radius still "counts"
                                 // as the default view, so float noise from
                                 // model-viewer's own damping never flips
                                 // this on its own.
  var PAN_EPSILON_RATIO = 0.01;  // A pan shorter than 1% of the default
                                 // distance (about 1% of the screen) is
                                 // likewise still the default view.

  function reportZoomState(isDefault) {
    if (isDefault === lastReportedDefaultZoom) return;
    lastReportedDefaultZoom = isDefault;
    if (window.ZoomState && window.ZoomState.postMessage) {
      window.ZoomState.postMessage(isDefault ? 'default' : 'zoomed');
    }
  }

  if (zoomStateViewer) {
    zoomStateViewer.addEventListener('load', function () {
      defaultRadius = zoomStateViewer.getCameraOrbit().radius;
      defaultTarget = zoomStateViewer.getCameraTarget();
    });
    zoomStateViewer.addEventListener('camera-change', function (event) {
      if (defaultRadius == null) return;
      // Only a real pinch/drag should ever flip the footer chrome — a
      // region tap's own flyCameraTo (source 'none') must not.
      if (!event.detail || event.detail.source !== 'user-interaction') return;

      // A real drag/pinch is actually happening right now — this is the
      // only reliable moment to know that, so it's also where
      // interpolationDecay switches back from FLY_DECAY to the fast,
      // ~1:1 DRAG_DECAY (see flyCameraTo's doc comment for why this
      // used to happen on a timer instead, and why that was the actual
      // cause of a stutter/flick near the end of every glide). Setting
      // it here means manual dragging is never left waiting on a clock:
      // if the previous fly is still gliding when a new touch lands,
      // this line simply hands control back to the finger the instant
      // that happens, rather than the finger fighting a leftover slow
      // decay for however long was left on a timer. If this event turns
      // out to be a leftover touch racing a reset (see resetLockUntil
      // just below), flyCameraTo puts interpolationDecay back to
      // FLY_DECAY a moment later in this same tick — correct, since
      // that drag is being overridden, not honored.
      zoomStateViewer.interpolationDecay = DRAG_DECAY;

      if (Date.now() < resetLockUntil) {
        // A reset is still "in force" and this is a real user-interaction
        // event, meaning some touch is still live despite the reset —
        // most likely a finger that was already mid-drag on the model
        // when "Reset view" got tapped (with another finger, or a beat
        // later). Flutter disables controls and absorbs new touches the
        // moment a reset fires, but that can only stop a gesture that
        // HASN'T started yet; a drag already in progress on the WebView
        // keeps being delivered straight to it regardless of anything
        // Flutter does afterward — this is what that leftover drag would
        // quietly overwrite. (It turned out not to be what was actually
        // behind "zooms out, but doesn't really reset" in practice — see
        // [_defaultFieldOfView] — but it's still a real gap worth
        // holding shut.) Re-issuing the same flyCameraTo call here —
        // rather than snapping instantly — is deliberate: the target hasn't
        // changed, so this just re-affirms the same glide already under
        // way instead of visibly popping partway through it. The
        // "clear the attribute first" trick in flyCameraTo (see its doc
        // comment) is what guarantees this re-affirmation always takes,
        // even though the target value is identical to what was already
        // set moments ago.
        flyCameraTo(DEFAULT_ORBIT, DEFAULT_TARGET);
        return;
      }

      // Zoomed in or out, or panned away: either one is a view the user
      // may want to get back from, so either one shows "Reset view".
      // Rotating alone still doesn't — every angle is a fine way to look
      // at the whole plant.
      var radius = zoomStateViewer.getCameraOrbit().radius;
      var zoomed =
          Math.abs(radius - defaultRadius) > defaultRadius * ZOOM_EPSILON_RATIO;
      var moved = false;
      if (defaultTarget) {
        var target = zoomStateViewer.getCameraTarget();
        var dx = target.x - defaultTarget.x;
        var dy = target.y - defaultTarget.y;
        var dz = target.z - defaultTarget.z;
        moved = Math.sqrt(dx * dx + dy * dy + dz * dz) >
            defaultRadius * PAN_EPSILON_RATIO;
      }
      reportZoomState(!zoomed && !moved);
    });
  }

  // ── Turntable spin ────────────────────────────────────────────────────
  //
  // Like the 3D models on the portfolio: the plant turns slowly on the spot
  // from the moment it appears, zoomed in or not. Every .glb is centred on
  // its pot, so it turns around the pot's centre, like a plant on a
  // turntable, instead of swinging around.
  //
  // This is model-viewer's own auto-rotate, which turns the MODEL, not the
  // camera, so the camera code above is untouched by it. Dragging still
  // works as before: model-viewer pauses the spin while a finger is on the
  // plant and picks it up again SPIN_DELAY_MS after it lifts. Zooming in or
  // panning doesn't stop it, the same as on the portfolio.
  //
  // How long model-viewer waits before turning (autoRotateDelay) depends on
  // why it is starting:
  //  * 0 when the model first appears and after a reset, so it is already
  //    turning as the loading screen fades out — no pause on a still plant.
  //  * SPIN_DELAY_MS after the user's own drag or pinch, so a plant they just
  //    turned to look at doesn't move off again straight away.
  //
  // The one time it stands still is while a part is open. Part views were
  // framed in the admin app with the plant facing its front, so the plant
  // turns back to the front in the same glide as the camera
  // (straightenTurntable), or the camera would fly to a leaf that had turned
  // away. Closing the part (or "Reset view") lets it turn again at once.
  //
  // Set as JS properties, like the lighting above, rather than through
  // ModelViewer's Dart parameters (autoRotate stays false there).
  var SPIN_DELAY_MS = 1500;
  var SPIN_SPEED = '20deg'; // per second — one full turn every 18 s
  var spinViewer = document.getElementById('$_modelViewerId');
  var spinPartOpen = false;
  var spinLoaded = false;
  var spinTween = 0;

  function updateSpin() {
    if (!spinViewer) return;
    spinViewer.autoRotate = spinLoaded && !spinPartOpen;
  }

  // Turns the plant back to the front (turntable angle 0) over the same
  // time the camera's fly takes (FLY_DECAY * 4), the short way round.
  function straightenTurntable() {
    if (!spinViewer || typeof spinViewer.resetTurntableRotation !== 'function') return;
    var start = Number(spinViewer.turntableRotation);
    if (!isFinite(start)) {
      // Older model-viewer without a readable angle: straight to the front.
      spinViewer.resetTurntableRotation(0);
      return;
    }
    var full = Math.PI * 2;
    start = ((start % full) + full) % full;
    if (start > Math.PI) start -= full;
    if (Math.abs(start) < 0.0005) return;
    var duration = FLY_DECAY * 4;
    var startedAt = performance.now();
    var tween = ++spinTween;
    function step(now) {
      if (tween !== spinTween) return;
      var k = Math.min(1, (now - startedAt) / duration);
      var eased = 1 - Math.pow(1 - k, 3);
      spinViewer.resetTurntableRotation(start * (1 - eased));
      if (k < 1) requestAnimationFrame(step);
    }
    requestAnimationFrame(step);
  }

  // Called from Flutter when a part is tapped (see _onRegionTapped).
  window.__holdSpin = function () {
    spinPartOpen = true;
    updateSpin();
    straightenTurntable();
  };

  // Called from window.__resetCamera: closing a part and "Reset view" both
  // end there. Turns again straight away, no wait.
  function spinAfterReset() {
    spinPartOpen = false;
    if (spinViewer) spinViewer.autoRotateDelay = 0;
    updateSpin();
  }

  if (spinViewer) {
    spinViewer.autoRotateDelay = 0;
    spinViewer.rotationPerSecond = SPIN_SPEED;
    spinViewer.addEventListener('load', function () {
      spinLoaded = true;
      // A new model always starts facing the front, and turning at once.
      if (typeof spinViewer.resetTurntableRotation === 'function') {
        spinViewer.resetTurntableRotation(0);
      }
      spinViewer.autoRotateDelay = 0;
      updateSpin();
    });
    // The user's own drag or pinch: from now on, wait a moment after they
    // let go before turning again.
    spinViewer.addEventListener('camera-change', function (event) {
      if (event.detail && event.detail.source === 'user-interaction') {
        spinViewer.autoRotateDelay = SPIN_DELAY_MS;
      }
    });
  }
''';

// ─────────────────────────── Local model server ──────────────────────────

/// Serves one downloaded `.glb` over loopback HTTP so `<model-viewer>` can
/// load it.
///
/// This exists because `model_viewer_plus` accepts exactly two kinds of
/// `src`: a bundled Flutter asset, or an `http(s)` URL. A path on the
/// filesystem is neither — it goes down the asset branch and throws
/// "Unable to load asset", which is precisely what an on-device model
/// downloaded from Supabase is. `file://` fails the same way.
///
/// Pointing the viewer at the public Supabase URL instead would have been
/// a two-line change, but it would mean no 3D model without a connection —
/// and offline use is the whole reason this app keeps a local mirror at
/// all. A loopback server keeps the bytes local while still handing the
/// viewer the URL it insists on.
///
/// One server for the whole app, serving whichever file was most recently
/// requested. Never torn down: a viewer screen can be opened and closed
/// many times a session, and rebinding each time would be churn for no
/// benefit.
///
/// It also serves the AR page (`/ar`) that Chrome opens — see
/// [_ViewerScreenState._launchAr]. Chrome reaches it at the same loopback
/// address, so AR loads the downloaded model too and works offline.
class _LocalModelServer {
  static HttpServer? _server;
  static String? _filePath;
  static Uint8List? _modelViewerJs;

  /// Fixed rather than random because Chrome remembers its AR camera
  /// permission per address, port included: a new port every launch would
  /// mean a new permission prompt every launch. Falls back to any free
  /// port if something else already holds this one.
  static const _preferredPort = 47811;

  static Future<HttpServer> _ensureServer() async {
    final existing = _server;
    if (existing != null) return existing;
    HttpServer server;
    try {
      server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, _preferredPort);
    } catch (_) {
      // Port 0 asks the OS for any free port — no risk of colliding with
      // model_viewer_plus's own proxy server, which is doing the same.
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    }
    _server = server;
    server.listen(_handle);
    return server;
  }

  static String _tagFor(String filePath) =>
      Uri.encodeComponent(filePath.split(RegExp(r'[/\\]')).last);

  /// Starts the server if needed, points it at [filePath], and returns the
  /// URL to hand `ModelViewer`.
  static Future<String> serve(String filePath) async {
    _filePath = filePath;
    final server = await _ensureServer();
    // Cache-buster: the WebView will happily reuse a previously fetched
    // response for the same URL, which would show the old species' model
    // after switching plants.
    return 'http://127.0.0.1:${server.port}/${_tagFor(filePath)}';
  }

  /// Points the server at [filePath] and returns the address of the AR
  /// page for it, for Chrome to open.
  static Future<String> arPage(String filePath, String name) async {
    _filePath = filePath;
    final server = await _ensureServer();
    return Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: server.port,
      path: '/ar',
      queryParameters: {'name': name, 'v': _tagFor(filePath)},
    ).toString();
  }

  static Future<void> _handle(HttpRequest request) async {
    final route = request.uri.path;
    final response = request.response;
    try {
      if (route == '/ar') {
        response.headers
          ..contentType = ContentType.html
          ..add('Cache-Control', 'no-store');
        response.write(_arPageHtml);
        await response.close();
        return;
      }
      if (route == '/model-viewer.min.js') {
        // The copy model_viewer_plus already bundles, so the AR page needs
        // no connection either.
        final js = _modelViewerJs ??= (await rootBundle.load(
                'packages/model_viewer_plus/assets/model-viewer.min.js'))
            .buffer
            .asUint8List();
        response.headers
          ..contentType =
              ContentType('application', 'javascript', charset: 'utf-8')
          ..add('Cache-Control', 'no-store');
        response.contentLength = js.length;
        response.add(js);
        await response.close();
        return;
      }
      if (route == '/favicon.ico') {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      // Anything else is the model itself.
      final path = _filePath;
      if (path == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final file = File(path);
      if (!await file.exists()) {
        debugPrint('[model-server] MISSING $path');
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      response.headers
        ..contentType = ContentType('model', 'gltf-binary')
        // The page requesting this is served from model_viewer_plus's own
        // local server, so it is a different origin as far as the WebView
        // is concerned.
        ..add('Access-Control-Allow-Origin', '*')
        ..add('Cache-Control', 'no-store');
      response.contentLength = await file.length();

      await response.addStream(file.openRead());
      await response.close();
    } catch (e) {
      debugPrint('[model-server] failed serving $route: $e');
      try {
        response.statusCode = HttpStatus.internalServerError;
        await response.close();
      } catch (_) {}
    }
  }
}

/// The page Chrome opens for AR — see [_ViewerScreenState._launchAr].
///
/// Uses WebXR, Chrome's own AR built on ARCore, which never goes through
/// the Google app. Chrome counts 127.0.0.1 as a secure address, which
/// WebXR requires, so plain HTTP over loopback is enough. Everything it
/// loads comes from [_LocalModelServer]; the species name arrives as a
/// query parameter and is only ever set as text.
const _arPageHtml = r'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Flora AR</title>
<style>
  :root { --green: #15803D; --ink: #111827; --muted: #6B7280; --bg: #FAFDFB; }
  * { box-sizing: border-box; }
  html, body { margin: 0; height: 100%; background: var(--bg); color: var(--ink);
    font-family: system-ui, -apple-system, "Segoe UI", Roboto, sans-serif; }
  model-viewer { width: 100%; height: 100%; display: block; background: var(--bg); }

  /* ── Preview page ─────────────────────────────────────────────────── */
  .top { position: fixed; top: 0; left: 0; right: 0; padding: 20px 20px 0;
    padding-top: max(20px, env(safe-area-inset-top)); pointer-events: none; }
  .eyebrow { font-size: 12px; font-weight: 600; letter-spacing: .08em;
    text-transform: uppercase; color: var(--green); margin: 0 0 4px; }
  .name { font-size: 22px; font-weight: 700; margin: 0; }
  .ar-btn { position: absolute; left: 50%; transform: translateX(-50%);
    bottom: max(84px, calc(env(safe-area-inset-bottom) + 84px));
    display: inline-flex; align-items: center; justify-content: center; gap: 10px;
    width: calc(100% - 40px); max-width: 360px; height: 56px; border: 0; border-radius: 999px;
    background: var(--green); color: #fff; font: inherit; font-size: 16px; font-weight: 600;
    box-shadow: 0 4px 20px rgba(21,128,61,.28); cursor: pointer; }
  .ar-btn:active { background: #166534; }
  .ar-btn svg { width: 20px; height: 20px; fill: none; stroke: #fff; stroke-width: 1.8;
    stroke-linejoin: round; stroke-linecap: round; }
  .hint { position: fixed; left: 0; right: 0; bottom: 0; margin: 0; padding: 0 28px 28px;
    padding-bottom: max(28px, env(safe-area-inset-bottom));
    text-align: center; font-size: 13px; line-height: 1.5; color: var(--muted); }
  .status { position: fixed; left: 50%; top: 50%; transform: translate(-50%, -50%);
    width: min(80%, 320px); text-align: center; font-size: 14px; color: var(--muted); }
  .bar { height: 6px; border-radius: 999px; background: #E5E7EB; overflow: hidden; margin-top: 10px; }
  .bar > div { height: 100%; width: 0; background: linear-gradient(90deg, #15803D, #0891B2); }
  .hidden { display: none !important; }

  /* ── Shown over the camera during AR ──────────────────────────────────
     Children of <model-viewer> stay visible during Chrome's AR session
     (model-viewer hands them to WebXR's DOM overlay). Hidden outside AR
     by default and switched on by model-viewer's own ar-status and
     ar-tracking attributes. pointer-events: none so they never get in
     the way of moving, turning or resizing the plant. */
  .ar-ui { display: none; position: absolute; pointer-events: none; color: #fff; }
  .ar-chip { top: max(20px, env(safe-area-inset-top)); left: 16px;
    padding: 8px 14px; border-radius: 999px; background: rgba(0,0,0,.45);
    font-size: 14px; font-weight: 600; -webkit-backdrop-filter: blur(8px); backdrop-filter: blur(8px); }
  /* The floor guide is a slim banner at the bottom, where the tips go —
     not a card in the middle. Chrome shows the plant floating in front of
     the camera as soon as AR starts, before it has recognised the floor
     (and on a dark or shiny floor it may never), so a card in the middle
     sat right on top of the plant. */
  .ar-find { left: 16px; right: 16px; bottom: max(28px, calc(env(safe-area-inset-bottom) + 16px));
    flex-direction: row; align-items: center; gap: 12px; padding: 12px 16px; border-radius: 16px;
    background: rgba(0,0,0,.45); text-align: left; font-size: 14px; line-height: 1.4;
    -webkit-backdrop-filter: blur(8px); backdrop-filter: blur(8px); }
  .ar-find svg { flex: none; width: 28px; height: 28px; fill: none; stroke: #fff; stroke-width: 1.6;
    stroke-linecap: round; stroke-linejoin: round; animation: sweep 2.2s ease-in-out infinite; }
  @keyframes sweep { 0%, 100% { transform: translateX(-6px) rotate(-8deg); }
                     50% { transform: translateX(6px) rotate(8deg); } }
  .ar-tips { left: 16px; right: 16px; bottom: max(28px, calc(env(safe-area-inset-bottom) + 16px));
    padding: 14px 16px; border-radius: 16px; background: rgba(0,0,0,.45); text-align: center;
    font-size: 13px; line-height: 1.6; transition: opacity .6s ease;
    -webkit-backdrop-filter: blur(8px); backdrop-filter: blur(8px); }
  .ar-tips strong { font-size: 14px; }
  .ar-tips.faded { opacity: 0; }

  model-viewer[ar-status="session-started"] .ar-chip,
  model-viewer[ar-status="object-placed"] .ar-chip { display: block; }
  /* Until the floor is found — but not once the person is touching the
     plant (class "touched", see the script): by then they have found it,
     and the guide only gets in the way. Back whenever tracking is lost. */
  model-viewer[ar-status="session-started"]:not(.touched) .ar-find,
  model-viewer[ar-status="object-placed"][ar-tracking="not-tracking"] .ar-find { display: flex; }
  model-viewer[ar-status="object-placed"] .ar-tips { display: block; }
  model-viewer[ar-status="object-placed"][ar-tracking="not-tracking"] .ar-tips { display: none; }
</style>
</head>
<body>
  <!-- camera-orbit 150%: farther back than model-viewer's default 105%,
       so the whole plant sits comfortably between the title and the
       button instead of filling the screen. -->
  <model-viewer id="mv" ar ar-modes="webxr" ar-scale="auto" camera-controls
      camera-orbit="0deg 75deg 150%" max-camera-orbit="Infinity 157.5deg 300%"
      touch-action="pan-y" shadow-intensity="1" shadow-softness="0.75"
      environment-image="legacy" exposure="1" interaction-prompt="none"
      alt="A 3D model of a medicinal plant">
    <button slot="ar-button" class="ar-btn" id="arBtn">
      <svg viewBox="0 0 24 24" aria-hidden="true">
        <path d="M12 2 L21 7 L21 17 L12 22 L3 17 L3 7 Z"/><path d="M12 2 L12 12 L3 7"/>
        <path d="M12 12 L21 7"/><path d="M12 12 L12 22"/>
      </svg>
      View in your space
    </button>

    <div class="ar-ui ar-chip" id="arName"></div>

    <div class="ar-ui ar-find">
      <svg viewBox="0 0 24 24" aria-hidden="true">
        <rect x="7" y="2.5" width="10" height="19" rx="2.2"/><path d="M11 18.5h2"/>
      </svg>
      Point your camera at the floor and move your phone slowly
    </div>

    <div class="ar-ui ar-tips" id="arTips">
      <strong>Placed!</strong><br>
      Drag to move &middot; Pinch to resize &middot; Twist with two fingers to rotate<br>
      To save it, take a screenshot or use your phone's screen recorder.
    </div>
  </model-viewer>

  <div class="top">
    <p class="eyebrow">Flora AR</p>
    <p class="name" id="name"></p>
  </div>

  <div class="status" id="status">
    Loading 3D model…
    <div class="bar"><div id="barFill"></div></div>
  </div>

  <p class="hint" id="hint">Tap the button, then point your camera at the floor and move your phone slowly.</p>

<script type="module" src="/model-viewer.min.js"></script>
<script>
  var params = new URLSearchParams(location.search);
  var plantName = params.get('name') || '';
  document.getElementById('name').textContent = plantName;
  document.getElementById('arName').textContent = plantName;

  var mv = document.getElementById('mv');
  var statusEl = document.getElementById('status');
  var barFill = document.getElementById('barFill');
  var hint = document.getElementById('hint');
  var tips = document.getElementById('arTips');
  var tipsTimer = null;

  mv.addEventListener('progress', function (e) {
    var p = e.detail && e.detail.totalProgress;
    if (typeof p === 'number') barFill.style.width = Math.round(p * 100) + '%';
  });

  mv.addEventListener('load', function () {
    statusEl.classList.add('hidden');
    // Same fix as the in-app viewer: overlapping leaves draw correctly.
    // Glass materials (the clear pot) are skipped, as there: clipping them
    // would delete the see-through walls and make the rim and base solid.
    var materials = mv.model && mv.model.materials;
    if (materials) materials.forEach(function (m) {
      if (/glass|clear/i.test(m.name || '')) return;
      m.setAlphaMode('MASK'); m.setAlphaCutoff(0.5);
    });
    if (!mv.canActivateAR) {
      hint.textContent = "AR isn't available here. Open this page in Google Chrome, and make sure Google Play Services for AR is installed.";
    }
  });

  mv.addEventListener('error', function () {
    statusEl.classList.remove('hidden');
    statusEl.textContent = "Couldn't load the 3D model. Go back to Flora and try again.";
  });

  // A touch during AR means the person is already moving or turning the
  // plant, so the floor guide steps aside (see the .touched rule above),
  // even if the floor itself hasn't been recognised yet. Listened for on
  // the way down (capture), so nothing in model-viewer can stop it.
  function inAr() {
    var s = mv.getAttribute('ar-status');
    return s === 'session-started' || s === 'object-placed';
  }
  function onArTouch() { if (inAr()) mv.classList.add('touched'); }
  window.addEventListener('pointerdown', onArTouch, true);
  window.addEventListener('touchstart', onArTouch, { capture: true, passive: true });

  mv.addEventListener('ar-status', function (e) {
    var status = e.detail.status;
    // Every new AR session starts with the guide showing again.
    if (status === 'session-started' || status === 'not-presenting') {
      mv.classList.remove('touched');
    }
    if (status === 'object-placed') {
      // The tips are only needed for a moment; they fade out so the plant
      // has the screen to itself.
      tips.classList.remove('faded');
      clearTimeout(tipsTimer);
      tipsTimer = setTimeout(function () { tips.classList.add('faded'); }, 6000);
    } else if (status === 'failed') {
      hint.textContent = "AR couldn't start on this phone. Make sure Google Play Services for AR is installed and up to date.";
    }
  });

  // Set last, once the listeners above are in place.
  mv.src = '/model.glb?v=' + encodeURIComponent(params.get('v') || String(Date.now()));
</script>
</body>
</html>
''';

// ────────────────────────────── State ────────────────────────────────────

class _ViewerScreenState extends State<ViewerScreen> {
  /// Index into `_regions` of whichever region button is currently
  /// selected, or null. Drives the bottom sheet and the instruction-text
  /// visibility. Deliberately **not** used to derive `ModelViewer`'s
  /// `cameraOrbit`/`cameraTarget` props — see the class doc comment for
  /// why the camera is driven from inside the WebView instead of from
  /// this state.
  int? _activeRegion;

  /// Whether the camera is currently at (or within a small tolerance of)
  /// this model's default framing. Starts true because the model opens on
  /// its default framing. Flips to false only in response to a genuine
  /// pinch/drag — see the `ZoomState` channel wired up in `build()` and
  /// the zoom-state-reporting doc comment on `_cameraControlJs` — never
  /// as a side effect of a region tap's own programmatic camera fly.
  /// Drives the footer hint text and region-button-row fade-out, and the
  /// "Reset view" button's fade-in, alongside [_activeRegion].
  bool _isDefaultZoom = true;

  /// True for the ~0.7s a reset's fly-back animation is in flight (see
  /// `_resetCamera`). Folded into `AbsorbPointer.absorbing` in `build()`
  /// alongside `_activeRegion != null`, so a reset triggered from the
  /// free-zoomed state (no sheet open) gets the same "nothing can touch
  /// the model mid-fly" protection a sheet-triggered reset already got
  /// for free from controls having been off since the sheet opened.
  bool _isResettingCamera = false;

  /// Captured via `onWebViewCreated` once the underlying WebView exists.
  WebViewController? _webViewController;

  /// What actually gets handed to `ModelViewer`'s `src`. Null while the
  /// loopback server is still starting; see [_resolveSrc].
  String? _resolvedSrc;

  // What the page has reported about loading the model itself — distinct
  // from _resolvedSrc, which only says the file can be served. See the
  // "Load reporting" block in the viewer's JavaScript.
  bool _modelLoaded = false;
  bool _modelFailed = false;
  double _loadProgress = 0;

  /// If the page never reports back, the loading screen lifts anyway.
  /// Trapping someone behind an overlay over a model that did in fact
  /// load would be worse than the blank moment this screen replaced.
  Timer? _loadFallback;

  void _startLoadFallback() {
    _loadFallback?.cancel();
    _loadFallback = Timer(const Duration(seconds: 30), () {
      if (mounted && !_modelLoaded) setState(() => _modelLoaded = true);
    });
  }

  /// True once the page has actually reported the model loaded — unlike
  /// [_modelLoaded], which the fallback timer can also set.
  bool _loadReported = false;

  void _onModelLoadMessage(String message) {
    if (!mounted) return;
    if (message == 'loaded') {
      _loadFallback?.cancel();
      _loadReported = true;
      setState(() {
        _loadProgress = 1;
        _modelLoaded = true;
        // A failure reported earlier was not the last word after all.
        _modelFailed = false;
      });
    } else if (message == 'error') {
      // Once the model is on screen, nothing can un-load it. A late error
      // is never a reason to cover a working viewer with the failure
      // screen (the page already filters out the usual cause — see the
      // 'error' listener in _cameraControlJs).
      if (_loadReported) return;
      _loadFallback?.cancel();
      setState(() => _modelFailed = true);
    } else if (message.startsWith('progress:')) {
      final value = double.tryParse(message.substring('progress:'.length));
      // Only ever forwards, so a late or repeated event cannot make the
      // bar jump backwards.
      if (value != null && value > _loadProgress) {
        setState(() => _loadProgress = value);
      }
    }
  }

  // ─────────────────────────────── AR ────────────────────────────────

  /// Guards against a second tap while the first is still fetching the
  /// model's online address.
  bool _arLaunching = false;

  /// Opens this model in augmented reality, trying three routes in turn:
  ///
  ///  1. Flora's own AR camera (native `ArActivity.kt`) — ARCore directly,
  ///     inside the app, offline. Needs ARCore and the camera permission.
  ///  2. Chrome's AR, described below — for when 1 can't open (an app
  ///     built without it) or the user asks for it from the AR screen.
  ///  3. Google's Scene Viewer — for a phone without Chrome either.
  ///
  /// All three run on Google Play Services for AR (ARCore). A phone Google
  /// doesn't support for AR can't use any of them, so that phone is told
  /// so plainly instead of being sent on to Chrome — see [_openInAppAr].
  ///
  /// Chrome's AR (WebXR): Chrome opens a small page
  /// served by [_LocalModelServer] that shows the downloaded model and a
  /// "View in your space" button. It runs on ARCore directly and never
  /// touches the Google app — which matters, because Google's AR viewer
  /// (Scene Viewer) lives in the Google app, and a Google app update broke
  /// it outright: a crash on open, even for Google's own 3D animals, and
  /// even when started through ARCore, which hands off to the same code.
  /// The page and model are both local, so this needs no connection.
  ///
  /// Scene Viewer remains the fallback for a phone without Chrome. It
  /// needs the model at an HTTPS address, so that route fetches a
  /// short-lived signed Supabase URL and needs a connection.
  Future<void> _launchAr() async {
    if (_arLaunching) return;
    final localPath = widget.modelPath;
    if (localPath == null) return;
    _arLaunching = true;
    _showArMessage('Opening AR…', duration: const Duration(seconds: 3));
    try {
      if (await _openInAppAr(localPath)) return;
      if (await _openInChrome(localPath)) {
        if (mounted) ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
        return;
      }
      final url = await _onlineModelUrl(localPath);
      if (!mounted) return;
      if (url == null) {
        _showArMessage(
          'AR needs an internet connection to load this model. '
          'Check your connection and try again.',
        );
        return;
      }
      final opened = await _openSceneViewer(url);
      if (!mounted) return;
      if (opened) {
        ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
      } else {
        _showArMessage(
          "Couldn't open AR on this phone. Make sure Google Play Services "
          'for AR is installed and up to date.',
        );
      }
    } finally {
      _arLaunching = false;
    }
  }

  /// Opens Flora's own AR camera — the native `ArActivity` (Android side,
  /// `android/app/src/main/kotlin/.../ArActivity.kt`), over the `flora/ar`
  /// channel. True when the tap has been dealt with here — AR opened, the
  /// camera permission refused, or the phone can't do AR at all — and
  /// false when the caller should try Chrome (the model isn't a downloaded
  /// file, or this build has no AR screen).
  Future<bool> _openInAppAr(String localPath) async {
    if (localPath.startsWith('assets/') || localPath.contains('://')) {
      return false;
    }
    if (!await File(localPath).exists()) return false;

    final availability = await _arAvailability();
    debugPrint('[ar] ARCore availability: $availability');
    if (!mounted) return true;
    switch (availability) {
      case 'unsupported':
        // Chrome's AR and Google's both need ARCore too, so there is
        // nowhere better to send this phone.
        _showArMessage(
          "AR isn't available on this phone — Google doesn't support AR on "
          'this model, so no app can show it. You can still view '
          '${widget.name} in 3D here.',
          duration: const Duration(seconds: 6),
        );
        return true;
      case null:
        // An Android side built before the availability check: the old
        // test, and Chrome when it fails.
        if (!await _arCoreInstalled()) {
          debugPrint('[ar] ARCore not installed — skipping in-app AR');
          return false;
        }
      default:
        // "installed" opens AR. "needs_install" opens it too: the AR
        // screen shows Google's own install for Google Play Services for
        // AR (a one-time download), then starts once it's in. "unknown"
        // (usually no connection to ask Google) is left to that same
        // screen, which says what's missing if AR can't start.
        break;
    }

    // Asked here so a refusal gets Flora's own message. A phone that came
    // straight from the Library may never have opened the scanner, and so
    // never been asked.
    final camera = await Permission.camera.request();
    if (!mounted) return true;
    if (!camera.isGranted) {
      _showArMessage(
        'Flora needs the camera for AR. Allow it in Settings → Apps → '
        'Flora → Permissions.',
      );
      return true;
    }

    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    debugPrint('[ar] opening native AR for $localPath');
    try {
      // Completes when the AR screen closes. "chrome" means the user asked
      // for Chrome's AR instead (no floor found).
      final outcome = await _arChannel.invokeMethod<String>('open', {
        'modelPath': localPath,
        'name': widget.name,
      });
      debugPrint('[ar] native AR closed: $outcome');
      if (outcome == 'chrome' && mounted) await _openInChrome(localPath);
      return true;
    } catch (e) {
      // e.g. an app built before ArActivity existed. Chrome takes over.
      debugPrint('[ar] native AR failed: $e');
      return false;
    }
  }

  static const _arChannel = MethodChannel('flora/ar');

  /// Whether this phone can do AR, from ARCore itself (MainActivity's
  /// "availability"): "installed", "needs_install", "unsupported" or
  /// "unknown". Null when the Android side has no such check.
  Future<String?> _arAvailability() async {
    try {
      return await _arChannel.invokeMethod<String>('availability');
    } catch (e) {
      debugPrint('[ar] availability check failed: $e');
      return null;
    }
  }

  /// Whether Google Play Services for AR (ARCore) is on this phone. Asked
  /// through its Scene Viewer entry point, which only ARCore answers;
  /// needs the `com.google.ar.core` <queries> entry in AndroidManifest.xml.
  Future<bool> _arCoreInstalled() async {
    try {
      final probe = AndroidIntent(
        action: 'android.intent.action.VIEW',
        data: 'https://arvr.google.com/scene-viewer/1.0',
        package: 'com.google.ar.core',
      );
      return await probe.canResolveActivity() == true;
    } catch (_) {
      return false;
    }
  }

  /// Opens the AR page in Chrome. False when that isn't possible — Chrome
  /// missing, or the model isn't a downloaded file.
  Future<bool> _openInChrome(String localPath) async {
    if (localPath.startsWith('assets/') || localPath.contains('://')) {
      return false;
    }
    if (!await File(localPath).exists()) return false;
    try {
      final page = await _LocalModelServer.arPage(localPath, widget.name);
      final intent = AndroidIntent(
        action: 'android.intent.action.VIEW',
        data: page,
        package: 'com.android.chrome',
        arguments: const <String, dynamic>{
          // Chrome reuses one tab per application id, so opening AR again
          // replaces the last AR page instead of piling up tabs.
          'com.android.browser.application_id': 'flora.ar',
        },
      );
      // Needs <package android:name="com.android.chrome" /> under
      // <queries> in AndroidManifest.xml — see _openSceneViewer.
      if (await intent.canResolveActivity() != true) {
        debugPrint('[ar] Chrome not available');
        return false;
      }
      await intent.launch();
      debugPrint('[ar] opened Chrome AR page $page');
      return true;
    } catch (e) {
      debugPrint('[ar] opening Chrome failed: $e');
      return false;
    }
  }

  /// An HTTPS address for this species' `.glb` that another app can load,
  /// or null when none can be produced (usually: no connection).
  Future<String?> _onlineModelUrl(String localPath) async {
    if (localPath.startsWith('https://')) return localPath;

    // Downloaded models live at <documents>/<bucket>/<file name>, so the
    // local path already says which bucket the file came from.
    final segments = localPath.split(RegExp(r'[/\\]'));
    final fileName = segments.last;
    final localBucket =
        segments.length > 1 ? segments[segments.length - 2] : null;

    final client = Supabase.instance.client;

    // The object's full name in storage. Usually just the file name, but
    // looked up rather than assumed, in case it sits inside a folder.
    var remotePath = fileName;
    try {
      final rows = await client
          .from('plants')
          .select('model_path')
          .eq('scientific_name', widget.scientificName)
          .limit(1)
          .timeout(const Duration(seconds: 8));
      final value =
          rows.isNotEmpty ? rows.first['model_path'] as String? : null;
      if (value != null && value.isNotEmpty) remotePath = value;
    } catch (e) {
      debugPrint('[ar] model_path lookup failed, using $fileName: $e');
    }

    final buckets = <String>{
      ?localBucket,
      'plant_assets',
      'ml_models',
    };

    // A signed URL works whether or not the bucket is public, as long as
    // the app can read the file — which it can, since it downloaded it.
    for (final bucket in buckets) {
      try {
        final url = await client.storage
            .from(bucket)
            .createSignedUrl(remotePath, 60 * 60)
            .timeout(const Duration(seconds: 8));
        debugPrint('[ar] using signed URL for $bucket/$remotePath');
        return url;
      } catch (e) {
        debugPrint('[ar] no signed URL for $bucket/$remotePath: $e');
      }
    }

    // Last resort: a public bucket with no read policy for signing.
    for (final bucket in buckets) {
      final url = client.storage.from(bucket).getPublicUrl(remotePath);
      if (await _isReachable(url)) {
        debugPrint('[ar] using public URL for $bucket/$remotePath');
        return url;
      }
    }
    return null;
  }

  /// Hands [fileUrl] to Scene Viewer — through ARCore first, then the
  /// Google app. True once one of them has been launched.
  Future<bool> _openSceneViewer(String fileUrl) async {
    Future<bool> launchVia(String package, String mode) async {
      final intent = AndroidIntent(
        action: 'android.intent.action.VIEW',
        data: Uri.https('arvr.google.com', '/scene-viewer/1.0', {
          'file': fileUrl,
          'mode': mode,
        }).toString(),
        package: package,
      );
      try {
        // Needs the <queries> entries in AndroidManifest.xml: without
        // them Android 11+ hides other apps, this always says no, and
        // launch() would quietly drop the package and open whatever app
        // claims the link instead.
        if (await intent.canResolveActivity() != true) {
          debugPrint('[ar] $package not available');
          return false;
        }
        await intent.launch();
        debugPrint('[ar] opened Scene Viewer via $package ($mode)');
        return true;
      } catch (e) {
        debugPrint('[ar] launching via $package failed: $e');
        return false;
      }
    }

    return await launchVia('com.google.ar.core', 'ar_only') ||
        await launchVia(
            'com.google.android.googlequicksearchbox', 'ar_preferred');
  }

  static Future<bool> _isReachable(String url) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final request = await http.headUrl(Uri.parse(url));
      final response =
          await request.close().timeout(const Duration(seconds: 8));
      await response.drain<void>();
      return response.statusCode == HttpStatus.ok;
    } catch (_) {
      return false;
    } finally {
      http.close(force: true);
    }
  }

  void _showArMessage(String text,
      {Duration duration = const Duration(seconds: 4)}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(text),
        duration: duration,
        behavior: SnackBarBehavior.floating,
      ));
  }

  @override
  void initState() {
    super.initState();
    _resolveSrc();
    _startLoadFallback();
  }

  @override
  void dispose() {
    _loadFallback?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ViewerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.modelPath != widget.modelPath) {
      _loadReported = false;
      setState(() {
        _resolvedSrc = null;
        _modelLoaded = false;
        _modelFailed = false;
        _loadProgress = 0;
      });
      _resolveSrc();
      _startLoadFallback();
    }
  }

  /// Works out what `src` this model needs.
  ///
  /// A bundled asset path is handed straight through — that is the one
  /// form `model_viewer_plus` reads directly. Anything else is a file on
  /// disk, which it cannot open at all, so it gets served over loopback
  /// instead (see [_LocalModelServer]).
  Future<void> _resolveSrc() async {
    final path = widget.modelPath;
    if (path == null) return;

    if (path.startsWith('assets/') ||
        path.startsWith('http://') ||
        path.startsWith('https://')) {
      if (mounted) setState(() => _resolvedSrc = path);
      return;
    }

    try {
      final url = await _LocalModelServer.serve(path);
      debugPrint('[viewer] serving $path at $url');
      if (mounted) setState(() => _resolvedSrc = url);
    } catch (e) {
      debugPrint('[viewer] could not serve $path: $e');
      // Leave _resolvedSrc null — build() shows the loading state rather
      // than handing ModelViewer a path that would throw.
      if (mounted) setState(() {});
    }
  }

  /// The hardcoded framing/icon list for this model, with `label`/
  /// `description` overridden by whatever real text was passed in
  /// Per-part camera framing comes from the part row itself, so a
  /// reordered part carries its angle with it rather than inheriting
  /// whatever now sits in that position.
  List<ModelRegion> get _regions {
    final path = widget.modelPath;
    final fallbacks = path == null
        ? const <ModelRegion>[]
        : (_modelRegions[_modelKey(path)] ?? const []);

    // Database first. A species framed by an admin arrives complete and
    // needs no entry in [_modelRegions] and no app rebuild — which is the
    // whole point of moving this data out of the source.
    if (widget.parts.isNotEmpty) {
      return [
        for (var i = 0; i < widget.parts.length; i++)
          _regionFor(widget.parts[i],
              i < fallbacks.length ? fallbacks[i] : null),
      ];
    }

    // Nothing documented yet: fall back to whatever was compiled in for
    // this model, exactly as before.
    return fallbacks;
  }

  ModelRegion _regionFor(PlantPart part, ModelRegion? fallback) {
    return ModelRegion(
      // Icons stay in the app: they are visual identity, not something an
      // admin should have to choose. Guessed from the label, with a
      // neutral default for anything unrecognised.
      icon: fallback?.icon ?? _iconForLabel(part.label),
      label: part.label,
      title: part.label,
      description: part.description,
      // A part with no captured framing borrows the compiled-in angle for
      // that position if there is one, and otherwise just opens on the
      // default view — better than flying somewhere arbitrary.
      framing: part.isFramed
          ? _CameraFraming(part.cameraOrbit!, part.cameraTarget!)
          : fallback?.framing ?? _defaultFraming,
    );
  }

  /// This model's opening view. A framing captured by an admin wins; the
  /// compiled-in map is the fallback.
  _CameraFraming get _defaultFraming {
    if (widget.framing.hasDefault) {
      return _CameraFraming(
        widget.framing.defaultOrbit!,
        widget.framing.defaultTarget!,
      );
    }
    final path = widget.modelPath;
    return path == null ? _fallbackDefaultFraming : _defaultFramingFor(path);
  }

  /// Furthest the user may zoom out. Same precedence as [_defaultFraming].
  String get _maxRadius {
    final captured = widget.framing.maxRadius;
    if (captured != null && captured.isNotEmpty) return captured;
    final path = widget.modelPath;
    return path == null ? _fallbackMaxRadius : _maxRadiusFor(path);
  }

  void _back() {
    widget.onBack?.call();
    if (widget.onBack == null) {
      // pop rather than maybePop: the header's back button always leaves,
      // even with a part's sheet open. Only the phone's own Back closes the
      // sheet first — see the PopScope in build().
      final navigator = Navigator.of(context);
      if (navigator.canPop()) navigator.pop();
    }
  }

  /// Called when a region button is tapped. Flies the camera (via JS —
  /// see class doc comment) and opens or switches the matching bottom-sheet
  /// card. Tapping another region while the card is open replaces the active
  /// region and retargets the camera without closing the sheet first.
  ///
  /// Also disables manual drag/pinch for the duration (see
  /// `window.__setControlsEnabled`'s doc comment) — without this, zooming
  /// in further by hand while the sheet is open could leave the camera
  /// somewhere `window.__resetCamera()` couldn't cleanly recover from.
  void _onRegionTapped(int index) {
    final region = _regions[index];
    _webViewController?.runJavaScript(
      "window.__holdSpin && window.__holdSpin();"
      "window.__flyCameraTo && window.__flyCameraTo("
      "'${region.framing.orbit}', '${region.framing.target}');"
      "window.__setControlsEnabled && window.__setControlsEnabled(false);",
    );
    setState(() => _activeRegion = index);
  }

  /// Snaps the camera back to this model's default framing, re-enables
  /// manual drag/pinch, and closes the sheet. Runs entirely inside the
  /// WebView via `window.__resetCamera()` — see the class doc comment for
  /// why this doesn't touch `ModelViewer`'s props directly.
  ///
  /// Also doubles as the "Reset view" footer button's handler for the
  /// no-sheet-just-zoomed-in case — `_activeRegion` is already null then,
  /// so that assignment is a no-op, but resetting `_isDefaultZoom` here
  /// too is what makes the footer fade back in instantly instead of
  /// waiting on the `ZoomState` channel's round trip back from the
  /// WebView (which will separately confirm the same thing a moment
  /// later, once `flyCameraTo`'s own camera-change event fires).
  ///
  /// Controls are kept OFF for the duration of the fly-back
  /// (`_isResettingCamera`, mirrored into `AbsorbPointer` in `build()`),
  /// not just re-enabled afterward. Closing a sheet already had this
  /// protection for free — controls had been off since the sheet opened,
  /// so there was nothing left to fight the glide. Resetting from the
  /// free-zoomed state (footer "Reset view" button, no sheet) never had
  /// that: controls stayed on right up to and through the tap, so a
  /// still-settling touch — e.g. the trailing finger of a two-finger
  /// pinch lifting a beat late, or a single-finger rotate that hadn't
  /// fully lifted — could keep feeding model-viewer its own
  /// `user-interaction` camera-change events right as `flyCameraTo` was
  /// animating back to default, fighting the glide and leaving the
  /// camera short of it. Flutter can only block a gesture that hasn't
  /// started yet — one already in progress on the WebView keeps being
  /// delivered straight to it regardless of anything Flutter does
  /// afterward — so the JS side's own `resetLockUntil` (see its doc
  /// comment) is what actually re-affirms the glide against those; this
  /// Flutter-side window is belt and suspenders, cutting off as many of
  /// them as possible at the source instead of relying on JS to catch
  /// every one after the fact.
  /// Bumped by every reset, so the delayed hand-back below only ever acts
  /// for the newest one.
  int _resetGeneration = 0;

  void _resetCamera() {
    final generation = ++_resetGeneration;
    _webViewController?.runJavaScript(
          'window.__resetCamera && window.__resetCamera();'
      'window.__setControlsEnabled && window.__setControlsEnabled(false);',
    );
    setState(() {
      _activeRegion = null;
      _isDefaultZoom = true;
      _isResettingCamera = true;
    });
    // Matches FLY_DECAY * 4 in `_cameraControlJs` — the time the glide
    // needs to fully settle, and a generous upper bound on how long a
    // touch that was already live when the reset fired might take to
    // actually lift. The two protections (JS-side re-affirmed glide,
    // Flutter-side touch-absorb) cover the same window rather than one
    // lapsing before the other. This is a literal number, not computed
    // from a shared constant (Dart here vs. the JS string above can't
    // easily share one) — if FLY_DECAY changes again, update this too:
    // 180 * 4 = 720.
    Future.delayed(const Duration(milliseconds: 720), () {
      // A newer reset has its own timer, and hands back for itself.
      if (!mounted || generation != _resetGeneration) return;
      // A part opened during the glide keeps the camera controls off for
      // as long as its sheet is open. Turning them back on here, as this
      // used to, re-enabled them underneath the open sheet.
      if (_activeRegion == null) {
        _webViewController?.runJavaScript(
          'window.__setControlsEnabled && window.__setControlsEnabled(true);',
        );
      }
      setState(() => _isResettingCamera = false);
    });
  }

  /// `onMessageReceived` for the `ZoomState` JS channel (see
  /// `_cameraControlJs`'s zoom-state-reporting doc comment). Only ever
  /// posted on a genuine true/false change on the JS side, but this still
  /// guards with an equality check before calling `setState` in case a
  /// message arrives after `_resetCamera` already applied the same value
  /// optimistically.
  void _onZoomStateMessage(String message) {
    final isDefault = message == 'default';
    if (isDefault == _isDefaultZoom) return;
    setState(() => _isDefaultZoom = isDefault);
  }

  @override
  Widget build(BuildContext context) {
    // No model yet for this species — show a clear "coming soon" state
    // instead of trying to load an asset that doesn't exist, or silently
    // falling back to a different plant's model, which would be
    // confusing at best.
    if (widget.modelPath == null) {
      return Scaffold(
        backgroundColor: const Color(0xFFF3F6F4),
        body: SafeArea(
          child: Column(
            children: [
              // 16 from the top and 20 from the side, the same as the
              // viewer's header and the species page, so the back button
              // doesn't jump when this screen opens.
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                child: Row(
                  children: [
                    _GlassIconButton(
                      icon: Icons.arrow_back_ios_new_rounded,
                      onTap: _back,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 40),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.view_in_ar_outlined,
                          size: 48,
                          color: Color(0xFF9CA3AF),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          '3D model coming soon',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 16,
                            color: Color(0xFF1F2937),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${widget.name} hasn\'t been modeled in 3D yet.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 13,
                            color: Color(0xFF6B7280),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final modelPath = widget.modelPath!;

    // The loopback server binds in a few milliseconds, but ModelViewer
    // must not be built with a src it cannot load, so hold off one frame.
    final resolvedSrc = _resolvedSrc;
    // Same loading screen as while the model downloads into the viewer,
    // so resolving the file and loading it read as one step rather than a
    // spinner that swaps for something else halfway through.
    if (resolvedSrc == null) {
      return Scaffold(
        backgroundColor: const Color(0xFFF3F6F4),
        body: _ModelLoadingOverlay(
          progress: 0,
          failed: false,
        ),
      );
    }

    final defaultFraming = _defaultFraming;
    final regions = _regions;
    // How close the nearest part view is framed — the hand-zoom limit is
    // never set further out than this (see "Keeping the view on the plant"
    // in _cameraControlJs).
    double? closestPartRadius;
    for (final region in regions) {
      final radius = _orbitRadiusInMetres(region.framing.orbit);
      if (radius != null &&
          (closestPartRadius == null || radius < closestPartRadius)) {
        closestPartRadius = radius;
      }
    }
    // A part list that changed underneath an open sheet (a sync landing
    // while it was open) can leave the selection pointing past the end.
    // Treated as closed rather than crashing on regions[_activeRegion!].
    if (_activeRegion != null && _activeRegion! >= regions.length) {
      _activeRegion = null;
    }

    // Footer-chrome visibility. The hint text hides whenever a region
    // sheet is open OR the user has manually zoomed or panned away from
    // default — either one is reason enough to declutter. The region-button row
    // has one extra `_activeRegion != null` clause the hint text doesn't:
    // it must stay visible and tappable while a sheet is open even if
    // `_isDefaultZoom` happens to be false, so the user can switch
    // regions without closing the sheet first — see `_onRegionTapped`
    // and the "Bottom overlay" comment below. In practice a sheet being
    // open and `_isDefaultZoom` being false can't actually coincide (manual
    // pinch is blocked outright while a sheet is open — see the
    // `AbsorbPointer` around `ModelViewer` above), but the extra clause
    // costs nothing and removes any dependence on that invariant holding.
    // The reset button is the mirror image of the row: shown only when
    // the user has zoomed away from default with no sheet open.
    final showHintText = _activeRegion == null && _isDefaultZoom;
    final showRegionRow = _activeRegion != null || _isDefaultZoom;
    final showResetButton = _activeRegion == null && !_isDefaultZoom;

    // Read once per build and reuse for every floating overlay below —
    // the gradient and ModelViewer run full-bleed under the status bar
    // and home indicator (no SafeArea), so each overlay that needs to
    // dodge those insets does so itself, individually.
    final safePadding = MediaQuery.of(context).padding;

    // How far the footer (and, in lockstep, the region sheet — see
    // [_kFooterLiftFraction]) sits above the true bottom edge, on top of
    // safePadding.bottom. Screen-height-relative rather than a flat
    // constant so the lift reads the same across device sizes.
    final footerLift =
        MediaQuery.of(context).size.height * _kFooterLiftFraction;

    // See [_kResetButtonLiftFraction]'s doc comment for why this is
    // deliberately smaller than `footerLift`.
    final resetButtonLift =
        MediaQuery.of(context).size.height * _kResetButtonLiftFraction;

    // Fixed, and the same for every part. Was sized to the longest
    // description among the model's parts, so a long enough description
    // pushed the sheet's top edge up into the button labels. It is now
    // derived from where the buttons sit — their labels end at
    // footerLift + the row's bottom padding — minus a small gap, and text
    // longer than that scrolls inside the card.
    final regionSheetHeight =
        footerLift + _kRegionRowBottomPadding - _kSheetGapBelowButtons;

    final page = Scaffold(
      backgroundColor: const Color(0xFFF3F6F4),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // ── Background gradient — spans the full display ─────────────
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(0, -0.2),
                radius: 1.0,
                colors: [Color(0xFFF3F6F4), Color(0xFFE2E9E5)],
              ),
            ),
          ),

          // ── 3D stage — full display, edge-to-edge ─────────────────────
          // Wrapped in AbsorbPointer so that once a region sheet is open,
          // touch on the stage does *nothing* at all — no pinch-zoom, no
          // drag-to-rotate. `window.__setControlsEnabled(false)` (see
          // `_cameraControlJs`) already tells model-viewer itself to
          // ignore camera input while a sheet is open, but that flag is
          // delivered async via `runJavaScript`, fired from the very same
          // `_onRegionTapped`/`_resetCamera` calls that also `setState` and
          // rebuild this widget with its own `cameraControls: true` prop
          // unchanged — so a touch could still land on the WebView in the
          // gap around that flag actually taking effect. Absorbing the
          // gesture here, before it ever reaches the platform view, closes
          // that gap outright instead of racing it. The JS toggle is left
          // in place too — belt and suspenders, and still what makes
          // `window.__resetCamera()` reliable (see its doc comment).
          //
          // `_isResettingCamera` extends the exact same protection to a
          // reset triggered from the footer "Reset view" button (no
          // sheet open) — see `_resetCamera`'s doc comment for why that
          // path needed it and the sheet-close path didn't.
          AbsorbPointer(
            absorbing: _activeRegion != null || _isResettingCamera,
            child: ModelViewer(
              key: ValueKey(modelPath),
              id: _modelViewerId,
              backgroundColor: Colors.transparent,
              src: resolvedSrc,
              alt: 'A 3D model of ${widget.name}',
              ar: true,
              arModes: const ['scene-viewer', 'webxr', 'quick-look'],
              // Off here on purpose: the slow turntable spin is switched on
              // from _cameraControlJs once the model has loaded, and held
              // still while a part is open or the view is zoomed — see
              // "Turntable spin" there.
              autoRotate: false,
              // Drag to rotate, pinch to zoom, two-finger drag to move.
              cameraControls: true,
              disableZoom: false,
              // Two-finger panning. The point it pans to is kept inside the
              // plant's own bounding box (see "Keeping the view on the
              // plant" in _cameraControlJs), so the plant can be moved
              // around but never lost, and "Reset view" brings it back.
              disablePan: false,
              // With panning on, model-viewer would also re-centre on
              // whatever spot is tapped, so a single stray tap on a leaf
              // would swing the whole view. Off, so only deliberate
              // gestures move it.
              disableTap: true,
              interactionPrompt: InteractionPrompt.none,
              loading: Loading.eager,
              exposure: 1.0,
              // Placeholders only: model_viewer_plus writes these into the
              // page malformed, so the real shadow values are set from
              // _cameraControlJs (see "Lighting and shading" there).
              shadowIntensity: 1.0,
              shadowSoftness: 0.8,
              fieldOfView: _defaultFieldOfView,
              // Fixed at this model's default framing for the widget's
              // whole lifetime — never re-derived from _activeRegion. All
              // camera motion after first load happens via direct JS
              // property writes inside the WebView instead. See class doc
              // comment.
              cameraOrbit: defaultFraming.orbit,
              cameraTarget: defaultFraming.target,
              // 5 cm. Was 30 cm, which at this field of view shows only ~21 cm of
              // height — enough for the whole plant, far too distant for a
              // single flower or leaf, which is what the part buttons frame.
              // Must equal min-camera-orbit in the admin framing tool, or a
              // part view framed closer than this would be pushed back out
              // on the phone and no longer match what was captured.
              //
              // Only the starting value. Once the model loads, it is raised
              // once to a limit worked out from the plant's size — never
              // past the closest part view — see "Keeping the view on the
              // plant" in _cameraControlJs.
              minCameraOrbit: 'auto auto 0.05m',
              maxCameraOrbit: 'auto auto $_maxRadius',
              interpolationDecay: 50, // matches DRAG_DECAY in _cameraControlJs
              innerModelViewerHtml: _arButtonHtml,
              relatedCss: _arButtonCss(safePadding.top),
              relatedJs: _cameraControlJs(
                defaultFraming,
                _defaultFieldOfView,
                closestPartRadius,
              ),
              // See `_cameraControlJs`'s zoom-state-reporting doc comment
              // for why this is the one piece of camera state that needs
              // a channel back to Dart at all.
              javascriptChannels: {
                JavascriptChannel(
                  'ZoomState',
                  onMessageReceived: (JavaScriptMessage message) {
                    _onZoomStateMessage(message.message);
                  },
                ),
                JavascriptChannel(
                  'ModelLoad',
                  onMessageReceived: (JavaScriptMessage message) {
                    _onModelLoadMessage(message.message);
                  },
                ),
                JavascriptChannel(
                  'ArLaunch',
                  onMessageReceived: (JavaScriptMessage message) {
                    _launchAr();
                  },
                ),
              },
              onWebViewCreated: (controller) {
                _webViewController = controller;
              },
            ),
          ),

          // ── Region sheet ───────────────────────────────────────────────
          // Pinned to the screen's TRUE bottom (bottom: 0), padded only
          // by safePadding.bottom — NOT lifted up by footerLift or any
          // button-row height. The sheet originates at the true bottom
          // edge and grows upward from there on its own, independent of
          // wherever the footer happens to sit.
          //
          // Placed BEFORE the bottom-overlay footer block below in this
          // children list — Stack paints later children on top, so the
          // footer (instruction text + buttons) always paints in front
          // of this sheet, no matter how tall a region's description
          // makes the card. That's what makes the buttons read as
          // staying above the sheet, and the sheet as sliding in below
          // them, rather than the sheet stacking above the buttons (with
          // a gap) the way an earlier version did.
          //
          // AnimatedSlide's fractional Offset(0, 1) travels the child's
          // own height (padding included), so anchoring at bottom: 0
          // with just safePadding.bottom folded into that padding still
          // guarantees "fully hidden" always means "below the true
          // bottom edge," regardless of how tall the card's content is.
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: AnimatedSlide(
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic,
              offset:
                  _activeRegion == null ? const Offset(0, 1) : Offset.zero,
              child: Padding(
                padding: EdgeInsets.only(bottom: safePadding.bottom),
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  opacity: _activeRegion == null ? 0 : 1,
                  child: IgnorePointer(
                    ignoring: _activeRegion == null,
                    child: _RegionSheet(
                      region: _activeRegion == null
                          ? null
                          : regions[_activeRegion!],
                      height: regionSheetHeight,
                      onClose: _resetCamera,
                    ),
                  ),
                ),
              ),
            ),
          ),

          // ── Top header ─────────────────────────────────────────────────
          Positioned(
            left: 0,
            right: 0,
            top: safePadding.top + 16,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  _GlassIconButton(
                    icon: Icons.arrow_back_ios_new_rounded,
                    onTap: _back,
                  ),
                  // Expanded (not another flex-competing Spacer) so the
                  // pill gets ALL remaining width, not a mere equal share
                  // against neighboring flex widgets — see _NamePill's
                  // doc comment for why that equal-share math is what
                  // caused the overflow warning in the first place.
                  Expanded(
                    child: Center(
                      child: _NamePill(
                        name: widget.name,
                        scientificName: widget.scientificName,
                      ),
                    ),
                  ),
                  // Always-present invisible spacer — NOT a real button.
                  // Balances the back button so the pill still centers
                  // correctly, while deliberately leaving this exact
                  // corner empty for the WebView's real AR button to
                  // occupy without anything Flutter-rendered competing
                  // for taps on top of it.
                  const SizedBox(width: 40, height: 40),
                ],
              ),
            ),
          ),

          // ── Bottom overlay — instruction text + region button row ────
          // Fixed in place — deliberately NOT repositioned when a region
          // becomes active, and deliberately the LAST child in this
          // Stack's children list, so it always paints on top of (in
          // front of) the region sheet above. That's what keeps the
          // buttons visible and tappable no matter how tall the sheet's
          // content is, and is what makes the sheet read as sliding in
          // *below* the buttons rather than stacking above them — see
          // the "Region sheet" comment above.
          //
          // bottom: safePadding.bottom + footerLift — lifted off the
          // true bottom edge per [_kFooterLiftFraction]; see that
          // constant's doc comment.
          Positioned(
            left: 0,
            right: 0,
            bottom: safePadding.bottom + footerLift,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: showHintText ? 1 : 0,
                    duration: const Duration(milliseconds: 200),
                    child: const Padding(
                      padding: EdgeInsets.only(bottom: 14),
                      child: Center(
                        child: Text(
                          'Drag to rotate · Pinch to zoom · Two fingers to move',
                          style: TextStyle(
                            fontSize: 11,
                            color: Color(0xFF9CA3AF),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // Fades the region row in/out on its own now — it no
                // longer swaps with the "Reset view" button in this same
                // slot; that button has its own lower Positioned below so
                // it can sit further down the screen instead of sharing
                // this row's height (see that Positioned's doc comment).
                // AnimatedSwitcher still needs a distinct key per branch
                // to know a swap (not an update) happened, which is what
                // drives the fade — the empty branch is what lets the row
                // fade out to nothing rather than jump.
                if (regions.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(
                        bottom: _kRegionRowBottomPadding),
                    child: IgnorePointer(
                      ignoring: false,
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        child: showRegionRow
                            ? _RegionButtonRow(
                                key: const ValueKey('regions'),
                                regions: regions,
                                activeIndex: _activeRegion,
                                onTap: _onRegionTapped,
                              )
                            : const SizedBox.shrink(key: ValueKey('empty')),
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // ── Reset view button — sits lower than the row it replaces ───
          // Its own Positioned, not another AnimatedSwitcher branch above:
          // the row above sits at `footerLift` because that's where a row
          // of region choices reads best, but "Reset view" is one
          // unambiguous action, so it sits lower — closer to the thumb,
          // though still lifted clear of the true bottom edge (and any
          // device home indicator) via `resetButtonLift`. Plain
          // AnimatedOpacity + IgnorePointer rather than AnimatedSwitcher,
          // since nothing else occupies this slot for it to cross-fade
          // against — it only ever fades against itself.
          Positioned(
            left: 0,
            right: 0,
            bottom: safePadding.bottom + resetButtonLift,
            child: IgnorePointer(
              ignoring: !showResetButton,
              child: AnimatedOpacity(
                opacity: showResetButton ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                child: Center(
                  child: _ResetViewButton(onTap: _resetCamera),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    // The phone's Back closes an open part sheet first, the way Android
    // bottom sheets behave, rather than leaving the viewer with the sheet
    // still up. A second Back then leaves as usual.
    return PopScope(
      canPop: _activeRegion == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _activeRegion != null) _resetCamera();
      },
      child: _withLoadingCover(page),
    );
  }

  Widget _withLoadingCover(Widget page) {
    return Stack(
      fit: StackFit.expand,
      children: [
        page,
        // Above everything, including the part buttons, so nothing can
        // be tapped until there is a model on screen to act on. Fades
        // rather than cuts, so the model is revealed rather than swapped
        // in.
        IgnorePointer(
          ignoring: _modelLoaded && !_modelFailed,
          child: AnimatedOpacity(
            opacity: (_modelLoaded && !_modelFailed) ? 0 : 1,
            duration: const Duration(milliseconds: 380),
            curve: Curves.easeOut,
            child: _ModelLoadingOverlay(
              progress: _loadProgress,
              failed: _modelFailed,
            ),
          ),
        ),
      ],
    );
  }
}

// ───────────────────────────── Region buttons ─────────────────────────────

class _RegionButtonRow extends StatelessWidget {
  final List<ModelRegion> regions;
  final int? activeIndex;
  final ValueChanged<int> onTap;

  const _RegionButtonRow({
    super.key,
    required this.regions,
    required this.activeIndex,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < regions.length; i++) ...[
          if (i > 0) const SizedBox(width: 16),
          _RegionButton(
            region: regions[i],
            active: activeIndex == i,
            onTap: () => onTap(i),
          ),
        ],
      ],
    );
  }
}

class _RegionButton extends StatelessWidget {
  final ModelRegion region;
  final bool active;
  final VoidCallback onTap;

  const _RegionButton({
    required this.region,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active ? const Color(0xFF15803D) : Colors.white,
              border: Border.all(
                color: active
                    ? const Color(0xFF15803D)
                    : const Color(0xFFE5E7EB),
                width: 1.5,
              ),
              boxShadow: [
                BoxShadow(
                  color:
                      Colors.black.withValues(alpha: active ? 0.18 : 0.10),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Icon(
              region.icon,
              size: 16,
              color: active ? Colors.white : const Color(0xFF4B5563),
            ),
          ),
          const SizedBox(height: 5),
          Text(
            region.label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color:
                  active ? const Color(0xFF15803D) : const Color(0xFF6B7280),
            ),
          ),
        ],
      ),
    );
  }
}

/// Pill shown, in its own lower Positioned (see the "Reset view button"
/// comment in `build()`), once the user has manually zoomed or panned
/// away from the default framing (see `showResetButton` in `build()`). Tapping it
/// reuses [_ViewerScreenState._resetCamera] —
/// the same handler the region sheet's close button and the toggle-off
/// tap on an active region button already use — so this is just a third
/// entry point into an existing, already-correct reset path, not a
/// separate one.
///
/// Deliberately a labeled pill rather than another plain icon circle like
/// [_RegionButton]: it needs to read as a distinct action to take, not as
/// one more region to select among the others it's replacing.
class _ResetViewButton extends StatelessWidget {
  final VoidCallback onTap;

  const _ResetViewButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: const Color(0xFFE5E7EB), width: 1.5),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.10),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.center_focus_strong_rounded,
              size: 16,
              color: Color(0xFF15803D),
            ),
            SizedBox(width: 8),
            Text(
              'Reset view',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF1F2937),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────── Bottom sheet ──────────────────────────────

/// The sheet that slides up when a part button is tapped.
///
/// Fixed height, the same for every part, passed in by the screen and
/// calculated from where the region buttons sit so the sheet's top edge
/// always stops just below their labels.
///
/// It used to size itself to the longest description among the model's
/// parts, by laying out an invisible copy of every part's card and taking
/// the tallest. That kept every part the same height, but once the
/// medicinal descriptions made the tallest card tall enough, the sheet
/// reached up into the button labels. A fixed height with a scrolling
/// description cannot do that, however long the text gets.
class _RegionSheet extends StatelessWidget {
  /// Null while hidden — kept around (rather than removed from the tree)
  /// so the slide/fade-out animation has content to animate away with.
  final ModelRegion? region;

  /// Fixed height, calculated by the screen from where the region buttons
  /// sit, so the sheet's top edge always stops just below their labels
  /// whichever part is open.
  final double height;

  final VoidCallback onClose;

  const _RegionSheet({
    required this.region,
    required this.height,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: _RegionSheetCard(region: region, onClose: onClose),
    );
  }
}

/// The visual card — drag handle, title row, description. Fills whatever
/// height [_RegionSheet] gives it; the description scrolls inside when it
/// is longer than that.
class _RegionSheetCard extends StatelessWidget {
  final ModelRegion? region;
  final VoidCallback onClose;

  const _RegionSheetCard({required this.region, required this.onClose});

  @override
  Widget build(BuildContext context) {
    final title = region?.title ?? '';
    final description = region?.description ?? '';

    return Container(
      width: double.infinity,
      // Bottom was 28, which reserved room for the phone's gesture bar —
      // but the sheet is already lifted clear of that by the safe-area
      // padding the screen puts around it, so the space was counted twice
      // and came straight out of the room left for the description.
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(22),
          topRight: Radius.circular(22),
        ),
        boxShadow: [
          BoxShadow(
            color: Color(0x1F000000),
            blurRadius: 24,
            offset: Offset(0, -6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFE5E7EB),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 18,
                    color: Color(0xFF1F2937),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              GestureDetector(
                onTap: onClose,
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: const BoxDecoration(
                    color: Color(0xFFF3F4F6),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: Color(0xFF6B7280),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Scrolls when the description is longer than the fixed sheet
          // allows, rather than the sheet growing to fit it — growing is
          // what used to push the sheet up into the buttons.
          Expanded(
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              child: Text(
                description,
                style: const TextStyle(
                  fontSize: 13,
                  height: 20 / 13,
                  color: Color(0xFF6B7280),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────────── Header widgets ────────────────────────────

/// Translucent white pill badge — e.g. "Pili · Canarium ovatum".
class _NamePill extends StatelessWidget {
  final String name;
  final String scientificName;

  const _NamePill({required this.name, required this.scientificName});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.84),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: Colors.black.withValues(alpha: 0.05)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: Color(0xFF1F2937),
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  scientificName,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: const TextStyle(
                    fontStyle: FontStyle.italic,
                    fontSize: 11,
                    color: Color(0xFF6B7280),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 40x40 glassmorphism circular icon button.
class _GlassIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _GlassIconButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
        child: Material(
          color: const Color(0x52000000), // rgba(0,0,0,0.32)
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              width: 40,
              height: 40,
              // 18: the back arrow's size everywhere in the app (see
              // GlassCircleButton.back). Only used for the back arrow.
              child: Icon(icon, color: Colors.white, size: 18),
            ),
          ),
        ),
      ),
    );
  }
}

/// Covers the viewer until the 3D model is actually on screen.
///
/// Shows real progress — the percentage model-viewer reports while it
/// downloads and parses the file — rather than a timed animation, so it
/// ends exactly when there is something to see instead of guessing.
class _ModelLoadingOverlay extends StatefulWidget {
  final double progress;
  final bool failed;

  const _ModelLoadingOverlay({
    required this.progress,
    required this.failed,
  });

  @override
  State<_ModelLoadingOverlay> createState() => _ModelLoadingOverlayState();
}

class _ModelLoadingOverlayState extends State<_ModelLoadingOverlay>
    with SingleTickerProviderStateMixin {
  // A slow breathing pulse on the icon. Without motion somewhere, a bar
  // that sits still for a second while the model parses reads as a hang.
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Material rather than a plain coloured box. This overlay sits in a
    // Stack ABOVE the page's Scaffold, not inside it, so its text had no
    // Material ancestor to take a text style from — which Flutter marks
    // with a yellow double underline under every line.
    return Material(
      color: const Color(0xFFF3F6F4),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 48),
          child: widget.failed ? _failure() : _loading(),
        ),
      ),
    );
  }

  Widget _loading() {
    final percent = (widget.progress * 100).round();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ScaleTransition(
          scale: Tween(begin: 0.92, end: 1.06).animate(
            CurvedAnimation(parent: _pulse, curve: Curves.easeInOut),
          ),
          child: Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              color: const Color(0xFF15803D).withValues(alpha: 0.10),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.view_in_ar_rounded,
              size: 34,
              color: Color(0xFF15803D),
            ),
          ),
        ),
        const SizedBox(height: 22),
        const Text(
          'Loading 3D model',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: Color(0xFF1F2937),
          ),
        ),
        const SizedBox(height: 14),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: SizedBox(
            height: 5,
            width: 180,
            child: Stack(
              children: [
                Container(color: const Color(0xFFE5E7EB)),
                // Animates between the stepped values the page sends, so
                // 5% jumps read as a smooth fill.
                TweenAnimationBuilder<double>(
                  tween: Tween(end: widget.progress.clamp(0.0, 1.0)),
                  duration: const Duration(milliseconds: 240),
                  curve: Curves.easeOut,
                  builder: (context, value, _) => FractionallySizedBox(
                    widthFactor: value,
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
        Text(
          // Nothing reported yet is common for the first moment — say
          // what is happening rather than showing a confident "0%".
          percent == 0 ? 'Preparing…' : '$percent%',
          style: const TextStyle(fontSize: 12, color: Color(0xFF9CA3AF)),
        ),
      ],
    );
  }

  Widget _failure() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: BoxDecoration(
            color: const Color(0xFFDC2626).withValues(alpha: 0.08),
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.error_outline_rounded,
            size: 34,
            color: Color(0xFFDC2626),
          ),
        ),
        const SizedBox(height: 22),
        const Text(
          "This 3D model couldn't be loaded",
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: Color(0xFF1F2937),
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'The file may be damaged or still downloading. '
          'Use your phone\'s back gesture to return and try again.',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            height: 1.5,
            color: Color(0xFF6B7280),
          ),
        ),
      ],
    );
  }
}