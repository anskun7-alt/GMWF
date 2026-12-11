// lib/pages/office/branch_profile_dialog.dart
//
// Branches management › Edit details (user, 2026-12-11: "the branch details and things should
// be edited from branches management … redesign … what data they need to edit as well").
//
// One window, two tabs:
//   Details  — name (English / Urdu), city, address, map link, person in charge + phone,
//              opened on, notes.
//   Contacts — helpline (printed on receipts, donor messages, prescriptions), landline,
//              WhatsApp number for reports, other numbers.
//
// Saved into the one branch record (BranchDeskSettings.saveRecordFields: every stored copy,
// open screens told), then the cloud `branches/<id>` (merge, 6 s); no answer = queued as
// `update_branch`. Every change is written to the audit log with old → new.
//
// Helpline rule: a number already saved as ANOTHER branch's helpline is warned about (that is
// how Gujrat ended up showing Sialkot's number). No number is filled in by itself any more.

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf/services/branch_desk_settings.dart';
import 'package:gmwf/services/branch_directory.dart';
import 'package:gmwf/services/branch_incharge.dart';
import 'package:gmwf/services/branch_records.dart';
import 'package:gmwf/services/finance_local_storage.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/whatsapp_desktop_sender.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf/widgets/gmwf_notify.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;

/// The branch fields this window edits, in one place (also read by the branch panel).
class BranchProfile {
  static const nameUrdu = 'nameUrdu';
  static const city = 'city';
  static const address = 'address';
  static const mapLink = 'mapLink';
  static const inchargeName = 'inchargeName';
  static const inchargePhone = 'inchargePhone';
  static const openedOn = 'openedOn'; // yyyy-MM-dd
  static const notes = 'notes';

  static const helpline = 'verificationPhone'; // also written as complaintPhone
  static const landline = 'phone';
  static const otherNumbers = 'contactNumbers';
  static const whatsappReports = WhatsAppDesktopSender.branchFieldKey;

  static String text(Map branch, String key) => (branch[key] ?? '').toString().trim();

  static String helplineOf(Map branch) {
    final v = text(branch, helpline);
    return v.isNotEmpty ? v : text(branch, 'complaintPhone');
  }

  static List<String> otherNumbersOf(Map branch) {
    final raw = branch[otherNumbers];
    if (raw is List) return [for (final e in raw) if (e.toString().trim().isNotEmpty) e.toString().trim()];
    final s = (raw ?? '').toString();
    return [for (final p in s.split(RegExp(r'[,\n]'))) if (p.trim().isNotEmpty) p.trim()];
  }

  /// Digits only ("+92 331-8525333" → "923318525333").
  static String digits(String v) => v.replaceAll(RegExp(r'\D'), '');

  /// Same phone line, whatever way it is written (0331…, 92331…, +92 331…).
  static String phoneKey(String v) {
    var d = digits(v);
    if (d.startsWith('0092')) d = d.substring(4);
    if (d.startsWith('92') && d.length == 12) d = d.substring(2);
    if (d.startsWith('0')) d = d.substring(1);
    return d;
  }

  /// null = fine; otherwise what is wrong, in plain words. Empty is fine (optional fields).
  static String? phoneProblem(String v) {
    final t = v.trim();
    if (t.isEmpty) return null;
    if (RegExp(r'[^0-9+\-\s()]').hasMatch(t)) return 'Use digits only, for example 0331-8525333';
    final n = phoneKey(t).length;
    if (n < 9 || n > 11) return 'This does not look like a full phone number';
    return null;
  }

  /// Other branches whose helpline is this number.
  static List<String> branchesWithHelpline(String number, String exceptBranchId) {
    final key = phoneKey(number);
    if (key.isEmpty) return const [];
    final out = <String>[];
    try {
      for (final e in BranchRecords.allById().entries) {
        final id = (e.value['id'] ?? e.key).toString().toLowerCase().trim();
        if (id == exceptBranchId.toLowerCase().trim()) continue;
        if (phoneKey(helplineOf(e.value)) == key) {
          out.add((e.value['name'] ?? id).toString());
        }
      }
    } catch (e, st) {
      logQuiet(e, st, 'branch_profile_dialog#1');
    }
    return out;
  }

  /// Details a branch should have that are still empty (shown on the panel).
  static List<String> missing(Map branch) => [
        if (text(branch, city).isEmpty) 'city',
        if (text(branch, address).isEmpty) 'address',
        if (text(branch, inchargeName).isEmpty) 'person in charge',
        if (helplineOf(branch).isEmpty) 'helpline',
      ];
}

enum BranchProfileTab { details, contacts }

class BranchProfileDialog extends StatefulWidget {
  const BranchProfileDialog({
    super.key,
    required this.branchId,
    required this.branch,
    this.initialTab = BranchProfileTab.details,
  });

  final String branchId;
  final Map<String, dynamic> branch;
  final BranchProfileTab initialTab;

  /// true when something was saved.
  static Future<bool> show(
    BuildContext context, {
    required String branchId,
    required Map<String, dynamic> branch,
    BranchProfileTab initialTab = BranchProfileTab.details,
  }) async {
    final r = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => BranchProfileDialog(branchId: branchId, branch: branch, initialTab: initialTab),
    );
    return r == true;
  }

  @override
  State<BranchProfileDialog> createState() => _BranchProfileDialogState();
}

class _BranchProfileDialogState extends State<BranchProfileDialog> {
  late int _tab = widget.initialTab.index;
  bool _saving = false;
  bool _tried = false;

  late final Map<String, TextEditingController> _ctrl;
  DateTime? _openedOn;

  /// Person in charge linked to a user account / HR employee (BranchIncharge), or null.
  InchargePerson? _linked;
  static const _linkKey = 'inchargeLink';
  late final Map<String, String> _opened; // what was there when the window opened

  static const _textKeys = [
    'name',
    BranchProfile.nameUrdu,
    BranchProfile.city,
    BranchProfile.address,
    BranchProfile.mapLink,
    BranchProfile.inchargeName,
    BranchProfile.inchargePhone,
    BranchProfile.notes,
    BranchProfile.helpline,
    BranchProfile.landline,
    BranchProfile.whatsappReports,
    BranchProfile.otherNumbers,
  ];

  @override
  void initState() {
    super.initState();
    final b = widget.branch;
    String initial(String key) {
      if (key == BranchProfile.helpline) return BranchProfile.helplineOf(b);
      if (key == BranchProfile.otherNumbers) return BranchProfile.otherNumbersOf(b).join('\n');
      return BranchProfile.text(b, key);
    }

    _ctrl = {for (final k in _textKeys) k: TextEditingController(text: initial(k))};
    for (final c in _ctrl.values) {
      c.addListener(_changed);
    }
    _openedOn = DateTime.tryParse(BranchProfile.text(b, BranchProfile.openedOn));
    _linked = BranchIncharge.shown(b).person;
    _opened = _values();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final c in _ctrl.values) {
      c.dispose();
    }
    super.dispose();
  }

  String _v(String key) => _ctrl[key]!.text.trim();

  Map<String, String> _values() => {
        for (final k in _textKeys) k: _v(k),
        BranchProfile.openedOn: _openedOn == null ? '' : _ymd(_openedOn!),
        _linkKey: _linked == null ? '' : '${_linked!.label}: ${_linked!.name} (${BranchIncharge.linkKey(_linked!.kind, _linked!.id)})',
      };

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  bool get _dirty {
    final now = _values();
    return now.entries.any((e) => _opened[e.key] != e.value);
  }

  String? _problem(String key) {
    if (key == 'name' && _v('name').isEmpty) return 'A branch needs a name';
    if (key == BranchProfile.mapLink) {
      final v = _v(key);
      if (v.isNotEmpty && !RegExp(r'^https?://', caseSensitive: false).hasMatch(v)) {
        return 'Paste the full link, starting with https://';
      }
      return null;
    }
    if (key == BranchProfile.otherNumbers) {
      for (final p in _v(key).split(RegExp(r'[,\n]'))) {
        final why = BranchProfile.phoneProblem(p);
        if (why != null) return '"${p.trim()}": $why';
      }
      return null;
    }
    if (key == BranchProfile.helpline ||
        key == BranchProfile.landline ||
        key == BranchProfile.whatsappReports ||
        key == BranchProfile.inchargePhone) {
      return BranchProfile.phoneProblem(_v(key));
    }
    return null;
  }

  int _problemsIn(BranchProfileTab tab) {
    final keys = tab == BranchProfileTab.details
        ? ['name', BranchProfile.mapLink, BranchProfile.inchargePhone]
        : [BranchProfile.helpline, BranchProfile.landline, BranchProfile.whatsappReports, BranchProfile.otherNumbers];
    return keys.where((k) => _problem(k) != null).length;
  }

  Future<void> _save() async {
    setState(() => _tried = true);
    final bad = BranchProfileTab.values.where((t) => _problemsIn(t) > 0).toList();
    if (bad.isNotEmpty) {
      setState(() => _tab = bad.first.index);
      return;
    }
    setState(() => _saving = true);

    final now = _values();
    final who = LocalStorageService.getActiveUserData()['name']?.toString().trim().isNotEmpty == true
        ? LocalStorageService.getActiveUserData()['name'].toString()
        : (FirebaseAuth.instance.currentUser?.displayName ?? FirebaseAuth.instance.currentUser?.email ?? 'Unknown');
    final stamp = DateTime.now().toUtc().toIso8601String();

    final data = <String, dynamic>{
      'name': now['name'],
      BranchProfile.nameUrdu: now[BranchProfile.nameUrdu],
      BranchProfile.city: now[BranchProfile.city],
      BranchProfile.address: now[BranchProfile.address],
      BranchProfile.mapLink: now[BranchProfile.mapLink],
      BranchProfile.inchargeName: now[BranchProfile.inchargeName],
      BranchProfile.inchargePhone: now[BranchProfile.inchargePhone],
      BranchProfile.openedOn: now[BranchProfile.openedOn],
      BranchProfile.notes: now[BranchProfile.notes],
      BranchProfile.helpline: now[BranchProfile.helpline],
      'complaintPhone': now[BranchProfile.helpline],
      BranchProfile.landline: now[BranchProfile.landline],
      BranchProfile.whatsappReports: now[BranchProfile.whatsappReports],
      BranchProfile.otherNumbers: [
        for (final p in now[BranchProfile.otherNumbers]!.split(RegExp(r'[,\n]')))
          if (p.trim().isNotEmpty) p.trim(),
      ],
      // The link is written only when it changed (its time = when it was made).
      if (_opened[_linkKey] != now[_linkKey]) ...BranchIncharge.linkFields(_linked),
      'detailsUpdatedAt': stamp,
      'detailsUpdatedBy': who,
      'updatedAt': stamp,
    };

    final changes = <Map<String, dynamic>>[
      for (final e in now.entries)
        if (_opened[e.key] != e.value) {'field': _label(e.key), 'oldValue': _opened[e.key], 'newValue': e.value},
    ];

    try {
      // 1. This PC first (every stored copy of the branch, open screens told).
      await BranchDeskSettings.saveRecordFields(widget.branchId, {...data, 'id': widget.branchId});

      // 2. The cloud; no answer in 6 s = queued, uploaded by the normal sync.
      var uploaded = true;
      try {
        await FirebaseFirestore.instance
            .collection('branches')
            .doc(widget.branchId)
            .set(data, SetOptions(merge: true))
            .timeout(const Duration(seconds: 6));
      } catch (e, st) {
        uploaded = false;
        logQuiet(e, st, 'branch_profile_dialog#2');
        try {
          await LocalStorageService.enqueueSync({
            'type': 'update_branch',
            'collection': 'branches',
            'docId': widget.branchId,
            'branchId': widget.branchId,
            'data': data,
            'timestamp': stamp,
          });
        } catch (e2, st2) {
          logQuiet(e2, st2, 'branch_profile_dialog#3');
        }
      }

      // 3. Audit: what changed, old → new.
      try {
        await FinanceLocalStorage.logAction(
          branchId: widget.branchId,
          entityType: 'branch',
          entityId: widget.branchId,
          action: 'update_branch_details',
          performedBy: who,
          reason: 'Changed ${changes.map((c) => c['field']).join(', ')}',
          fieldChanges: changes,
        );
      } catch (e, st) {
        logQuiet(e, st, 'branch_profile_dialog#4');
      }

      widget.branch.addAll(data);
      if (!mounted) return;
      Navigator.of(context).pop(true);
      unawaited(GmwfNotify.saved(null, 'Details of ${now['name']}', uploaded: uploaded));
    } catch (e, st) {
      logQuiet(e, st, 'branch_profile_dialog#5');
      if (!mounted) return;
      setState(() => _saving = false);
      unawaited(GmwfNotify.failed(null, 'Could not save the branch details', why: '$e'));
    }
  }

  static String _label(String key) => switch (key) {
        'name' => 'Name',
        BranchProfile.nameUrdu => 'Name in Urdu',
        BranchProfile.city => 'City',
        BranchProfile.address => 'Address',
        BranchProfile.mapLink => 'Map link',
        BranchProfile.inchargeName => 'Person in charge',
        BranchProfile.inchargePhone => 'Phone of person in charge',
        _linkKey => 'Linked person in charge',
        BranchProfile.openedOn => 'Opened on',
        BranchProfile.notes => 'Notes',
        BranchProfile.helpline => 'Helpline',
        BranchProfile.landline => 'Landline',
        BranchProfile.whatsappReports => 'WhatsApp for reports',
        BranchProfile.otherNumbers => 'Other numbers',
        _ => key,
      };

  Future<bool> _confirmLeave() async {
    if (!_dirty) return true;
    return confirmGmwf(
      context,
      title: 'Leave without saving?',
      message: 'The changes in this window are not saved yet.',
      confirmLabel: 'Leave',
      danger: true,
    );
  }

  // ── Look ───────────────────────────────────────────────────────────────────

  Widget _field(
    String key, {
    String? hint,
    String? help,
    IconData? icon,
    int lines = 1,
    bool phone = false,
    bool urdu = false,
    Widget? below,
  }) {
    final c = context.comfort;
    final problem = _tried || _v(key).isNotEmpty ? _problem(key) : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: Gsp.sp3),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(_label(key), style: GText.body2Bold(c.textPrimary)),
        if (help != null) ...[
          const SizedBox(height: 2),
          Text(help, style: GText.caption(c.textMuted)),
        ],
        const SizedBox(height: Gsp.sp1),
        TextField(
          controller: _ctrl[key],
          maxLines: lines,
          minLines: 1,
          textDirection: urdu ? TextDirection.rtl : null,
          keyboardType: phone ? TextInputType.phone : (lines > 1 ? TextInputType.multiline : TextInputType.text),
          inputFormatters: phone ? [FilteringTextInputFormatter.allow(RegExp(r'[0-9+\-\s()]'))] : null,
          style: GText.body2(c.textPrimary),
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            errorText: problem,
            prefixIcon: icon == null ? null : Icon(icon, size: 18, color: c.textMuted),
          ),
        ),
        ?below,
      ]),
    );
  }

  Widget _twoCols(Widget a, Widget b) => LayoutBuilder(
        builder: (_, box) => box.maxWidth < 520
            ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [a, b])
            : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: a),
                const SizedBox(width: Gsp.sp3),
                Expanded(child: b),
              ]),
      );

  // ── Person in charge: link to a user account or HR employee ────────────────

  Future<void> _pickPerson() async {
    final picked = await InchargePickerDialog.pick(context, branchId: widget.branchId, branchName: _v('name'));
    if (picked == null || !mounted) return;
    setState(() {
      _linked = picked;
      _ctrl[BranchProfile.inchargeName]!.text = picked.name;
      if (picked.phone.isNotEmpty) _ctrl[BranchProfile.inchargePhone]!.text = picked.phone;
    });
  }

  Widget _linkedBox() {
    final c = context.comfort;
    final p = _linked;
    if (p == null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: Gsp.sp3),
        child: Row(children: [
          Expanded(
            child: Text(
              'Pick a user or employee to fill these in and link them, or type a name and phone.',
              style: GText.caption(c.textMuted),
            ),
          ),
          const SizedBox(width: Gsp.sp2),
          OutlinedButton.icon(
            onPressed: _pickPerson,
            icon: const Icon(GIcons.users, size: 16),
            label: const Text('Link a user or employee'),
          ),
        ]),
      );
    }
    final live = BranchIncharge.find(p.kind, p.id) != null;
    return Container(
      margin: const EdgeInsets.only(bottom: Gsp.sp3),
      padding: const EdgeInsets.all(Gsp.sp2),
      decoration: BoxDecoration(
        color: c.brand.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.brand.withValues(alpha: 0.30)),
      ),
      child: Row(children: [
        GmwfIconTile(icon: p.kind == InchargeKind.user ? GIcons.profile : GIcons.employee, size: 34),
        const SizedBox(width: Gsp.sp2),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p.name.isEmpty ? 'Linked person' : p.name, style: GText.body2Bold(c.textPrimary)),
            Text(
              live ? '${p.tag} · ${p.label}' : '${p.tag} · not on this PC, the saved name and phone are shown',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: GText.caption(c.textSecondary),
            ),
          ]),
        ),
        TextButton(onPressed: _pickPerson, child: const Text('Change')),
        TextButton(
          onPressed: () => setState(() => _linked = null),
          child: Text('Unlink', style: TextStyle(color: c.danger)),
        ),
      ]),
    );
  }

  Widget _group(String title, IconData icon, List<Widget> children) {
    final c = context.comfort;
    return Container(
      margin: const EdgeInsets.only(bottom: Gsp.sp3),
      padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp3, Gsp.sp3, 0),
      decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(icon, size: 16, color: c.brand),
          const SizedBox(width: Gsp.sp2),
          Text(title, style: GText.body2Bold(c.textPrimary)),
        ]),
        const SizedBox(height: Gsp.sp3),
        ...children,
      ]),
    );
  }

  Widget _detailsTab() {
    final c = context.comfort;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _group('Name', GIcons.branch, [
        _twoCols(
          _field('name', hint: 'e.g. Gujrat'),
          _field(BranchProfile.nameUrdu, hint: 'مثلاً گجرات', urdu: true),
        ),
      ]),
      _group('Where it is', GIcons.location, [
        _field(BranchProfile.city, hint: 'e.g. Gujrat'),
        _field(BranchProfile.address, hint: 'Street, area, landmark', lines: 2),
        _field(
          BranchProfile.mapLink,
          hint: 'https://maps.google.com/…',
          help: 'Optional. Open the place in Google Maps, Share, Copy link.',
        ),
      ]),
      _group('Who runs it', GIcons.users, [
        _linkedBox(),
        _twoCols(
          _field(BranchProfile.inchargeName, hint: 'Branch manager or in-charge'),
          _field(BranchProfile.inchargePhone, hint: '03xx-xxxxxxx', phone: true),
        ),
        if (BranchIncharge.shown(widget.branch).isSet)
          Row(children: [
            Icon(GIcons.info, size: 14, color: context.comfort.textMuted),
            const SizedBox(width: Gsp.sp1),
            Expanded(
              child: Text(
                'Use these fields to correct the details. A new person taking over? Close this and use '
                '"Change person in charge" on the branch panel, so the past in-charge is kept in the history.',
                style: GText.caption(context.comfort.textMuted),
              ),
            ),
          ]),
      ]),
      _group('Other', GIcons.info, [
        Padding(
          padding: const EdgeInsets.only(bottom: Gsp.sp3),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(_label(BranchProfile.openedOn), style: GText.body2Bold(c.textPrimary)),
            const SizedBox(height: Gsp.sp1),
            Row(children: [
              OutlinedButton.icon(
                icon: const Icon(GIcons.calendar, size: 16),
                label: Text(_openedOn == null ? 'Pick a date' : GmwfDates.dmy(_openedOn!)),
                onPressed: () async {
                  final d = await showGmwfDatePicker(
                    context: context,
                    initialDate: _openedOn ?? DateTime.now(),
                    firstDate: DateTime(1950),
                    lastDate: DateTime.now(),
                  );
                  if (d != null) setState(() => _openedOn = d);
                },
              ),
              if (_openedOn != null) ...[
                const SizedBox(width: Gsp.sp2),
                TextButton(onPressed: () => setState(() => _openedOn = null), child: const Text('Clear')),
              ],
            ]),
          ]),
        ),
        _field(BranchProfile.notes, hint: 'Anything HQ should know about this branch', lines: 3),
      ]),
    ]);
  }

  Widget _contactsTab() {
    final c = context.comfort;
    final helpline = _v(BranchProfile.helpline);
    final shared = BranchProfile.phoneProblem(helpline) == null
        ? BranchProfile.branchesWithHelpline(helpline, widget.branchId)
        : const <String>[];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _group('Helpline', GIcons.phone, [
        _field(
          BranchProfile.helpline,
          hint: '03xx-xxxxxxx',
          phone: true,
          icon: GIcons.phone,
          help: 'Printed on receipts and prescriptions, and given to donors and patients for questions and complaints.',
          below: shared.isEmpty
              ? (helpline.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.only(top: Gsp.sp1),
                      child: Text('Helpline not set yet: receipts will show the HQ number.',
                          style: GText.caption(c.warning)),
                    )
                  : null)
              : Container(
                  margin: const EdgeInsets.only(top: Gsp.sp2),
                  padding: const EdgeInsets.all(Gsp.sp2),
                  decoration: BoxDecoration(
                    color: c.warning.withValues(alpha: 0.10),
                    borderRadius: OfficeErp.radius,
                    border: Border.all(color: c.warning.withValues(alpha: 0.35)),
                  ),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(GIcons.warning, size: 16, color: c.warning),
                    const SizedBox(width: Gsp.sp2),
                    Expanded(
                      child: Text(
                        'This number is also the helpline of ${shared.join(', ')}. '
                        'Check it is really this branch\'s number.',
                        style: GText.caption(c.textPrimary),
                      ),
                    ),
                  ]),
                ),
        ),
      ]),
      _group('Other numbers', GIcons.contact, [
        _twoCols(
          _field(BranchProfile.landline, hint: 'e.g. 053-3520000', phone: true),
          _field(
            BranchProfile.whatsappReports,
            hint: '03xx-xxxxxxx',
            phone: true,
            help: 'Reports with no person\'s number are sent here.',
          ),
        ),
        _field(
          BranchProfile.otherNumbers,
          hint: 'One number per line',
          lines: 3,
          help: 'Optional. Any other numbers people may call.',
        ),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final dirty = _dirty;
    final name = _v('name').isEmpty ? widget.branchId : _v('name');

    Widget tabButton(BranchProfileTab t, String label, IconData icon) {
      final problems = _tried ? _problemsIn(t) : 0;
      final on = _tab == t.index;
      return Padding(
        padding: const EdgeInsetsDirectional.only(end: Gsp.sp2),
        child: ChoiceChip(
          selected: on,
          showCheckmark: false,
          avatar: Icon(problems > 0 ? GIcons.warning : icon, size: 16, color: problems > 0 ? c.danger : (on ? c.brand : c.textSecondary)),
          label: Text(problems > 0 ? '$label ($problems to fix)' : label),
          onSelected: (_) => setState(() => _tab = t.index),
        ),
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmLeave() && context.mounted) Navigator.of(context).pop(false);
      },
      child: GmwfDialog(
        icon: GIcons.branch,
        title: 'Branch details',
        subtitle: '$name · ID: ${widget.branchId}',
        maxWidth: 640,
        maxHeight: 760,
        fillHeight: true,
        onClose: () async {
          if (await _confirmLeave() && context.mounted) Navigator.of(context).pop(false);
        },
        belowHeader: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, Gsp.sp2),
          child: Row(children: [
            tabButton(BranchProfileTab.details, 'Details', GIcons.info),
            tabButton(BranchProfileTab.contacts, 'Contacts', GIcons.phone),
          ]),
        ),
        body: _tab == 0 ? _detailsTab() : _contactsTab(),
        footerLeading: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(dirty ? GIcons.edit : GIcons.check, size: 14, color: dirty ? c.warning : c.success),
          const SizedBox(width: Gsp.sp1),
          Flexible(
            child: Text(
              dirty ? 'Changes not saved yet' : 'Saved',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: GText.caption(dirty ? c.warning : c.success),
            ),
          ),
        ]),
        actions: [
          TextButton(
            onPressed: _saving
                ? null
                : () async {
                    if (await _confirmLeave() && context.mounted) Navigator.of(context).pop(false);
                  },
            child: const Text('Cancel'),
          ),
          GmwfPrimaryButton(
            icon: GIcons.save,
            label: 'Save details',
            busy: _saving,
            busyLabel: 'Saving…',
            onPressed: dirty && !_saving ? _save : null,
          ),
        ],
      ),
    );
  }
}

/// Picks the person in charge from this branch's user accounts and HR employees (search by
/// name, phone or CNIC). HQ roles may also show other branches' people; everyone else sees
/// only the branch's own. Returns the picked person; links nothing by itself.
class InchargePickerDialog extends StatefulWidget {
  const InchargePickerDialog({super.key, required this.branchId, required this.branchName});
  final String branchId;
  final String branchName;

  /// Opens the picker; returns the person picked, or null.
  static Future<InchargePerson?> pick(BuildContext context, {required String branchId, required String branchName}) =>
      showDialog<InchargePerson>(
        context: context,
        builder: (_) => InchargePickerDialog(branchId: branchId, branchName: branchName),
      );

  @override
  State<InchargePickerDialog> createState() => InchargePickerDialogState();
}

class InchargePickerDialogState extends State<InchargePickerDialog> {
  final _search = TextEditingController();
  bool _otherBranches = false;
  late final bool _hq = BranchIncharge.canPickOtherBranches();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final people = BranchIncharge.candidates(widget.branchId, query: _search.text, otherBranches: _hq && _otherBranches);
    final branchLabel = widget.branchName.isEmpty ? 'this branch' : widget.branchName;
    return GmwfDialog(
      icon: GIcons.users,
      title: 'Link the person in charge',
      subtitle: 'User accounts and employees of $branchLabel',
      maxWidth: 560,
      maxHeight: 640,
      fillHeight: true,
      scrollBody: false,
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
          controller: _search,
          autofocus: true,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            prefixIcon: Icon(GIcons.search, size: 18),
            hintText: 'Search by name, phone or CNIC',
          ),
        ),
        if (_hq)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: _otherBranches,
            onChanged: (v) => setState(() => _otherBranches = v),
            title: Text('Also show people of other branches', style: GText.body2(c.textPrimary)),
          ),
        const SizedBox(height: Gsp.sp2),
        Expanded(
          child: people.isEmpty
              ? GmwfEmptyState.search(
                  title: 'Nobody found',
                  message: _search.text.trim().isEmpty
                      ? 'This PC holds no user account or employee of $branchLabel.'
                      : 'Try another name, or the phone or CNIC digits.',
                )
              : ListView.separated(
                  itemCount: people.length,
                  separatorBuilder: (_, _) => Divider(height: 1, color: c.border),
                  itemBuilder: (context, i) {
                    final p = people[i];
                    final otherBranch = p.branch.isNotEmpty && p.branch != (BranchDirectory.canonical(widget.branchId) ?? '');
                    return ListTile(
                      key: ValueKey('${p.kind.name}:${p.id}'),
                      contentPadding: const EdgeInsets.symmetric(horizontal: Gsp.sp1),
                      leading: GmwfIconTile(
                        icon: p.kind == InchargeKind.user ? GIcons.profile : GIcons.employee,
                        tone: p.kind == InchargeKind.user ? c.brand : c.info,
                        size: 34,
                      ),
                      title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
                      subtitle: Text(
                        [
                          p.label,
                          if (p.phone.isNotEmpty) p.phone,
                          if (otherBranch) BranchDirectory.nameOf(p.branch),
                        ].join('  ·  '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: GText.caption(c.textSecondary),
                      ),
                      trailing: TextButton(onPressed: () => Navigator.of(context).pop(p), child: const Text('Pick')),
                      onTap: () => Navigator.of(context).pop(p),
                    );
                  },
                ),
        ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
      ],
    );
  }
}

/// Name of the signed-in person, for "set by" lines and the audit log.
String branchEditorName() {
  final n = (LocalStorageService.getActiveUserData()['name'] ?? '').toString().trim();
  if (n.isNotEmpty) return n;
  final u = FirebaseAuth.instance.currentUser;
  return u?.displayName ?? u?.email ?? 'Unknown';
}

/// Saves branch fields the same way as Edit details: this PC (every stored copy, open
/// screens told), then the cloud `branches/<id>` (merge, 6 s), else queued `update_branch`;
/// then one audit line with old → new. Returns true when the cloud took it at once.
Future<bool> saveBranchFields(
  String branchId,
  Map<String, dynamic> data, {
  required String reason,
  List<Map<String, dynamic>> changes = const [],
  String action = 'update_branch_details',
}) async {
  final stamp = DateTime.now().toUtc().toIso8601String();
  final out = {...data, 'updatedAt': stamp, 'detailsUpdatedAt': stamp, 'detailsUpdatedBy': branchEditorName()};
  await BranchDeskSettings.saveRecordFields(branchId, {...out, 'id': branchId});
  var uploaded = true;
  try {
    await FirebaseFirestore.instance
        .collection('branches')
        .doc(branchId)
        .set(out, SetOptions(merge: true))
        .timeout(const Duration(seconds: 6));
  } catch (e, st) {
    uploaded = false;
    logQuiet(e, st, 'branch_profile_dialog#save_fields');
    try {
      await LocalStorageService.enqueueSync({
        'type': 'update_branch',
        'collection': 'branches',
        'docId': branchId,
        'branchId': branchId,
        'data': out,
        'timestamp': stamp,
      });
    } catch (e2, st2) {
      logQuiet(e2, st2, 'branch_profile_dialog#save_fields_queue');
    }
  }
  try {
    await FinanceLocalStorage.logAction(
      branchId: branchId,
      entityType: 'branch',
      entityId: branchId,
      action: action,
      performedBy: branchEditorName(),
      reason: reason,
      fieldChanges: changes,
    );
  } catch (e, st) {
    logQuiet(e, st, 'branch_profile_dialog#save_fields_audit');
  }
  return uploaded;
}
