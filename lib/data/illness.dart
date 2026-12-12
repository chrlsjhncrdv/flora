/// A folk illness from Cerio (2020), and the plants that treat it.
///
/// Its own entity rather than text on the plant row: what Sibang is does
/// not change depending on which of the seven plants treats it. Stored per
/// plant, the same paragraph would be duplicated seven times.
///
/// It also drives the Library's categories, which is the stricter reason
/// for the table. The source paper spells several illnesses two ways —
/// Nasibugan / Nasibogan, Surep / Surip — so categories built by matching
/// text would split one illness into two, each listing different plants.
class Illness {
  final int id;
  final String name;

  /// Spelling variants from the paper, so searching one finds the other.
  final String? alsoKnownAs;

  final String description;

  /// Display order in the Library's category row, set by the admin.
  final int sortOrder;

  const Illness({
    required this.id,
    required this.name,
    this.alsoKnownAs,
    this.description = '',
    this.sortOrder = 0,
  });

  factory Illness.fromSupabase(Map<String, dynamic> row) => Illness(
        id: (row['id'] as num).toInt(),
        name: (row['name'] as String?) ?? '',
        alsoKnownAs: row['also_known_as'] as String?,
        description: (row['description'] as String?) ?? '',
        sortOrder: (row['sort_order'] as num?)?.toInt() ?? 0,
      );

  factory Illness.fromLocalRow(Map<String, dynamic> row) => Illness(
        id: row['id'] as int,
        name: row['name'] as String,
        alsoKnownAs: row['also_known_as'] as String?,
        description: (row['description'] as String?) ?? '',
        sortOrder: row['sort_order'] as int? ?? 0,
      );

  Map<String, dynamic> toLocalRow() => {
        'id': id,
        'name': name,
        'also_known_as': alsoKnownAs,
        'description': description,
        'sort_order': sortOrder,
      };

  @override
  bool operator ==(Object other) => other is Illness && other.id == id;

  @override
  int get hashCode => id.hashCode;
}