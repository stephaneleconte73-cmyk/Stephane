import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'data/database.dart';
import 'util.dart';

/// Fiche détail d'un objet (feuille modale) : photo zoomable, verrou,
/// fourchette d'estimation et édition de chaque exemplaire.
/// Elle possède son propre Scaffold pour que les messages s'affichent
/// au-dessus de la feuille.
class ItemDetailSheet extends StatefulWidget {
  final AppDatabase db;
  final int itemId;
  final String currency;

  const ItemDetailSheet({
    super.key,
    required this.db,
    required this.itemId,
    required this.currency,
  });

  @override
  State<ItemDetailSheet> createState() => _ItemDetailSheetState();
}

class _ItemDetailSheetState extends State<ItemDetailSheet> {
  late final Stream<ItemWithCopies?> _stream;

  @override
  void initState() {
    super.initState();
    _stream = widget.db.watchItem(widget.itemId);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: false,
      body: StreamBuilder<ItemWithCopies?>(
        stream: _stream,
        builder: (context, snap) {
          final entry = snap.data;
          if (entry == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return _SheetBody(db: widget.db, entry: entry, currency: widget.currency);
        },
      ),
    );
  }
}

void _toast(BuildContext context, String msg) {
  final m = ScaffoldMessenger.of(context);
  m.clearSnackBars();
  m.showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
}

class _SheetBody extends StatelessWidget {
  final AppDatabase db;
  final ItemWithCopies entry;
  final String currency;

  const _SheetBody({required this.db, required this.entry, required this.currency});

  @override
  Widget build(BuildContext context) {
    final it = entry.item;
    final locked = it.isLocked;
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    final provider = itemImageProvider(it);

    return ListView(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 24 + bottom),
      children: [
        Center(
          child: Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.grey.shade400,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (provider != null)
              GestureDetector(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => ZoomImageScreen(
                      provider: provider,
                      title: '${it.country} ${it.year}',
                    ),
                  ),
                ),
                child: ClipOval(
                  child: Image(
                    image: provider,
                    width: 96,
                    height: 96,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            if (provider != null) const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${it.year} — ${it.theme}',
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    it.mintDetails.isEmpty ? it.country : '${it.country} • ${it.mintDetails}',
                    style: const TextStyle(fontSize: 12.5, color: Color(0xFF64748B)),
                  ),
                  if (provider != null)
                    const Padding(
                      padding: EdgeInsets.only(top: 4),
                      child: Text(
                        'Touchez la photo pour zoomer',
                        style: TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
                      ),
                    ),
                  if (!locked)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          final picked = await FilePicker.platform.pickFiles(type: FileType.image);
                          final srcPath = picked?.files.single.path;
                          if (srcPath == null) return;
                          final docs = await getApplicationDocumentsDirectory();
                          final photosDir = Directory(p.join(docs.path, 'photos'));
                          await photosDir.create(recursive: true);
                          final ext = p.extension(srcPath).isEmpty ? '.jpg' : p.extension(srcPath);
                          final dest = File(p.join(
                            photosDir.path,
                            'item_${it.id}_${DateTime.now().millisecondsSinceEpoch}$ext',
                          ));
                          await File(srcPath).copy(dest.path);
                          final ok = await db.updateItemPhoto(it.id, dest.path);
                          if (context.mounted) {
                            _toast(context, ok ? 'Photo enregistrée' : '🔒 Fiche verrouillée');
                          }
                        },
                        icon: const Icon(Icons.photo_camera, size: 16),
                        label: const Text('Photo perso'),
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: locked,
          onChanged: (v) => db.setLocked(it.id, v),
          title: const Text('Fiche verrouillée'),
          subtitle: const Text('Bloque +/−, la suppression et toute modification'),
          secondary: Icon(locked ? Icons.lock : Icons.lock_open),
        ),
        _EstimateEditor(key: ValueKey('est-${it.id}'), db: db, item: it, currency: currency),
        const Divider(height: 28),
        Text(
          'Exemplaires (${entry.quantity})',
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
        ),
        if (entry.copies.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('Aucun exemplaire : la pièce est manquante.'),
          ),
        for (final cp in entry.copies)
          _CopyEditor(
            key: ValueKey('cp-${cp.id}'),
            db: db,
            item: it,
            copy: cp,
            currency: currency,
          ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: locked
              ? null
              : () async {
                  if (entry.quantity >= kMaxCopies) return;
                  await db.changeQuantity(it.id, 1);
                },
          icon: const Icon(Icons.add),
          label: const Text('Ajouter un exemplaire'),
        ),
      ],
    );
  }
}

class _EstimateEditor extends StatefulWidget {
  final AppDatabase db;
  final CatalogItem item;
  final String currency;

  const _EstimateEditor({
    super.key,
    required this.db,
    required this.item,
    required this.currency,
  });

  @override
  State<_EstimateEditor> createState() => _EstimateEditorState();
}

class _EstimateEditorState extends State<_EstimateEditor> {
  late final TextEditingController _low;
  late final TextEditingController _high;

  @override
  void initState() {
    super.initState();
    _low = TextEditingController(text: centsToInput(widget.item.estLowCents));
    _high = TextEditingController(text: centsToInput(widget.item.estHighCents));
  }

  @override
  void dispose() {
    _low.dispose();
    _high.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    try {
      final low = parseCents(_low.text);
      final high = parseCents(_high.text);
      if (low == null || high == null || high < low) {
        throw const FormatException('Fourchette invalide');
      }
      final ok = await widget.db.updateItemEstimates(widget.item.id, low, high);
      if (!mounted) return;
      _toast(context, ok ? 'Fourchette enregistrée' : '🔒 Fiche verrouillée');
    } on FormatException {
      _toast(context, 'Montants invalides (basse ≤ haute)');
    }
  }

  @override
  Widget build(BuildContext context) {
    final locked = widget.item.isLocked;
    final sym = currencySymbol(widget.currency);
    const keyboard = TextInputType.numberWithOptions(decimal: true);
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _low,
            enabled: !locked,
            keyboardType: keyboard,
            decoration: InputDecoration(
              labelText: 'Estimation basse ($sym)',
              isDense: true,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: TextField(
            controller: _high,
            enabled: !locked,
            keyboardType: keyboard,
            decoration: InputDecoration(
              labelText: 'Estimation haute ($sym)',
              isDense: true,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        const SizedBox(width: 8),
        FilledButton(
          onPressed: locked ? null : _save,
          child: const Icon(Icons.check),
        ),
      ],
    );
  }
}

class _CopyEditor extends StatefulWidget {
  final AppDatabase db;
  final CatalogItem item;
  final ItemCopy copy;
  final String currency;

  const _CopyEditor({
    super.key,
    required this.db,
    required this.item,
    required this.copy,
    required this.currency,
  });

  @override
  State<_CopyEditor> createState() => _CopyEditorState();
}

class _CopyEditorState extends State<_CopyEditor> {
  late String _grade;
  late final TextEditingController _price;
  late final TextEditingController _value;
  late final TextEditingController _loc;
  late final TextEditingController _notes;
  DateTime? _date;

  @override
  void initState() {
    super.initState();
    final c = widget.copy;
    _grade = c.grade;
    _price = TextEditingController(text: centsToInput(c.purchasePriceCents));
    _value = TextEditingController(text: centsToInput(c.estimatedValueCents));
    _loc = TextEditingController(text: c.storageLocation);
    _notes = TextEditingController(text: c.notes);
    _date = c.acquiredAt;
  }

  @override
  void dispose() {
    _price.dispose();
    _value.dispose();
    _loc.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date ?? now,
      firstDate: DateTime(1990),
      lastDate: DateTime(now.year + 1),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _save() async {
    try {
      final price = parseCents(_price.text);
      final value = parseCents(_value.text);
      final ok = await widget.db.updateCopy(
        widget.copy,
        grade: _grade,
        purchasePriceCents: price,
        estimatedValueCents: value,
        storageLocation: _loc.text.trim(),
        notes: _notes.text.trim(),
        acquiredAt: _date,
      );
      if (!mounted) return;
      _toast(context, ok ? 'Exemplaire enregistré' : '🔒 Fiche verrouillée');
    } on FormatException {
      _toast(context, 'Montant invalide');
    }
  }

  Future<void> _delete() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Supprimer cet exemplaire ?'),
        content: const Text('Son prix, son rangement et ses notes seront perdus.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Supprimer')),
        ],
      ),
    );
    if (confirm != true) return;
    final ok = await widget.db.deleteCopy(widget.copy);
    if (!mounted) return;
    if (!ok) _toast(context, '🔒 Fiche verrouillée');
  }

  @override
  Widget build(BuildContext context) {
    final locked = widget.item.isLocked;
    final sym = currencySymbol(widget.currency);
    const keyboard = TextInputType.numberWithOptions(decimal: true);

    return Card(
      margin: const EdgeInsets.only(top: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SegmentedButton<String>(
              segments: [
                for (final g in kGrades) ButtonSegment<String>(value: g, label: Text(g)),
              ],
              selected: {_grade},
              showSelectedIcon: false,
              onSelectionChanged: locked ? null : (s) => setState(() => _grade = s.first),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _price,
                    enabled: !locked,
                    keyboardType: keyboard,
                    decoration: InputDecoration(
                      labelText: 'Prix d’achat ($sym)',
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _value,
                    enabled: !locked,
                    keyboardType: keyboard,
                    decoration: InputDecoration(
                      labelText: 'Valeur perso ($sym)',
                      helperText: 'Vide = automatique',
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _loc,
              enabled: !locked,
              decoration: const InputDecoration(
                labelText: 'Rangement (classeur, page, case…)',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _notes,
              enabled: !locked,
              decoration: const InputDecoration(
                labelText: 'Notes',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: locked ? null : _pickDate,
                  icon: const Icon(Icons.event, size: 18),
                  label: Text(_date == null ? 'Date d’acquisition' : formatDate(_date!)),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Supprimer l’exemplaire',
                  onPressed: locked ? null : _delete,
                  icon: const Icon(Icons.delete_outline),
                ),
                FilledButton(
                  onPressed: locked ? null : _save,
                  child: const Text('Enregistrer'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Photo plein écran, pincer pour zoomer.
class ZoomImageScreen extends StatelessWidget {
  final ImageProvider provider;
  final String title;

  const ZoomImageScreen({super.key, required this.provider, required this.title});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(title),
      ),
      body: Center(
        child: InteractiveViewer(
          minScale: 1,
          maxScale: 8,
          child: Image(image: provider, fit: BoxFit.contain),
        ),
      ),
    );
  }
}
