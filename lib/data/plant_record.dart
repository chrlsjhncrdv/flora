import 'package:flutter/material.dart';

import 'illness.dart';
import 'plant_part.dart';
import 'viewer_framing.dart';

/// One row of the Supabase `plants` table, plus the local, on-device
/// state (`localImagePath` / `localModelPath`) once its photo and model
/// have been downloaded.
///
/// This is the single source of truth both `species_data.dart`'s scan
/// lookup and `library_screen.dart`'s browsing grid are built from, so
/// the two can never drift the way the old hardcoded lists could.
class PlantRecord {
  final int id;
  final String commonName;
  final String scientificName;
  final String conservationStatus;
  /// How folk healers prepare and administer this plant. Was
  /// `description`; renamed for the medicinal scope.
  final String traditionalMedicalUse;

  /// leaf, root, bark, whole plant. Was `ecologicalImportance`.
  final String plantPartUsed;

  /// herb, shrub, tree or vine.
  final String growthForm;

  /// The illnesses this plant treats. Also what the Library's categories
  /// are built from.
  final List<Illness> illnesses;

  /// The exact string the YOLO detector emits for this species — the
  /// Roboflow class name.
  ///
  /// Split out from [scientificName] deliberately. The two used to be one
  /// field, which meant correcting a scientific name's capitalisation for
  /// display would silently stop every scan of that plant from matching.
  /// Null for a species documented in the Library but not trained into
  /// the detector yet.
  final String? detectionClass;

  /// Object name inside the `plant_assets` bucket, e.g.
  /// `dendrobium_bigibbum_1788975.jpg`. Not directly renderable — use
  /// [displayImagePath].
  final String? imagePath;

  /// Object name inside `plant_assets` for the `.glb`. Note: models live
  /// in the SAME bucket as photos, not in `ml_models` — that bucket is
  /// the detector's alone. See `SpeciesRepository.sync()`.
  final String? modelPath;

  /// Labelled regions of the 3D model, in display order.
  ///
  /// Came from six columns on this row until the parts became their own
  /// table. A list has no ceiling, and the camera framing for each part
  /// now travels with the part instead of in a parallel set of columns
  /// that had to be kept positionally in step.
  final List<PlantPart> parts;

  /// Camera framing for the 3D viewer, captured by an admin.
  final ViewerFraming framing;

  /// False once an admin has deactivated the species. The row still
  /// exists — see `SpeciesRepository.sync()` for why deletion is a soft
  /// flag rather than a real DELETE.
  final bool isActive;

  /// Absolute path on this device, once `SpeciesRepository.sync()` has
  /// downloaded [imagePath]. Null until then.
  final String? localImagePath;

  /// Absolute path on this device, once [modelPath] has been downloaded.
  final String? localModelPath;

  final DateTime updatedAt;

  const PlantRecord({
    required this.id,
    required this.commonName,
    required this.scientificName,
    required this.conservationStatus,
    this.traditionalMedicalUse = '',
    this.plantPartUsed = '',
    this.growthForm = '',
    this.illnesses = const [],
    this.detectionClass,
    this.imagePath,
    this.modelPath,
    this.parts = const [],
    this.framing = ViewerFraming.empty,
    this.isActive = true,
    this.localImagePath,
    this.localModelPath,
    required this.updatedAt,
  });

  /// Builds from a raw row returned by `supabase.from('plants').select()`.
  factory PlantRecord.fromSupabase(Map<String, dynamic> row) {
    return PlantRecord(
      id: row['id'] as int,
      commonName: row['common_name'] as String,
      scientificName: row['scientific_name'] as String,
      conservationStatus: row['conservation_status'] as String,
      traditionalMedicalUse:
          (row['traditional_medical_use'] as String?) ?? '',
      plantPartUsed: (row['plant_part_used'] as String?) ?? '',
      growthForm: (row['growth_form'] as String?) ?? '',
      detectionClass: row['detection_class'] as String?,
      imagePath: row['image_path'] as String?,
      modelPath: row['model_path'] as String?,
      // Supabase nests the joined rows under the table name when the
      // select asks for `*, plant_parts(*)`. Sorted here because the order
      // of an embedded resource is not guaranteed.
      parts: (() {
        final raw = row['plant_parts'];
        if (raw is! List) return const <PlantPart>[];
        final list = raw
            .map((r) =>
                PlantPart.fromSupabase(Map<String, dynamic>.from(r as Map)))
            .where((p) => p.isUsable)
            .toList()
          ..sort((a, b) => a.displayOrder.compareTo(b.displayOrder));
        return list;
      })(),
      framing: ViewerFraming(
        defaultOrbit: row['default_orbit'] as String?,
        defaultTarget: row['default_target'] as String?,
        maxRadius: row['max_radius'] as String?,
      ),
      // Postgres sends a real boolean; an older row predating the column
      // arrives null, which should mean active rather than hidden.
      isActive: (row['is_active'] as bool?) ?? true,
      updatedAt: DateTime.parse(row['updated_at'] as String),
    );
  }

  /// Builds from a row read back out of the local SQLite `plants` table.
  ///
  /// Note the type difference from [fromSupabase]: SQLite has no boolean,
  /// so `is_active` comes back as INTEGER 0/1.
  factory PlantRecord.fromLocalRow(Map<String, dynamic> row) {
    return PlantRecord(
      id: row['id'] as int,
      commonName: row['common_name'] as String,
      scientificName: row['scientific_name'] as String,
      conservationStatus: row['conservation_status'] as String,
      traditionalMedicalUse:
          (row['traditional_medical_use'] as String?) ?? '',
      plantPartUsed: (row['plant_part_used'] as String?) ?? '',
      growthForm: (row['growth_form'] as String?) ?? '',
      detectionClass: row['detection_class'] as String?,
      imagePath: row['image_path'] as String?,
      modelPath: row['model_path'] as String?,
      // Parts and illnesses live in their own local tables, so
      // SpeciesRepository attaches them after this row is read rather
      // than them being parsed here.
      framing: ViewerFraming(
        defaultOrbit: row['default_orbit'] as String?,
        defaultTarget: row['default_target'] as String?,
        maxRadius: row['max_radius'] as String?,
      ),
      isActive: (row['is_active'] as int?) != 0,
      localImagePath: row['local_image_path'] as String?,
      localModelPath: row['local_model_path'] as String?,
      updatedAt: DateTime.parse(row['updated_at'] as String),
    );
  }

  Map<String, dynamic> toLocalRow() => {
        'id': id,
        'common_name': commonName,
        'scientific_name': scientificName,
        'conservation_status': conservationStatus,
        'traditional_medical_use': traditionalMedicalUse,
        'plant_part_used': plantPartUsed,
        'growth_form': growthForm,
        // The three columns these replaced are still declared NOT NULL in
        // the local table — SQLite cannot drop a column without rebuilding
        // the table, so they are fed empty strings rather than rebuilt.
        // Nothing reads them. Remove once the table is next rebuilt.
        'description': '',
        'habitat_info': '',
        'ecological_importance': '',
        'detection_class': detectionClass,
        'image_path': imagePath,
        'model_path': modelPath,
        'default_orbit': framing.defaultOrbit,
        'default_target': framing.defaultTarget,
        'max_radius': framing.maxRadius,
        'is_active': isActive ? 1 : 0,
        'local_image_path': localImagePath,
        'local_model_path': localModelPath,
        'updated_at': updatedAt.toIso8601String(),
      };

  PlantRecord copyWith({
    String? localImagePath,
    String? localModelPath,
    List<PlantPart>? parts,
    List<Illness>? illnesses,
  }) {
    return PlantRecord(
      id: id,
      commonName: commonName,
      scientificName: scientificName,
      conservationStatus: conservationStatus,
      traditionalMedicalUse: traditionalMedicalUse,
      plantPartUsed: plantPartUsed,
      growthForm: growthForm,
      detectionClass: detectionClass,
      imagePath: imagePath,
      modelPath: modelPath,
      parts: parts ?? this.parts,
      illnesses: illnesses ?? this.illnesses,
      framing: framing,
      isActive: isActive,
      localImagePath: localImagePath ?? this.localImagePath,
      localModelPath: localModelPath ?? this.localModelPath,
      updatedAt: updatedAt,
    );
  }

  /// The string the camera should match this species on, normalised.
  /// Falls back to [scientificName] for rows that predate
  /// `detection_class`.
  ///
  /// Normalised because the class names a model emits come from the
  /// Roboflow dataset's data.yaml, and they change format between dataset
  /// versions: one export said `plectranthus_amboinicus`, the next said
  /// `Plectranthus amboinicus`. Matched exactly, retraining silently broke
  /// every scan until all 27 detector classes were re-entered by hand.
  String get matchKey => normaliseClassName(
        (detectionClass != null && detectionClass!.isNotEmpty)
            ? detectionClass!
            : scientificName,
      );

  /// Reduces a class name to a form that survives export-to-export drift.
  ///
  /// Lowercases, and treats underscores, hyphens and runs of whitespace
  /// as a single space. So `Plectranthus amboinicus`,
  /// `plectranthus_amboinicus` and `PLECTRANTHUS-AMBOINICUS` all become
  /// `plectranthus amboinicus`.
  ///
  /// Deliberately stops there. It does not strip botanical authorities
  /// like "(Lour.) Spreng." or guess at abbreviations — past case and
  /// separators, two names that differ are more likely to be two species
  /// than one species written twice, and a false match shows a user the
  /// wrong plant's medical use.
  static String normaliseClassName(String raw) => raw
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[_\-\s]+'), ' ');

  /// Best photo to show right now: the downloaded file if there is one,
  /// otherwise a bundled placeholder — never a bare remote path, since
  /// the whole point of this layer is that it has to render with zero
  /// connectivity.
  String get displayImagePath =>
      localImagePath ?? 'assets/images/photo_placeholder.png';

  /// Whether a real photo has been downloaded for this species.
  ///
  /// Distinct from [displayImagePath], which always returns something —
  /// it falls back to a bundled placeholder, so it can never be used to
  /// tell a documented species from an undocumented one.
  bool get hasPhoto => localImagePath != null;

  /// Best `.glb` to show right now, or null for "no 3D model yet" —
  /// `ViewerScreen` already renders a "coming soon" state for null.
  String? get displayModelPath => localModelPath;

  /// Maps `conservation_status` text to the (foreground, background)
  /// chip colors. The six statuses follow DENR DAO 2026-20 and match
  /// `StatusPill.colorsFor` in the admin panel.
  (Color, Color) get statusColors {
    switch (conservationStatus) {
      case 'Critically Endangered':
        return (const Color(0xFF9B1C1C), const Color(0xFFFEE2E2));
      case 'Endangered':
        return (const Color(0xFFDC2626), const Color(0xFFFEE2E2));
      case 'Vulnerable':
        return (const Color(0xFFD97706), const Color(0xFFFEF3C7));
      case 'Other Threatened Species':
        return (const Color(0xFFA16207), const Color(0xFFFEF9C3));
      case 'Other Wildlife Species':
        return (const Color(0xFF16A34A), const Color(0xFFDCFCE7));
      case 'Not covered by DAO 2026-20':
        return (const Color(0xFF475569), const Color(0xFFF1F5F9));
      default:
        return (const Color(0xFF6B7280), const Color(0xFFF3F4F6));
    }
  }
}