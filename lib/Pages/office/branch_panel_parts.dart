// lib/pages/office/branch_panel_parts.dart
//
// Building blocks of the branch panel in Branches management (user, 2026-12-11: the plain
// label / value lists "feel really empty and lonely"): section cards with an icon tile and
// a visible Edit, fact tiles with an icon each, empty values as an invitation ("Add city")
// instead of a bare "Not set", and a strip of key figures under the branch name.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../widgets/erp/office_erp.dart';
import '../../widgets/gmwf_dialog.dart';

/// A card for one part of the branch: icon tile, title, one-line subtitle, an optional
/// action at the end of the heading, then [child].
class BranchSectionCard extends StatelessWidget {
  const BranchSectionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.child,
    this.subtitle,
    this.tone,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Color? tone;
  final Widget? action;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      margin: const EdgeInsets.only(top: Gsp.sp3),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp3, Gsp.sp2, Gsp.sp2),
          child: Row(children: [
            GmwfIconTile(icon: icon, tone: tone ?? c.brand, size: 30),
            const SizedBox(width: Gsp.sp2),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: GText.body2Bold(c.textPrimary)),
                if (subtitle != null && subtitle!.isNotEmpty)
                  Text(subtitle!, maxLines: 2, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
              ]),
            ),
            ?action,
          ]),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, 0, Gsp.sp3, Gsp.sp3),
          child: child,
        ),
      ]),
    );
  }
}

/// One fact: icon, small label, value. With no value it becomes an invitation: "+ Add
/// city" in the brand colour, tappable when [onAdd] is given.
class BranchFactTile extends StatelessWidget {
  const BranchFactTile({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    this.detail,
    this.addLabel,
    this.onAdd,
    this.tone,
    this.badge,
    this.actions = const [],
    this.notes = const [],
  });

  final IconData icon;
  final String label;
  final String value;

  /// A second, smaller line (e.g. the phone under a name).
  final String? detail;

  /// Text of the invitation shown when [value] is empty ("Add city").
  final String? addLabel;
  final VoidCallback? onAdd;
  final Color? tone;

  /// A small tag after the label ("On receipts").
  final String? badge;

  /// Small buttons under the value (e.g. Open / Unlink of a linked person).
  final List<Widget> actions;

  /// Extra lines under the value (in charge since, warnings).
  final List<Widget> notes;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final empty = value.trim().isEmpty;
    final t = tone ?? c.textSecondary;
    final body = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Container(
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: (empty ? c.textMuted : t).withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(icon, size: 16, color: empty ? c.textMuted : t),
      ),
      const SizedBox(width: Gsp.sp2),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted))),
            if (badge != null && !empty) ...[
              const SizedBox(width: Gsp.sp1),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(6)),
                child: Text(badge!, style: GText.caption(c.brand).copyWith(fontSize: 10)),
              ),
            ],
          ]),
          const SizedBox(height: 2),
          if (empty)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(GIcons.add, size: 14, color: onAdd == null ? c.textMuted : c.brand),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  onAdd == null ? 'Not added yet' : (addLabel ?? 'Add ${label.toLowerCase()}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GText.body2Bold(onAdd == null ? c.textMuted : c.brand),
                ),
              ),
            ])
          else ...[
            Text(value, maxLines: 3, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
            if (detail != null && detail!.trim().isNotEmpty)
              Text(detail!, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary)),
            ...notes,
            if (actions.isNotEmpty) Wrap(spacing: Gsp.sp1, children: actions),
          ],
        ]),
      ),
    ]);
    final box = Container(
      padding: const EdgeInsets.all(Gsp.sp2),
      decoration: BoxDecoration(
        color: empty ? c.surfaceSunken : c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: empty && onAdd != null ? c.brand.withValues(alpha: 0.35) : c.border),
      ),
      child: body,
    );
    if (!empty || onAdd == null) return box;
    return Material(
      color: Colors.transparent,
      child: InkWell(borderRadius: BorderRadius.circular(10), onTap: onAdd, child: box),
    );
  }
}

/// Fact tiles two to a row (one on a narrow panel); a tile marked wide takes the full row.
class BranchFactGrid extends StatelessWidget {
  const BranchFactGrid({super.key, required this.tiles, this.wide = const {}});

  final List<Widget> tiles;

  /// Indexes of [tiles] that take a full row (address, notes).
  final Set<int> wide;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      const gap = Gsp.sp2;
      final two = box.maxWidth >= 360;
      final half = two ? (box.maxWidth - gap) / 2 : box.maxWidth;
      return Wrap(spacing: gap, runSpacing: gap, children: [
        for (final (i, t) in tiles.indexed) SizedBox(width: wide.contains(i) ? box.maxWidth : half, child: t),
      ]);
    });
  }
}

/// One key figure under the branch name: number / short value, label, optional bar.
class BranchKeyFigure {
  const BranchKeyFigure(this.icon, this.value, this.label, {this.tone, this.progress, this.onTap});
  final IconData icon;
  final String value;
  final String label;
  final Color? tone;

  /// 0–1: drawn as a thin bar under the label.
  final double? progress;
  final VoidCallback? onTap;
}

/// The strip of key figures: four in a row, two by two on a narrow panel.
class BranchKeyFigures extends StatelessWidget {
  const BranchKeyFigures({super.key, required this.figures});
  final List<BranchKeyFigure> figures;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return LayoutBuilder(builder: (context, box) {
      const gap = Gsp.sp2;
      final perRow = box.maxWidth >= 520 ? figures.length : 2;
      final w = (box.maxWidth - gap * (perRow - 1)) / perRow;
      return Wrap(spacing: gap, runSpacing: gap, children: [
        for (final f in figures)
          SizedBox(
            width: w,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: f.onTap,
                child: Container(
                  padding: const EdgeInsets.all(Gsp.sp2),
                  decoration: BoxDecoration(
                    color: (f.tone ?? c.brand).withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: (f.tone ?? c.brand).withValues(alpha: 0.20)),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Icon(f.icon, size: 15, color: f.tone ?? c.brand),
                      const SizedBox(width: Gsp.sp1),
                      Expanded(
                        child: Text(
                          f.value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GText.body1(c.textPrimary).copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 2),
                    Text(f.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
                    if (f.progress != null) ...[
                      const SizedBox(height: 4),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: f.progress!.clamp(0, 1),
                          minHeight: 4,
                          backgroundColor: c.border,
                          color: f.tone ?? c.brand,
                        ),
                      ),
                    ],
                  ]),
                ),
              ),
            ),
          ),
      ]);
    });
  }
}

/// A small coloured count pill for a department ("2 Dispensary").
class BranchDeptPill extends StatelessWidget {
  const BranchDeptPill({super.key, required this.icon, required this.label, required this.count, this.tone});
  final IconData icon;
  final String label;
  final int count;
  final Color? tone;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final on = count > 0;
    final t = on ? (tone ?? c.brand) : c.textMuted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: 6),
      decoration: BoxDecoration(
        color: t.withValues(alpha: on ? 0.10 : 0.05),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: t.withValues(alpha: on ? 0.30 : 0.15)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: t),
        const SizedBox(width: 6),
        Text(on ? '$count $label' : label, style: GText.caption(t).copyWith(fontWeight: on ? FontWeight.w600 : null)),
      ]),
    );
  }
}
