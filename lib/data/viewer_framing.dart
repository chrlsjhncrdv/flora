/// Whole-model camera framing for one species, captured by an admin in the
/// browser framing tool.
///
/// Per-part framing used to live here too, as `part1Orbit` and friends. It
/// moved onto `PlantPart` when the parts became their own table — a part's
/// camera angle belongs to that part, not to a parallel list that has to be
/// kept positionally in step with it.
///
/// Both fields null means nobody has framed this species, and
/// `ViewerScreen` falls back to its compiled-in maps exactly as before.
class ViewerFraming {
  /// The opening view: how the model is angled when the viewer loads.
  final String? defaultOrbit;
  final String? defaultTarget;

  /// Furthest the user may zoom out, e.g. `6.3m`.
  final String? maxRadius;

  const ViewerFraming({
    this.defaultOrbit,
    this.defaultTarget,
    this.maxRadius,
  });

  static const empty = ViewerFraming();

  bool get hasDefault =>
      (defaultOrbit?.isNotEmpty ?? false) &&
      (defaultTarget?.isNotEmpty ?? false);
}