import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:drift/drift.dart';
import 'database.dart';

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

String? _emptyToNull(Object? v) {
  final t = v?.toString() ?? '';
  return t.isEmpty ? null : t;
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
      'exportedAt': DateTime.now().toIso8601String(),
      'collections': cols
          .map((c) => {
                'id': c.id,
                'name': c.name,
              })
          .toList(),
      'items': items
          .map((i) => {
                'id': i.id,
                'collectionId': i.collectionId,
                'externalCode': i.externalCode,
                'category': i.category,
                'country': i.country,
                'year': i.year,
                'theme': i.theme,
                'mintDetails': i.mintDetails,
                'estLowCents': i.estLowCents,
                'estHighCents': i.estHighCents,
                'assetImagePath': i.assetImagePath,
                'localImagePath': i.localImagePath,
                'localImageBackPath': i.localImageBackPath,
                'islocked': i.isLocked,
                'sortOrder': i.sortOrder,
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

    final jsonBytes = utf8.encode(jsonEncode(payload));
    archive.addFile(ArchiveFile('backup.json', jsonBytes.length, jsonBytes));

    final tempDir = await getTemporaryDirectory();
    final outFile = File(p.join(tempDir.path, 'colecto_2euros_backup.zip'));
    final zipBytes = ZipEncoder().encode(archive);
    await outFile.writeAsBytes(zipBytes ?? const <int>[], flush: true);
    return outFile;
  }

  Future<void> shareBackupZip() async {
    final file = await exportFullZip();
    await Share.shareXFiles([XFile(file.path)], text: 'Sauvegarde Colecto 2 Euros');
  }

  Future<RestoreResult?> pickAndRestoreZip() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
    if (result == null || result.files.single.path == null) {
      return null;
    }
    return restoreFromZip(File(result.files.single.path!));
  }

  Future<RestoreResult> restoreFromZip(File zipFile) async {
    final bytes = await zipFile.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);

    ArchiveFile? jsonEntry;
    for (final f in archive.files) {
      if (f.isFile && p.basename(f.name) == 'backup.json') {
        jsonEntry = f;
        break;
      }
    }
    if (jsonEntry == null) {
      throw Exception('Fichier backup.json introuvable dans l\'archive.');
    }

    final content = utf8.decode(jsonEntry.content as List<int>);
    final decoded = jsonDecode(content) as Map<String, dynamic>;

    final rawCols = (decoded['collections'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>();

    final rawItems = (decoded['items'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>();

    final rawCopies = (decoded['copies'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>();

    var insertedCols = 0;
    var insertedItems = 0;
    var insertedCopies = 0;
    int? firstColId;

    await db.transaction(() async {
      final colIdMap = <int, int>{};
      for (final c in rawCols) {
        final oldId = (c['id'] as num?)?.toInt();
        final name = (c['name'] ?? 'Collection').toString();
        final newId = await db.into(db.collections).insert(
              CollectionsCompanion.insert(name: Value(name)),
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
        final targetColId =
            (oldColId != null ? colIdMap[oldColId] : null) ?? fallbackColId;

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
                localImagePath: Value(_emptyToNull(it['localImagePath'])),
                localImageBackPath: Value(_emptyToNull(it['localImageBackPath'])),
                isLocked: Value(it['islocked'] == true),
                sortOrder: Value((it['sortOrder'] as num?)?.toInt() ?? 0),
              ),
            );
        if (oldId != null) itemIdMap[oldId] = newId;
        insertedItems++;
      }

      for (final cp in rawCopies) {
        final oldItemId = (cp['itemId'] as num?)?.toInt();
        final targetItemId =
            oldItemId != null ? itemIdMap[oldItemId] : null;
        if (targetItemId == null) continue;

        final acquired = cp['acquiredAt'] == null
            ? null
            : DateTime.tryParse(cp['acquiredAt'].toString());

        await db.into(db.itemCopies).insert(
              ItemCopiesCompanion.insert(
                itemId: targetItemId,
                grade: Value(cp['grade']?.toString() ?? 'UNC'),
                purchasePriceCents:
                    Value((cp['purchasePriceCents'] as num?)?.toInt()),
                estimatedValueCents:
                    Value((cp['estimatedValueCents'] as num?)?.toInt()),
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
