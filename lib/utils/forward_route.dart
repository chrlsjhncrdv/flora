import 'package:flutter/widgets.dart';

/// A forward transition: the new screen grows into place from just behind
/// the current one while fading in.
///
/// Home adds the other half itself — see [recedeTransition] — swelling
/// slightly toward the viewer as the Library grows in on top of it. Both
/// screens moving together is what makes it read as stepping INTO the
/// Library, rather than a page simply appearing over another one.
///
/// This route does NOT recede when something opens on top of it. Home can
/// afford to: it is three buttons and a logo. The Library is a grid of
/// photos, and scaling all of it every frame while a species' detail
/// screen also grew in was what made opening a species lag.
Route<T> forwardRoute<T>(Widget page) {
  return PageRouteBuilder<T>(
    transitionDuration: const Duration(milliseconds: 380),
    // Leaving is quicker than arriving: going back is a return to somewhere
    // already known, and a slow exit feels like the app is holding you.
    reverseTransitionDuration: const Duration(milliseconds: 280),
    pageBuilder: (context, animation, secondaryAnimation) => page,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      // Opacity finishes early and the scale runs the full length, so the
      // screen is solid while it is still settling — it arrives, then
      // finishes arriving, rather than both ending on the same frame.
      final fade = CurvedAnimation(
        parent: animation,
        curve: const Interval(0.0, 0.7, curve: Curves.easeOut),
        reverseCurve: const Interval(0.3, 1.0, curve: Curves.easeIn),
      );
      final grow = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: fade,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.94, end: 1.0).animate(grow),
          // See [_scaleAsPicture].
          filterQuality: _scaleAsPicture,
          child: child,
        ),
      );
    },
  );
}

/// Makes a scale transition scale a picture of the screen instead of
/// redrawing the screen at each new size.
///
/// Without it, every frame of the transition drew the whole screen again at
/// a slightly different size — and text drawn at a size the phone has not
/// drawn before has to have every letter rendered from scratch. The Library
/// is full of text (names, scientific names, statuses, filters), so the
/// first time it opened, each frame of its arrival rendered hundreds of
/// letters anew and the animation stuttered; the second time, those letters
/// were already made, which is why only the first opening was slow.
///
/// With a filter quality set, the screen is drawn at its normal size and
/// that drawing is what gets scaled, so the letters are only ever made at
/// the one size. Flutter applies this only while the transition is
/// actually running and drops it once it settles, so the screen is drawn
/// normally — and as sharply — the rest of the time.
const _scaleAsPicture = FilterQuality.medium;

/// Home's half of [forwardRoute]: as the Library arrives on top, Home swells
/// slightly toward the viewer, and settles back when returned to.
///
/// It has to live in Home's own route, which the splash screen creates.
/// Flutter drives a screen's reaction to being covered through that
/// screen's route (its secondary animation), not the route arriving on top.
///
/// Home is only ever scaled, never faded, so it stays solid underneath the
/// whole time — two screens both part-transparent at once would let the
/// window's dark background flash through.
Widget recedeTransition(Animation<double> secondaryAnimation, Widget child) {
  final curved = CurvedAnimation(
    parent: secondaryAnimation,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  return ScaleTransition(
    scale: Tween<double>(begin: 1.0, end: 1.05).animate(curved),
    // See [_scaleAsPicture].
    filterQuality: _scaleAsPicture,
    child: child,
  );
}

/// A plain fade, for opening a species from the Library.
///
/// Opacity only — no scaling or movement — because every richer version
/// lagged here. The detail screen is heavy on its first frame (a large
/// photo, the illness cards), and anything that also transforms a full
/// screen every frame competes with that. A fade is the cheapest
/// transition there is.
///
/// Short on purpose. People open species one after another while
/// browsing, so it should get out of the way; a brief fade also hides a
/// small first-frame hitch better than a longer, busier transition would.
Route<T> fadeRoute<T>(Widget page) {
  return PageRouteBuilder<T>(
    transitionDuration: const Duration(milliseconds: 220),
    reverseTransitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (context, animation, secondaryAnimation) => page,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      return FadeTransition(
        opacity: CurvedAnimation(
          parent: animation,
          curve: Curves.easeOut,
          reverseCurve: Curves.easeIn,
        ),
        child: child,
      );
    },
  );
}