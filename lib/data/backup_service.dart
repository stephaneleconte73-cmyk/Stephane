import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'database.dart';
import 'package:drift/drift.dart';

class RestoreResult {
  final int collections;
  final int items;
  final int copies;
  final int? firstCollectionId;

  const RestoreResult({
    required this.collections,
    required this.items,
    required this.copies,
    required this.firstCollectionId,
  });
}

class BackupService {
  final AppDatabase db;
  BackupService(this.db);

  Future<File> exportFullZip() async {
    final cols = await db.select(db.collections).get();
    final items = await db.select(db.catalogItems).get();
    final copies = await db.select(db.itemCopies).get();

    final archive = Archive();
    final payload = {
      'version': 1,
      'exportedAt': DateTime.now().toIso8601String(),
      'collections': cols
          .map((c) => {
                'id': c.id,
                'name': c.name,
                'currency': c.currency,
                'faceValueCents': c.faceValueCents,
                'coverImagePath': c.coverImagePath,
                'createdAt': c.createdAt.toIso8601String(),
              })
          .toList(),
      'items': items
          .map((it) => {
                'id': it.id,
                'collectionId': it.collectionId,
                'externalCode': it.externalCode,
                'category': it.category,
                'country': it.country,
                'year': it.year,
                'theme': it.theme,
                'mintDetails': it.mintDetails,
                'estLowCents': it.estLowCents,
                'estHighCents': it.estHighCents,
                'assetImagePath': it.assetImagePath,
                'localImagePath': it.localImagePath,
                'localImageBackPath': it.localImageBackPath,
                'isLocked': it.isLocked,
                'sortOrder': it.sortOrder,
              })
          .toList(),
      'copies': copies
          .map((cp) => {
                'id': cp.id,
                'itemId': cp.itemId,
                'grade': cp.grade,
                'purchasePriceCents': cp.purchasePriceCents,
                'estimatedValueCents': cp.estimatedValueCents,
                'storageLocation': cp.storageLocation,
                'notes': cp.notes,
                'acquiredAt': cp.acquiredAt?.toIso8601String(),
              })
          .toList(),
    };

    final jsonBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(payload));
    archive.addFile(ArchiveFile('backup.json', jsonBytes.length, jsonBytes));

    final addedPhotos = <String>{};
    for (final it in items) {
      for (final rawPath in [it.localImagePath, it.localImageBackPath]) {
        if (rawPath == null || rawPath.trim().isEmpty) continue;
        final f = File(rawPath);
        if (!f.existsSync()) continue;
        final base = p.basename(rawPath);
        if (!addedPhotos.add(base)) continue;
        final bytes = await f.readAsBytes();
        archive.addFile(ArchiveFile('photos/$base', bytes.length, bytes));
      }
    }

    final zipBytes = ZipEncoder().encode(archive);
    final tempDir = await getTemporaryDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final outFile = File(p.join(tempDir.path, 'colecto_backup_$stamp.zip'));
    await outFile.writeAsBytes(zipBytes ?? const <int>[], flush: true);


    return outFile;
  }

  Future<String?> saveToFolder(File zipFile) async {
    final bytes = await zipFile.readAsBytes();
    return FilePicker.platform.saveFile(
      dialogTitle: 'Enregistrer la sauvegarde',
      fileName: p.basename(zipFile.path),
      bytes: bytes,
    );
  }

  Future<void> shareFile(File file, String subject) async {
    await Share.shareXFiles([XFile(file.path)], subject: subject);
  }

  Future<File> exportCsv(
    String collectionName,
    List<ItemWithCopies> items, {
    required bool missing,
  }) async {
    final rows = <String>[
      'Pays;Année;Catégorie;Thème;Atelier;Quantité;États;Est. basse;Est. haute',
    ];
    for (final entry in items) {
      final isMissing = !entry.isOwned;
      if (missing && !isMissing) continue;
      if (!missing && isMissing) continue;
      final it = entry.item;
      final grades = entry.copies.map((c) => c.grade).join(' + ');
      final line = [
        _csvEscape(it.country),
        '${it.year}',
        _csvEscape(it.category),
        _csvEscape(it.theme),
        _csvEscape(it.mintDetails),
        '${entry.quantity}',
        _csvEscape(grades),
        (it.estLowCents / 100).toStringAsFixed(2).replaceAll('.', ','),
        (it.estHighCents / 100).toStringAsFixed(2).replaceAll('.', ','),
      ].join(';');
      rows.add(line);
    }

    final tempDir = await getTemporaryDirectory();
    final safeName = collectionName.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final suffix = missing ? 'manquantes' : 'possedees';
    final outFile = File(p.join(tempDir.path, '${safeName}_$suffix.csv'));
    await outFile.writeAsString('\uFEFF${rows.join('\n')}', encoding: utf8);
    return outFile;
  }

  String _csvEscape(String s) {
    final clean = s.replaceAll('"', '""');
    return '"$clean"';
  }

  Future<RestoreResult> restoreFromZip(File zipFile, {required bool replaceAll}) async {
    final bytes = await zipFile.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);

    final jsonEntry = archive.files.firstWhere(
      (f) => f.isFile && p.basename(f.name) == 'backup.json',
      orElse: () => throw const FormatException('Archive invalide : backup.json introuvable.'),
    );

    final decoded = jsonDecode(utf8.decode(jsonEntry.content as List<int>));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Format de sauvegarde non reconnu.');
    }

    final docs = await getApplicationDocumentsDirectory();
    final photosDir = Directory(p.join(docs.path, 'photos'));
    await photosDir.create(recursive: true);

    final photoMap = <String, String>{};
    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      if (entry.name.startsWith('photos/')) {
        final base = p.basename(entry.name);
        if (base.isEmpty) continue;
        final dest = File(p.join(photosDir.path, base));
        await dest.writeAsBytes(entry.content as List<int>, flush: true);
        photoMap[base] = dest.path;
      }
    }

    String? remapPhoto(dynamic rawPath) {
      if (rawPath == null) return null;
      final s = rawPath.toString().trim();
      if (s.isEmpty) return null;
      final base = p.basename(s);
      return photoMap[base] ?? s;
    final rawCols = (decoded['collections'] as List<dynamic>? ?? const []).cast>();
final rawItems = (decoded['items'] as List<dynamic>? ?? const []).cast>();
final rawCopies = (decoded['copies'] as List<dynamic>? ?? const []).cast>();

final rawCopies = (decoded['copies'] as List<dynamic>? ?? const []).cast>();

    final rawCopies = (decoded['copies'] as List<dynamic>? ?? const []).cast>();

    int insertedCols = 0;
    int insertedItems = 0;
    int insertedCopies = 0;
    int? firstColId;

    await db.transaction(() async {
      if (replaceAll) {
        await db.deleteAllData();
      }

      final colIdMap = <int, int>{};
      final list = (jsonDecode(rawJson) as List<dynamic>).cast>();

        final oldId = (c['id'] as num?)?.toInt();
        final created = DateTime.tryParse(c['createdAt']?.toString() ?? '') ?? DateTime.now();
        final newId = await db.into(db.collections).insert(
              CollectionsCompanion.insert(
                name: Value(c['name']?.toString() ?? 'Collection restaurée'),
                currency: Value(c['currency']?.toString() ?? 'EUR'),
                faceValueCents: Value((c['faceValueCents'] as num?)?.toInt() ?? 200),
                coverImagePath: Value(remapPhoto(c['coverImagePath'])),
                createdAt: Value(created),
              ),
            );
        if (oldId != null) colIdMap[oldId] = newId;
        firstColId ??= newId;
        insertedCols++;
      }

      final fallbackColId = firstColId ??
          await db.into(db.collections).insert(
                CollectionsCompanion.insert(name: const Value('Ma Collection 2 Euros')),
              );

      final itemIdMap = <int, int>{};
      for (final it in rawItems) {
        final oldId = (it['id'] as num?)?.toInt();
        final oldColId = (it['collectionId'] as num?)?.toInt();
        final targetColId = (oldColId != null ? colIdMap[oldColId] : null) ?? fallbackColId;

        final newId = await db.into(db.catalogItems).insert(
              CatalogItemsCompanion.insert(
                collectionId: targetColId,
                externalCode: it['externalCode']?.toString() ?? 'restored',
                category: Value(it['category']?.toString() ?? 'Commémorative'),
                country: it['country']?.toString() ?? 'Inconnu',
                year: (it['year'] as num?)?.toInt() ?? 2026,
                theme: it['theme']?.toString() ?? '',
                mintDetails: Value(it['mintDetails']?.toString() ?? ''),
                estLowCents: Value((it['estLowCents'] as num?)?.toInt() ?? 250),
                estHighCents: Value((it['estHighCents'] as num?)?.toInt() ?? 450),
                assetImagePath: Value(it['assetImagePath']?.toString() ?? ''),
                localImagePath: Value(remapPhoto(it['localImagePath'])),
                localImageBackPath: Value(remapPhoto(it['localImageBackPath'])),
                isLocked: Value(it['isLocked'] == true),
                sortOrder: Value((it['sortOrder'] as num?)?.toInt() ?? 0),
              ),
            );
        if (oldId != null) itemIdMap[oldId] = newId;
        insertedItems++;
      }

      for (final cp in rawCopies) {
        final oldItemId = (cp['itemId'] as num?)?.toInt();
        final targetItemId = oldItemId != null ? itemIdMap[oldItemId] : null;
        if (targetItemId == null) continue;
        final acquired = cp['acquiredAt'] == null
            ? null
            : DateTime.tryParse(cp['acquiredAt'].toString());

        await db.into(db.itemCopies).insert(
              ItemCopiesCompanion.insert(
                itemId: targetItemId,
                grade: Value(cp['grade']?.toString() ?? 'UNC'),
                purchasePriceCents: Value((cp['purchasePriceCents'] as num?)?.toInt()),
                estimatedValueCents: Value((cp['estimatedValueCents'] as num?)?.toInt()),
                storageLocation: Value(cp['storageLocation']?.toString() ?? ''),
                notes: Value(cp['notes']?.toString() ?? ''),
                acquiredAt: Value(acquired),
              ),
            );
        insertedCopies++;
      }
    });

        return RestoreResult(
      collections: insertedCols,
      items: insertedItems,
      copies: insertedCopies,
      firstCollectionId: firstColId,
    );

  }
}
