import 'package:flutter/widgets.dart';

/// Signature for building a [Pressable]'s contents.
///
/// [pressed] is true while a finger is down. [duration] is what any
/// animation inside should use — usually the press duration, but zero in
/// the one frame where a tap is acted on (see [Pressable]).
typedef PressableBuilder = Widget Function(
  BuildContext context,
  bool pressed,
  Duration duration,
);

/// A tap target that shrinks slightly while held and springs back on
/// release — the pressed state used by every primary button in the app.
///
/// One widget rather than each screen wiring its own, so a fix to how
/// presses behave lands on every button at once. Two such fixes are
/// already folded in here:
///
///  * The press reacts the instant the finger lands. A GestureDetector's
///    own onTapDown waits about 100ms when a scroll view is an ancestor,
///    which made the button visibly trail the finger.
///  * The release snaps back instantly when a tap is acted on. A tap
///    usually opens a new screen at once, and Flutter pauses animations
///    on a screen once it is covered — an animated release froze partway
///    and played out the rest when the user came back, so the button
///    appeared to bounce on its own.
class Pressable extends StatefulWidget {
  /// Null disables the button: no press state, no tap.
  final VoidCallback? onTap;

  final PressableBuilder builder;

  /// Scale while held. 0.96 reads as a press; much below about 0.94 it
  /// starts to look like the button is collapsing.
  final double pressedScale;

  final String? semanticLabel;

  const Pressable({
    super.key,
    required this.onTap,
    required this.builder,
    this.pressedScale = 0.96,
    this.semanticLabel,
  });

  static const pressDuration = Duration(milliseconds: 110);

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _pressed = false;
  bool _snapBack = false;

  Duration get _duration =>
      _snapBack ? Duration.zero : Pressable.pressDuration;

  void _setPressed(bool value) {
    if (widget.onTap == null) return;
    if (_pressed != value) setState(() => _pressed = value);
  }

  void _handleTap() {
    final onTap = widget.onTap;
    if (onTap == null) return;
    setState(() {
      _pressed = false;
      _snapBack = true;
    });
    onTap();
    WidgetsBinding.instance.addPostFrameCallback((_) => _snapBack = false);
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: widget.onTap != null,
      label: widget.semanticLabel,
      child: Listener(
        onPointerDown: (_) => _setPressed(true),
        onPointerUp: (_) => _setPressed(false),
        onPointerCancel: (_) => _setPressed(false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap == null ? null : _handleTap,
          // The touch became a scroll rather than a tap: let go.
          onTapCancel: () => _setPressed(false),
          child: AnimatedScale(
            scale: _pressed ? widget.pressedScale : 1,
            duration: _duration,
            curve: Curves.easeOut,
            child: widget.builder(context, _pressed, _duration),
          ),
        ),
      ),
    );
  }
}