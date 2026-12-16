import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'database.dart';

/// Version du format de sauvegarde (à incrémenter si le JSON change).
const int kBackupFormatVersion = 2;
const String kBackupFormatName = 'colecto-backup';

class RestoreResult {
  final int collections;
  final int items;
  final int copies;
  final int? firstCollectionId;
  const RestoreResult(this.collections, this.items, this.copies, this.firstCollectionId);
}

/// 2026-12-16 ou 2026-12-16_1530
String _dateTag(DateTime d, {bool withTime = false}) {
  String two(int n) => n.toString().padLeft(2, '0');
  final day = '${d.year}-${two(d.month)}-${two(d.day)}';
  return withTime ? '${day}_${two(d.hour)}${two(d.minute)}' : day;
}

class BackupService {
  final AppDatabase db;
  BackupService(this.db);

  // -----------------------------------------------------------------------
  // Export ZIP (toutes les collections + photos personnelles)
  // -----------------------------------------------------------------------

  Future<File> exportFullZip() async {
    final cols = await db.select(db.collections).get();
    final allItems = await db.select(db.catalogItems).get();
    final allCopies = await db.select(db.itemCopies).get();

    final archive = Archive();
    var photoCounter = 0;

    Future<String?> addPhoto(String? path) async {
      if (path == null) return null;
      final f = File(path);
      if (!await f.exists()) return null;
      final data = await f.readAsBytes();
      final name = '${photoCounter++}_${p.basename(path)}';
      archive.addFile(ArchiveFile('photos/$name', data.length, data));
      return name;
    }

    final collectionsJson = <Map<String, dynamic>>[];
    for (final col in cols) {
      final itemsJson = <Map<String, dynamic>>[];
      for (final it in allItems.where((i) => i.collectionId == col.id)) {
        final copies = allCopies.where((c) => c.itemId == it.id).toList();
        itemsJson.add({
          'externalCode': it.externalCode,
          'category': it.category,
          'country': it.country,
          'year': it.year,
          'theme': it.theme,
          'mintDetails': it.mintDetails,
          'estLowCents': it.estLowCents,
          'estHighCents': it.estHighCents,
          'assetImagePath': it.assetImagePath,
          'photoFile': await addPhoto(it.localImagePath),
          'photoBackFile': await addPhoto(it.localImageBackPath),
          'isLocked': it.isLocked,
          'sortOrder': it.sortOrder,
          'copies': copies
              .map((cp) => {
                    'grade': cp.grade,
                    'purchasePriceCents': cp.purchasePriceCents,
                    'estimatedValueCents': cp.estimatedValueCents,
                    'storageLocation': cp.storageLocation,
                    'notes': cp.notes,
                    'acquiredAt': cp.acquiredAt?.toIso8601String(),
                  })
              .toList(),
        });
      }
      collectionsJson.add({
        'name': col.name,
        'currency': col.currency,
        'faceValueCents': col.faceValueCents,
        'createdAt': col.createdAt.toIso8601String(),
        'coverFile': await addPhoto(col.coverImagePath),
        'items': itemsJson,
      });
    }

    final jsonBytes = utf8.encode(jsonEncode({
      'format': kBackupFormatName,
      'schemaVersion': kBackupFormatVersion,
      'exportedAt': DateTime.now().toIso8601String(),
      'collections': collectionsJson,
    }));
    archive.addFile(ArchiveFile('collection_data.json', jsonBytes.length, jsonBytes));

    final zipBytes = ZipEncoder().encode(archive)!;
    final tempDir = await getTemporaryDirectory();
    final dateTag = _dateTag(DateTime.now(), withTime: true);
    final file = File(p.join(tempDir.path, 'sauvegarde_colecto_$dateTag.zip'));
    await file.writeAsBytes(zipBytes, flush: true);
    return file;
  }

  /// Propose à l'utilisateur de choisir un dossier (sélecteur système).
  Future<String?> saveToFolder(File zip) async {
    final bytes = await zip.readAsBytes();
    return FilePicker.platform.saveFile(
      dialogTitle: 'Enregistrer la sauvegarde',
      fileName: p.basename(zip.path),
      bytes: bytes,
    );
  }

  // -----------------------------------------------------------------------
  // Restauration
  // -----------------------------------------------------------------------

  int? _int(Object? v) => (v as num?)?.toInt();

  /// Restaure une sauvegarde. replaceAll = true efface d'abord toutes les
  /// données actuelles ; sinon les collections sont AJOUTÉES.
  /// Lève une FormatException avec un message lisible si le fichier est invalide.
  Future<RestoreResult> restoreFromZip(File zipFile, {required bool replaceAll}) async {
    Archive? decoded;
    try {
      decoded = ZipDecoder().decodeBytes(await zipFile.readAsBytes());
    } catch (_) {
      decoded = null;
    }
    if (decoded == null) {
      throw const FormatException('Ce fichier n’est pas une archive ZIP valide.');
    }
    final archive = decoded;

    ArchiveFile? jsonEntry;
    final photos = <String, ArchiveFile>{};
    for (final f in archive.files) {
      if (!f.isFile) continue;
      if (f.name == 'collection_data.json') jsonEntry = f;
      if (f.name.startsWith('photos/')) photos[f.name.substring(7)] = f;
    }
    if (jsonEntry == null) {
      throw const FormatException('Sauvegarde invalide : collection_data.json introuvable.');
    }

    Map<String, dynamic>? parsed;
    try {
      parsed = jsonDecode(utf8.decode(jsonEntry.content as List<int>)) as Map<String, dynamic>;
    } catch (_) {
      parsed = null;
    }
    if (parsed == null) {
      throw const FormatException('Sauvegarde illisible (JSON invalide).');
    }
    final data = parsed;
    if (data['format'] != kBackupFormatName) {
      throw const FormatException('Ce fichier n’est pas une sauvegarde Colecto.');
    }
    final version = _int(data['schemaVersion']) ?? 0;
    if (version > kBackupFormatVersion) {
      throw const FormatException(
          'Sauvegarde créée par une version plus récente de l’application. Mettez l’application à jour.');
    }
    if (version < 2) {
      throw const FormatException('Format de sauvegarde trop ancien.');
    }

    final docs = await getApplicationDocumentsDirectory();
    final photosDir = Directory(p.join(docs.path, 'photos'));
    await photosDir.create(recursive: true);
    final stamp = DateTime.now().millisecondsSinceEpoch;

    Future<String?> extractPhoto(Object? fileName) async {
      if (fileName is! String) return null;
      final entry = photos[fileName];
      if (entry == null) return null;
      final target = File(p.join(photosDir.path, 'r${stamp}_${p.basename(fileName)}'));
      await target.writeAsBytes(entry.content as List<int>, flush: true);
      return target.path;
    }

    // Les photos sont écrites avant la transaction ; en cas d'échec ce sont
    // de simples fichiers orphelins, sans conséquence sur la base.
    final cols = (data['collections'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>();
    final prepared = <Map<String, dynamic>>[];
    for (final c in cols) {
      final items = <Map<String, dynamic>>[];
      for (final raw in (c['items'] as List<dynamic>? ?? const [])) {
        final it = Map<String, dynamic>.from(raw as Map);
        it['_photo'] = await extractPhoto(it['photoFile']);
        it['_photoBack'] = await extractPhoto(it['photoBackFile']);
        items.add(it);
      }
      final col = Map<String, dynamic>.from(c);
      col['_cover'] = await extractPhoto(c['coverFile']);
      col['items'] = items;
      prepared.add(col);
    }

    int nCols = 0, nItems = 0, nCopies = 0;
    int? firstId;
    await db.transaction(() async {
      if (replaceAll) await db.deleteAllData();
      for (final c in prepared) {
        final colId = await db.into(db.collections).insert(
              CollectionsCompanion.insert(
                name: Value(c['name']?.toString() ?? 'Collection restaurée'),
                currency: Value(c['currency']?.toString() ?? 'EUR'),
                faceValueCents: Value(_int(c['faceValueCents']) ?? 200),
                coverImagePath: Value(c['_cover'] as String?),
              ),
            );
        firstId ??= colId;
        nCols++;
        for (final it in (c['items'] as List<Map<String, dynamic>>)) {
          final itemId = await db.into(db.catalogItems).insert(
                CatalogItemsCompanion.insert(
                  collectionId: colId,
                  externalCode: it['externalCode']?.toString() ?? '',
                  category: Value(it['category']?.toString() ?? 'Commémorative'),
                  country: it['country']?.toString() ?? '',
                  year: _int(it['year']) ?? 0,
                  theme: it['theme']?.toString() ?? '',
                  mintDetails: Value(it['mintDetails']?.toString() ?? ''),
                  estLowCents: Value(_int(it['estLowCents']) ?? 250),
                  estHighCents: Value(_int(it['estHighCents']) ?? 450),
                  assetImagePath: Value(it['assetImagePath']?.toString() ?? ''),
                  localImagePath: Value(it['_photo'] as String?),
                  localImageBackPath: Value(it['_photoBack'] as String?),
                  isLocked: Value(it['isLocked'] == true),
                  sortOrder: Value(_int(it['sortOrder']) ?? 0),
                ),
              );
          nItems++;
          for (final cp in (it['copies'] as List<dynamic>? ?? const [])) {
            final m = cp as Map<String, dynamic>;
            await db.into(db.itemCopies).insert(
                  ItemCopiesCompanion.insert(
                    itemId: itemId,
                    grade: Value(m['grade']?.toString() ?? 'UNC'),
                    purchasePriceCents: Value(_int(m['purchasePriceCents'])),
                    estimatedValueCents: Value(_int(m['estimatedValueCents'])),
                    storageLocation: Value(m['storageLocation']?.toString() ?? ''),
                    notes: Value(m['notes']?.toString() ?? ''),
                    acquiredAt: Value(m['acquiredAt'] == null
                        ? null
                        : DateTime.tryParse(m['acquiredAt'].toString())),
                  ),
                );
            nCopies++;
          }
        }
      }
    });
    return RestoreResult(nCols, nItems, nCopies, firstId);
  }

  // -----------------------------------------------------------------------
  // Export CSV (Excel français : UTF-8 avec BOM, séparateur « ; »)
  // -----------------------------------------------------------------------

  /// Entre guillemets + neutralise les formules (=, +, -, @) pour Excel.
  String _cell(String v) {
    var s = v;
    if (s.isNotEmpty && '=+-@'.contains(s[0])) s = "'$s";
    return '"${s.replaceAll('"', '""')}"';
  }

  String _num(int cents) => (cents / 100.0).toStringAsFixed(2).replaceAll('.', ',');

  /// missing = false : liste des pièces possédées ; true : liste des manquantes
  /// (pratique à emporter en brocante).
  Future<File> exportCsv(String collectionName, List<ItemWithCopies> items,
      {required bool missing}) async {
    final sb = StringBuffer('\uFEFF');
    if (missing) {
      sb.write('Pays;Année;Catégorie;Thème;Détails\r\n');
      for (final e in items.where((e) => !e.isOwned)) {
        final it = e.item;
        sb.write([
          _cell(it.country),
          it.year,
          _cell(it.category),
          _cell(it.theme),
          _cell(it.mintDetails),
        ].join(';'));
        sb.write('\r\n');
      }
    } else {
      sb.write(
          'Pays;Année;Catégorie;Thème;Quantité;Doubles;États;Coût achat connu;Exemplaires sans prix;Valeur estimée;Verrouillée;Rangement\r\n');
      for (final e in items.where((e) => e.isOwned)) {
        final it = e.item;
        final grades = e.copies.map((c) => c.grade).join('+');
        final locs = e.copies
            .map((c) => c.storageLocation)
            .where((s) => s.isNotEmpty)
            .toSet()
            .join(' / ');
        sb.write([
          _cell(it.country),
          it.year,
          _cell(it.category),
          _cell(it.theme),
          e.quantity,
          e.doublesCount,
          _cell(grades),
          e.quantity == e.unknownPriceCopies ? '' : _num(e.knownPurchaseCents),
          e.unknownPriceCopies,
          _num(e.totalEstimatedCents),
          it.isLocked ? 'Oui' : 'Non',
          _cell(locs),
        ].join(';'));
        sb.write('\r\n');
      }
    }

    final tempDir = await getTemporaryDirectory();
    final dateTag = _dateTag(DateTime.now());
    final kind = missing ? 'manquantes' : 'possedees';
    final file = File(p.join(tempDir.path, 'colecto_${kind}_$dateTag.csv'));
    await file.writeAsString(sb.toString(), encoding: utf8, flush: true);
    return file;
  }

  Future<void> shareFile(File file, String subject) async {
    await Share.shareXFiles([XFile(file.path)], subject: subject);
  }
}
