/// One labelled region of a species' 3D model.
///
/// Replaces the `part1_label` / `part2_label` / `part3_label` columns and
/// their descriptions and camera framing — eighteen columns holding what
/// was always a list. A species can now document as many parts as it has,
/// and one with a single part no longer carries twelve empty columns.
class PlantPart {
  final int id;

  /// Left-to-right position of this part's button in the viewer.
  final int displayOrder;

  final String label;
  final String description;

  /// Where the camera flies when this part's button is tapped, captured by
  /// an admin in the browser framing tool. Null until framed, in which case
  /// `ViewerScreen` falls back to its compiled-in framing for that model.
  final String? cameraOrbit;
  final String? cameraTarget;

  const PlantPart({
    required this.id,
    required this.displayOrder,
    required this.label,
    required this.description,
    this.cameraOrbit,
    this.cameraTarget,
  });

  factory PlantPart.fromSupabase(Map<String, dynamic> row) => PlantPart(
        id: (row['id'] as num).toInt(),
        displayOrder: (row['display_order'] as num?)?.toInt() ?? 1,
        label: (row['label'] as String?) ?? '',
        description: (row['description'] as String?) ?? '',
        cameraOrbit: row['camera_orbit'] as String?,
        cameraTarget: row['camera_target'] as String?,
      );

  factory PlantPart.fromLocalRow(Map<String, dynamic> row) => PlantPart(
        id: row['id'] as int,
        displayOrder: row['display_order'] as int,
        label: row['label'] as String,
        description: row['description'] as String,
        cameraOrbit: row['camera_orbit'] as String?,
        cameraTarget: row['camera_target'] as String?,
      );

  Map<String, dynamic> toLocalRow(int plantId) => {
        'id': id,
        'plant_id': plantId,
        'display_order': displayOrder,
        'label': label,
        'description': description,
        'camera_orbit': cameraOrbit,
        'camera_target': cameraTarget,
      };

  bool get isFramed =>
      (cameraOrbit?.isNotEmpty ?? false) &&
      (cameraTarget?.isNotEmpty ?? false);

  /// The viewer shows label and description together, so a part missing
  /// either one would open an empty sheet. The admin panel refuses to save
  /// those, but a row written before that rule existed could still exist.
  bool get isUsable =>
      label.trim().isNotEmpty && description.trim().isNotEmpty;
}