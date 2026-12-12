import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

/// Thin wrapper around the on-device SQLite database that mirrors the
/// `plants` table in Supabase, plus a small key/value table for sync
/// bookkeeping.
///
/// This is what makes the app usable with no network at all: every
/// screen reads from here (via `SpeciesRepository`'s in-memory cache),
/// never from Supabase directly. `SpeciesRepository.sync()` is the only
/// thing that writes to it from a network response.
class LocalDatabase {
  LocalDatabase._();
  static final LocalDatabase instance = LocalDatabase._();

  static const _dbName = 'flora.db';

  /// Bumped 1 → 2 for the admin-panel columns: `detection_class`,
  /// `is_active`, and the nine 3D-framing values.
  ///
  /// The bump is the important part. Every device that has already run
  /// this app has a version-1 table on disk, and `onCreate` does NOT run
  /// again for them — so without [_migrateToV2] their table would keep
  /// the old column set while `PlantRecord.toLocalRow()` tried to insert
  /// the new one, and every write would fail with "no such column". The
  /// failure would surface as sync silently doing nothing, which is the
  /// hardest kind of bug to attribute.
  /// v5 adds the medicinal columns to `plants`. v4 added the illness
  /// tables but not these, so every sync insert failed on an unknown
  /// column and the cache silently stopped updating.
  static const _dbVersion = 5;

  /// Columns added in v2, as `name TYPE` pairs. Used by both [onCreate]
  /// and the upgrade path so the two can't disagree about the schema.
  static const _v2Columns = <String>[
    'detection_class TEXT',
    'is_active INTEGER NOT NULL DEFAULT 1',
    'default_orbit TEXT',
    'default_target TEXT',
    'max_radius TEXT',
    'part1_orbit TEXT',
    'part1_target TEXT',
    'part2_orbit TEXT',
    'part2_target TEXT',
    'part3_orbit TEXT',
    'part3_target TEXT',
  ];

  /// Added in v5, alongside the medicinal scope. Listed separately so the
  /// same definitions serve both the fresh-install CREATE and the ALTER
  /// path for a device upgrading in place — the two drifting apart is what
  /// caused this table to be missing them in the first place.
  static const _v5Columns = <String>[
    'traditional_medical_use TEXT',
    'plant_part_used TEXT',
    'growth_form TEXT',
  ];

  /// Mirrors `public.plant_parts`. The parts of a species used to be six
  /// columns on the plants row; they are rows here now, which is what
  /// removes the three-part ceiling.
  static const _plantPartsTable = '''
    CREATE TABLE IF NOT EXISTS plant_parts (
      id INTEGER PRIMARY KEY,
      plant_id INTEGER NOT NULL,
      display_order INTEGER NOT NULL,
      label TEXT NOT NULL,
      description TEXT NOT NULL,
      camera_orbit TEXT,
      camera_target TEXT
    )
  ''';

  /// Mirrors `public.illnesses`. Small — eighteen rows — and pulled whole
  /// on every sync rather than incrementally, because an admin correcting
  /// a description does not touch any plant row and so would otherwise
  /// never reach a device.
  static const _illnessesTable = '''
    CREATE TABLE IF NOT EXISTS illnesses (
      id INTEGER PRIMARY KEY,
      name TEXT NOT NULL,
      also_known_as TEXT,
      description TEXT NOT NULL DEFAULT '',
      sort_order INTEGER NOT NULL DEFAULT 0
    )
  ''';

  /// Mirrors `public.plant_illnesses`. Many-to-many: Pasma is treated by
  /// ten plants, and one plant may treat five illnesses.
  static const _plantIllnessesTable = '''
    CREATE TABLE IF NOT EXISTS plant_illnesses (
      plant_id INTEGER NOT NULL,
      illness_id INTEGER NOT NULL,
      PRIMARY KEY (plant_id, illness_id)
    )
  ''';

  Database? _db;

  Future<Database> get database async {
    final existing = _db;
    if (existing != null) return existing;
    final opened = await _open();
    _db = opened;
    return opened;
  }

  Future<Database> _open() async {
    final dir = await getApplicationDocumentsDirectory();
    final path = p.join(dir.path, _dbName);
    return openDatabase(
      path,
      version: _dbVersion,
      onCreate: (db, version) async {
        // Column names match the Supabase `plants` table 1:1 so
        // `PlantRecord.fromSupabase` and `PlantRecord.fromLocalRow` can
        // share the same field list. `local_image_path` /
        // `local_model_path` are local-only — absolute on-device paths to
        // whatever was last downloaded from the `plant_assets` bucket.
        //
        // SQLite has no boolean type; `is_active` is INTEGER 0/1.
        await db.execute('''
          CREATE TABLE plants (
            id INTEGER PRIMARY KEY,
            common_name TEXT NOT NULL,
            scientific_name TEXT NOT NULL,
            conservation_status TEXT NOT NULL,
            description TEXT NOT NULL,
            habitat_info TEXT NOT NULL,
            ecological_importance TEXT NOT NULL,
            image_path TEXT,
            model_path TEXT,
            part1_label TEXT,
            part1_description TEXT,
            part2_label TEXT,
            part2_description TEXT,
            part3_label TEXT,
            part3_description TEXT,
            local_image_path TEXT,
            local_model_path TEXT,
            updated_at TEXT NOT NULL,
            ${_v2Columns.join(',\n            ')},
            ${_v5Columns.join(',\n            ')}
          )
        ''');
        await db.execute(
          'CREATE UNIQUE INDEX idx_plants_scientific_name ON plants (scientific_name)',
        );
        await db.execute(_plantPartsTable);
        await db.execute(_illnessesTable);
        await db.execute(_plantIllnessesTable);
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_plant_illnesses_illness '
          'ON plant_illnesses (illness_id)',
        );
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_plant_parts_plant_id '
          'ON plant_parts (plant_id)',
        );
        await db.execute('''
          CREATE TABLE sync_meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) await _migrateToV2(db);
        if (oldVersion < 3) await _migrateToV3(db);
        if (oldVersion < 4) await _migrateToV4(db);
        if (oldVersion < 5) await _migrateToV5(db);
      },
    );
  }

  /// Adds the v2 columns to an existing table.
  ///
  /// Each ALTER is wrapped individually rather than run as one batch: if
  /// a device somehow already has one of these columns (a half-applied
  /// upgrade, a beta build), that single statement fails and the rest
  /// still apply. Failing the whole migration over one duplicate column
  /// would leave the table permanently stuck at v1 with no way forward.
  static Future<void> _migrateToV2(Database db) async {
    for (final column in _v2Columns) {
      try {
        await db.execute('ALTER TABLE plants ADD COLUMN $column');
      } catch (_) {
        // Column already present — fine.
      }
    }
  }

  /// Adds the parts table to an existing database.
  ///
  /// Deliberately does NOT backfill from the old part1_/part2_/part3_
  /// columns. Those are already stale on a device that has not synced
  /// since the server-side migration, and the next sync brings the real
  /// rows down anyway — copying them here would only risk resurrecting
  /// values an admin has since changed.
  static Future<void> _migrateToV3(Database db) async {
    await db.execute(_plantPartsTable);
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_plant_parts_plant_id '
      'ON plant_parts (plant_id)',
    );
    // Force the next sync to be a full pull so every species arrives with
    // its parts, rather than only those an admin happens to edit later.
    await db.delete('sync_meta', where: 'key = ?',
        whereArgs: ['plants_last_synced_at']);
  }

  /// Adds the illness tables to an existing database.
  ///
  /// Clears the sync watermark for the same reason v3 did: without a full
  /// pull, only species an admin happens to edit later would ever get
  /// their illness links, and every other plant would sit in the Library
  /// under no category at all.
  static Future<void> _migrateToV4(Database db) async {
    await db.execute(_illnessesTable);
    await db.execute(_plantIllnessesTable);
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_plant_illnesses_illness '
      'ON plant_illnesses (illness_id)',
    );
    await db.delete('sync_meta', where: 'key = ?',
        whereArgs: ['plants_last_synced_at']);
  }

  /// Adds the medicinal columns to an existing `plants` table.
  ///
  /// The legacy description / habit_info / ecological_importance columns
  /// are left in place rather than dropped. SQLite cannot drop a column
  /// without rebuilding the whole table, and they are harmless once
  /// nothing reads them — PlantRecord.toLocalRow writes empty strings to
  /// satisfy their NOT NULL declarations.
  static Future<void> _migrateToV5(Database db) async {
    for (final column in _v5Columns) {
      // No IF NOT EXISTS for ADD COLUMN in SQLite, and a device that got
      // half way through an earlier attempt would already have some.
      try {
        await db.execute('ALTER TABLE plants ADD COLUMN $column');
      } catch (_) {
        // Already present — nothing to do.
      }
    }

    // Every sync since the medicinal columns landed has been failing, so
    // whatever is cached is stale or partial. Force a full re-pull.
    await db.delete('sync_meta', where: 'key = ?',
        whereArgs: ['plants_last_synced_at']);
  }

  Future<String?> getMeta(String key) async {
    final db = await database;
    final rows = await db.query('sync_meta', where: 'key = ?', whereArgs: [key]);
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  Future<void> setMeta(String key, String value) async {
    final db = await database;
    await db.insert(
      'sync_meta',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}