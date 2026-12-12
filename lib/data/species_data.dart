export 'species_info.dart' show SpeciesInfo;

import 'species_info.dart';
import 'species_repository.dart';

/// Looks up the species matching [className] — the exact string
/// `ultralytics_yolo` returns as `YOLOResult.className` from
/// `_yolo.predict()` in `camera_screen.dart`. These must stay in sync
/// with the class names used in Roboflow at training time — casing and
/// spacing matter, since this is a plain string match against
/// `scientific_name` in the `plants` table.
///
/// This used to be a hardcoded lookup into a `Map` baked into the app
/// binary. It's now backed by [SpeciesRepository], which mirrors the
/// `plants` table (and its photos/models) from Supabase into an
/// on-device SQLite database and an in-memory cache. This still returns
/// synchronously — no `await` — because `camera_screen.dart`'s capture
/// flow needs an instant answer and must keep working with zero
/// connectivity; it just now reflects whatever was most recently synced,
/// including species added after this app build shipped, instead of
/// whatever was hardcoded at build time.
///
/// Returns null if [className] isn't in the local cache yet — e.g. an
/// admin trained and uploaded a new species/model but this device hasn't
/// synced since. `camera_screen.dart` already handles that case (shows
/// the raw class name with "Not yet documented" copy) rather than
/// assuming a match always exists.
SpeciesInfo? lookupSpecies(String className) =>
    SpeciesRepository.instance.lookupSpecies(className);