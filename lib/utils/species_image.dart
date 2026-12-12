import 'dart:io';

import 'package:flutter/material.dart';

/// Resolves a species photo path — e.g. `PlantRecord.displayImagePath`
/// — to the right [ImageProvider]:
///  - starts with `assets/` → a bundled asset (the placeholder shown
///    before a species' real photo has finished downloading)
///  - anything else → a local file `SpeciesRepository.sync()` downloaded
///    from the `plant_assets` bucket
///
/// Use this anywhere a screen used to call `Image.asset(path)` directly
/// on a species photo, so it keeps working whether that path came from
/// `assets/` or from the on-device cache.
ImageProvider speciesImageProvider(String path) {
  if (path.startsWith('assets/')) return AssetImage(path);
  return FileImage(File(path));
}