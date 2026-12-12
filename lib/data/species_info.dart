import 'package:flutter/material.dart';

import 'illness.dart';
import 'plant_part.dart';
import 'plant_record.dart';
import 'viewer_framing.dart';

/// Static per-species content shown on `ResultScreen`. Field-for-field
/// identical to the original hardcoded version in `species_data.dart` —
/// only where the data comes from changed (see `species_repository.dart`),
/// so `camera_screen.dart` needed zero changes.
class SpeciesInfo {
  final String name;
  final String scientificName;
  final String status;
  final Color statusColor;
  final Color statusBg;
  final String traditionalMedicalUse;
  final String plantPartUsed;

  /// herb, shrub, tree or vine.
  final String growthForm;
  final List<Illness> illnesses;
  final String? modelPath;

  /// Labelled regions of the 3D model, in display order. Empty for a
  /// species with no part breakdown documented yet — `ViewerScreen` falls
  /// back to its compiled-in regions in that case.
  final List<PlantPart> parts;

  /// Camera framing captured by an admin. [ViewerFraming.empty] means
  /// nobody has framed this species, and `ViewerScreen` uses its
  /// compiled-in values instead.
  final ViewerFraming framing;

  const SpeciesInfo({
    required this.name,
    required this.scientificName,
    required this.status,
    required this.statusColor,
    required this.statusBg,
    this.traditionalMedicalUse = '',
    this.plantPartUsed = '',
    this.growthForm = '',
    this.illnesses = const [],
    this.modelPath,
    this.parts = const [],
    this.framing = ViewerFraming.empty,
  });
}

extension PlantRecordToSpeciesInfo on PlantRecord {
  SpeciesInfo toSpeciesInfo() {
    final (color, bg) = statusColors;
    return SpeciesInfo(
      name: commonName,
      scientificName: scientificName,
      status: conservationStatus,
      statusColor: color,
      statusBg: bg,
      traditionalMedicalUse: traditionalMedicalUse,
      plantPartUsed: plantPartUsed,
      growthForm: growthForm,
      illnesses: illnesses,
      modelPath: displayModelPath,
      parts: parts,
      framing: framing,
    );
  }
}