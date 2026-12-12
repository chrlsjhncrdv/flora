import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'local_database.dart';
import 'illness.dart';
import 'plant_part.dart';
import 'plant_record.dart';
import 'species_info.dart';

/// Keeps the on-device species catalog in sync with the `plants` table
/// and the `plant_assets` / `ml_models` storage buckets in Supabase, and
/// is the single thing every screen should read from — never Supabase
/// directly.
///
/// This is what makes the app work with no signal: [lookupSpecies] and
/// [all] read a plain in-memory map loaded from SQLite at startup, so
/// they're instant and need no network. [sync] is the only method that
/// talks to Supabase; call it opportunistically (app start, pull-to-
/// refresh, connectivity restored) — never let a UI flow that needs to
/// keep working offline `await` it.
///
/// Extends [ChangeNotifier] so screens like `LibraryScreen` can rebuild
/// automatically the moment a background sync brings in a species that
/// wasn't there before, without needing their own polling.
class SpeciesRepository extends ChangeNotifier {
  SpeciesRepository._();
  static final SpeciesRepository instance = SpeciesRepository._();

  static const _lastSyncedAtKey = 'plants_last_synced_at';

  /// Photos AND 3D models both live here. `ml_models` belongs to the
  /// detector (`ModelRepository`) alone — see the note in [sync].
  static const _assetsBucket = 'plant_assets';

  /// Keyed by the string the detector emits — `detection_class`, falling
  /// back to `scientific_name` for rows predating that column (see
  /// `PlantRecord.matchKey`).
  ///
  /// Keying on the match key rather than the scientific name is what lets
  /// an admin correct a species' displayed name without breaking scans of
  /// it. Deactivated species are removed from here outright: they must
  /// not resolve from a scan.
  final Map<String, PlantRecord> _byMatchKey = {};

  /// Every illness in the catalog, whether or not a plant treats it.
  /// Drives the Library's category row.
  final Map<int, Illness> _illnessesById = {};

  /// Illnesses in display order, for the Library's categories.
  List<Illness> get allIllnesses {
    final list = _illnessesById.values.toList()
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    return list;
  }
  bool _initialized = false;
  bool _syncing = false;

  bool get isSyncing => _syncing;

  /// Whether a species is still waiting for its photo or 3D model — a
  /// first download that was cut short, by closing the app or by the
  /// splash screen giving up on a slow connection. The splash gives this
  /// the same long wait as a brand new install, since that download is
  /// still, in effect, the first.
  bool get hasMissingFiles => _byMatchKey.values.any((r) =>
      r.id > 0 &&
      (((r.imagePath ?? '').isNotEmpty && r.localImagePath == null) ||
          ((r.modelPath ?? '').isNotEmpty && r.localModelPath == null)));

  /// How far the running [sync] has got, for the splash screen's bar.
  /// Null when no sync is running.
  ///
  /// Kept apart from [notifyListeners], which the Library listens to: a
  /// progress tick is not a catalog change, and rebuilding the Library on
  /// every downloaded file would be wasted work.
  final ValueNotifier<SyncProgress?> progress = ValueNotifier(null);

  /// Adds files about to be downloaded to [progress]'s total, and marks
  /// the total as known.
  void _addToProgress({int photos = 0, int models = 0}) {
    final p = progress.value ?? SyncProgress.checking;
    progress.value = SyncProgress(
      counted: true,
      filesDone: p.filesDone,
      filesTotal: p.filesTotal + photos + models,
      unitsDone: p.unitsDone,
      unitsTotal: p.unitsTotal +
          photos * SyncProgress.photoUnits +
          models * SyncProgress.modelUnits,
    );
  }

  /// A file of [units] has started downloading.
  void _fileStarted(int units) {
    final p = progress.value;
    if (p == null) return;
    progress.value = SyncProgress(
      counted: p.counted,
      filesDone: p.filesDone,
      filesTotal: p.filesTotal,
      unitsDone: p.unitsDone,
      unitsTotal: p.unitsTotal,
      unitsInFlight: units,
    );
  }

  /// A file of [units] is finished with — downloaded, failed, or no
  /// longer needed. Counted either way: the bar measures work left, and a
  /// failed file is not left.
  void _fileFinished(int units) {
    final p = progress.value;
    if (p == null) return;
    progress.value = SyncProgress(
      counted: p.counted,
      filesDone: p.filesDone + 1,
      filesTotal: p.filesTotal,
      unitsDone: p.unitsDone + units,
      unitsTotal: p.unitsTotal,
    );
  }

  /// All species currently cached on-device, most recently updated
  /// first. Feed this to `LibraryScreen` instead of a hardcoded list.
  List<PlantRecord> get all =>
      _byMatchKey.values.toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  /// Synchronous, offline-safe lookup by the exact class name
  /// `ultralytics_yolo` returns (== `scientific_name` in the `plants`
  /// table). Returns null if this device hasn't synced a matching row
  /// yet — e.g. the admin trained and uploaded a new species after this
  /// device's last sync.
  /// Normalised on both sides — [PlantRecord.matchKey] already is, so the
  /// detector's raw output has to be too, or the map is keyed in one form
  /// and queried in another.
  SpeciesInfo? lookupSpecies(String className) =>
      _byMatchKey[PlantRecord.normaliseClassName(className)]
          ?.toSpeciesInfo();

  /// Loads whatever is already on disk into memory. Call this once,
  /// before `runApp`, so the very first frame already has real data.
  /// Pure local I/O — returns fast even with zero connectivity.
  ///
  /// On a completely fresh install (nothing synced yet, ever), the local
  /// database is empty, so this also seeds it from the bundled
  /// `assets/data/species_seed.json` snapshot — a fixed copy of whatever
  /// species shipped with this app build. That seed is deliberately
  /// never touched again after the first real [sync] succeeds: seeded
  /// rows use negative, made-up ids and are looked up only by
  /// `scientific_name`, which has a UNIQUE index in SQLite (see
  /// `local_database.dart`), so the moment Supabase returns a real row
  /// for that same species, inserting it replaces the seed row outright
  /// instead of leaving a stale duplicate behind.
  Future<void> initialize() async {
    if (_initialized) return;
    final db = await LocalDatabase.instance.database;
    final rows = await db.query('plants');

    // Parts live in their own table now, so they are read once and grouped
    // rather than queried per species — two queries instead of N+1.
    final partRows = await db.query('plant_parts', orderBy: 'display_order');
    final partsByPlant = <int, List<PlantPart>>{};
    for (final row in partRows) {
      final plantId = row['plant_id'] as int;
      (partsByPlant[plantId] ??= []).add(PlantPart.fromLocalRow(row));
    }

    // Illnesses are read once into a lookup and shared by reference. Seven
    // plants treat Sibang; holding one Illness object rather than seven
    // copies is also what makes an admin's correction show up everywhere
    // at once after a sync.
    final illnessRows = await db.query('illnesses', orderBy: 'sort_order');
    _illnessesById
      ..clear()
      ..addEntries(illnessRows.map((row) {
        final illness = Illness.fromLocalRow(row);
        return MapEntry(illness.id, illness);
      }));

    final linkRows = await db.query('plant_illnesses');
    final illnessesByPlant = <int, List<Illness>>{};
    for (final row in linkRows) {
      final illness = _illnessesById[row['illness_id'] as int];
      if (illness == null) continue;
      (illnessesByPlant[row['plant_id'] as int] ??= []).add(illness);
    }
    for (final list in illnessesByPlant.values) {
      list.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    }

    for (final row in rows) {
      var record = PlantRecord.fromLocalRow(row);
      record = record.copyWith(
        parts: partsByPlant[record.id] ?? const [],
        illnesses: illnessesByPlant[record.id] ?? const [],
      );
      _byMatchKey[record.matchKey] = record;
    }
    await _seedFromBundleIfEmpty();
    _initialized = true;
  }

  /// Bootstraps a brand new install — with no local data and possibly no
  /// connectivity yet — from a bundled JSON snapshot, so the app isn't
  /// simply blank (empty Library, every scan "not yet documented") for
  /// however long it takes to get online and complete a first sync.
  /// A no-op if there's already anything in the local cache, whether
  /// that came from a previous sync or a previous seed.
  Future<void> _seedFromBundleIfEmpty() async {
    if (_byMatchKey.isNotEmpty) return;
    try {
      final jsonText = await rootBundle.loadString('assets/data/species_seed.json');
      final entries = jsonDecode(jsonText) as List<dynamic>;
      final db = await LocalDatabase.instance.database;
      var nextId = -1; // negative, so a seed row's id can never collide
      // with a real Supabase id once one arrives.
      for (final entry in entries) {
        final map = Map<String, dynamic>.from(entry as Map);
        final record = PlantRecord(
          id: nextId--,
          commonName: map['common_name'] as String,
          scientificName: map['scientific_name'] as String,
          conservationStatus: map['conservation_status'] as String,
          // The bundled seed predates the medicinal scope, so these keys
          // may be absent — read them leniently rather than crashing a
          // first launch on a file that is only a fallback anyway.
          traditionalMedicalUse:
              (map['traditional_medical_use'] ?? map['description'] ?? '')
                  as String,
          plantPartUsed:
              (map['plant_part_used'] ?? map['ecological_importance'] ?? '')
                  as String,
          localModelPath: map['local_model_path'] as String?,
          detectionClass: map['detection_class'] as String?,
          // Deliberately epoch, not `DateTime.now()`: this row didn't
          // come from Supabase, so it shouldn't ever look "newer" than
          // a real one. Seeding also never writes to `sync_meta`, so the
          // very next `sync()` still treats itself as a first full pull
          // and fetches every row regardless of this timestamp anyway.
          updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
        );
        await db.insert(
          'plants',
          record.toLocalRow(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        _byMatchKey[record.matchKey] = record;
      }
    } catch (_) {
      // Seed asset missing, malformed, or already consumed — not fatal.
      // The app just starts with an empty catalog until the first real
      // sync succeeds, same as before this method existed.
    }
  }

  /// Downloads every photo and 3D model in [missing], and returns the ids
  /// of the species that got something back.
  ///
  /// All the photos first, then the 3D models. Photos are small, and a
  /// photo is what puts a species in the Library — it lists only species
  /// that have one — so on a slow connection the Library fills in a few
  /// seconds per species instead of waiting behind every 3D model. Each
  /// file is saved, and the Library told, the moment it arrives.
  ///
  /// [missing] covers every species, not only the ones that changed, so
  /// this is also what retries a file whose download failed in an earlier
  /// sync — a dropped connection in the middle of a first run — instead of
  /// that species staying on the placeholder until someone happened to
  /// edit it in the admin. Normally nothing is missing, and it makes no
  /// requests.
  ///
  /// [_findMissingFiles] runs first so the whole amount is counted into
  /// [progress] before the first download starts.
  Future<Set<int>> _repairMissingFiles(
    Database db,
    List<_MissingFiles> missing,
  ) async {
    final saved = <int>{};
    for (final photoPass in const [true, false]) {
      for (final item in missing) {
        if (photoPass ? !item.photo : !item.model) continue;

        // The species as it is now: on the model pass, that includes the
        // photo saved on the first.
        final current = _byMatchKey[item.record.matchKey];

        // Removed by the prune that runs before this — nothing to fetch,
        // but the file was counted, so it still has to be ticked off.
        if (current == null || current.id != item.record.id) {
          _fileFinished(
              photoPass ? SyncProgress.photoUnits : SyncProgress.modelUnits);
          continue;
        }

        final path = await _downloadIfNeeded(
          // Photos and 3D models both live in plant_assets — not
          // ml_models, which is the detector's (see [_assetsBucket]).
          bucket: _assetsBucket,
          remotePath: photoPass ? current.imagePath : current.modelPath,
          previousRemotePath: null,
          existingLocalPath: null,
          resizeAsImage: photoPass,
        );
        if (path == null) continue; // unreachable now; the next sync retries

        final fixed = photoPass
            ? current.copyWith(localImagePath: path)
            : current.copyWith(localModelPath: path);

        // Only the two file columns: the rest of the row is already saved,
        // and leaving it alone keeps this from touching the watermark.
        await db.update(
          'plants',
          {
            'local_image_path': fixed.localImagePath,
            'local_model_path': fixed.localModelPath,
          },
          where: 'id = ?',
          whereArgs: [fixed.id],
        );
        _byMatchKey[fixed.matchKey] = fixed;
        saved.add(fixed.id);
        debugPrint('[sync] SAVED ${photoPass ? 'photo' : '3D model'} '
            'for ${fixed.scientificName}');
        notifyListeners();
      }
    }
    return saved;
  }

  /// Every species with a photo or 3D model in Supabase that isn't on
  /// the phone — new or changed in this sync, or still missing from an
  /// earlier one — counted into [progress] for [_repairMissingFiles].
  Future<List<_MissingFiles>> _findMissingFiles() async {
    final missing = <_MissingFiles>[];
    for (final record in _byMatchKey.values.toList()) {
      // Bundled seed rows (negative ids) have no files in Supabase.
      if (record.id <= 0) continue;

      final photo = await _isMissing(record.imagePath, record.localImagePath);
      final model = await _isMissing(record.modelPath, record.localModelPath);
      if (photo || model) missing.add(_MissingFiles(record, photo, model));
    }
    _addToProgress(
      photos: missing.where((m) => m.photo).length,
      models: missing.where((m) => m.model).length,
    );
    return missing;
  }

  /// A file the species has in Supabase but not on this phone — never
  /// downloaded, or deleted from the phone's storage since.
  Future<bool> _isMissing(String? remotePath, String? localPath) async {
    if (remotePath == null || remotePath.isEmpty) return false;
    if (localPath == null) return true;
    // A bundled asset path is a stand-in, never the species' real file.
    if (localPath.startsWith('assets/')) return true;
    return !await File(localPath).exists();
  }

  /// Removes species that no longer exist in Supabase at all.
  ///
  /// The incremental pull in [sync] only ever sees rows that still exist:
  /// a species an admin deleted permanently simply stops appearing, so on
  /// its own this device would keep it forever. Asking for every id on the
  /// server — a few dozen numbers — is what lets it notice.
  ///
  /// Runs only after the pull has succeeded, and does nothing if the
  /// server answers with no ids at all: an empty catalog is far likelier
  /// to be a blocked or broken request than a real state, and acting on it
  /// would wipe the Library.
  ///
  /// Also clears out bundled seed rows (negative ids) that no real row
  /// replaced — species that shipped with the build but were since
  /// deleted from the catalog. Those aren't counted as "removed" in the
  /// sync message: the user never saw them come from a sync.
  Future<int> _pruneDeleted(SupabaseClient client, Database db) async {
    final serverRows = await client.from('plants').select('id') as List<dynamic>;
    final serverIds = <int>{
      for (final row in serverRows)
        if ((row as Map)['id'] is int) row['id'] as int,
    };
    if (serverIds.isEmpty) return 0;

    var removed = 0;
    for (final record in _byMatchKey.values.toList()) {
      if (serverIds.contains(record.id)) continue;
      debugPrint('[sync] DELETED ${record.scientificName} — removing locally');
      await db.delete('plants', where: 'id = ?', whereArgs: [record.id]);
      await db.delete('plant_parts',
          where: 'plant_id = ?', whereArgs: [record.id]);
      await db.delete('plant_illnesses',
          where: 'plant_id = ?', whereArgs: [record.id]);
      _byMatchKey.remove(record.matchKey);
      if (record.id > 0) removed++;
    }
    return removed;
  }

  /// Replaces the local illness catalog when it differs from what is held.
  ///
  /// Compares before writing so an unchanged catalog — the common case —
  /// costs one query and no disk writes, and does not mark the sync as
  /// having changed anything, which would rebuild the Library needlessly.
  Future<bool> _syncIllnessCatalog(SupabaseClient client) async {
    final rows = await client
        .from('illnesses')
        .select()
        .eq('is_active', true)
        .order('sort_order') as List<dynamic>;

    final fetched = rows
        .map((r) => Illness.fromSupabase(Map<String, dynamic>.from(r as Map)))
        .toList();

    // Compared illness by illness, matched on id — never by position.
    //
    // This used to join both lists in display order and compare the two
    // strings. Illnesses that share a sort_order (newly added ones often
    // do) can come back from Postgres in either order, while the copy on
    // the phone keeps whatever order it was saved in — so the very same
    // catalog in a different order read as a change, and pull-to-refresh
    // said "Illness details updated" when no one had touched an illness.
    //
    // Text is trimmed and a missing value treated as empty for the same
    // reason: the server's copy and the copy read back from SQLite can
    // spell "no description" differently (null vs ''), which is not an
    // edit either.
    String norm(Object? value) => (value ?? '').toString().trim();
    String fingerprint(Illness i) =>
        '${norm(i.name)}|${norm(i.description)}|${i.sortOrder}';

    final local = {
      for (final i in _illnessesById.values) i.id: fingerprint(i),
    };
    final server = {
      for (final i in fetched) i.id: fingerprint(i),
    };
    final differing = {...local.keys, ...server.keys}
        .where((id) => local[id] != server[id])
        .toList();

    if (differing.isEmpty) return false;

    // Names the illnesses that actually differ, so a false "updated" can be
    // traced to a specific row instead of guessed at.
    debugPrint('[sync] illnesses changed on the server, ids: $differing');

    final db = await LocalDatabase.instance.database;
    await db.delete('illnesses');
    for (final illness in fetched) {
      await db.insert(
        'illnesses',
        illness.toLocalRow(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    _illnessesById
      ..clear()
      ..addEntries(fetched.map((i) => MapEntry(i.id, i)));

    // A link pointing at an illness that no longer exists is left alone
    // rather than cleaned up here: the loader already skips an unknown id,
    // and the link is replaced anyway next time its plant syncs.
    // Swap the new illness objects into every species already in memory.
    // Each record holds references to Illness objects, not ids, so without
    // this a corrected description reached the database but the Library
    // kept showing the old text until the app was restarted. An illness
    // removed from the catalog drops out of the lists here as well.
    for (final key in _byMatchKey.keys.toList()) {
      final record = _byMatchKey[key]!;
      _byMatchKey[key] = record.copyWith(
        illnesses: [
          for (final old in record.illnesses)
            if (_illnessesById[old.id] != null) _illnessesById[old.id]!,
        ],
      );
    }

    debugPrint('[sync] illness catalog updated: ${fetched.length} illnesses');
    return true;
  }

  /// Pulls whatever changed in Supabase since the last successful sync,
  /// upserts it locally, and downloads any new/changed photo or model
  /// file. Any failure (no connection, Supabase unreachable, a storage
  /// object that moved) is swallowed — the existing local cache is left
  /// exactly as it was rather than the app crashing or the catalog going
  /// empty mid-scan.
  ///
  /// Reports what happened, so the Library can tell the user rather than
  /// spinning and showing nothing.
  ///
  /// A call made while a sync is already running waits for that one and
  /// returns its result, rather than returning immediately. Pulling to
  /// refresh during the sync that runs at launch would otherwise stop the
  /// spinner at once with no answer, which looks like nothing happened.
  Future<SyncResult> sync() =>
      _inFlight ??= _runSync().whenComplete(() => _inFlight = null);

  Future<SyncResult>? _inFlight;

  Future<SyncResult> _runSync() async {
    _syncing = true;
    progress.value = SyncProgress.checking;
    var changed = false;
    var updated = 0;
    var removed = 0;
    var illnessesChanged = false;
    final stopwatch = Stopwatch()..start();
    try {
      final client = Supabase.instance.client;

      // ── the illness catalog ─────────────────────────────────────────
      //
      // Pulled whole every sync, and deliberately BEFORE the early return
      // below. Illnesses have no per-row watermark on the plants table,
      // so an admin correcting the Sibang description touches no plant
      // row at all — gating this behind "did any plant change" would mean
      // those corrections never reached a device. Eighteen rows is a
      // cheap request to make unconditionally.
      illnessesChanged = await _syncIllnessCatalog(client);
      if (illnessesChanged) changed = true;

      final lastSyncedAt = await LocalDatabase.instance.getMeta(_lastSyncedAtKey);
      debugPrint('[sync] lastSyncedAt=$lastSyncedAt');

      // Incremental: only rows changed since the last successful sync.
      // On a brand new device (lastSyncedAt == null) this pulls everything.
      // `*, plant_parts(*)` brings each species and its parts down in one
      // request. Fetching parts separately would be a second round trip
      // per species, on a connection this app assumes is poor.
      // Illness LINKS come with the plant; the illness rows themselves are
      // pulled separately below. Nesting the full illness under every
      // plant would send the Sibang paragraph seven times in one response.
      var query = client
          .from('plants')
          .select('*, plant_parts(*), plant_illnesses(illness_id)');
      if (lastSyncedAt != null) {
        query = query.gt('updated_at', lastSyncedAt);
      }
      final rows = await query.order('updated_at') as List<dynamic>;
      debugPrint('[sync] rows returned by Supabase: ${rows.length}');
      final db = await LocalDatabase.instance.database;
      // Two passes: every changed species' text first — names,
      // descriptions, illnesses, parts — then the photos and 3D models.
      //
      // It used to be one pass, a species' text saved only once its photo
      // and 3D model had downloaded. On a slow connection one large model
      // held up every species after it: a scan could recognise a plant
      // the phone had no information on yet, and if the splash stopped
      // waiting, the Library stayed empty until the very end. The text is
      // a few kilobytes and is all saved within a second or two.

      // Species that came down in this pull, so the file pass doesn't
      // count them as updated a second time.
      final pulledIds = <int>{};

      String? newestUpdatedAt = lastSyncedAt;

      for (final raw in rows) {
        final row = Map<String, dynamic>.from(raw as Map);
        var record = PlantRecord.fromSupabase(row);
        final previous = _byMatchKey[record.matchKey];
        final updatedAtStr = row['updated_at'] as String;

        // An admin deactivated this species. A hard DELETE in Supabase
        // would never reach here at all — a removed row simply stops
        // appearing in query results, so every device that already synced
        // it would show it forever with no way to be told otherwise. The
        // soft flag is what makes removal something a device can learn
        // about, and this branch is what acts on it.
        if (!record.isActive) {
          debugPrint(
              '[sync] DEACTIVATED ${record.scientificName} — removing locally');
          await db.delete('plants', where: 'id = ?', whereArgs: [record.id]);
          await db.delete('plant_parts',
              where: 'plant_id = ?', whereArgs: [record.id]);
          await db.delete('plant_illnesses',
              where: 'plant_id = ?', whereArgs: [record.id]);
          _byMatchKey.remove(record.matchKey);
          if (previous != null) removed++;
          changed = true;
          if (newestUpdatedAt == null ||
              updatedAtStr.compareTo(newestUpdatedAt) > 0) {
            newestUpdatedAt = updatedAtStr;
          }
          continue;
        }

        debugPrint(
          '[sync] row scientific_name=${record.scientificName} '
          'updated_at=$updatedAtStr '
          'image_path=${record.imagePath} previous.image_path=${previous?.imagePath} '
          'previous.local_image_path=${previous?.localImagePath}',
        );

        pulledIds.add(record.id);

        // Keeps the photo and 3D model already on the phone only if the
        // species still uses those same files. A new or changed one is
        // left empty for the file pass below to fetch — empty rather than
        // the old file, so that if the app closes before the new one
        // arrives, the next sync still finds it missing and fetches it,
        // instead of keeping the outdated file for good.
        record = record.copyWith(
          localImagePath: await _keptLocalPath(
            remotePath: record.imagePath,
            previousRemotePath: previous?.imagePath,
            existingLocalPath: previous?.localImagePath,
          ),
          localModelPath: await _keptLocalPath(
            remotePath: record.modelPath,
            previousRemotePath: previous?.modelPath,
            existingLocalPath: previous?.localModelPath,
          ),
        );

        await db.insert(
          'plants',
          record.toLocalRow(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );

        // Same wholesale replacement for the illness links.
        //
        // The resolved illnesses are also attached to the in-memory record
        // below. Only the link ids arrive with the plant — the names and
        // descriptions live in the separate illnesses table — so the
        // record built by fromSupabase has an empty list. Storing that
        // as-is left the Library showing no illnesses until the app was
        // launched a second time and the loader read them back from disk,
        // which looked exactly like an admin edit failing to save.
        await db.delete('plant_illnesses',
            where: 'plant_id = ?', whereArgs: [record.id]);

        final linked = <Illness>[];
        final links = row['plant_illnesses'];
        if (links is List) {
          for (final link in links) {
            final illnessId = (link as Map)['illness_id'];
            if (illnessId is! int) continue;
            await db.insert(
              'plant_illnesses',
              {'plant_id': record.id, 'illness_id': illnessId},
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
            final illness = _illnessesById[illnessId];
            if (illness != null) linked.add(illness);
          }
        }
        linked.sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
        record = record.copyWith(illnesses: linked);

        // Replace this species' parts wholesale. The server sends the
        // complete list every time, so reconciling row by row would be
        // work with no benefit — and deleting first is what makes a
        // removed part actually disappear locally.
        await db.delete('plant_parts',
            where: 'plant_id = ?', whereArgs: [record.id]);
        for (final part in record.parts) {
          await db.insert(
            'plant_parts',
            part.toLocalRow(record.id),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }

        _byMatchKey[record.matchKey] = record;
        updated++;
        changed = true;

        if (newestUpdatedAt == null || updatedAtStr.compareTo(newestUpdatedAt) > 0) {
          newestUpdatedAt = updatedAtStr;
        }
      }

      // Saved before the files arrive, and safe to be: a species whose
      // file hasn't come yet has an empty local path, which the file pass
      // of every later sync looks for.
      if (newestUpdatedAt != null) {
        await LocalDatabase.instance.setMeta(_lastSyncedAtKey, newestUpdatedAt);
      }

      final pruned = await _pruneDeleted(client, db);
      if (pruned > 0) {
        removed += pruned;
        changed = true;
      }

      // The text is in. The Library and scans get it now, not after the
      // files, which can take minutes on a slow connection.
      if (changed) notifyListeners();

      // ── the files ───────────────────────────────────────────────────
      final missing = await _findMissingFiles();
      final saved = await _repairMissingFiles(db, missing);
      if (saved.isNotEmpty) changed = true;
      // Species pulled above are already counted as updated.
      updated += saved.difference(pulledIds).length;

      return SyncResult(
        speciesUpdated: updated,
        speciesRemoved: removed,
        illnessesUpdated: illnessesChanged,
      );
    } catch (e, st) {
      // Was previously a silent catch (_) — logging now because a
      // logic bug here (bad cast, permission error, etc.) would look
      // EXACTLY like "offline" from the outside, and we've now ruled out
      // two other hypotheses without this actually being checked.
      debugPrint('[sync] FAILED: $e');
      debugPrint('$st');
      return SyncResult.failed(offline: _looksOffline(e));
    } finally {
      stopwatch.stop();
      debugPrint('[sync] finished in ${stopwatch.elapsedMilliseconds}ms, changed=$changed');
      _syncing = false;
      progress.value = null;
      if (changed) notifyListeners();
    }
  }

  /// Downloads [remotePath] from [bucket] into the app's documents
  /// directory and returns the local path to use.
  ///
  /// [previousRemotePath] is what this species' path was BEFORE this
  /// sync pulled a changed row — if it's identical to [remotePath] and
  /// the file we already downloaded for it is still on disk, this skips
  /// the network entirely. That distinction matters: `sync()` reaches
  /// this method for every row Supabase reports as changed, but a row
  /// changing doesn't mean this particular file changed — e.g. an admin
  /// only edited the description. Without this check, editing any single
  /// column on a species would silently re-download its photo and model
  /// on every sync, which is wasted bandwidth at best and, on a slow
  /// connection, was consistently the actual cause of Library photos
  /// visibly popping in after the screen had already rendered.
  ///
  /// [resizeAsImage] shrinks the downloaded file to thumbnail size before
  /// writing it to disk — set true for photos (`plant_assets`), never for
  /// `.glb` models (`ml_models`), which aren't images and would just be
  /// corrupted by this. This exists because precaching the full-size
  /// photo into Flutter's in-memory image cache turned out not to be
  /// reliable: on a lower-RAM device, Android can send Flutter a memory
  /// pressure signal at any time, and Flutter's default response is to
  /// wipe that cache — silently discarding all the precaching work and
  /// forcing a fresh, slow decode of the full-resolution camera photo the
  /// next time Library builds it. Shrinking the file itself, once, here,
  /// means even a from-scratch decode is fast enough not to matter,
  /// regardless of whatever the OS does to Flutter's cache in between.
  Future<String?> _downloadIfNeeded({
    required String bucket,
    required String? remotePath,
    required String? previousRemotePath,
    required String? existingLocalPath,
    bool resizeAsImage = false,
  }) async {
    if (remotePath == null || remotePath.isEmpty) return null;

    if (!await _needsDownload(
      remotePath: remotePath,
      previousRemotePath: previousRemotePath,
      existingLocalPath: existingLocalPath,
    )) {
      debugPrint('[sync] SKIP $bucket/$remotePath — already cached at $existingLocalPath');
      return existingLocalPath;
    }

    final units =
        resizeAsImage ? SyncProgress.photoUnits : SyncProgress.modelUnits;
    _fileStarted(units);
    try {
      return await _download(
        bucket: bucket,
        remotePath: remotePath,
        existingLocalPath: existingLocalPath,
        resizeAsImage: resizeAsImage,
      );
    } finally {
      _fileFinished(units);
    }
  }

  /// Whether [_downloadIfNeeded] would fetch [remotePath] rather than keep
  /// the copy already on the phone. Also what [sync] counts with up front,
  /// so the progress total matches the files actually fetched.
  Future<bool> _needsDownload({
    required String? remotePath,
    required String? previousRemotePath,
    required String? existingLocalPath,
  }) async {
    if (remotePath == null || remotePath.isEmpty) return false;
    return !(existingLocalPath != null &&
        remotePath == previousRemotePath &&
        await File(existingLocalPath).exists());
  }

  /// The local copy to keep for [remotePath] while saving a species' text:
  /// the existing file if it is still the species' current one, otherwise
  /// null, for the file pass to fetch.
  Future<String?> _keptLocalPath({
    required String? remotePath,
    required String? previousRemotePath,
    required String? existingLocalPath,
  }) async {
    if (remotePath == null || remotePath.isEmpty) return null;
    final needed = await _needsDownload(
      remotePath: remotePath,
      previousRemotePath: previousRemotePath,
      existingLocalPath: existingLocalPath,
    );
    return needed ? null : existingLocalPath;
  }

  Future<String?> _download({
    required String bucket,
    required String remotePath,
    required String? existingLocalPath,
    required bool resizeAsImage,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final fileName = p.basename(remotePath);
    final localPath = p.join(dir.path, bucket, fileName);
    final localFile = File(localPath);
    final stopwatch = Stopwatch()..start();

    try {
      await localFile.parent.create(recursive: true);
      var bytes = await Supabase.instance.client.storage.from(bucket).download(remotePath);
      final originalSize = bytes.length;

      if (resizeAsImage) {
        try {
          bytes = await _shrinkForThumbnail(bytes);
        } catch (e) {
          // Resize failed (corrupt/unsupported image, etc.) — fall back
          // to the original bytes rather than losing the photo entirely.
          debugPrint('[sync] RESIZE FAILED for $bucket/$remotePath: $e');
        }
      }

      // Note: resized bytes are always PNG-encoded regardless of the
      // original file's extension (e.g. a `.jpg` on disk may contain PNG
      // bytes after this). Harmless — Flutter's image decoder sniffs the
      // actual format from file content, not the extension — just worth
      // knowing if you ever inspect these files directly.
      await localFile.writeAsBytes(bytes);
      debugPrint(
        '[sync] DOWNLOADED $bucket/$remotePath ($originalSize → ${bytes.length} bytes) '
        'in ${stopwatch.elapsedMilliseconds}ms',
      );
      return localPath;
    } catch (e) {
      // Keep whatever was already cached rather than losing the last
      // known-good copy over a transient network failure.
      debugPrint('[sync] DOWNLOAD FAILED for $bucket/$remotePath: $e');
      if (existingLocalPath != null) return existingLocalPath;
      return await localFile.exists() ? localPath : null;
    }
  }

  /// Decodes [bytes] and re-encodes it capped at [maxDimension] on its
  /// longest side, preserving aspect ratio. Uses `dart:ui` directly (no
  /// extra package) since Flutter's own image codec already supports
  /// decoding straight to a smaller target size — it doesn't fully
  /// decode at full resolution first, so this is fast even for a large
  /// source photo.
  Future<Uint8List> _shrinkForThumbnail(Uint8List bytes, {int maxDimension = 800}) async {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: maxDimension);
    final frame = await codec.getNextFrame();
    final byteData = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) {
      throw StateError('toByteData returned null');
    }
    return byteData.buffer.asUint8List();
  }
}

/// Whether a sync failure looks like no connection rather than a bug.
///
/// Matters for what the user is told: "no connection" is an ordinary state
/// for an app built to work offline, while any other failure is something
/// worth a different message. The network errors arrive wrapped in
/// different types depending on where they surface — the socket, the HTTP
/// client, or Supabase — so the type is checked first and the text second.
bool _looksOffline(Object error) {
  if (error is SocketException ||
      error is TimeoutException ||
      error is HandshakeException) {
    return true;
  }
  final text = error.toString();
  return text.contains('SocketException') ||
      text.contains('Failed host lookup') ||
      text.contains('ClientException') ||
      text.contains('Connection refused') ||
      text.contains('Network is unreachable');
}

/// What one sync did, phrased for the person who asked for it.
class SyncResult {
  final int speciesUpdated;
  final int speciesRemoved;
  final bool illnessesUpdated;
  final bool failed;
  final bool offline;

  const SyncResult({
    this.speciesUpdated = 0,
    this.speciesRemoved = 0,
    this.illnessesUpdated = false,
  })  : failed = false,
        offline = false;

  const SyncResult.failed({required this.offline})
      : speciesUpdated = 0,
        speciesRemoved = 0,
        illnessesUpdated = false,
        failed = true;

  bool get changedAnything =>
      speciesUpdated > 0 || speciesRemoved > 0 || illnessesUpdated;

  String get message {
    if (offline) return 'No connection — showing saved plants';
    if (failed) return "Couldn't refresh — showing saved plants";

    final parts = <String>[
      // "species" is the same singular and plural, which conveniently
      // means no pluralisation logic for the most common line.
      if (speciesUpdated > 0) '$speciesUpdated species updated',
      if (speciesRemoved > 0) '$speciesRemoved removed',
    ];
    if (parts.isNotEmpty) return parts.join(', ');
    if (illnessesUpdated) return 'Illness details updated';
    return 'Library is up to date';
  }
}

/// How far a running [SpeciesRepository.sync] has got — what the splash
/// screen's bar shows on a first run, while every photo and 3D model is
/// downloaded.
///
/// Measured in weighted units rather than files: a 3D model is several
/// times the size of a photo, so forty photos and five models are not
/// forty-five equal steps. Supabase's storage downloads report no bytes
/// received, so a file's weight is the closest the bar can get to how
/// much is left.
class SyncProgress {
  /// What one photo counts for. The original is downloaded and shrunk on
  /// the phone, so this is the size of the upload, not the thumbnail.
  static const photoUnits = 1;

  /// What one `.glb` 3D model counts for.
  static const modelUnits = 4;

  /// False while Supabase is still being asked what changed, before the
  /// total is known.
  final bool counted;

  final int filesDone;
  final int filesTotal;
  final int unitsDone;
  final int unitsTotal;

  /// The weight of the file downloading right now; 0 between files.
  final int unitsInFlight;

  const SyncProgress({
    required this.counted,
    required this.filesDone,
    required this.filesTotal,
    required this.unitsDone,
    required this.unitsTotal,
    this.unitsInFlight = 0,
  });

  static const checking = SyncProgress(
    counted: false,
    filesDone: 0,
    filesTotal: 0,
    unitsDone: 0,
    unitsTotal: 0,
  );
}

/// A species with a file in Supabase that isn't on the phone.
class _MissingFiles {
  final PlantRecord record;
  final bool photo;
  final bool model;

  const _MissingFiles(this.record, this.photo, this.model);
}