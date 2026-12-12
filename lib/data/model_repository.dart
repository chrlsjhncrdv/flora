import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'local_database.dart';

/// Tracks which YOLO detection model (`plant_model.tflite`) this device
/// should be using, and keeps a full local copy of it — never just a
/// remote URL — which is what makes it safe to delete an old `.tflite`
/// from the `ml_models` bucket right after uploading a new one.
///
/// The key design choice: [checkForUpdate] downloads the actual model
/// bytes itself, immediately, the moment it sees a newer version — it
/// does NOT just remember a URL for `ultralytics_yolo` to fetch lazily
/// whenever the camera screen next opens. That means the remote file
/// only needs to exist for as long as an in-progress download needs it;
/// once a device has finished pulling it down, it's running entirely
/// off its own local copy and never touches Supabase Storage for that
/// model again — exactly like it would with a bundled asset.
///
/// Same reasoning as elsewhere in this app: models are loaded once, when
/// the camera screen starts up. Swapping the active model doesn't reach
/// into an already-running detector — it just takes effect the next
/// time `CameraScreen` builds a new `YOLO` instance.
class ModelRepository {
  ModelRepository._();
  static final ModelRepository instance = ModelRepository._();

  static const _versionKey = 'model_active_version';
  static const _pathKey = 'model_active_path';
  /// Deliberately NOT 'ml_models'.
  ///
  /// The bucket is called `ml_models`, and this used to reuse that name
  /// for the on-device folder too — which put the detector's `.tflite`
  /// in the same directory that `SpeciesRepository` was writing `.glb`
  /// files into. [_deleteOtherCachedModels] deletes everything in this
  /// folder except the active model, so the first successful detector
  /// update would have wiped every downloaded 3D model on the device.
  ///
  /// That never fired only because the download itself was failing (a
  /// filename mismatch in `model_releases`). Fixing that mismatch without
  /// also fixing this would have turned a dormant bug into a live one.
  static const _modelsSubdir = 'detector';

  /// The model built into the app — what a fresh install identifies with
  /// from its very first scan, even with no connection at all.
  ///
  /// This has to be a current model. It used to be the first test model,
  /// which knew only two plants (Dendrobium Bigibbum and Dracaena
  /// Trifasciata Laurentii): a new phone whose first download of the real
  /// model failed went on calling every leaf one of those two, which is
  /// how a Mayana leaf came back as Dendrobium Bigibbum in testing.
  static const _bundledModelPath = 'assets/ai_models/plant_model_v7.tflite';

  /// The Model Releases version of the model above. Update the two
  /// together whenever a newer model is built into the app, so phones
  /// neither re-download the model they already carry nor keep an older
  /// download in its place.
  static const _bundledVersion = 7;

  int? _activeVersion;
  String? _activePath;
  bool _checking = false;

  /// True while a newer detector is being downloaded, for the splash
  /// screen's bar. Most launches never set it: the built-in model is
  /// usually the newest.
  final ValueNotifier<bool> downloading = ValueNotifier(false);

  /// What a detector download counts for on the splash screen's bar, in
  /// the units of `SyncProgress` — about twice a 3D model.
  static const downloadUnits = 8;

  /// The model path `camera_screen.dart` should hand to
  /// `YOLO(modelPath: ...)` right now — an absolute local file path once
  /// a newer model than the built-in one has been downloaded, otherwise
  /// the built-in asset. Never null and never requires network to read.
  String get currentModelPath => _activePath ?? _bundledModelPath;

  /// Loads whatever model choice was already recorded locally. Call once
  /// at startup, alongside `SpeciesRepository.instance.initialize()`.
  ///
  /// A downloaded model is only used if it is newer than the built-in one.
  /// An app update can bring a newer model than the phone downloaded
  /// before, and then the built-in one must win.
  Future<void> initialize() async {
    final storedVersion =
        int.tryParse(await LocalDatabase.instance.getMeta(_versionKey) ?? '');
    final storedPath = await LocalDatabase.instance.getMeta(_pathKey);

    // Only trust a stored path if the file is still actually on disk —
    // if it somehow went missing, fall back to the bundled asset rather
    // than pointing YOLO at a file that doesn't exist.
    if (storedVersion != null &&
        storedVersion > _bundledVersion &&
        storedPath != null &&
        await File(storedPath).exists()) {
      _activeVersion = storedVersion;
      _activePath = storedPath;
      return;
    }

    _activeVersion = _bundledVersion;
    _activePath = null;
    // Any older download is now just taking up space.
    _deleteOtherCachedModels(keep: null).catchError((_) {});
  }

  /// Checks Supabase's `model_releases` table for a version newer than
  /// what's active, and if there is one, downloads it in full before
  /// switching over. Swallows any failure (offline, table empty, bucket
  /// unreachable, partial download) exactly like `SpeciesRepository.sync()`
  /// — the existing model just keeps being used, and a half-downloaded
  /// file never becomes "active".
  Future<void> checkForUpdate() async {
    if (_checking) return;
    _checking = true;
    try {
      final client = Supabase.instance.client;
      final rows = await client
          .from('model_releases')
          .select()
          .order('version', ascending: false)
          .limit(1) as List<dynamic>;
      if (rows.isEmpty) return;

      final latest = Map<String, dynamic>.from(rows.first as Map);
      final latestVersion = latest['version'] as int;
      // Includes the built-in model: a fresh install already has v7 and
      // only downloads when a higher version is published.
      if (latestVersion <= (_activeVersion ?? _bundledVersion)) return;

      final filename = latest['filename'] as String;

      // Download the real bytes now — this is the step that makes
      // "delete the old file right after uploading the new one" safe.
      downloading.value = true;
      final bytes = await client.storage.from('ml_models').download(filename);

      final dir = await getApplicationDocumentsDirectory();
      final localPath = p.join(dir.path, _modelsSubdir, filename);
      final file = File(localPath);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes);

      // Only flip the pointer after the file is fully and successfully
      // written to disk.
      await LocalDatabase.instance.setMeta(_versionKey, latestVersion.toString());
      await LocalDatabase.instance.setMeta(_pathKey, localPath);
      _activeVersion = latestVersion;
      _activePath = localPath;

      await _deleteOtherCachedModels(keep: localPath);
    } catch (_) {
      // Offline, download failed, bucket unreachable — keep using
      // whatever model is already active.
    } finally {
      _checking = false;
      downloading.value = false;
    }
  }

  /// Removes any previously-downloaded `.tflite` files other than the
  /// one now active, so old versions don't quietly pile up in the app's
  /// own local storage across many updates. A null [keep] removes every
  /// download, for when the built-in model is the one in use.
  Future<void> _deleteOtherCachedModels({required String? keep}) async {
    final dir = await getApplicationDocumentsDirectory();
    final modelsDir = Directory(p.join(dir.path, _modelsSubdir));
    if (!await modelsDir.exists()) return;
    await for (final entity in modelsDir.list()) {
      // Extension check as well as the directory change: two independent
      // reasons this can no longer touch a 3D model. Belt and braces on a
      // routine whose failure mode is silent data loss.
      if (entity is File &&
          entity.path != keep &&
          entity.path.toLowerCase().endsWith('.tflite')) {
        await entity.delete();
      }
    }
  }
}