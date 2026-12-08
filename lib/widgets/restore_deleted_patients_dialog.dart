// lib/widgets/restore_deleted_patients_dialog.dart
//
// Patients › "Restore deleted" (user, 2026-12-08: "restore these deleted adults"). Lists
// the patients the cloud holds as deleted for the branches on screen, adults ticked, and
// restores the ticked ones through PatientRestore (cloud mark cleared, shared deleted list
// cleared, every PC takes them back).

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:intl/intl.dart';

import '../services/patient_restore.dart';
import 'gmwf_dialog.dart';
import 'gmwf_empty_state.dart';
import 'gmwf_loading.dart';

/// Opens the window; returns how many patients were restored (0 when none).
Future<int> showRestoreDeletedPatientsDialog(BuildContext context, {required List<String> branchIds}) async {
  final n = await showDialog<int>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _RestoreDeletedPatientsDialog(branchIds: branchIds),
  );
  return n ?? 0;
}

class _RestoreDeletedPatientsDialog extends StatefulWidget {
  const _RestoreDeletedPatientsDialog({required this.branchIds});
  final List<String> branchIds;

  @override
  State<_RestoreDeletedPatientsDialog> createState() => _RestoreDeletedPatientsDialogState();
}

class _RestoreDeletedPatientsDialogState extends State<_RestoreDeletedPatientsDialog> {
  List<DeletedPatient>? _rows;
  String? _error;
  bool _adultsOnly = true;
  final Set<String> _ticked = <String>{};
  String _search = '';
  bool _busy = false;
  final _reason = TextEditingController(text: 'Deleted by mistake');

  String _key(DeletedPatient r) => '${r.branchId}/${r.id}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _rows = null;
      _error = null;
    });
    try {
      final rows = await PatientRestore.loadFromCloud(widget.branchIds);
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _ticked
          ..clear()
          ..addAll(rows.where((r) => !r.isChild).map(_key));
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'The deleted patients could not be read from the cloud. Check the internet '
          '(or the daily cloud limit) and press Try again. ($e)');
    }
  }

  List<DeletedPatient> get _shown {
    final q = _search.trim().toLowerCase();
    return (_rows ?? const <DeletedPatient>[])
        .where((r) => !_adultsOnly || !r.isChild)
        .where((r) => q.isEmpty || r.name.toLowerCase().contains(q) || r.cnic.replaceAll('-', '').contains(q.replaceAll('-', '')))
        .toList();
  }

  Future<void> _restore() async {
    final pick = (_rows ?? const <DeletedPatient>[]).where((r) => _ticked.contains(_key(r))).toList();
    if (pick.isEmpty) return;
    setState(() => _busy = true);
    final failed = <String>[];
    final n = await PatientRestore.restore(pick, reason: _reason.text, failed: failed);
    if (!mounted) return;
    setState(() => _busy = false);
    if (failed.isNotEmpty) {
      await GmwfDialog.show<void>(
        context,
        icon: Icons.cloud_off_rounded,
        tone: context.comfort.warning,
        title: '$n restored, ${failed.length} not',
        body: Text(
          'These could not be restored because the cloud did not answer: ${failed.take(12).join(', ')}'
          '${failed.length > 12 ? ' …' : ''}. Open this window again later and restore them.',
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
      );
      if (!mounted) return;
    }
    Navigator.pop(context, n);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final rows = _rows;
    final shown = _shown;
    final tickedCount = (rows ?? const <DeletedPatient>[]).where((r) => _ticked.contains(_key(r))).length;
    final fmt = DateFormat('dd-MM-yyyy, hh:mm a');

    Widget body;
    if (_error != null) {
      body = Column(mainAxisSize: MainAxisSize.min, children: [
        Text(_error!, style: GText.body2(c.danger)),
        const SizedBox(height: Gsp.sp3),
        FilledButton.icon(onPressed: _load, icon: const Icon(Icons.refresh_rounded, size: 18), label: const Text('Try again')),
      ]);
    } else if (rows == null) {
      body = const SizedBox(height: 220, child: GmwfLoading(message: 'Reading deleted patients from the cloud…'));
    } else if (rows.isEmpty) {
      body = const GmwfEmptyState(
        illustration: GEmptyIllustrationKind.search,
        title: 'No deleted patients',
        message: 'The cloud holds no deleted patients for these branches.',
      );
    } else {
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
          'The cloud kept every deleted patient\'s details. Tick who comes back and press Restore: '
          'they return on every PC, with their tokens and history.',
          style: GText.body2(c.textSecondary),
        ),
        const SizedBox(height: Gsp.sp3),
        Wrap(spacing: Gsp.sp3, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SizedBox(
            width: 240,
            child: TextField(
              decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.search_rounded, size: 18), hintText: 'Search name or CNIC'),
              onChanged: (v) => setState(() => _search = v),
            ),
          ),
          FilterChip(
            label: const Text('Adults only'),
            selected: _adultsOnly,
            onSelected: (v) => setState(() => _adultsOnly = v),
          ),
          TextButton(
            onPressed: () => setState(() => _ticked.addAll(shown.map(_key))),
            child: Text('Tick all shown (${shown.length})'),
          ),
          TextButton(onPressed: () => setState(_ticked.clear), child: const Text('Untick all')),
        ]),
        const SizedBox(height: Gsp.sp2),
        Container(
          height: 360,
          decoration: BoxDecoration(border: Border.all(color: c.border), borderRadius: BorderRadius.circular(Gr.r3)),
          child: ListView.builder(
            itemCount: shown.length,
            itemBuilder: (_, i) {
              final r = shown[i];
              final k = _key(r);
              final when = r.deletedAt;
              return CheckboxListTile(
                dense: true,
                value: _ticked.contains(k),
                onChanged: _busy ? null : (v) => setState(() => v == true ? _ticked.add(k) : _ticked.remove(k)),
                title: Text(r.name, style: GText.body2Bold(c.textPrimary)),
                subtitle: Text(
                  [
                    r.isChild ? 'Child of ${r.cnic}' : 'Adult · ${r.cnic}',
                    r.branchId,
                    if (when != null) 'deleted ${fmt.format(when.toLocal())}',
                  ].join('  ·  '),
                  style: GText.caption(c.textSecondary),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: Gsp.sp3),
        TextField(
          controller: _reason,
          decoration: const InputDecoration(isDense: true, labelText: 'Reason (kept in the audit log)'),
        ),
      ]);
    }

    return GmwfDialog(
      icon: Icons.restore_rounded,
      title: 'Restore deleted patients',
      subtitle: rows == null ? null : '${rows.length} deleted · ${rows.where((r) => !r.isChild).length} adults',
      maxWidth: 720,
      body: body,
      onClose: _busy ? () {} : null,
      actions: [
        OutlinedButton(onPressed: _busy ? null : () => Navigator.pop(context, 0), child: const Text('Cancel')),
        GmwfPrimaryButton(
          label: 'Restore $tickedCount',
          icon: Icons.restore_rounded,
          busy: _busy,
          busyLabel: 'Restoring…',
          onPressed: tickedCount == 0 || _busy || _reason.text.trim().isEmpty ? null : _restore,
        ),
      ],
    );
  }
}
