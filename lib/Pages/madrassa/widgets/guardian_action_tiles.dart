// lib/pages/madrassa/widgets/guardian_action_tiles.dart
//
// What a parent can do for a day, as big labelled tiles (user, 2026-12-18: the reply
// button showed twice and "Request leave" had the same colour as Reply, so parents were
// confused). One tile per action, each with its own colour, icon and a line saying what it
// does: Reply = green, Leave = amber, PTM = blue. A done / waiting state replaces the tile
// so the parent sees it was sent. English and Urdu (Noori Nastaliq, right-to-left).
// Look only: the tiles call the same reply / leave / PTM dialogs as before.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;

import '../../../design/design_system.dart';

/// One action. [onTap] null with [state] = done / waiting shows a status tile instead.
class GuardianAction {
  const GuardianAction({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.tone,
    this.onTap,
    this.state = GuardianActionState.open,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color tone;
  final VoidCallback? onTap;
  final GuardianActionState state;
}

enum GuardianActionState { open, done, waiting, info }

/// The "What would you like to do?" section: tiles stacked on phones, two per row when
/// there is room (≥ 520 px).
class GuardianActionTiles extends StatelessWidget {
  const GuardianActionTiles({super.key, required this.actions, required this.urdu, this.showHeading = true});

  final List<GuardianAction> actions;
  final bool urdu;
  final bool showHeading;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) return const SizedBox.shrink();
    final c = context.comfort;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      if (showHeading)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            urdu ? 'آپ کیا کرنا چاہتے ہیں؟' : 'What would you like to do?',
            style: TextStyle(
              fontSize: urdu ? 14 : 12.5,
              fontWeight: FontWeight.w700,
              color: c.textSecondary,
              fontFamily: urdu ? 'Noori' : null,
              height: urdu ? 1.8 : null,
            ),
          ),
        ),
      LayoutBuilder(builder: (context, box) {
        final two = box.maxWidth >= 520 && actions.length > 1;
        final w = two ? (box.maxWidth - 10) / 2 : box.maxWidth;
        return Wrap(spacing: 10, runSpacing: 10, children: [
          for (final a in actions) SizedBox(width: w, child: GuardianActionTile(action: a, urdu: urdu)),
        ]);
      }),
    ]);
  }
}

class GuardianActionTile extends StatelessWidget {
  const GuardianActionTile({super.key, required this.action, required this.urdu});

  final GuardianAction action;
  final bool urdu;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final a = action;
    final open = a.state == GuardianActionState.open && a.onTap != null;
    final tone = switch (a.state) {
      GuardianActionState.done => c.success,
      GuardianActionState.waiting => c.warning,
      GuardianActionState.info => c.textMuted,
      GuardianActionState.open => a.tone,
    };
    final icon = switch (a.state) {
      GuardianActionState.done => GIcons.checkCircle,
      GuardianActionState.waiting => Icons.hourglass_top_rounded,
      _ => a.icon,
    };
    final noori = urdu ? 'Noori' : null;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      child: Row(children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: open ? tone : tone.withValues(alpha: 0.14),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 22, color: open ? c.onBrand : tone),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(
              a.title,
              style: TextStyle(
                fontSize: urdu ? 16 : 14.5,
                fontWeight: FontWeight.w700,
                color: open ? c.textPrimary : tone,
                fontFamily: noori,
                height: urdu ? 1.7 : 1.25,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              a.subtitle,
              style: TextStyle(
                fontSize: urdu ? 13 : 12,
                color: c.textSecondary,
                fontFamily: noori,
                height: urdu ? 1.7 : 1.3,
              ),
            ),
          ]),
        ),
        if (open) ...[
          const SizedBox(width: 6),
          Icon(GIcons.chevronRight, size: 22, color: tone),
        ],
      ]),
    );
    return Material(
      color: tone.withValues(alpha: open ? 0.08 : 0.06),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: tone.withValues(alpha: open ? 0.45 : 0.25), width: open ? 1.4 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: open
          ? Semantics(button: true, label: a.title, child: InkWell(onTap: a.onTap, child: content))
          : content,
    );
  }
}
