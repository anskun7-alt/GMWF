// Report › Medicine ledger › medicine picker (user, 2026-12-11: "redesign and add better
// details and make sure we can search as well").
//
// One row per medicine (name + form + strength; its batches added together, like the
// reports), never one per batch. Search by name, formula, form, strength or code
// ("TAB-002", "2", "amox"); form chips with counts. Each row: form icon, name, form ·
// strength · code, batches (+ "removed from stock" when every batch was deleted), stock now
// as a whole number, "Out of stock" / "Low" in colour. "All medicines" stays first.

import 'package:flutter/material.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/pages/dispensary/widgets/medicine_icon_badge.dart';
import 'package:gmwf/services/master_proforma_service.dart';
import 'package:gmwf/services/stock/stock_reader.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;

/// What was picked: [all] = every medicine, else [batch] (one batch of the medicine) + [key].
class LedgerMedicinePick {
  const LedgerMedicinePick.all()
      : all = true,
        batch = null,
        key = '';
  const LedgerMedicinePick.one(this.batch, this.key) : all = false;
  final bool all;
  final Map<String, dynamic>? batch;
  final String key;
}

/// One medicine of the list (batches of one name + form + strength).
class LedgerPickRow {
  LedgerPickRow({required this.key, required this.first});
  final String key;
  final Map<String, dynamic> first;
  final List<Map<String, dynamic>> batches = [];
  double qty = 0;
  int liveBatches = 0;

  String get name {
    final raw = (first['name'] ?? first['formula'] ?? '').toString();
    final isCustom = first['isCustomized'] == true || first['userEdited'] == true;
    final clean = isCustom ? raw : MasterProformaService.cleanBrandToFormula(raw);
    return (clean.isNotEmpty ? clean : raw).trim();
  }

  String get form => (first['type'] ?? first['dosageForm'] ?? '').toString().trim();
  String get dose => (first['dose'] ?? '').toString().trim();
  String get code => MasterProformaService.displayBarcode(first['barcode']?.toString(), form);
  bool get allDeleted => liveBatches == 0;

  /// Groups [batches] into medicines, sorted by name.
  static List<LedgerPickRow> build(List<Map<String, dynamic>> batches) {
    final rows = <String, LedgerPickRow>{};
    for (final b in batches) {
      final key = StockReader.groupKey(b);
      final r = rows.putIfAbsent(key, () => LedgerPickRow(key: key, first: b));
      r.batches.add(b);
      if (b['deleted'] != true) {
        r.liveBatches++;
        r.qty += StockReader.qty(b);
        // A live batch names the medicine better than a deleted one.
        if (r.first['deleted'] == true) rows[key] = LedgerPickRow(key: key, first: b)
          ..batches.addAll(r.batches)
          ..qty = r.qty
          ..liveBatches = r.liveBatches;
      }
    }
    return rows.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  /// Name, formula, form, strength or code ("TAB-002", "tab 2", "2").
  bool matches(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    final text = [name, first['formula'] ?? '', first['name'] ?? '', form, dose, code].join(' ').toLowerCase();
    if (q.split(RegExp(r'\s+')).every(text.contains)) return true;
    return MasterProformaService.barcodeMatchesQuery(first['barcode']?.toString(), q);
  }
}

Future<LedgerMedicinePick?> showLedgerMedicinePicker(
  BuildContext context, {
  required List<Map<String, dynamic>> batches,
  String? selectedKey,
}) {
  return GmwfDialog.show<LedgerMedicinePick>(
    context,
    icon: Icons.medication_rounded,
    title: 'Choose a medicine',
    subtitle: 'The ledger shows this medicine only, all its batches together.',
    maxWidth: 640,
    scrollBody: false,
    body: LedgerMedicinePickerBody(batches: batches, selectedKey: selectedKey),
  );
}

class LedgerMedicinePickerBody extends StatefulWidget {
  const LedgerMedicinePickerBody({super.key, required this.batches, this.selectedKey});
  final List<Map<String, dynamic>> batches;
  final String? selectedKey;

  @override
  State<LedgerMedicinePickerBody> createState() => _LedgerMedicinePickerBodyState();
}

class _LedgerMedicinePickerBodyState extends State<LedgerMedicinePickerBody> {
  final _search = TextEditingController();
  late final List<LedgerPickRow> _rows = LedgerPickRow.build(widget.batches);
  String _form = '';

  static const double _lowBelow = 20;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  static String _n(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final forms = <String, int>{};
    for (final r in _rows) {
      if (r.form.isNotEmpty) forms[r.form] = (forms[r.form] ?? 0) + 1;
    }
    final shown = [
      for (final r in _rows)
        if ((_form.isEmpty || r.form == _form) && r.matches(_search.text)) r,
    ];
    final total = _rows.fold<double>(0, (s, r) => s + r.qty);
    final height = (MediaQuery.sizeOf(context).height * 0.62).clamp(320.0, 620.0);

    return SizedBox(
      height: height,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
          key: const ValueKey('ledger-picker-search'),
          controller: _search,
          autofocus: true,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: Icon(GIcons.search, size: 18, color: c.brand),
            suffixIcon: _search.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    icon: Icon(GIcons.close, size: 16, color: c.textSecondary),
                    onPressed: () => setState(_search.clear),
                  ),
            hintText: 'Search name, formula, strength or code (TAB-002)',
            filled: true,
            fillColor: c.surfaceSunken,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
            enabledBorder:
                OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
          ),
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            _chip('All forms', _rows.length, _form.isEmpty, () => setState(() => _form = '')),
            for (final e in forms.entries) ...[
              const SizedBox(width: 6),
              _chip(e.key, e.value, _form == e.key, () => setState(() => _form = _form == e.key ? '' : e.key)),
            ],
          ]),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView(children: [
            if (_search.text.isEmpty && _form.isEmpty)
              _tile(
                selected: widget.selectedKey == null || widget.selectedKey!.isEmpty,
                leading: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(10)),
                  child: Icon(Icons.apps_rounded, size: 18, color: c.brand),
                ),
                title: 'All medicines',
                line: '${_rows.length} medicines together',
                qty: _n(total),
                qtyTone: c.textPrimary,
                onTap: () => Navigator.pop(context, const LedgerMedicinePick.all()),
              ),
            if (shown.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 24),
                child: GmwfEmptyState.search(),
              ),
            for (final r in shown) _rowTile(r),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            '${shown.length} of ${_rows.length} medicines',
            style: TextStyle(fontSize: 11.5, color: c.textMuted),
          ),
        ),
      ]),
    );
  }

  Widget _chip(String label, int count, bool on, VoidCallback onTap) {
    final c = context.comfort;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? c.brandSoft : c.surfaceSunken,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: on ? c.brand : c.border),
        ),
        child: Text('$label  $count',
            style: TextStyle(fontSize: 12, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? c.brand : c.textSecondary)),
      ),
    );
  }

  Widget _rowTile(LedgerPickRow r) {
    final c = context.comfort;
    final facts = [
      if (r.form.isNotEmpty) r.form,
      if (r.dose.isNotEmpty) r.dose,
      if (r.code.isNotEmpty) r.code,
      if (r.allDeleted)
        'removed from stock'
      else
        '${r.liveBatches} batch${r.liveBatches == 1 ? '' : 'es'}',
    ].join(' · ');
    final out = !r.allDeleted && r.qty <= 0;
    final low = !out && !r.allDeleted && r.qty < _lowBelow;
    return _tile(
      selected: widget.selectedKey == r.key,
      leading: MedicineIconBadge(name: r.name, type: r.form, size: 36, iconSize: 17, borderRadius: 10),
      title: r.name,
      line: facts,
      qty: r.allDeleted ? '—' : _n(r.qty),
      qtyTone: out ? c.danger : (low ? c.warning : c.textPrimary),
      qtyNote: r.allDeleted ? 'deleted' : (out ? 'out of stock' : (low ? 'low' : 'in stock')),
      faded: r.allDeleted,
      onTap: () => Navigator.pop(context, LedgerMedicinePick.one(r.first, r.key)),
    );
  }

  Widget _tile({
    required bool selected,
    required Widget leading,
    required String title,
    required String line,
    required String qty,
    required Color qtyTone,
    String qtyNote = 'in stock',
    bool faded = false,
    required VoidCallback onTap,
  }) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? c.brandSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Opacity(
            opacity: faded ? 0.6 : 1,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              child: Row(children: [
                leading,
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: c.textPrimary)),
                    const SizedBox(height: 2),
                    Text(line,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: c.textSecondary)),
                  ]),
                ),
                const SizedBox(width: 8),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text(qty, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: qtyTone)),
                  Text(qtyNote, style: TextStyle(fontSize: 10.5, color: faded ? c.textMuted : qtyTone.withValues(alpha: 0.8))),
                ]),
                if (selected) ...[
                  const SizedBox(width: 8),
                  Icon(GIcons.checkCircle, size: 18, color: c.brand),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
