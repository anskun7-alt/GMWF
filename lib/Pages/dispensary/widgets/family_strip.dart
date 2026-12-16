// lib/pages/dispensary/widgets/family_strip.dart
//
// The patient's family for the doctor (user, 2026-12-16: "the doc should also be shown the
// family link and how many of these tokens are from the same family, so any family allergies
// can also be mentioned, or family disease as well"). One set of widgets, used by the doctor
// panel, Edit Prescription, the visit history and the Patients screen:
//   FamilyStrip – one short block: who, today's tokens of the family, what runs in the family
//   FamilyPanel – everyone, with relation, today's token, allergies and long-term illnesses
// The family itself comes from lib/services/family_tree.dart. A doctor can change anybody's
// allergies and illnesses from here; the rest is read only.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;

import '../../../services/family_tree.dart';
import '../../../services/patient_allergies.dart';
import '../../../widgets/gmwf_dialog.dart';
import 'allergy_strip.dart';

/// Today's tokens only, so the number alone: "#001".
String _no(String serial) => '#${serial.split('-').last}';

class FamilyStrip extends StatelessWidget {
  const FamilyStrip({super.key, required this.token, required this.branchId, this.margin = EdgeInsets.zero});

  final Map? token;
  final String branchId;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) => patientsLive((context) {
        final family = FamilyTree.of(token);
        if (family == null) return const SizedBox.shrink();
        final c = context.comfort;
        final me = family.personOf(token);
        final tokens = family.tokensToday(branchId);
        final mine = (token?['serial'] ?? '').toString();
        final rest = tokens.where((t) => t.serial != mine).toList();
        final who = [
          for (final p in family.parents)
            if (!identical(p, me)) '${family.relationTo(me, p)} ${p.name}',
          for (final m in family.missing) '${family.missingRole()} ${m.name}',
          if (family.children.where((p) => !identical(p, me)).length case final int n when n > 0)
            me != null && me.isChild
                ? '$n ${n == 1 ? 'brother / sister' : 'brothers / sisters'}'
                : '$n ${n == 1 ? 'child' : 'children'}',
        ];
        final health = [
          if (PatientAllergies.canSee)
            for (final k in HealthKind.values)
              for (final i in family.health(k))
                if (i.has.any((p) => !identical(p, me))) '${i.title}: ${family.whoHas(i, me)}',
        ];
        Widget line(String text, {Color? color, FontWeight weight = FontWeight.w600}) => Text(text,
            // Never cut short: an allergy must not end in "…".
            style: TextStyle(fontSize: 12, height: 1.35, fontWeight: weight, color: color ?? c.textSecondary));
        return Container(
          width: double.infinity,
          margin: margin,
          padding: const EdgeInsetsDirectional.fromSTEB(10, 4, 5, 4),
          decoration: BoxDecoration(
            color: c.surfaceSunken,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: health.isEmpty ? c.border : c.warning.withValues(alpha: 0.5)),
          ),
          child: Row(children: [
            Icon(GIcons.guardian, size: 16, color: c.brandStrong),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                line('Family: ${who.join(' · ')}'),
                if (rest.isNotEmpty)
                  line(
                    '${tokens.length} tokens from this family today: '
                    '${[
                      for (final name in {for (final t in tokens) t.name})
                        '$name ${[
                          for (final t in tokens)
                            if (t.name == name) '${_no(t.serial)}${t.serial == mine ? ' (this one)' : ''}',
                        ].join(' ')}',
                    ].join(' · ')}',
                    color: c.brandStrong,
                    weight: FontWeight.w700,
                  ),
                if (health.isNotEmpty)
                  line('In the family: ${health.join(' · ')}', color: c.textPrimary, weight: FontWeight.w700),
              ]),
            ),
            const SizedBox(width: 6),
            TextButton.icon(
              onPressed: () => showFamilyDialog(context, token: token!, branchId: branchId),
              icon: Icon(GIcons.flow, size: 16),
              label: const Text('See family'),
              style: TextButton.styleFrom(foregroundColor: c.brandStrong, visualDensity: VisualDensity.compact),
            ),
          ]),
        );
      });
}

Future<void> showFamilyDialog(BuildContext context, {required Map token, required String branchId}) =>
    GmwfDialog.show<void>(
      context,
      icon: GIcons.guardian,
      title: 'Family',
      subtitle: (token['patientName'] ?? token['name'] ?? '').toString(),
      maxWidth: 560,
      actions: [TextButton(onPressed: () => Navigator.of(context, rootNavigator: true).pop(), child: const Text('Close'))],
      body: FamilyPanel(token: token, branchId: branchId),
    );

class FamilyPanel extends StatelessWidget {
  const FamilyPanel({super.key, required this.token, required this.branchId, this.onOpen, this.note});

  final Map? token;
  final String branchId;

  /// Opens another person of the family (Patients screen). Null = not clickable.
  final void Function(Map<String, dynamic> patient)? onOpen;

  /// A short extra fact per person ("3 visits").
  final String Function(Map<String, dynamic> patient)? note;

  @override
  Widget build(BuildContext context) => patientsLive((context) {
        final c = context.comfort;
        final family = FamilyTree.of(token);
        if (family == null) {
          return Text('Not linked to a family yet. Reception can add the husband, wife or children with Fix family.',
              style: TextStyle(fontSize: 12, color: c.textSecondary));
        }
        final me = family.personOf(token);
        final tokens = family.tokensToday(branchId);
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          if (tokens.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                tokens.length == 1 ? '1 token from this family today' : '${tokens.length} tokens from this family today',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: c.brandStrong),
              ),
            ),
          if (PatientAllergies.canSee) _healthBox(context, family, me),
          for (final p in [...family.parents]) _row(context, family, me, p, tokens),
          for (final m in family.missing)
            _box(c, Text('${family.missingRole()}: ${m.name} · ${m.cnic} · record not on this PC',
                style: TextStyle(fontSize: 12, color: c.textSecondary))),
          for (final p in [...family.children, ...family.others]) _row(context, family, me, p, tokens),
        ]);
      });

  /// What runs in the family: each allergy / illness once, with who has it and who is immune.
  Widget _healthBox(BuildContext context, FamilyTree f, FamilyPerson? me) {
    final c = context.comfort;
    final items = [for (final k in HealthKind.values) ...f.health(k)];
    if (items.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsetsDirectional.fromSTEB(10, 8, 4, 6),
      decoration: BoxDecoration(
        color: c.warning.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: c.warning.withValues(alpha: 0.45)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Allergies and illnesses in the family',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: c.textPrimary)),
        for (final i in items)
          Row(children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text.rich(TextSpan(
                  style: TextStyle(fontSize: 12, height: 1.35, color: c.textPrimary),
                  children: [
                    TextSpan(
                        text: '${i.title}: ',
                        style: TextStyle(
                            fontWeight: FontWeight.w800,
                            color: i.kind == HealthKind.allergy ? c.danger : c.warning)),
                    TextSpan(text: f.whoHas(i, me)),
                  ],
                )),
              ),
            ),
            if (PatientAllergies.isDoctor && me != null)
              TextButton(
                onPressed: () => showHealthDialog(context, token!, i.kind, open: i.key),
                style: TextButton.styleFrom(foregroundColor: c.brandStrong, visualDensity: VisualDensity.compact),
                child: const Text('Change'),
              ),
          ]),
      ]),
    );
  }

  Widget _box(GComfortColors c, Widget child, {bool current = false}) => Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: current ? c.brand.withValues(alpha: 0.08) : c.surfaceSunken,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: current ? c.brand.withValues(alpha: 0.5) : c.border),
        ),
        child: child,
      );

  Widget _row(
      BuildContext context, FamilyTree f, FamilyPerson? me, FamilyPerson p, List<FamilyToken> tokens) {
    final c = context.comfort;
    final current = identical(me, p);
    final health = [
      if (PatientAllergies.canSee) ...[
        ...p.allergies,
        ...p.illnesses,
        for (final k in HealthKind.values) ...PatientAllergies.of(p.record, kind: k, immune: true),
      ],
    ];
    final today = tokens.where((t) => identical(t.person, p)).toList();
    final row = _box(
      c,
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text.rich(
              TextSpan(children: [
                TextSpan(
                    text: '${f.relationTo(me, p)}  ',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: c.textSecondary)),
                TextSpan(text: p.name.isEmpty ? 'No name saved' : p.name),
                if (p.age != null) TextSpan(text: '  ·  ${p.age} yrs', style: TextStyle(color: c.textSecondary)),
                if (note != null)
                  TextSpan(
                      text: '  ·  ${note!(p.record)}',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: c.textSecondary)),
              ]),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.textPrimary),
            ),
          ),
          if (current)
            Text('This patient', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: c.brandStrong))
          else if (onOpen != null)
            Icon(GIcons.chevronRight, size: 18, color: c.textMuted),
        ]),
        if (today.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              'Today: ${[for (final t in today) '${_no(t.serial)} ${t.vitalsOnly ? 'vitals, ' : ''}${t.status}'].join(' · ')}',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c.brandStrong),
            ),
          ),
        if (health.isNotEmpty || PatientAllergies.isDoctor)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Row(children: [
              Expanded(
                child: Wrap(spacing: 6, runSpacing: 4, children: [
                  for (final a in health) HealthChip(a),
                ]),
              ),
              if (PatientAllergies.isDoctor)
                TextButton.icon(
                  onPressed: () => showHealthDialog(
                      context, current ? token! : {...p.record, 'patientId': p.id}, HealthKind.allergy),
                  icon: Icon(health.isEmpty ? GIcons.add : GIcons.edit, size: 14),
                  label: Text(health.isEmpty ? 'Allergy / illness' : 'Add / edit', style: const TextStyle(fontSize: 12)),
                  style: TextButton.styleFrom(foregroundColor: c.brandStrong, visualDensity: VisualDensity.compact),
                ),
            ]),
          ),
      ]),
      current: current,
    );
    if (onOpen == null || current) return row;
    return InkWell(borderRadius: BorderRadius.circular(9), onTap: () => onOpen!(p.record), child: row);
  }
}
