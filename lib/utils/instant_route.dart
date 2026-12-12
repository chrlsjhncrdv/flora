import 'package:flutter/material.dart';

/// A page route with no transition animation.
///
/// Use this instead of [MaterialPageRoute] anywhere you want the new
/// screen to appear immediately — no slide, no fade — and, just as
/// importantly, [Navigator.pop] back off of it is instant too (both
/// `transitionDuration` and `reverseTransitionDuration` are zero).
///
/// Example:
/// ```dart
/// Navigator.of(context).push(instantRoute(const ResultScreen()));
/// ```
PageRoute<T> instantRoute<T>(Widget page) {
  return PageRouteBuilder<T>(
    transitionDuration: Duration.zero,
    reverseTransitionDuration: Duration.zero,
    pageBuilder: (context, animation, secondaryAnimation) => page,
  );
}