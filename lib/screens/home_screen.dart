import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;

import '../utils/forward_route.dart';
import '../utils/instant_route.dart';
import '../widgets/pressable.dart';
import 'camera_screen.dart';
import 'library_screen.dart';

/// The home screen — shown right after [SplashScreen] finishes loading.
/// Three actions: Identify (opens the camera), Library, and Exit.
///
/// Ported from a Figma Make React (.tsx) design drawn at a fixed 390x844
/// reference frame. As with the other screens, the vertical spacing above
/// the wordmark and the wordmark's own width scale with the actual screen
/// size (clamped to sane bounds) instead of being hard-coded. The whole
/// layout also sits inside a scroll view with a spacer, so on very short
/// screens it becomes scrollable instead of overflowing, while on normal
/// screens the footer still settles at the bottom exactly like the design.
class HomeScreen extends StatefulWidget {
  /// Called when "Identify" is tapped. Defaults to pushing [CameraScreen].
  final VoidCallback? onIdentify;

  /// Called when "Library" is tapped. Defaults to pushing [LibraryScreen].
  final VoidCallback? onLibrary;

  /// Called when "Exit" is tapped. Defaults to a confirmation dialog
  /// followed by closing the app.
  final VoidCallback? onExit;

  const HomeScreen({super.key, this.onIdentify, this.onLibrary, this.onExit});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

/// The footer's band at the bottom, matched by an empty band at the top so
/// the wordmark and buttons are centred on the whole screen.
const double _footerHeight = 32;

/// Space between the wordmark and the buttons.
const double _wordmarkGap = 48;

class _HomeScreenState extends State<HomeScreen> {
  Timer? _warmUpTimer;

  @override
  void initState() {
    super.initState();
    // First look just after Home has arrived: the splash fades it in over
    // 500ms, and a short pause on top lets it settle.
    _scheduleWarmUp(const Duration(milliseconds: 850));
  }

  @override
  void dispose() {
    _warmUpTimer?.cancel();
    super.dispose();
  }

  /// Gets the camera ready in the background while the user is reading
  /// Home — see [CameraScreen.warmUp] for what that covers.
  ///
  /// Only ever while Home is sitting still on screen. If the Library (or
  /// anything else) is opening or open, it waits and looks again, so the
  /// warm-up can never land in the middle of another screen's transition
  /// and make that one stutter instead. If Identify is tapped first, the
  /// camera does the same work itself, as before; it is never done twice.
  void _scheduleWarmUp(Duration delay) {
    _warmUpTimer?.cancel();
    _warmUpTimer = Timer(delay, () {
      if (!mounted) return;
      if (_isSettled()) {
        CameraScreen.warmUp();
      } else {
        _scheduleWarmUp(const Duration(milliseconds: 600));
      }
    });
  }

  /// Home is fully arrived, nothing is on top of it, and no transition is
  /// running into or out of it.
  bool _isSettled() {
    final route = ModalRoute.of(context);
    if (route == null) return true;
    final arriving = route.animation?.status;
    final covered = route.secondaryAnimation?.status;
    return route.isCurrent &&
        (arriving == null || arriving == AnimationStatus.completed) &&
        (covered == null || covered == AnimationStatus.dismissed);
  }

  void _identify(BuildContext context) {
    widget.onIdentify?.call();
    if (widget.onIdentify == null) {
      Navigator.of(context).push(instantRoute(const CameraScreen()));
    }
  }

  void _library(BuildContext context) {
    widget.onLibrary?.call();
    if (widget.onLibrary == null) {
      // Animated, unlike Identify: the camera covers its own start-up with a
      // loader, whereas the Library has nothing to hide behind an instant
      // cut, so it can arrive with some motion.
      Navigator.of(context).push(forwardRoute(const LibraryScreen()));
    }
  }

  Future<void> _exit(BuildContext context) async {
    if (widget.onExit != null) {
      widget.onExit!.call();
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Exit Flora?'),
        content: const Text("You'll need to reopen the app to identify more plants."),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Exit'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      SystemNavigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final wordmarkWidth = (size.width * 0.56).clamp(160.0, 220.0).toDouble();
    final wordmarkHeight = wordmarkWidth * 0.34;

    return Scaffold(
      backgroundColor: const Color(0xFFFAFDFB),
      body: Stack(
        children: [
          // Soft radial glow behind the wordmark.
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.25),
                  radius: 0.9,
                  colors: [
                    const Color(0xFF15803D).withValues(alpha: 0.07),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),

          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Scrollable + IntrinsicHeight so the Spacers below can
                // share out the free height on normal screens, while short
                // screens simply scroll instead of overflowing.
                return SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: constraints.maxHeight),
                    child: IntrinsicHeight(
                      child: Column(
                        children: [
                          // The three buttons sit in the middle of the
                          // screen, with the wordmark above them.
                          //
                          // Done by balancing: below the buttons there is an
                          // empty band exactly as tall as the wordmark plus
                          // its gap (see the end of this column), so the
                          // block is symmetrical about the buttons, and
                          // equal free space above and below then centres
                          // the buttons themselves. Centring the whole block
                          // instead put its middle — the gap between the
                          // wordmark and the buttons — in the middle, which
                          // left the buttons below it. The band at the top
                          // matches the footer's, so the footer doesn't push
                          // anything up either.
                          const SizedBox(height: _footerHeight),
                          const Spacer(),

                          Image.asset(
                            'assets/images/WoodMark.png',
                            width: wordmarkWidth,
                            height: wordmarkHeight,
                            fit: BoxFit.cover,
                          ),

                          const SizedBox(height: _wordmarkGap),

                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 32),
                            child: Column(
                              children: [
                                _HomeButton(
                                  icon: Icons.camera_alt_rounded,
                                  label: 'Identify',
                                  variant: _ButtonVariant.primary,
                                  onTap: () => _identify(context),
                                ),
                                const SizedBox(height: 14),
                                _HomeButton(
                                  icon: Icons.view_agenda_outlined,
                                  label: 'Library',
                                  variant: _ButtonVariant.outlined,
                                  onTap: () => _library(context),
                                ),
                                const SizedBox(height: 14),
                                _HomeButton(
                                  icon: Icons.logout_rounded,
                                  label: 'Exit',
                                  variant: _ButtonVariant.ghost,
                                  onTap: () => _exit(context),
                                ),
                              ],
                            ),
                          ),

                          // The balance for the wordmark above (see the top
                          // of this column).
                          SizedBox(height: wordmarkHeight + _wordmarkGap),

                          const Spacer(),

                          const SizedBox(
                            height: _footerHeight,
                            child: Align(
                              alignment: Alignment.bottomCenter,
                              child: Padding(
                                padding: EdgeInsets.only(bottom: 12),
                                child: Text(
                                  'Flora · Partido District, Bicol',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Color(0xFFD1D5DB),
                                    letterSpacing: 0.02,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

enum _ButtonVariant { primary, outlined, ghost }

/// Full-width pill button used for all three home actions — styling
/// (fill / outline / ghost) driven entirely by [variant]. The press
/// behaviour itself comes from [Pressable].
class _HomeButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final _ButtonVariant variant;

  const _HomeButton({
    required this.icon,
    required this.label,
    required this.onTap,
    required this.variant,
  });

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      semanticLabel: label,
      builder: (context, pressed, duration) {
        final Color background;
        final Color foreground;
        final Border? border;
        List<BoxShadow>? shadow;

        switch (variant) {
          case _ButtonVariant.primary:
            background =
                pressed ? const Color(0xFF166534) : const Color(0xFF15803D);
            foreground = Colors.white;
            border = null;
            // Tightens as the button goes down, so it reads as pressed
            // into the surface rather than only changing colour.
            shadow = [
              BoxShadow(
                color: const Color(0xFF15803D)
                    .withValues(alpha: pressed ? 0.18 : 0.28),
                blurRadius: pressed ? 10 : 20,
                offset: Offset(0, pressed ? 2 : 4),
              ),
            ];
            break;
          case _ButtonVariant.outlined:
            background = pressed ? const Color(0xFFF0FDF4) : Colors.white;
            foreground = const Color(0xFF15803D);
            border = Border.all(color: const Color(0xFF15803D), width: 2);
            break;
          case _ButtonVariant.ghost:
            // The resting colour is the pressed grey at zero opacity — NOT
            // Colors.transparent. That constant is black at zero opacity,
            // so animating from it to grey passed through semi-transparent
            // dark greys on the way: a dark flash, then a settle onto a
            // grey so close to the page it looked like it had vanished.
            // Same RGB at both ends means only the opacity animates.
            background =
                pressed ? const Color(0xFFEBEDF0) : const Color(0x00EBEDF0);
            foreground = const Color(0xFF6B7280);
            border = Border.all(color: const Color(0xFFE5E7EB), width: 2);
            break;
        }

        return AnimatedContainer(
          duration: duration,
          curve: Curves.easeOut,
          height: 56,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(999),
            border: border,
            boxShadow: shadow,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: foreground, size: 22),
              const SizedBox(width: 10),
              Text(
                label,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 16,
                  color: foreground,
                  letterSpacing: 0.1,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}