// lib/pages/dispensary/receptionist/family_tree_view.dart
//
// Reception's family list as one tree (user, 2026-12-14: "display the tree in a clear and
// modern way"; "the spouses share the children").
//   • One tree = one family: the father on top, the mother right under, joined by a link
//     (user, 2026-12-16); the order and the roles come from FamilyTree.
//   • ONE line runs down from the parents to every child, with a rounded bend into each
//     child. The children are of both parents, whichever CNIC they are registered on.
//   • A linked parent whose record is not on this PC is named, but cannot be selected.
//   • Each person: avatar, name, role, short facts, what reception can do today, Select.
// Display only: it changes no record and no family link.

import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_rail.dart';
import 'package:gmwf/design/design_system.dart';

class FamilyTreePerson {
  const FamilyTreePerson({
    required this.name,
    required this.isChild,
    required this.role,
    required this.statusLabel,
    required this.statusIcon,
    required this.statusTone,
    this.blocked = false,
    this.age,
    this.gender = '',
    this.blood = '',
    this.holdsCnic = '',
    this.maybeSameAs,
    this.data = const {},
  });

  final String name;
  final bool isChild;

  /// Father / Mother / Son / Daughter …
  final String role;
  final int? age;
  final String gender;
  final String blood;

  /// The CNIC this parent holds, '' for everyone else.
  final String holdsCnic;

  /// A child on the other parent's CNIC that looks like the same child (asked in Fix family).
  final String? maybeSameAs;
  final String statusLabel;
  final IconData statusIcon;
  final Color statusTone;
  final bool blocked;

  /// The patient record (handed back on Select).
  final Map<String, dynamic> data;
}

class FamilyTreeView extends StatelessWidget {
  const FamilyTreeView({
    super.key,
    required this.parents,
    required this.children,
    required this.onSelect,
    this.others = const [],
    this.missing = const [],
    this.compact = false,
  });

  /// Father first, then mother.
  final List<FamilyTreePerson> parents;
  final List<FamilyTreePerson> children;

  /// More adults saved on the same CNIC.
  final List<FamilyTreePerson> others;

  /// Linked parents with no record on this PC.
  final List<({String role, String text})> missing;
  final void Function(FamilyTreePerson p) onSelect;
  final bool compact;

  // The line's x inside the card, under the parents' avatars.
  static const double _railX = 30;
  static const double _slot = 52; // space in front of a child for the line + bend

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final kids = children;
    final hasTree = kids.isNotEmpty && (parents.isNotEmpty || missing.isNotEmpty);
    final couple = parents.length + missing.length > 1;

    final rows = <Widget>[];
    void joint() {
      if (rows.isNotEmpty) rows.add(_spouseLink(c, kids.isNotEmpty));
    }

    for (var i = 0; i < parents.length; i++) {
      joint();
      rows.add(_parentTile(context, parents[i],
          lineBelow: i < parents.length - 1 || missing.isNotEmpty || hasTree));
    }
    for (final m in missing) {
      joint();
      rows.add(_missingTile(c, m));
    }
    if (parents.isEmpty && missing.isEmpty && kids.isNotEmpty) {
      rows.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Row(children: [
          Icon(Icons.info_outline_rounded, size: 15, color: c.warning),
          const SizedBox(width: 6),
          Expanded(
            child: Text('No CNIC holder saved for this family: use Fix family to add the adult.',
                style: TextStyle(color: c.warning, fontSize: 12, fontWeight: FontWeight.w600)),
          ),
        ]),
      ));
    }
    if (kids.isNotEmpty) {
      rows.add(_childrenHeader(c, kids.length, rail: hasTree, both: couple));
      for (var i = 0; i < kids.length; i++) {
        rows.add(_childRow(context, kids[i], rail: hasTree, last: i == kids.length - 1));
      }
    }
    for (final p in others) {
      rows.add(Padding(
        padding: const EdgeInsets.only(top: 6),
        child: _personRow(context, p,
            avatarRadius: 16, tone: c.warning, role: p.role, padding: const EdgeInsets.fromLTRB(10, 7, 10, 7)),
      ));
    }

    return Container(
      padding: EdgeInsets.all(compact ? 8 : 10),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.border),
        boxShadow: [BoxShadow(color: c.textPrimary.withValues(alpha: 0.04), blurRadius: 12, offset: const Offset(0, 3))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
    );
  }

  // ── Parents ────────────────────────────────────────────────────────────────

  Widget _parentTile(BuildContext context, FamilyTreePerson p, {required bool lineBelow}) {
    final c = context.comfort;
    final tone = c.brand;
    return Stack(children: [
      if (lineBelow)
        Positioned(
          left: _railX - 1,
          bottom: 0,
          width: 2,
          height: 14,
          child: ColoredBox(color: c.borderStrong),
        ),
      Container(
        margin: const EdgeInsets.only(bottom: 0),
        decoration: BoxDecoration(
          color: tone.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: tone.withValues(alpha: 0.22)),
        ),
        child: _personRow(
          context,
          p,
          avatarRadius: 20,
          tone: tone,
          role: p.role,
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
        ),
      ),
    ]);
  }

  Widget _missingTile(GComfortColors c, ({String role, String text}) m) => Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        decoration: BoxDecoration(
          color: c.surfaceSunken,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
        ),
        child: Row(children: [
          Icon(Icons.person_off_outlined, size: 18, color: c.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: Text('${m.role}: ${m.text}', style: TextStyle(color: c.textSecondary, fontSize: 12.5)),
          ),
        ]),
      );

  /// The joint between two spouses: the line goes on, with a link badge on it.
  Widget _spouseLink(GComfortColors c, bool kids) => SizedBox(
        height: 30,
        child: Stack(children: [
          Positioned(left: _railX - 1, top: 0, bottom: 0, width: 2, child: ColoredBox(color: c.borderStrong)),
          Positioned(
            left: _railX - 11,
            top: 4,
            child: Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: c.surface,
                shape: BoxShape.circle,
                border: Border.all(color: c.brand.withValues(alpha: 0.5), width: 1.5),
              ),
              child: Icon(Icons.link_rounded, size: 13, color: c.brand),
            ),
          ),
          Positioned(
            left: _railX + 18,
            top: 8,
            child: Text(kids ? 'Husband and wife · children shared' : 'Husband and wife',
                style: TextStyle(color: c.textSecondary, fontSize: 11, fontWeight: FontWeight.w700)),
          ),
        ]),
      );

  // ── Children ───────────────────────────────────────────────────────────────

  Widget _childrenHeader(GComfortColors c, int n, {required bool rail, required bool both}) => SizedBox(
        height: 30,
        child: Stack(children: [
          if (rail) Positioned(left: _railX - 1, top: 0, bottom: 0, width: 2, child: ColoredBox(color: c.borderStrong)),
          Positioned(
            left: rail ? _slot : 4,
            top: 8,
            child: Text(
              '${n == 1 ? '1 child' : '$n children'}${both ? ' · of both' : ''}',
              style: TextStyle(color: c.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 0.2),
            ),
          ),
        ]),
      );

  Widget _childRow(BuildContext context, FamilyTreePerson p, {required bool rail, required bool last}) {
    final c = context.comfort;
    final row = _personRow(
      context,
      p,
      avatarRadius: 16,
      tone: c.info,
      role: p.role,
      padding: const EdgeInsets.fromLTRB(4, 7, 10, 7),
    );
    if (!rail) return row;
    // The app's shared rail (gmwf_rail.dart), as on the syringe pair and patient history.
    return GmwfRail(width: _slot, railX: _railX, last: last, tone: c.info, child: row);
  }

  // ── One person ─────────────────────────────────────────────────────────────

  Widget _personRow(
    BuildContext context,
    FamilyTreePerson p, {
    required double avatarRadius,
    required Color tone,
    required String role,
    required EdgeInsets padding,
  }) {
    final c = context.comfort;
    final parts = p.name.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
    final initials = parts.isEmpty
        ? '?'
        : (parts.first.characters.first + (parts.length > 1 ? parts.last.characters.first : '')).toUpperCase();
    final g = p.gender.trim().toLowerCase();
    // The role (Father, Daughter …) already says it; written out only when the role does not.
    final genderText = const {'CNIC holder', 'Also on this CNIC'}.contains(p.role)
        ? (g.startsWith('m') ? 'Male' : (g.startsWith('f') ? 'Female' : ''))
        : '';
    final grown = p.isChild && p.age != null && p.age! >= 18 && p.age! <= 120;

    Widget chip(String text, Color tc, {IconData? icon}) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: tc.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[Icon(icon, size: 11, color: tc), const SizedBox(width: 3)],
            Text(text, style: TextStyle(color: tc, fontSize: 10.5, fontWeight: FontWeight.w700)),
          ]),
        );

    final facts = [
      if (genderText.isNotEmpty) genderText,
      if (p.age != null && p.age! > 0) '${p.age} yrs',
      if (p.blood.isNotEmpty && p.blood != 'N/A') 'Blood ${p.blood}',
      if (p.holdsCnic.isNotEmpty) p.holdsCnic,
    ];

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => onSelect(p),
      child: Padding(
        padding: padding,
        child: Row(children: [
          CircleAvatar(
            radius: avatarRadius,
            backgroundColor: tone.withValues(alpha: 0.14),
            child: Text(initials,
                style: TextStyle(color: tone, fontSize: avatarRadius * 0.62, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Wrap(spacing: 6, runSpacing: 3, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text(p.name.isEmpty ? 'No name saved' : p.name,
                    style: TextStyle(color: c.textPrimary, fontSize: p.isChild ? 14 : 15, fontWeight: FontWeight.w700)),
                chip(role, tone),
              ]),
              if (facts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(facts.join('  ·  '),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.textSecondary, fontSize: 12)),
                ),
              const SizedBox(height: 4),
              Wrap(spacing: 6, runSpacing: 4, children: [
                chip(p.statusLabel, p.statusTone, icon: p.statusIcon),
                if (p.maybeSameAs != null)
                  chip('Same child as ${p.maybeSameAs}? Check in Fix family', c.warning, icon: Icons.help_outline_rounded),
                if (grown) chip('Saved as a child but ${p.age}: use Fix family', c.warning, icon: Icons.warning_amber_rounded),
              ]),
            ]),
          ),
          const SizedBox(width: 8),
          _selectButton(c, p.blocked),
        ]),
      ),
    );
  }

  Widget _selectButton(GComfortColors c, bool blocked) {
    final tone = blocked ? c.textSecondary : c.brand;
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 5, 6, 5),
      decoration: BoxDecoration(
        color: blocked ? null : c.brand.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(blocked ? 'View' : 'Select', style: TextStyle(color: tone, fontSize: 12.5, fontWeight: FontWeight.w800)),
        Icon(Icons.chevron_right_rounded, size: 18, color: tone),
      ]),
    );
  }
}
