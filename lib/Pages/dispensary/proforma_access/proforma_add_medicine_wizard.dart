// lib/pages/dispensary/proforma_access/proforma_add_medicine_wizard.dart
//
// "Add new medicine to proforma" (user, 2026-12-02): asks the name, whether it is an oral
// medicine / injectable / infusion / nebulization material / dressing or other consumable,
// the form, one or more doses with their unit, the default price and which branches see it.
// Each dose becomes one proforma row with the next free 3-digit barcode. This is the only
// way new medicines enter the proforma (Update Stock's Register New and Add Medicine open it).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../../services/branch_directory.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/master_proforma_service.dart';
import '../../../services/stock/proforma_branch_access.dart';

/// Opens the wizard. Returns the new proforma rows, or null when cancelled.
Future<List<Map<String, dynamic>>?> showProformaAddMedicineWizard(
  BuildContext context, {
  String? branchId,
  String initialName = '',
}) {
  return showDialog<List<Map<String, dynamic>>>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ProformaAddMedicineWizard(branchId: branchId, initialName: initialName),
  );
}

class _DoseRow {
  _DoseRow(this.unit) : amount = TextEditingController();
  final TextEditingController amount;
  String unit;
}

class _ProformaAddMedicineWizard extends StatefulWidget {
  const _ProformaAddMedicineWizard({this.branchId, this.initialName = ''});
  final String? branchId;
  final String initialName;

  @override
  State<_ProformaAddMedicineWizard> createState() => _ProformaAddMedicineWizardState();
}

class _ProformaAddMedicineWizardState extends State<_ProformaAddMedicineWizard> {
  static const _steps = ['Medicine', 'Kind & form', 'Doses & price', 'Branches'];

  int _step = 0;
  late final TextEditingController _name = TextEditingController(text: widget.initialName);
  final TextEditingController _price = TextEditingController();
  final TextEditingController _pack = TextEditingController();
  String? _kind;
  String? _form;
  bool _noDose = false;
  final List<_DoseRow> _doses = [];
  late final List<Map<String, String>> _branches = BranchDirectory.list();
  final Set<String> _visible = {};
  bool _saving = false;
  String? _error;

  late final String _role = LocalStorageService.getActiveUserRole();
  late final bool _hq = ProformaBranchAccess.isHqLevel(_role);
  late final String? _ownBranch =
      ProformaBranchAccess.branchKey(LocalStorageService.getActiveUserBranchId()) ?? ProformaBranchAccess.branchKey(widget.branchId);

  @override
  void initState() {
    super.initState();
    if (_hq) {
      _visible.addAll(_branches.map((b) => b['id']!));
    } else if (_ownBranch != null) {
      _visible.add(_ownBranch);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    _pack.dispose();
    for (final d in _doses) {
      d.amount.dispose();
    }
    super.dispose();
  }

  static String _defaultUnit(String? form) {
    switch ((form ?? '').toLowerCase()) {
      case 'syrup':
      case 'suspension':
      case 'drops':
      case 'infusion':
      case 'nebulization':
        return 'ml';
      case 'cream':
      case 'ointment':
        return 'g';
      case 'dressing item':
      case 'consumables':
      case 'others':
      case 'inhaler':
        return 'unit';
      default:
        return 'mg';
    }
  }

  static bool _consumableForm(String? form) =>
      const {'dressing item', 'consumables', 'others'}.contains((form ?? '').toLowerCase());

  List<String> get _doseTexts {
    if (_noDose) return const [];
    return [
      for (final d in _doses)
        if (d.amount.text.trim().isNotEmpty) d.unit == '%' ? '${d.amount.text.trim()}%' : '${d.amount.text.trim()} ${d.unit}',
    ];
  }

  /// Rows already in the proforma that look like this name (to avoid duplicates).
  List<Map<String, dynamic>> get _similar {
    final q = _name.text.trim().toLowerCase();
    if (q.length < 3) return const [];
    return MasterProformaService.getAllProformaItems()
        .where((m) => ((m['formula'] ?? m['name'] ?? '').toString().toLowerCase()).contains(q))
        .take(6)
        .toList();
  }

  String? _checkStep() {
    switch (_step) {
      case 0:
        if (_name.text.trim().length < 2) return 'Type the medicine name (generic formula).';
        return null;
      case 1:
        if (_kind == null) return 'Choose what kind of item it is.';
        if (_form == null) return 'Choose the form.';
        return null;
      case 2:
        if (!_noDose && _doseTexts.isEmpty) return 'Add at least one dose, or tick "No dose".';
        for (final d in _doseTexts) {
          if (MasterProformaService.findExactNameDoseTypeMatch(_name.text.trim(), _form!, d) != null) {
            return '${_name.text.trim()} $_form $d is already in the proforma.';
          }
        }
        return null;
      case 3:
        if (_visible.isEmpty) return 'Choose at least one branch that sees it.';
        return null;
    }
    return null;
  }

  void _next() {
    final err = _checkStep();
    setState(() => _error = err);
    if (err != null) return;
    if (_step < _steps.length - 1) {
      setState(() => _step++);
      if (_step == 2 && _doses.isEmpty && !_consumableForm(_form)) _doses.add(_DoseRow(_defaultUnit(_form)));
      if (_step == 2 && _consumableForm(_form) && _doses.isEmpty) _noDose = true;
    } else {
      _save();
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final rows = await ProformaBranchAccess.addMedicine(
        ProformaNewMedicine(
          name: _name.text.trim(),
          kind: _kind!,
          form: _form!,
          doses: _doseTexts,
          price: double.tryParse(_price.text.trim()) ?? 0,
          packBarcode: _pack.text.trim(),
        ),
        visibleIn: _visible,
        by: LocalStorageService.getActiveUsername(),
      );
      if (!mounted) return;
      Navigator.of(context).pop(rows);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e is StateError ? e.message : e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Dialog(
      backgroundColor: c.surface,
      insetPadding: const EdgeInsets.all(Gsp.sp4),
      shape: RoundedRectangleBorder(borderRadius: Gr.card),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620, maxHeight: 640),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          // Header
          Container(
            color: c.surfaceSunken,
            padding: const EdgeInsets.fromLTRB(Gsp.sp5, Gsp.sp4, Gsp.sp3, Gsp.sp3),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(GIcons.catalogue, color: c.brand),
                const SizedBox(width: Gsp.sp2),
                Expanded(child: Text('New medicine for the proforma', style: GText.h3(c.textPrimary))),
                IconButton(
                  tooltip: 'Close',
                  onPressed: _saving ? null : () => Navigator.of(context).pop(),
                  icon: const Icon(GIcons.close),
                ),
              ]),
              const SizedBox(height: Gsp.sp2),
              Row(children: [
                for (final (i, s) in _steps.indexed) ...[
                  if (i > 0) Expanded(child: Divider(color: i <= _step ? c.brand : c.border, thickness: 2)),
                  _StepDot(index: i, label: s, state: i < _step ? 2 : (i == _step ? 1 : 0)),
                ],
              ]),
            ]),
          ),
          Divider(height: 1, color: c.border),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(Gsp.sp5),
              child: switch (_step) {
                0 => _medicineStep(c),
                1 => _kindStep(c),
                2 => _doseStep(c),
                _ => _branchStep(c),
              },
            ),
          ),
          if (_error != null)
            Container(
              margin: const EdgeInsets.fromLTRB(Gsp.sp5, 0, Gsp.sp5, Gsp.sp2),
              padding: const EdgeInsets.all(Gsp.sp3),
              decoration: BoxDecoration(color: c.danger.withValues(alpha: 0.10), borderRadius: Gr.chip),
              child: Row(children: [
                Icon(GIcons.error, size: 18, color: c.danger),
                const SizedBox(width: Gsp.sp2),
                Expanded(child: Text(_error!, style: GText.body2(c.danger))),
              ]),
            ),
          Divider(height: 1, color: c.border),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp5, vertical: Gsp.sp3),
            child: Row(children: [
              if (_step > 0)
                OutlinedButton.icon(
                  onPressed: _saving ? null : () => setState(() {
                    _step--;
                    _error = null;
                  }),
                  icon: const Icon(GIcons.back, size: 18),
                  label: const Text('Back'),
                ),
              const Spacer(),
              FilledButton.icon(
                onPressed: _saving ? null : _next,
                icon: _saving
                    ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
                    : Icon(_step == _steps.length - 1 ? GIcons.check : GIcons.forward, size: 18),
                label: Text(_step == _steps.length - 1 ? 'Add to proforma' : 'Next'),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _label(GComfortColors c, String text, [String? hint]) => Padding(
        padding: const EdgeInsets.only(bottom: Gsp.sp2, top: Gsp.sp2),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(text, style: GText.body1Bold(c.textPrimary)),
          if (hint != null) Text(hint, style: GText.caption(c.textMuted)),
        ]),
      );

  Widget _medicineStep(GComfortColors c) {
    final similar = _similar;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _label(c, 'Name / formula', 'The generic name, not a brand (e.g. "Ceftriaxone"). A brand can go in brackets.'),
      TextField(
        controller: _name,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        decoration: const InputDecoration(hintText: 'e.g. Ceftriaxone'),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _next(),
      ),
      if (similar.isNotEmpty) ...[
        const SizedBox(height: Gsp.sp3),
        Text('Already in the proforma — is it one of these?', style: GText.caption(c.warning)),
        const SizedBox(height: Gsp.sp1),
        for (final m in similar)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              '${MasterProformaService.displayBarcode((m['barcode'] ?? '').toString(), m['type']?.toString())}  ·  ${(m['formula'] ?? m['name']).toString()}  ${(m['dose'] ?? '').toString()}  ·  ${(m['type'] ?? '').toString()}',
              style: GText.body2(c.textSecondary),
            ),
          ),
      ],
      _label(c, 'Pack barcode (optional)', 'The printed barcode on the box, if you want to scan it later.'),
      TextField(controller: _pack, decoration: const InputDecoration(hintText: 'Leave empty if none')),
    ]);
  }

  Widget _choice(GComfortColors c, String label, bool selected, VoidCallback onTap) => ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => onTap(),
        selectedColor: c.brand.withValues(alpha: 0.16),
        labelStyle: GText.body2(selected ? c.brandStrong : c.textPrimary).copyWith(fontWeight: selected ? FontWeight.w700 : null),
        side: BorderSide(color: selected ? c.brand : c.border),
      );

  Widget _kindStep(GComfortColors c) {
    final forms = _kind == null ? const <String>[] : ProformaBranchAccess.formsByKind[_kind]!;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _label(c, 'What kind of item is it?'),
      Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
        for (final k in ProformaBranchAccess.kinds)
          _choice(c, k, _kind == k, () => setState(() {
                _kind = k;
                final f = ProformaBranchAccess.formsByKind[k]!;
                _form = f.length == 1 ? f.first : (f.contains(_form) ? _form : null);
                for (final d in _doses) {
                  d.unit = _defaultUnit(_form);
                }
              })),
      ]),
      if (_kind != null) ...[
        _label(c, 'In what form?', _kind == 'Nebulization material' ? 'Nebulization materials are used through the nebulization kit.' : null),
        Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
          for (final f in forms)
            _choice(c, f, _form == f, () => setState(() {
                  _form = f;
                  for (final d in _doses) {
                    d.unit = _defaultUnit(f);
                  }
                })),
        ]),
      ],
    ]);
  }

  Widget _doseStep(GComfortColors c) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _label(c, 'Doses', 'Each dose becomes its own row in the proforma with its own barcode.'),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        value: _noDose,
        onChanged: (v) => setState(() => _noDose = v == true),
        title: Text('No dose (one item, e.g. a dressing or a consumable)', style: GText.body2(c.textPrimary)),
        controlAffinity: ListTileControlAffinity.leading,
      ),
      if (!_noDose) ...[
        for (final (i, d) in _doses.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: Gsp.sp2),
            child: Row(children: [
              SizedBox(
                width: 140,
                child: TextField(
                  controller: d.amount,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9./+]'))],
                  decoration: InputDecoration(labelText: 'Dose ${i + 1}', isDense: true),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: Gsp.sp2),
              SizedBox(
                width: 110,
                child: DropdownButtonFormField<String>(
                  initialValue: d.unit,
                  isDense: true,
                  decoration: const InputDecoration(labelText: 'Unit', isDense: true),
                  items: [for (final u in ProformaBranchAccess.doseUnits) DropdownMenuItem(value: u, child: Text(u))],
                  onChanged: (v) => setState(() => d.unit = v ?? d.unit),
                ),
              ),
              const SizedBox(width: Gsp.sp2),
              if (_doses.length > 1)
                IconButton(
                  tooltip: 'Remove this dose',
                  onPressed: () => setState(() => _doses.removeAt(i).amount.dispose()),
                  icon: Icon(GIcons.delete, color: c.textMuted, size: 20),
                ),
            ]),
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: () => setState(() => _doses.add(_DoseRow(_doses.isEmpty ? _defaultUnit(_form) : _doses.last.unit))),
            icon: const Icon(GIcons.add, size: 18),
            label: const Text('Add another dose'),
          ),
        ),
      ],
      _label(c, 'Default price (Rs, per unit)', 'Used when stock is added without a price. Can be 0.'),
      SizedBox(
        width: 200,
        child: TextField(
          controller: _price,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
          decoration: const InputDecoration(prefixText: 'Rs ', hintText: '0'),
        ),
      ),
    ]);
  }

  Widget _branchStep(GComfortColors c) {
    final doses = _doseTexts;
    final rows = doses.isEmpty ? ['Standard'] : doses;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _label(
        c,
        'Which branches see it in their proforma?',
        _hq ? 'Branches left unticked will not see it. You can change this any time.' : 'You can add it for your own branch. HQ can show it to other branches.',
      ),
      for (final b in _branches)
        CheckboxListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _visible.contains(b['id']),
          onChanged: (_hq || b['id'] == _ownBranch)
              ? (v) => setState(() => v == true ? _visible.add(b['id']!) : _visible.remove(b['id']))
              : null,
          title: Text(b['name']!, style: GText.body2(c.textPrimary)),
        ),
      const SizedBox(height: Gsp.sp3),
      Container(
        padding: const EdgeInsets.all(Gsp.sp3),
        decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: Gr.chip, border: Border.all(color: c.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('WILL BE ADDED', style: GText.overline(c.textMuted)),
          const SizedBox(height: Gsp.sp1),
          for (final d in rows)
            Text('${_name.text.trim()}  ·  $_form  ·  $d', style: GText.body2(c.textPrimary)),
          const SizedBox(height: Gsp.sp1),
          Text('Each row gets the next free barcode. Stock is added afterwards from Add Medicine.', style: GText.caption(c.textMuted)),
        ]),
      ),
    ]);
  }
}

class _StepDot extends StatelessWidget {
  const _StepDot({required this.index, required this.label, required this.state});
  final int index;
  final String label;

  /// 0 = later, 1 = current, 2 = done.
  final int state;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final on = state > 0;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: 26,
        height: 26,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: on ? c.brand : c.surface,
          border: Border.all(color: on ? c.brand : c.border, width: 2),
        ),
        child: state == 2
            ? Icon(GIcons.check, size: 14, color: c.onBrand)
            : Text('${index + 1}', style: GText.caption(on ? c.onBrand : c.textMuted).copyWith(fontWeight: FontWeight.w700)),
      ),
      const SizedBox(height: 2),
      Text(label, style: GText.caption(state == 1 ? c.textPrimary : c.textMuted)),
    ]);
  }
}
