import 'dart:convert';
import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

part 'database.g.dart';

/// Collections (2 €, verres, autres objets…)
@DataClassName('Collection')
class Collections extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withDefault(const Constant('Ma Collection'))();
  TextColumn get currency => text().withDefault(const Constant('EUR'))();

  /// Valeur faciale d'un exemplaire, en centimes (0 = pas de valeur faciale).
  IntColumn get faceValueCents => integer().withDefault(const Constant(200))();
  TextColumn get coverImagePath => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

/// Fiches (références du catalogue ou objets personnalisés)
@DataClassName('CatalogItem')
class CatalogItems extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get collectionId =>
      integer().references(Collections, #id, onDelete: KeyAction.cascade)();
  TextColumn get externalCode => text()(); // ex : "pdf-15"
  TextColumn get category => text().withDefault(const Constant('Commémorative'))();
  TextColumn get country => text()();
  IntColumn get year => integer()();
  TextColumn get theme => text()();
  TextColumn get mintDetails => text().withDefault(const Constant(''))();
  IntColumn get estLowCents => integer().withDefault(const Constant(250))();
  IntColumn get estHighCents => integer().withDefault(const Constant(450))();
  TextColumn get assetImagePath => text().withDefault(const Constant(''))();
  TextColumn get localImagePath => text().nullable()();
  TextColumn get localImageBackPath => text().nullable()(); // revers
  BoolColumn get isLocked => boolean().withDefault(const Constant(false))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
}

/// Exemplaires physiques détenus (1 UNC + 1 CIR possibles pour une même fiche)
@DataClassName('ItemCopy')
class ItemCopies extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get itemId =>
      integer().references(CatalogItems, #id, onDelete: KeyAction.cascade)();
  TextColumn get grade => text().withDefault(const Constant('UNC'))(); // CIR, UNC, BU, BE

  /// null = prix d'achat inconnu (ne compte pas dans le coût d'achat)
  IntColumn get purchasePriceCents => integer().nullable()();

  /// null = valeur calculée à partir de la fourchette de la fiche et de l'état
  IntColumn get estimatedValueCents => integer().nullable()();
  TextColumn get storageLocation => text().withDefault(const Constant(''))();
  TextColumn get notes => text().withDefault(const Constant(''))();

  /// null = date inconnue
  DateTimeColumn get acquiredAt => dateTime().nullable()();
}

class ItemWithCopies {
  final CatalogItem item;
  final List<ItemCopy> copies;

  ItemWithCopies(this.item, this.copies);

  int get quantity => copies.length;
  bool get isOwned => copies.isNotEmpty;
  int get doublesCount => copies.length > 1 ? copies.length - 1 : 0;

  /// Somme des prix d'achat CONNUS
  int get knownPurchaseCents =>
      copies.fold(0, (s, c) => s + (c.purchasePriceCents ?? 0));
  int get unknownPriceCopies =>
      copies.where((c) => c.purchasePriceCents == null).length;

  /// Barème par défaut : CIR = bas de fourchette, UNC = milieu, BU/BE = haut.
  /// Un exemplaire peut avoir sa propre valeur (estimatedValueCents).
  int valueOf(ItemCopy c) {
    final override = c.estimatedValueCents;
    if (override != null) return override;
    switch (c.grade) {
      case 'CIR':
        return item.estLowCents;
      case 'UNC':
        return ((item.estLowCents + item.estHighCents) / 2).round();
      default:
        return item.estHighCents;
    }
  }

  int get totalEstimatedCents => copies.fold(0, (s, c) => s + valueOf(c));
  bool hasGrade(String grade) => copies.any((c) => c.grade == grade);
}

class CollectionStats {
  final int ownedReferences;
  final int totalReferences;
  final int totalCopies;
  final int totalDoubles;
  final int totalFaceValueCents;
  final int knownPurchaseCents;
  final int copiesWithKnownPrice;
  final int copiesWithUnknownPrice;
  final int totalEstimatedCents;

  /// Complétion calculée hors catégorie « Courante »
  final int coreOwned;
  final int coreTotal;

  const CollectionStats({
    required this.ownedReferences,
    required this.totalReferences,
    required this.totalCopies,
    required this.totalDoubles,
    required this.totalFaceValueCents,
    required this.knownPurchaseCents,
    required this.copiesWithKnownPrice,
    required this.copiesWithUnknownPrice,
    required this.totalEstimatedCents,
    required this.coreOwned,
    required this.coreTotal,
  });

  factory CollectionStats.from(List<ItemWithCopies> items, int faceValueCents) {
    int ownedRefs = 0, copies = 0, doubles = 0, purchase = 0, known = 0, unknown = 0;
    int est = 0, coreOwned = 0, coreTotal = 0;
    for (final e in items) {
      final isCore = e.item.category != 'Courante';
      if (isCore) coreTotal++;
      if (!e.isOwned) continue;
      ownedRefs++;
      if (isCore) coreOwned++;
      copies += e.quantity;
      doubles += e.doublesCount;
      purchase += e.knownPurchaseCents;
      unknown += e.unknownPriceCopies;
      known += e.quantity - e.unknownPriceCopies;
      est += e.totalEstimatedCents;
    }
    return CollectionStats(
      ownedReferences: ownedRefs,
      totalReferences: items.length,
      totalCopies: copies,
      totalDoubles: doubles,
      totalFaceValueCents: copies * faceValueCents,
      knownPurchaseCents: purchase,
      copiesWithKnownPrice: known,
      copiesWithUnknownPrice: unknown,
      totalEstimatedCents: est,
      coreOwned: coreOwned,
      coreTotal: coreTotal,
    );
  }

  double get completionPercent =>
      coreTotal == 0 ? 0.0 : (coreOwned / coreTotal) * 100.0;
}

@DriftDatabase(tables: [Collections, CatalogItems, ItemCopies])
class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(_openConnection());

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async => m.createAll(),
        onUpgrade: (m, from, to) async {
          // Migrations futures : if (from < 2) { await m.addColumn(...); }
        },
        beforeOpen: (details) async {
          // Sans cette ligne SQLite ignore les ON DELETE CASCADE.
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );

  // ---------------------------------------------------------------------
  // Catalogue initial
  // ---------------------------------------------------------------------

  /// Reconstruit (état, note) d'un exemplaire à partir du libellé du fichier
  /// d'inventaire, ex. « Circulée (capsule) », « UNC (pochette) », « TTB ».
  List<String> _gradeFromEtat(String raw) {
    final s = raw.trim().toLowerCase();
    var grade = 'UNC';
    if (s.startsWith('circ') || s.startsWith('ttb')) {
      grade = 'CIR';
    } else if (s.startsWith('bu')) {
      grade = 'BU';
    } else if (s.startsWith('be')) {
      grade = 'BE';
    }
    final notes = <String>[];
    if (s.startsWith('ttb')) notes.add('TTB');
    if (s.contains('capsule')) notes.add('Capsule');
    if (s.contains('pochette')) notes.add('Pochette');
    return [grade, notes.join(', ')];
  }

  /// Crée la collection « 2 Euros » au premier lancement.
  /// Tout est dans UNE transaction : si l'app est interrompue, rien n'est
  /// écrit et le catalogue sera recréé au lancement suivant.
  Future<void> seedInitialCatalogIfEmpty() async {
    final existing = await (select(collections)..limit(1)).get();
    if (existing.isNotEmpty) return;

    final rawJson = await rootBundle.loadString('assets/data/initial_coins.json');
    final list = (jsonDecode(rawJson) as List<dynamic>).cast<Map<String, dynamic>>();
    final catalogueRef = RegExp(r'\s*\(Catalogue p\. \d+/\d+\)');

    await transaction(() async {
      final collectionId = await into(collections).insert(
        CollectionsCompanion.insert(name: const Value('Ma Collection 2 Euros')),
      );

      final idByCode = <String, int>{};
      for (var i = 0; i < list.length; i++) {
        final map = list[i];
        final code = map['id']?.toString() ?? 'item-$i';
        final itemId = await into(catalogItems).insert(
          CatalogItemsCompanion.insert(
            collectionId: collectionId,
            externalCode: code,
            category: Value(map['categorie']?.toString() ?? 'Commémorative'),
            country: map['pays']?.toString() ?? 'Inconnu',
            year: (map['annee'] as num?)?.toInt() ?? 2026,
            theme: map['theme']?.toString() ?? '',
            mintDetails: Value((map['atelier']?.toString() ?? '').replaceAll(catalogueRef, '')),
            estLowCents: Value((((map['estBasse'] as num?) ?? 2.5) * 100).round()),
            estHighCents: Value((((map['estHaute'] as num?) ?? 4.5) * 100).round()),
            assetImagePath: Value(map['assetPath']?.toString() ?? ''),
            isLocked: Value(map['locked'] == true),
            sortOrder: Value(i),
          ),
        );
        idByCode[code] = itemId;
      }

      for (final map in list) {
        final qty = (map['qty'] as num?)?.toInt() ?? 0;
        if (qty <= 0) continue;
        final itemId = idByCode[map['id']?.toString()];
        if (itemId == null) continue;

        final segments = (map['etat']?.toString() ?? '')
            .split(' + ')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();
        final checked = (map['checked'] as Map<String, dynamic>?) ?? {};
        final fallbackGrade = ['UNC', 'CIR', 'BU', 'BE'].firstWhere(
          (g) => checked[g] == true,
          orElse: () => 'UNC',
        );

        for (var k = 0; k < qty; k++) {
          String grade = fallbackGrade;
          String note = '';
          if (segments.length == qty) {
            final parsed = _gradeFromEtat(segments[k]);
            grade = parsed[0];
            note = parsed[1];
          }
          await into(itemCopies).insert(
            ItemCopiesCompanion.insert(
              itemId: itemId,
              grade: Value(grade),
              notes: Value(note),
            ),
          );
        }
      }
    });
  }

  // ---------------------------------------------------------------------
  // Lecture temps réel
  // ---------------------------------------------------------------------

  List<ItemWithCopies> _groupRows(List<TypedResult> rows) {
    // Une Map littérale conserve l'ordre d'insertion.
    final byId = <int, ItemWithCopies>{};
    for (final row in rows) {
      final item = row.readTable(catalogItems);
      final copy = row.readTableOrNull(itemCopies);
      final entry = byId.putIfAbsent(item.id, () => ItemWithCopies(item, <ItemCopy>[]));
      if (copy != null) entry.copies.add(copy);
    }
    return byId.values.toList();
  }

  /// Fiches + exemplaires d'une collection.
  /// La jointure fait que le flux se met à jour quand l'UNE des deux tables
  /// change (indispensable pour les boutons + / −).
  Stream<List<ItemWithCopies>> watchCollectionItems(int collectionId) {
    final query = select(catalogItems).join([
      leftOuterJoin(itemCopies, itemCopies.itemId.equalsExp(catalogItems.id)),
    ])
      ..where(catalogItems.collectionId.equals(collectionId))
      ..orderBy([
        OrderingTerm.asc(catalogItems.sortOrder),
        OrderingTerm.asc(itemCopies.id),
      ]);
    return query.watch().map(_groupRows);
  }

  Stream<ItemWithCopies?> watchItem(int itemId) {
    final query = select(catalogItems).join([
      leftOuterJoin(itemCopies, itemCopies.itemId.equalsExp(catalogItems.id)),
    ])
      ..where(catalogItems.id.equals(itemId))
      ..orderBy([OrderingTerm.asc(itemCopies.id)]);
    return query.watch().map((rows) {
      final grouped = _groupRows(rows);
      return grouped.isEmpty ? null : grouped.first;
    });
  }

  Stream<Collection?> watchCollection(int id) =>
      (select(collections)..where((t) => t.id.equals(id))).watchSingleOrNull();

  Stream<List<Collection>> watchCollections() =>
      (select(collections)..orderBy([(t) => OrderingTerm.asc(t.id)])).watch();

  // ---------------------------------------------------------------------
  // Verrouillage
  // ---------------------------------------------------------------------

  Future<bool> _isLocked(int itemId) async {
    final row = await (select(catalogItems)..where((t) => t.id.equals(itemId)))
        .getSingleOrNull();
    return row?.isLocked ?? true;
  }

  Future<void> setLocked(int itemId, bool locked) =>
      (update(catalogItems)..where((t) => t.id.equals(itemId)))
          .write(CatalogItemsCompanion(isLocked: Value(locked)));

  /// Verrouille toutes les fiches possédées (une seule requête SQL).
  Future<int> lockAllOwned(int collectionId) {
    final owned = selectOnly(itemCopies, distinct: true)
      ..addColumns([itemCopies.itemId]);
    return (update(catalogItems)
          ..where((t) =>
              t.collectionId.equals(collectionId) &
              t.isLocked.equals(false) &
              t.id.isInQuery(owned)))
        .write(const CatalogItemsCompanion(isLocked: Value(true)));
  }

  Future<int> unlockAll(int collectionId) {
    return (update(catalogItems)
          ..where((t) => t.collectionId.equals(collectionId) & t.isLocked.equals(true)))
        .write(const CatalogItemsCompanion(isLocked: Value(false)));
  }

  // ---------------------------------------------------------------------
  // Exemplaires (toutes ces méthodes respectent le verrou)
  // ---------------------------------------------------------------------

  /// Ajoute (delta > 0) ou retire (delta < 0, les plus récents d'abord).
  /// Retourne les exemplaires retirés (pour « Annuler »), ou null si la fiche
  /// est verrouillée.
  Future<List<ItemCopy>?> changeQuantity(int itemId, int delta, {String grade = 'UNC'}) async {
    if (await _isLocked(itemId)) return null;
    final removed = <ItemCopy>[];
    await transaction(() async {
      if (delta > 0) {
        for (var i = 0; i < delta; i++) {
          await into(itemCopies).insert(
            ItemCopiesCompanion.insert(itemId: itemId, grade: Value(grade)),
          );
        }
      } else if (delta < 0) {
        final newest = await (select(itemCopies)
              ..where((t) => t.itemId.equals(itemId))
              ..orderBy([(t) => OrderingTerm.desc(t.id)])
              ..limit(-delta))
            .get();
        for (final cp in newest) {
          await (delete(itemCopies)..where((t) => t.id.equals(cp.id))).go();
          removed.add(cp);
        }
      }
    });
    return removed;
  }

  /// Réinsère des exemplaires retirés (bouton « Annuler »).
  Future<void> restoreCopies(int itemId, List<ItemCopy> copies) async {
    if (await _isLocked(itemId)) return;
    await transaction(() async {
      for (final cp in copies) {
        await into(itemCopies).insert(
          ItemCopiesCompanion.insert(
            itemId: itemId,
            grade: Value(cp.grade),
            purchasePriceCents: Value(cp.purchasePriceCents),
            estimatedValueCents: Value(cp.estimatedValueCents),
            storageLocation: Value(cp.storageLocation),
            notes: Value(cp.notes),
            acquiredAt: Value(cp.acquiredAt),
          ),
        );
      }
    });
  }

  Future<bool> updateCopy(
    ItemCopy cp, {
    required String grade,
    int? purchasePriceCents,
    int? estimatedValueCents,
    required String storageLocation,
    required String notes,
    DateTime? acquiredAt,
  }) async {
    if (await _isLocked(cp.itemId)) return false;
    await (update(itemCopies)..where((t) => t.id.equals(cp.id))).write(
      ItemCopiesCompanion(
        grade: Value(grade),
        purchasePriceCents: Value(purchasePriceCents),
        estimatedValueCents: Value(estimatedValueCents),
        storageLocation: Value(storageLocation),
        notes: Value(notes),
        acquiredAt: Value(acquiredAt),
      ),
    );
    return true;
  }

  Future<bool> deleteCopy(ItemCopy cp) async {
    if (await _isLocked(cp.itemId)) return false;
    await (delete(itemCopies)..where((t) => t.id.equals(cp.id))).go();
    return true;
  }

  Future<bool> updateItemEstimates(int itemId, int lowCents, int highCents) async {
    if (await _isLocked(itemId)) return false;
    await (update(catalogItems)..where((t) => t.id.equals(itemId))).write(
      CatalogItemsCompanion(
        estLowCents: Value(lowCents),
        estHighCents: Value(highCents),
      ),
    );
    return true;
  }


  /// Ajoute une fiche personnalisée (+ ses éventuels exemplaires initiaux).
  Future<int> addCustomItem({
    required int collectionId,
    required String category,
    required String country,
    required int year,
    required String theme,
    required String mintDetails,
    required int estLowCents,
    required int estHighCents,
    String? localImagePath,
    bool isLocked = true,
    int initialQty = 1,
    String initialGrade = 'UNC',
    int? initialPurchaseCents,
    String initialLocation = '',
  }) async {
    return transaction(() async {
      final minSortRow = await (select(catalogItems)
            ..where((t) => t.collectionId.equals(collectionId))
            ..orderBy([(t) => OrderingTerm.asc(t.sortOrder)])
            ..limit(1))
          .getSingleOrNull();
      final nextSort = (minSortRow?.sortOrder ?? 0) - 1;
      final code = 'custom-${DateTime.now().millisecondsSinceEpoch}';
      final itemId = await into(catalogItems).insert(
        CatalogItemsCompanion.insert(
          collectionId: collectionId,
          externalCode: code,
          category: Value(category),
          country: country.trim(),
          year: year,
          theme: theme.trim(),
          mintDetails: Value(mintDetails.trim()),
          estLowCents: Value(estLowCents),
          estHighCents: Value(estHighCents),
          localImagePath: Value(localImagePath),
          isLocked: Value(isLocked),
          sortOrder: Value(nextSort),
        ),
      );
      for (var i = 0; i < initialQty; i++) {
        await into(itemCopies).insert(
          ItemCopiesCompanion.insert(
            itemId: itemId,
            grade: Value(initialGrade),
            purchasePriceCents: Value(initialPurchaseCents),
            storageLocation: Value(initialLocation.trim()),
          ),
        );
      }
      return itemId;
    });
  }

  Future<bool> updateItemPhoto(int itemId, String? localImagePath) async {
    if (await _isLocked(itemId)) return false;
    await (update(catalogItems)..where((t) => t.id.equals(itemId))).write(
      CatalogItemsCompanion(localImagePath: Value(localImagePath)),
    );
    return true;
  }

  // ---------------------------------------------------------------------
  // Collections
  // ---------------------------------------------------------------------

  Future<void> renameCollection(int collectionId, String newName) async {
    final clean = newName.trim().isEmpty ? 'Ma Collection' : newName.trim();
    await (update(collections)..where((t) => t.id.equals(collectionId)))
        .write(CollectionsCompanion(name: Value(clean)));
  }

  /// Supprime TOUT (utilisé par « Tout remplacer » lors d'une restauration).
  Future<void> deleteAllData() async {
    await transaction(() async {
      await delete(itemCopies).go();
      await delete(catalogItems).go();
      await delete(collections).go();
    });
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, 'colecto_2euros.sqlite'));
    return NativeDatabase.createInBackground(file);
  });
}
