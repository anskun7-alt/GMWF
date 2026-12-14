// lib/pages/office/branch_incharge_dialogs.dart
//
// Branches management › person in charge (user, 2026-12-11: "what if we need to change a
// person in charge or that employee or user left and we need a new one …").
//
//   • InchargeHandoverDialog — "Change person in charge": the new person (a user / employee
//     of the branch, or typed), the day it takes effect (dd-MM-yyyy, default today) and a
//     reason. The person before goes into the branch's history; a later date waits as a
//     planned change. Rules in lib/services/branch_incharge.dart.
//   • showInchargeHistory — past in-charges with from / to, set by and reason.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf/services/branch_incharge.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf/widgets/gmwf_notify.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;

import 'branch_profile_dialog.dart';

String _dmyText(String ymd) {
  final d = DateTime.tryParse(ymd);
  return d == null ? '' : GmwfDates.dmy(d);
}

class InchargeHandoverDialog extends StatefulWidget {
  const InchargeHandoverDialog({super.key, required this.branchId, required this.branch, required this.branchName});

  final String branchId;
  final Map<String, dynamic> branch;
  final String branchName;

  /// true when a change was saved.
  static Future<bool> show(BuildContext context,
      {required String branchId, required Map<String, dynamic> branch, required String branchName}) async {
    final r = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => InchargeHandoverDialog(branchId: branchId, branch: branch, branchName: branchName),
    );
    return r == true;
  }

  @override
  State<InchargeHandoverDialog> createState() => _InchargeHandoverDialogState();
}

class _InchargeHandoverDialogState extends State<InchargeHandoverDialog> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _reason = TextEditingController();
  InchargePerson? _person;
  DateTime _from = DateTime.now();
  bool _saving = false;
  bool _tried = false;

  late final InchargeState _now = BranchIncharge.shown(widget.branch);

  @override
  void initState() {
    super.initState();
    for (final c in [_name, _phone, _reason]) {
      c.addListener(() => setState(() {}));
    }
    if (_now.hasLeft) _reason.text = 'Previous in-charge ${_now.left}';
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _reason.dispose();
    super.dispose();
  }

  bool get _future => BranchIncharge.ymd(_from).compareTo(BranchIncharge.ymd(DateTime.now())) > 0;

  String? get _nameProblem => _name.text.trim().isEmpty ? 'Pick a person or type the new in-charge\'s name' : null;
  String? get _phoneProblem => BranchProfile.phoneProblem(_phone.text);
  String? get _reasonProblem => _reason.text.trim().isEmpty ? 'Write why the in-charge changes' : null;
  String? get _sameProblem {
    final p = _person;
    final cur = _now.person;
    if (p != null && cur != null && p.kind == cur.kind && p.id == cur.id) return 'This person is already the in-charge';
    if (p == null && cur == null && _now.name.isNotEmpty && _name.text.trim().toLowerCase() == _now.name.toLowerCase()) {
      return 'This person is already the in-charge';
    }
    return null;
  }

  Future<void> _pick() async {
    final picked = await InchargePickerDialog.pick(context, branchId: widget.branchId, branchName: widget.branchName);
    if (picked == null || !mounted) return;
    setState(() {
      _person = picked;
      _name.text = picked.name;
      _phone.text = picked.phone;
    });
  }

  Future<void> _pickDate() async {
    final d = await showGmwfDatePicker(
      context: context,
      initialDate: _from,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (d != null && mounted) setState(() => _from = d);
  }

  Future<void> _save() async {
    setState(() => _tried = true);
    if (_nameProblem != null || _phoneProblem != null || _reasonProblem != null || _sameProblem != null) return;
    setState(() => _saving = true);
    final who = branchEditorName();
    final fields = BranchIncharge.handoverFields(
      widget.branch,
      person: _person,
      name: _name.text,
      phone: _phone.text,
      from: _from,
      reason: _reason.text,
      by: who,
    );
    final newLabel = _person == null ? _name.text.trim() : '${_person!.label}: ${_person!.name}';
    final oldLabel = _now.person == null ? _now.name : '${_now.person!.label}: ${_now.name}';
    try {
      final uploaded = await saveBranchFields(
        widget.branchId,
        fields,
        action: 'change_branch_incharge',
        reason: _future
            ? 'Planned: new person in charge from ${GmwfDates.dmy(_from)}. ${_reason.text.trim()}'
            : 'Person in charge changed from ${GmwfDates.dmy(_from)}. ${_reason.text.trim()}',
        changes: [
          {
            'field': _future ? 'Planned person in charge' : 'Person in charge',
            'oldValue': _future ? (_now.upcoming?.name ?? '') : oldLabel,
            'newValue': '$newLabel (from ${GmwfDates.dmy(_from)})',
          },
        ],
      );
      widget.branch.addAll(fields);
      if (!mounted) return;
      Navigator.of(context).pop(true);
      unawaited(GmwfNotify.saved(
        null,
        _future ? 'New in-charge from ${GmwfDates.dmy(_from)}' : 'Person in charge of ${widget.branchName}',
        uploaded: uploaded,
      ));
    } catch (e, st) {
      logQuiet(e, st, 'branch_incharge_dialogs#save');
      if (!mounted) return;
      setState(() => _saving = false);
      unawaited(GmwfNotify.failed(null, 'Could not change the person in charge', why: '$e'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    Widget err(String? why) => !_tried || why == null
        ? const SizedBox.shrink()
        : Padding(padding: const EdgeInsets.only(top: 4), child: Text(why, style: GText.caption(c.danger)));

    return GmwfDialog(
      icon: GIcons.users,
      title: 'Change person in charge',
      subtitle: widget.branchName,
      maxWidth: 560,
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // Who is in charge now.
        Container(
          padding: const EdgeInsets.all(Gsp.sp2),
          decoration: BoxDecoration(
            color: c.surfaceSunken,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _now.hasLeft ? c.warning : c.border),
          ),
          child: Row(children: [
            Icon(GIcons.profile, size: 18, color: _now.hasLeft ? c.warning : c.textSecondary),
            const SizedBox(width: Gsp.sp2),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('In charge now', style: GText.caption(c.textMuted)),
                Text(_now.name.isEmpty ? 'Nobody set' : _now.name, style: GText.body2Bold(c.textPrimary)),
                if (_now.hasLeft)
                  Text(BranchIncharge.leftText(_now, GmwfDates.dmy), style: GText.caption(c.warning)),
                if (_now.since.isNotEmpty)
                  Text('In charge since ${_dmyText(_now.since)}', style: GText.caption(c.textSecondary)),
              ]),
            ),
          ]),
        ),
        const SizedBox(height: Gsp.sp3),
        Text('New person in charge', style: GText.body2Bold(c.textPrimary)),
        const SizedBox(height: Gsp.sp1),
        if (_person != null)
          Container(
            padding: const EdgeInsets.all(Gsp.sp2),
            decoration: BoxDecoration(
              color: c.brand.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.brand.withValues(alpha: 0.30)),
            ),
            child: Row(children: [
              GmwfIconTile(icon: _person!.kind == InchargeKind.user ? GIcons.profile : GIcons.employee, size: 34),
              const SizedBox(width: Gsp.sp2),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_person!.name, style: GText.body2Bold(c.textPrimary)),
                  Text('${_person!.tag} · ${_person!.label}', style: GText.caption(c.textSecondary)),
                ]),
              ),
              TextButton(onPressed: _pick, child: const Text('Change')),
              TextButton(
                onPressed: () => setState(() => _person = null),
                child: const Text('Type instead'),
              ),
            ]),
          )
        else
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              onPressed: _pick,
              icon: const Icon(GIcons.users, size: 16),
              label: const Text('Pick a user or employee'),
            ),
          ),
        const SizedBox(height: Gsp.sp2),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(
                controller: _name,
                enabled: _person == null,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              err(_nameProblem ?? _sameProblem),
            ]),
          ),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9-]')), LengthLimitingTextInputFormatter(12)],
                decoration: const InputDecoration(labelText: 'Phone', hintText: '03xx-xxxxxxx'),
              ),
              err(_phoneProblem),
            ]),
          ),
        ]),
        const SizedBox(height: Gsp.sp3),
        Text('Takes effect on', style: GText.body2Bold(c.textPrimary)),
        const SizedBox(height: Gsp.sp1),
        Row(children: [
          OutlinedButton.icon(
            onPressed: _pickDate,
            icon: const Icon(GIcons.calendar, size: 16),
            label: Text(GmwfDates.dmy(_from)),
          ),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Text(
              _future
                  ? '${_now.name.isEmpty ? 'Nobody' : _now.name} stays in charge until then.'
                  : 'The new person is in charge from this day. ${_now.name.isEmpty ? '' : '${_now.name} goes into the history.'}',
              style: GText.caption(c.textSecondary),
            ),
          ),
        ]),
        if (_now.upcoming != null)
          Padding(
            padding: const EdgeInsets.only(top: Gsp.sp1),
            child: Text(
              'A change is already planned (${_now.upcoming!.name} from ${_dmyText(_now.upcoming!.from)}). '
              '${_future ? 'This one replaces it.' : 'It is cancelled by this change.'}',
              style: GText.caption(c.warning),
            ),
          ),
        const SizedBox(height: Gsp.sp3),
        TextField(
          controller: _reason,
          maxLines: 2,
          decoration: const InputDecoration(labelText: 'Reason', hintText: 'e.g. transferred, resigned, new appointment'),
        ),
        err(_reasonProblem),
      ]),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        GmwfPrimaryButton(
          label: _future ? 'Plan the change' : 'Change in-charge',
          icon: GIcons.check,
          busy: _saving,
          busyLabel: 'Saving…',
          onPressed: _saving ? null : _save,
        ),
      ],
    );
  }
}

/// Past in-charges of a branch, newest first.
Future<void> showInchargeHistory(BuildContext context, {required String branchName, required InchargeState state}) {
  return GmwfDialog.show(
    context,
    icon: GIcons.history,
    title: 'Past in-charges',
    subtitle: branchName,
    body: Builder(builder: (context) {
      final c = context.comfort;
      if (state.history.isEmpty) {
        return const GmwfEmptyState(
          illustration: GEmptyIllustrationKind.people,
          title: 'History starts with the next change',
          message: 'Each time the person in charge changes, the one before is listed here.',
        );
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final (i, h) in state.history.indexed)
          Container(
            padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
            decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(
                h.kind == InchargeKind.employee ? GIcons.employee : GIcons.profile,
                size: 18,
                color: c.textSecondary,
              ),
              const SizedBox(width: Gsp.sp2),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(h.name, style: GText.body2Bold(c.textPrimary)),
                  Text(
                    [
                      '${h.from.isEmpty ? 'Start not known' : _dmyText(h.from)} to ${h.to.isEmpty ? '?' : _dmyText(h.to)}',
                      if (h.phone.isNotEmpty) h.phone,
                    ].join(' · '),
                    style: GText.caption(c.textSecondary),
                  ),
                  if (h.setBy.isNotEmpty || h.reason.isNotEmpty)
                    Text(
                      [if (h.setBy.isNotEmpty) 'Set by ${h.setBy}', if (h.reason.isNotEmpty) h.reason].join(' · '),
                      style: GText.caption(c.textMuted),
                    ),
                ]),
              ),
            ]),
          ),
      ]);
    }),
  );
}
