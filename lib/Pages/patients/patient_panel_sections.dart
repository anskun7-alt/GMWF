// lib/pages/patients/patient_panel_sections.dart
//
// Sections of the patient panel on the Patients screen (user, 2026-12-07: "display more and
// better data"): visits + history, family, record health, who and where.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../services/family_name_rules.dart';
import '../../services/patient_insights.dart';
import '../../widgets/erp/office_erp.dart';
import '../../widgets/gmwf_pickers.dart';

String _dmy(DateTime? d) => d == null ? '' : GmwfDates.dmy(d);

/// "3 days ago", "2 months ago" — short and plain.
String patientAgoText(DateTime? d, [DateTime? now]) {
  if (d == null) return '';
  final days = (now ?? DateTime.now()).difference(d).inDays;
  if (days <= 0) return 'today';
  if (days == 1) return 'yesterday';
  if (days < 31) return '$days days ago';
  if (days < 365) return '${(days / 30).floor()} month${days >= 60 ? 's' : ''} ago';
  final y = (days / 365).floor();
  return '$y year${y > 1 ? 's' : ''} ago';
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, {this.trailing});
  final String title;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
      child: Row(children: [
        Expanded(child: Text(title.toUpperCase(), style: GText.overline(c.textMuted))),
        ?trailing,
      ]),
    );
  }
}

class _Box extends StatelessWidget {
  const _Box({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final (i, w) in children.indexed)
          Container(
            decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
            child: w,
          ),
      ]),
    );
  }
}

/// Visits summary + the visit list (newest first, 10 shown, "Show all").
class PatientVisitsSection extends StatefulWidget {
  const PatientVisitsSection({super.key, required this.summary, required this.ready, this.onExport});
  final PatientVisitSummary summary;
  final bool ready;
  final VoidCallback? onExport;

  @override
  State<PatientVisitsSection> createState() => _PatientVisitsSectionState();
}

class _PatientVisitsSectionState extends State<PatientVisitsSection> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final s = widget.summary;
    if (!widget.ready) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const _SectionTitle('Visits'),
        Row(children: [
          const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: Gsp.sp2),
          Expanded(child: Text('Counting visits from this PC\'s tokens…', style: GText.caption(c.textSecondary))),
        ]),
      ]);
    }
    final shown = _all ? s.visits : s.visits.take(10).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      OfficeErpFacts(
        title: 'Visits',
        trailing: (s.count > 0 && widget.onExport != null)
            ? TextButton.icon(onPressed: widget.onExport, icon: const Icon(GIcons.download, size: 16), label: const Text('Export visits'))
            : null,
        facts: [
          ('Visits', s.count == 0 ? 'None on this PC' : '${s.count}'),
          ('Last visit', s.last == null ? '' : '${_dmy(s.last)} (${patientAgoText(s.last)})'),
          ('First visit', _dmy(s.first)),
          ('Last doctor', s.lastDoctor),
          ('Last diagnosis', s.lastDiagnosis),
        ],
      ),
      if (s.count > 0) ...[
        _SectionTitle('Visit history', trailing: Text('Older than 6 months: in the patient file', style: GText.caption(c.textMuted))),
        _Box(children: [
          for (final v in shown)
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                dense: true,
                tilePadding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
                childrenPadding: const EdgeInsets.fromLTRB(Gsp.sp3, 0, Gsp.sp3, Gsp.sp2),
                leading: Icon(GIcons.history, size: 18, color: c.brand),
                title: Text(
                  [_dmy(v.at), if (v.serial.isNotEmpty) v.serial].join(' · '),
                  style: GText.body2Bold(c.textPrimary),
                ),
                subtitle: Text(
                  [
                    if (v.doctor.isNotEmpty) v.doctor,
                    if (v.diagnosis.isNotEmpty) v.diagnosis else if (v.complaint.isNotEmpty) v.complaint,
                    if (v.medicines.isNotEmpty) '${v.medicines.length} medicine${v.medicines.length == 1 ? '' : 's'}',
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GText.caption(c.textSecondary),
                ),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (v.complaint.isNotEmpty) Text('Complaint: ${v.complaint}', style: GText.caption(c.textSecondary)),
                  if (v.camp.isNotEmpty || v.tokenBy.isNotEmpty)
                    Text([if (v.camp.isNotEmpty) 'At ${v.camp}', if (v.tokenBy.isNotEmpty) 'token by ${v.tokenBy}'].join(', '),
                        style: GText.caption(c.textSecondary)),
                  const SizedBox(height: Gsp.sp1),
                  if (v.medicines.isEmpty)
                    Text('No medicines on this token.', style: GText.caption(c.textMuted))
                  else
                    for (final m in v.medicines)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Icon(GIcons.check, size: 14, color: c.success),
                          const SizedBox(width: Gsp.sp1),
                          Expanded(child: Text(m, style: GText.body2(c.textPrimary))),
                        ]),
                      ),
                ],
              ),
            ),
          if (s.count > 10)
            TextButton(
              onPressed: () => setState(() => _all = !_all),
              child: Text(_all ? 'Show the last 10' : 'Show all ${s.count} visits'),
            ),
        ]),
      ],
    ]);
  }
}

/// The family on the patient's CNIC: adult first, then children; tap to open.
class PatientFamilySection extends StatelessWidget {
  const PatientFamilySection({
    super.key,
    required this.family,
    required this.current,
    required this.onOpen,
    required this.visitsOf,
  });
  final PatientFamily? family;
  final Map<String, dynamic> current;
  final ValueChanged<Map<String, dynamic>> onOpen;
  final int Function(Map<String, dynamic>) visitsOf;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final f = family;
    String id(Map<String, dynamic> p) => (p['patientId'] ?? p['id'] ?? '').toString();
    final me = id(current);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _SectionTitle(f == null ? 'Family' : 'Family · ${f.size} on CNIC ${f.cnic.length == 13 ? '${f.cnic.substring(0, 5)}-${f.cnic.substring(5, 12)}-${f.cnic.substring(12)}' : f.cnic}'),
      if (f == null)
        Text('No CNIC on this record, so no family.', style: GText.caption(c.textMuted))
      else
        _Box(children: [
          if (f.adults.isEmpty)
            Container(
              color: c.warning.withValues(alpha: 0.08),
              padding: const EdgeInsets.all(Gsp.sp3),
              child: Row(children: [
                Icon(GIcons.warning, size: 16, color: c.warning),
                const SizedBox(width: Gsp.sp2),
                Expanded(
                  child: Text(
                    f.children.any(FamilyNameRules.isGrownChildRecord)
                        ? 'The adult of this family is saved as a child (aged 18 or older). Do not delete: open that person and use "Make the adult".'
                        : 'No adult (CNIC holder) in this list.',
                    style: GText.caption(c.textPrimary),
                  ),
                ),
              ]),
            ),
          for (final p in f.members)
            InkWell(
              onTap: id(p) == me ? null : () => onOpen(p),
              child: Container(
                color: id(p) == me ? c.brandSoft : null,
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                child: Row(children: [
                  Icon(FamilyNameRules.isChild(p) ? GIcons.patient : GIcons.guardian, size: 16,
                      color: FamilyNameRules.isChild(p) ? c.textMuted : c.brand),
                  const SizedBox(width: Gsp.sp2),
                  Expanded(
                    child: Text(FamilyNameRules.nameOf(p), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
                  ),
                  Text(
                    [
                      FamilyNameRules.isChild(p) ? 'Child' : 'Adult',
                      if ((p['gender'] ?? '').toString().isNotEmpty) p['gender'].toString(),
                      if (p['age'] != null) '${p['age']} yrs',
                      '${visitsOf(p)} visits',
                    ].join(' · '),
                    style: GText.caption(c.textSecondary),
                  ),
                ]),
              ),
            ),
        ]),
    ]);
  }
}

/// Problems with this record, each with a short reason.
class PatientProblemsSection extends StatelessWidget {
  const PatientProblemsSection({super.key, required this.problems});
  final List<PatientProblem> problems;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const _SectionTitle('Record health'),
      if (problems.isEmpty)
        Row(children: [
          Icon(GIcons.checkCircle, size: 16, color: c.success),
          const SizedBox(width: Gsp.sp2),
          Text('No problems found', style: GText.body2(c.textPrimary)),
        ])
      else
        _Box(children: [
          for (final p in problems)
            Padding(
              padding: const EdgeInsets.all(Gsp.sp3),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(GIcons.warning, size: 16, color: problemTone(context, p.key)),
                const SizedBox(width: Gsp.sp2),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(p.label, style: GText.body2Bold(c.textPrimary)),
                    Text(p.detail, style: GText.caption(c.textSecondary)),
                  ]),
                ),
              ]),
            ),
        ]),
    ]);
  }

  static Color problemTone(BuildContext context, String key) {
    final c = context.comfort;
    return switch (key) {
      PatientProblem.sameName || PatientProblem.noAdult || PatientProblem.adultUnder18 => c.danger,
      PatientProblem.notUploaded || PatientProblem.madeByRepair => c.info,
      _ => c.warning,
    };
  }
}

/// Who registered the patient, where, and the last edit.
class PatientWhoSection extends StatelessWidget {
  const PatientWhoSection({super.key, required this.patient, required this.branchName});
  final Map<String, dynamic> patient;
  final String branchName;

  @override
  Widget build(BuildContext context) {
    final p = patient;
    final reg = patientRegisteredAt(p);
    final edited = DateTime.tryParse((p['updatedAt'] ?? '').toString());
    final camp = (p['campName'] ?? p['campId'] ?? '').toString().trim();
    final rec = (p['recoveredBy'] ?? '').toString().isNotEmpty;
    final merged = p['mergedFrom'] is List ? (p['mergedFrom'] as List).length : 0;
    return OfficeErpFacts(title: 'Who and where', facts: [
      ('Registered', [_dmy(reg), if (reg != null) '(${patientAgoText(reg)})'].join(' ')),
      ('Registered by', rec ? 'Old repair (from a token)' : PatientWho.registeredBy(p)),
      ('Branch', branchName),
      if (camp.isNotEmpty && camp.toLowerCase() != branchName.toLowerCase()) ('Camp', camp),
      ('Last edited', [
        if (edited != null) _dmy(edited.isUtc ? edited.toLocal() : edited),
        if (PatientWho.lastEditedBy(p).isNotEmpty) 'by ${PatientWho.lastEditedBy(p)}',
      ].join(' ')),
      if ((p['editReason'] ?? '').toString().trim().isNotEmpty) ('Edit reason', p['editReason'].toString().trim()),
      if (merged > 0) ('Merged records', '$merged'),
    ]);
  }
}
