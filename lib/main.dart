import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'data/backup_service.dart';
import 'data/database.dart';
import 'item_sheet.dart';
import 'util.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ColectoApp());
}

class ColectoApp extends StatefulWidget {
  const ColectoApp({super.key});

  @override
  State<ColectoApp> createState() => _ColectoAppState();
}

class _ColectoAppState extends State<ColectoApp> {
  late final AppDatabase _db;
  late final Future<void> _boot;

  @override
  void initState() {
    super.initState();
    _db = AppDatabase();
    _boot = _db.seedInitialCatalogIfEmpty();
  }

  @override
  void dispose() {
    _db.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Colecto 2€',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFB71C1C),
          primary: const Color(0xFFB71C1C),
          secondary: const Color(0xFFD4AF37),
        ),
        useMaterial3: true,
      ),
      home: FutureBuilder<void>(
        future: _boot,
        builder: (context, snap) {
          if (snap.hasError) {
            return Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('Erreur au démarrage : ${snap.error}'),
                ),
              ),
            );
          }
          if (snap.connectionState != ConnectionState.done) {
            return const Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 16),
                    Text('Préparation de votre catalogue…'),
                  ],
                ),
              ),
            );
          }
          return CollectionHomeScreen(db: _db);
        },
      ),
    );
  }
}

enum OwnershipFilter { owned, all, missing }

enum GroupByMode { country, year }

/// En-tête de groupe (pays ou millésime) dans la liste aplatie.
class _GroupHeader {
  final String key;
  final int owned;
  final int total;
  final bool collapsed;
  const _GroupHeader(this.key, this.owned, this.total, this.collapsed);
}

class CollectionHomeScreen extends StatefulWidget {
  final AppDatabase db;
  const CollectionHomeScreen({super.key, required this.db});

  @override
  State<CollectionHomeScreen> createState() => _CollectionHomeScreenState();
}

class _CollectionHomeScreenState extends State<CollectionHomeScreen> {
  int? _activeCollectionId;
  // null = choix automatique (Ma collection si non vide, sinon Catalogue)
  OwnershipFilter? _ownershipFilter;
  GroupByMode _groupMode = GroupByMode.country;
  String _searchQuery = '';
  final Set<String> _activeChips = {};
  final Set<String> _collapsedGroups = {};
  final TextEditingController _searchCtrl = TextEditingController();

  // Flux mis en cache par collection (sinon une nouvelle requête est
  // relancée à chaque frappe dans la recherche).
  int? _streamsFor;
  Stream<Collection?>? _colStream;
  Stream<List<ItemWithCopies>>? _itemsStream;

  void _ensureStreams(int colId) {
    if (_streamsFor == colId) return;
    _streamsFor = colId;
    _colStream = widget.db.watchCollection(colId);
    _itemsStream = widget.db.watchCollectionItems(colId);
  }

  @override
  void initState() {
    super.initState();
    _loadDefaultCollection();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDefaultCollection() async {
    final cols = await widget.db.select(widget.db.collections).get();
    if (cols.isNotEmpty && mounted) {
      setState(() => _activeCollectionId = cols.first.id);
    }
  }

  void _showSnack(String msg, {SnackBarAction? action, int seconds = 2}) {
    final m = ScaffoldMessenger.of(context);
    m.clearSnackBars();
    m.showSnackBar(SnackBar(
      content: Text(msg),
      duration: Duration(seconds: seconds),
      action: action,
    ));
  }

  // ---------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------


  Future<void> _openAddItemDialog(int colId) async {
    final paysCtrl = TextEditingController();
    final anneeCtrl = TextEditingController(text: '2026');
    final themeCtrl = TextEditingController();
    final atelierCtrl = TextEditingController();
    final qtyCtrl = TextEditingController(text: '1');
    final achatCtrl = TextEditingController(text: '2,00');
    final basseCtrl = TextEditingController(text: '3,00');
    final hauteCtrl = TextEditingController(text: '5,00');
    String category = 'Commémorative';
    String grade = 'UNC';
    String? pickedPhotoPath;

    Future<void> submit(BuildContext ctx, {required bool keepOpen}) async {
      final pays = paysCtrl.text.trim();
      final theme = themeCtrl.text.trim();
      final annee = int.tryParse(anneeCtrl.text.trim());
      if (pays.isEmpty || theme.isEmpty || annee == null) {
        _showSnack('Renseignez au minimum le pays, le millésime et le thème.');
        return;
      }
      final qty = (int.tryParse(qtyCtrl.text.trim()) ?? 1).clamp(1, kMaxCopies);
      int? purchaseCents;
      int lowCents = 250;
      int highCents = 450;
      try {
        purchaseCents = parseCents(achatCtrl.text);
        lowCents = parseCents(basseCtrl.text) ?? 250;
        highCents = parseCents(hauteCtrl.text) ?? lowCents;
        if (highCents < lowCents) highCents = lowCents;
      } on FormatException {
        _showSnack('Montant invalide');
        return;
      }

      String? storedPhoto;
      if (pickedPhotoPath != null) {
        final docs = await getApplicationDocumentsDirectory();
        final photosDir = Directory(p.join(docs.path, 'photos'));
        await photosDir.create(recursive: true);
        final ext = p.extension(pickedPhotoPath!).isEmpty ? '.jpg' : p.extension(pickedPhotoPath!);
        final dest = File(p.join(
          photosDir.path,
          'custom_${DateTime.now().millisecondsSinceEpoch}$ext',
        ));
        await File(pickedPhotoPath!).copy(dest.path);
        storedPhoto = dest.path;
      }

      await widget.db.addCustomItem(
        collectionId: colId,
        category: category,
        country: pays,
        year: annee,
        theme: theme,
        mintDetails: atelierCtrl.text,
        estLowCents: lowCents,
        estHighCents: highCents,
        localImagePath: storedPhoto,
        isLocked: true,
        initialQty: qty,
        initialGrade: grade,
        initialPurchaseCents: purchaseCents,
        initialLocation: atelierCtrl.text,
      );

      if (!mounted) return;
      if (keepOpen) {
        themeCtrl.clear();
        pickedPhotoPath = null;
        _showSnack('🔒 $pays $annee enregistrée — prête pour la suivante');
      } else {
        if (ctx.mounted) Navigator.pop(ctx);
        _showSnack('🔒 $pays $annee ajoutée et verrouillée');
      }
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Ajouter une pièce de 2 €'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: TextField(
                        controller: paysCtrl,
                        decoration: const InputDecoration(labelText: 'Pays *', isDense: true),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: anneeCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Année *', isDense: true),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: themeCtrl,
                  decoration: const InputDecoration(labelText: 'Thème / Description *', isDense: true),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: category,
                        isDense: true,
                        decoration: const InputDecoration(labelText: 'Catégorie', isDense: true),
                        items: const [
                          DropdownMenuItem(value: 'Commémorative', child: Text('Commémorative')),
                          DropdownMenuItem(value: 'Courante', child: Text('Courante')),
                        ],
                        onChanged: (v) {
                          if (v != null) setDialogState(() => category = v);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: grade,
                        isDense: true,
                        decoration: const InputDecoration(labelText: 'État', isDense: true),
                        items: [
                          for (final g in kGrades) DropdownMenuItem(value: g, child: Text(g)),
                        ],
                        onChanged: (v) {
                          if (v != null) setDialogState(() => grade = v);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: qtyCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: 'Quantité', isDense: true),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: achatCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'Prix achat (€)', isDense: true),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: basseCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'Est. basse (€)', isDense: true),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: hauteCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'Est. haute (€)', isDense: true),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: atelierCtrl,
                  decoration: const InputDecoration(labelText: 'Atelier / Rangement', isDense: true),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await FilePicker.platform.pickFiles(type: FileType.image);
                    final path = picked?.files.single.path;
                    if (path != null) {
                      setDialogState(() => pickedPhotoPath = path);
                    }
                  },
                  icon: const Icon(Icons.photo_camera, size: 18),
                  label: Text(pickedPhotoPath == null ? 'Ajouter une photo' : 'Photo sélectionnée ✓'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annuler')),
            TextButton(
              onPressed: () => submit(ctx, keepOpen: true),
              child: const Text('Enregistrer & +1'),
            ),
            FilledButton(
              onPressed: () => submit(ctx, keepOpen: false),
              child: const Text('Enregistrer (🔒)'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _renameCollectionDialog(Collection col) async {
    final ctrl = TextEditingController(text: col.name);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nom de la collection'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Ex : Mes 2 € commémoratives'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Enregistrer')),
        ],
      ),
    );
    if (res != null) {
      await widget.db.renameCollection(col.id, res);
      if (mounted) _showSnack('Collection renommée');
    }
  }

  /// Ajoute/retire des exemplaires, avec « Annuler » après un retrait.
  Future<void> _applyDelta(CatalogItem it, int delta) async {
    final removed = await widget.db.changeQuantity(it.id, delta);
    if (!mounted) return;
    if (removed == null) {
      HapticFeedback.heavyImpact();
      _showSnack('🔒 Fiche verrouillée');
      return;
    }
    if (removed.isNotEmpty) {
      _showSnack(
        removed.length == 1 ? 'Exemplaire retiré' : '${removed.length} exemplaires retirés',
        seconds: 5,
        action: SnackBarAction(
          label: 'Annuler',
          onPressed: () => widget.db.restoreCopies(it.id, removed),
        ),
      );
    }
  }

  void _onPlusMinus(ItemWithCopies entry, int delta) {
    final it = entry.item;
    if (it.isLocked) {
      HapticFeedback.heavyImpact();
      _showSnack('🔒 Fiche verrouillée — appui long sur le cadenas pour la déverrouiller');
      return;
    }
    if (delta > 0 && entry.quantity >= kMaxCopies) {
      _showSnack('Maximum $kMaxCopies exemplaires');
      return;
    }
    _applyDelta(it, delta);
  }

  Future<void> _promptExactQty(ItemWithCopies entry) async {
    final it = entry.item;
    if (it.isLocked) {
      HapticFeedback.heavyImpact();
      _showSnack('🔒 Fiche verrouillée — appui long sur le cadenas pour la déverrouiller');
      return;
    }
    final ctrl = TextEditingController(text: '${entry.quantity}');
    final res = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${it.country} (${it.year})'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Quantité exacte détenue'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annuler')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, int.tryParse(ctrl.text.trim())),
            child: const Text('Valider'),
          ),
        ],
      ),
    );
    if (res == null || res < 0 || res > kMaxCopies || res == entry.quantity) return;
    await _applyDelta(it, res - entry.quantity);
  }

  void _openDetail(CatalogItem it, String currency) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => FractionallySizedBox(
        heightFactor: 0.92,
        child: ItemDetailSheet(db: widget.db, itemId: it.id, currency: currency),
      ),
    );
  }

  Future<void> _switchCollectionSheet() async {
    final collectionsStream = widget.db.watchCollections();
    final selected = await showModalBottomSheet<int>(
      context: context,
      builder: (ctx) => StreamBuilder<List<Collection>>(
        stream: collectionsStream,
        builder: (ctx, snap) {
          final cols = snap.data ?? const <Collection>[];
          return ListView(
            shrinkWrap: true,
            children: [
              for (final c in cols)
                ListTile(
                  leading: Icon(
                    c.id == _activeCollectionId ? Icons.radio_button_checked : Icons.radio_button_off,
                  ),
                  title: Text(c.name),
                  subtitle: Text(c.currency),
                  onTap: () => Navigator.pop(ctx, c.id),
                ),
            ],
          );
        },
      ),
    );
    if (selected != null && mounted) {
      setState(() {
        _activeCollectionId = selected;
        _ownershipFilter = null;
        _collapsedGroups.clear();
      });
    }
  }

  Future<void> _restoreFlow() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
    final path = picked?.files.single.path;
    if (path == null || !mounted) return;

    final mode = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Restaurer la sauvegarde'),
        content: const Text(
          'Ajouter les collections de la sauvegarde à celles de cet appareil, '
          'ou tout remplacer ? « Tout remplacer » efface les données actuelles.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annuler')),
          TextButton(onPressed: () => Navigator.pop(ctx, 'add'), child: const Text('Ajouter')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'replace'), child: const Text('Tout remplacer')),
        ],
      ),
    );
    if (mode == null) return;

    final result = await BackupService(widget.db).restoreFromZip(
      File(path),
      replaceAll: mode == 'replace',
    );
    if (!mounted) return;
    setState(() {
      if (result.firstCollectionId != null) _activeCollectionId = result.firstCollectionId;
      _ownershipFilter = null;
      _collapsedGroups.clear();
    });
    _showSnack(
      'Restauré : ${result.collections} collection(s), ${result.items} fiche(s), '
      '${result.copies} exemplaire(s)',
      seconds: 4,
    );
  }

  Future<void> _onMenu(
    String action,
    int colId,
    Collection? col,
    List<ItemWithCopies> items,
  ) async {
    final backup = BackupService(widget.db);
    try {
      switch (action) {
        case 'backup_share':
          {
            final zip = await backup.exportFullZip();
            await backup.shareFile(zip, 'Sauvegarde Colecto');
            break;
          }
        case 'backup_save':
          {
            final zip = await backup.exportFullZip();
            final saved = await backup.saveToFolder(zip);
            if (saved != null && mounted) _showSnack('Sauvegarde enregistrée');
            break;
          }
        case 'restore':
          {
            await _restoreFlow();
            break;
          }
        case 'csv_owned':
          {
            final f = await backup.exportCsv(col?.name ?? 'Colecto', items, missing: false);
            await backup.shareFile(f, 'Mes pièces – ${col?.name ?? 'Colecto'}');
            break;
          }
        case 'csv_missing':
          {
            final f = await backup.exportCsv(col?.name ?? 'Colecto', items, missing: true);
            await backup.shareFile(f, 'Pièces manquantes – ${col?.name ?? 'Colecto'}');
            break;
          }
        case 'unlock_all':
          {
            final ok = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Tout déverrouiller ?'),
                content: const Text('Toutes les fiches redeviendront modifiables.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annuler')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Déverrouiller')),
                ],
              ),
            );
            if (ok == true) {
              final n = await widget.db.unlockAll(colId);
              if (mounted) _showSnack('🔓 $n fiche(s) déverrouillée(s)');
            }
            break;
          }
        case 'switch':
          {
            await _switchCollectionSheet();
            break;
          }
      }
    } on FormatException catch (e) {
      if (mounted) _showSnack(e.message, seconds: 5);
    } catch (e) {
      if (mounted) _showSnack('Erreur : $e', seconds: 5);
    }
  }

  // ---------------------------------------------------------------------
  // Interface
  // ---------------------------------------------------------------------

  bool _matches(ItemWithCopies entry, OwnershipFilter mode, List<String> tokens) {
    final it = entry.item;
    if (mode == OwnershipFilter.owned && !entry.isOwned) return false;
    if (mode == OwnershipFilter.missing && entry.isOwned) return false;

    if (_activeChips.contains('DOUBLES') && entry.doublesCount <= 0) return false;
    if (_activeChips.contains('LOCKED') && !it.isLocked) return false;
    if (_activeChips.contains('UNLOCKED') && it.isLocked) return false;
    if (_activeChips.contains('COUR') && it.category != 'Courante') return false;

    // États : si plusieurs sont choisis, la fiche doit en avoir AU MOINS un.
    final grades = kGrades.where(_activeChips.contains).toList();
    if (grades.isNotEmpty && !grades.any(entry.hasGrade)) return false;

    if (tokens.isNotEmpty) {
      final hay = fold('${it.country} ${it.year} ${it.theme} ${it.mintDetails} ${it.category}');
      for (final t in tokens) {
        if (!hay.contains(t)) return false;
      }
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final colId = _activeCollectionId;
    if (colId == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    _ensureStreams(colId);
    return StreamBuilder<Collection?>(
      key: ValueKey('col-$colId'),
      stream: _colStream,
      builder: (context, colSnap) {
        final col = colSnap.data;
        final currency = col?.currency ?? 'EUR';
        final faceValue = col?.faceValueCents ?? 200;
        return StreamBuilder<List<ItemWithCopies>>(
          key: ValueKey('items-$colId'),
          stream: _itemsStream,
          builder: (context, itemsSnap) {
            final allItems = itemsSnap.data ?? const <ItemWithCopies>[];
            final stats = CollectionStats.from(allItems, faceValue);
            final mode = _ownershipFilter ??
                (stats.ownedReferences > 0 ? OwnershipFilter.owned : OwnershipFilter.all);

            final tokens = fold(_searchQuery).split(' ').where((t) => t.isNotEmpty).toList();
            final byCountry = _groupMode == GroupByMode.country;
            String keyOf(CatalogItem it) => byCountry ? it.country : '${it.year}';

            // Totaux par groupe (sur toute la collection, hors filtres)
            final totals = <String, int>{};
            final owned = <String, int>{};
            for (final e in allItems) {
              final k = keyOf(e.item);
              totals[k] = (totals[k] ?? 0) + 1;
              if (e.isOwned) owned[k] = (owned[k] ?? 0) + 1;
            }

            final grouped = <String, List<ItemWithCopies>>{};
            for (final e in allItems) {
              if (_matches(e, mode, tokens)) {
                grouped.putIfAbsent(keyOf(e.item), () => []).add(e);
              }
            }
            final keys = grouped.keys.toList()
              ..sort((a, b) => byCountry ? fold(a).compareTo(fold(b)) : b.compareTo(a));

            // Liste aplatie : en-têtes + fiches (construite paresseusement)
            final rows = <Object>[];
            for (final k in keys) {
              final list = grouped[k]!;
              list.sort((a, b) => byCountry
                  ? b.item.year.compareTo(a.item.year)
                  : fold(a.item.country).compareTo(fold(b.item.country)));
              final collapsed = _collapsedGroups.contains(k);
              rows.add(_GroupHeader(k, owned[k] ?? 0, totals[k] ?? 0, collapsed));
              if (!collapsed) rows.addAll(list);
            }

            return Scaffold(
              backgroundColor: const Color(0xFFE2E8F0),
              appBar: AppBar(
                backgroundColor: const Color(0xFF8E0000),
                foregroundColor: Colors.white,
                title: InkWell(
                  onTap: col == null ? null : () => _renameCollectionDialog(col),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          col?.name ?? 'Colecto 2€',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Icon(Icons.edit, size: 16, color: Color(0xFFF3E5AB)),
                    ],
                  ),
                ),
                actions: [
                  IconButton(
                    icon: const Icon(Icons.lock),
                    tooltip: 'Verrouiller toutes les fiches possédées',
                    onPressed: () async {
                      final n = await widget.db.lockAllOwned(colId);
                      if (mounted) {
                        _showSnack(n > 0 ? '🔒 $n fiche(s) verrouillée(s)' : '🔒 Tout est déjà verrouillé');
                      }
                    },
                  ),
                  PopupMenuButton<String>(
                    onSelected: (a) => _onMenu(a, colId, col, allItems),
                    itemBuilder: (ctx) => const [
                      PopupMenuItem(value: 'switch', child: Text('Changer de collection…')),
                      PopupMenuDivider(),
                      PopupMenuItem(value: 'backup_share', child: Text('Sauvegarde ZIP (partager)')),
                      PopupMenuItem(value: 'backup_save', child: Text('Sauvegarde ZIP (enregistrer dans un dossier)')),
                      PopupMenuItem(value: 'restore', child: Text('Restaurer une sauvegarde…')),
                      PopupMenuDivider(),
                      PopupMenuItem(value: 'csv_owned', child: Text('Exporter CSV – possédées')),
                      PopupMenuItem(value: 'csv_missing', child: Text('Exporter CSV – manquantes')),
                      PopupMenuDivider(),
                      PopupMenuItem(value: 'unlock_all', child: Text('Tout déverrouiller…')),
                    ],
                  ),
                ],
              ),
              body: Column(
                children: [
                  _buildStatsBar(stats, currency),
                  _buildTabsBar(stats),
                  _buildSearchAndChips(),
                  Expanded(
                    child: rows.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(24),
                              child: Text(
                                'Aucune pièce ne correspond à ces critères.',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.all(8),
                            itemCount: rows.length,
                            itemBuilder: (context, idx) {
                              final r = rows[idx];
                              if (r is _GroupHeader) return _buildGroupHeader(r);
                              return _buildCoinTile(r as ItemWithCopies, currency);
                            },
                          ),
                  ),
                ],
              ),
              floatingActionButton: FloatingActionButton.extended(
                onPressed: () => _openAddItemDialog(colId),
                backgroundColor: const Color(0xFFB71C1C),
                foregroundColor: Colors.white,
                icon: const Icon(Icons.add),
                label: const Text('Ajouter'),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildStatsBar(CollectionStats s, String currency) {
    final String cost;
    if (s.totalCopies == 0 || s.copiesWithKnownPrice == 0) {
      cost = '—';
    } else {
      cost = '${formatMoney(s.knownPurchaseCents, currency)}${s.copiesWithUnknownPrice > 0 ? '*' : ''}';
    }
    final costHint = s.copiesWithUnknownPrice > 0
        ? '${s.copiesWithUnknownPrice} exemplaire(s) sans prix d’achat : ouvrez la fiche pour le renseigner.'
        : null;
    return Container(
      color: const Color(0xFF7F0000),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _statChip('Possédées', '${s.ownedReferences} (${s.totalCopies})'),
            _statChip('Doubles', '${s.totalDoubles}'),
            if (s.totalFaceValueCents > 0)
              _statChip('Faciale', formatMoney(s.totalFaceValueCents, currency)),
            _statChip('Coût achat', cost, hint: costHint),
            _statChip('Valeur est.', formatMoney(s.totalEstimatedCents, currency)),
            _statChip(
              'Complétion',
              '${s.completionPercent.toStringAsFixed(1).replaceAll('.', ',')} %',
              hint: '${s.coreOwned} / ${s.coreTotal} références (hors pièces courantes)',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabsBar(CollectionStats s) {
    final mode = _ownershipFilter ??
        (s.ownedReferences > 0 ? OwnershipFilter.owned : OwnershipFilter.all);
    Widget tab(String label, OwnershipFilter m) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: ChoiceChip(
            label: Text(label),
            selected: mode == m,
            selectedColor: const Color(0xFFD4AF37),
            onSelected: (_) => setState(() => _ownershipFilter = m),
          ),
        );
    return Container(
      color: const Color(0xFF1E293B),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            tab('Ma collection (${s.ownedReferences})', OwnershipFilter.owned),
            tab('Catalogue (${s.totalReferences})', OwnershipFilter.all),
            tab('Manquantes (${s.totalReferences - s.ownedReferences})', OwnershipFilter.missing),
            const SizedBox(width: 8),
            ActionChip(
              label: Text(_groupMode == GroupByMode.country ? '🇪🇺 Par pays' : '📅 Par année'),
              onPressed: () => setState(() {
                _groupMode = _groupMode == GroupByMode.country ? GroupByMode.year : GroupByMode.country;
                _collapsedGroups.clear();
              }),
            ),
          ],
        ),
      ),
    );
  }

  static const Map<String, String> _chipLabels = {
    'DOUBLES': 'En double',
    'LOCKED': '🔒 Verrouillées',
    'UNLOCKED': '🔓 Déverrouillées',
    'UNC': 'UNC',
    'CIR': 'CIR',
    'BU': 'BU',
    'BE': 'BE',
    'COUR': 'Courantes',
  };

  Widget _buildSearchAndChips() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(8),
      child: Column(
        children: [
          TextField(
            controller: _searchCtrl,
            onChanged: (v) => setState(() => _searchQuery = v.trim()),
            decoration: InputDecoration(
              hintText: 'Rechercher pays, année, thème…',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
            ),
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final entry in _chipLabels.entries)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      label: Text(entry.value),
                      selected: _activeChips.contains(entry.key),
                      onSelected: (sel) {
                        setState(() {
                          if (sel) {
                            if (entry.key == 'LOCKED') _activeChips.remove('UNLOCKED');
                            if (entry.key == 'UNLOCKED') _activeChips.remove('LOCKED');
                            _activeChips.add(entry.key);
                          } else {
                            _activeChips.remove(entry.key);
                          }
                        });
                      },
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupHeader(_GroupHeader h) {
    final progress = h.total == 0 ? 0.0 : h.owned / h.total;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Material(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => setState(() {
            if (h.collapsed) {
              _collapsedGroups.remove(h.key);
            } else {
              _collapsedGroups.add(h.key);
            }
          }),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  h.collapsed ? Icons.chevron_right : Icons.expand_more,
                  color: const Color(0xFFF3E5AB),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    h.key,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                ),
                SizedBox(
                  width: 60,
                  child: LinearProgressIndicator(
                    value: progress,
                    backgroundColor: Colors.white24,
                    color: Colors.greenAccent,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${h.owned}/${h.total}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _statChip(String label, String value, {String? hint}) {
    final chip = Container(
      margin: const EdgeInsets.only(right: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.black26,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0x99D4AF37)),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: const TextStyle(
              color: Color(0xFFF3E5AB),
              fontWeight: FontWeight.bold,
              fontSize: 13,
            ),
          ),
          Text(
            label.toUpperCase(),
            style: const TextStyle(color: Colors.white70, fontSize: 9),
          ),
        ],
      ),
    );
    if (hint == null) return chip;
    return GestureDetector(onTap: () => _showSnack(hint, seconds: 4), child: chip);
  }

  Widget _buildCoinTile(ItemWithCopies entry, String currency) {
    final it = entry.item;
    final locked = it.isLocked;

    return InkWell(
      onTap: () => _openDetail(it, currency),
      child: Container(
        decoration: BoxDecoration(
          color: locked
              ? const Color(0xFFFFFBEB)
              : (entry.isOwned ? const Color(0xFFF0FDF4) : Colors.white),
          border: const Border(bottom: BorderSide(color: Color(0xFFE2E8F0))),
        ),
        padding: const EdgeInsets.all(10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: locked ? Colors.amber : (entry.isOwned ? Colors.green : Colors.grey.shade300),
                  width: 2,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: buildItemThumb(it, size: 64),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${it.year} — ${it.theme}',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    it.mintDetails.isEmpty ? it.country : '${it.country} • ${it.mintDetails}',
                    style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      GestureDetector(
                        onLongPress: () => _promptExactQty(entry),
                        child: Container(
                          decoration: BoxDecoration(
                            color: locked ? const Color(0xFFFEF3C7) : const Color(0xFFF1F5F9),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: locked ? Colors.amber : Colors.grey.shade300),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.remove, size: 16),
                                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                                padding: EdgeInsets.zero,
                                onPressed: () => _onPlusMinus(entry, -1),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 6),
                                child: Text(
                                  '${entry.quantity}',
                                  style: const TextStyle(fontWeight: FontWeight.bold),
                                ),
                              ),
                              IconButton(
                                icon: const Icon(Icons.add, size: 16),
                                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                                padding: EdgeInsets.zero,
                                onPressed: () => _onPlusMinus(entry, 1),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (entry.isOwned)
                        Flexible(
                          child: Text(
                            entry.copies.map((c) => c.grade).join(' + '),
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF15803D),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            // Cadenas : toucher = verrouiller ; APPUI LONG = déverrouiller
            // (évite de déverrouiller par erreur à côté du compteur).
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () async {
                if (locked) {
                  HapticFeedback.lightImpact();
                  _showSnack('🔒 Appui long sur le cadenas pour déverrouiller');
                } else {
                  await widget.db.setLocked(it.id, true);
                  if (mounted) _showSnack('🔒 ${it.country} ${it.year} verrouillée');
                }
              },
              onLongPress: locked
                  ? () async {
                      HapticFeedback.mediumImpact();
                      await widget.db.setLocked(it.id, false);
                      if (mounted) _showSnack('🔓 ${it.country} ${it.year} déverrouillée');
                    }
                  : null,
              child: SizedBox(
                width: 48,
                height: 48,
                child: Icon(
                  locked ? Icons.lock : Icons.lock_open,
                  color: locked ? const Color(0xFFB45309) : const Color(0xFF475569),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
