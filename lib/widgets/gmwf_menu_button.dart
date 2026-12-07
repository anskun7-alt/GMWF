// lib/widgets/gmwf_menu_button.dart
//
// One labelled menu button for the whole app (user, 2026-12-05: "users do not
// understand unless they hover"): a visible word ("More") plus a down arrow,
// never a bare ⋮ icon. Opens a normal popup menu.
//
//   GmwfMenuButton<String>(
//     onSelected: (v) { ... },
//     items: [
//       GmwfMenuItem('timings', 'Dasterkhwaan timings', icon: GIcons.time),
//       GmwfMenuItem('offboard', 'Offboard branch', icon: GIcons.lock, tone: c.warning),
//     ],
//   )

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;

/// One row of a [GmwfMenuButton]: value, label, optional icon and colour.
class GmwfMenuItem<T> {
  const GmwfMenuItem(this.value, this.label, {this.icon, this.tone, this.enabled = true});
  final T value;
  final String label;
  final IconData? icon;
  final Color? tone;
  final bool enabled;
}

/// Outlined "More ▾" button that opens a menu. [label] defaults to "More".
class GmwfMenuButton<T> extends StatelessWidget {
  const GmwfMenuButton({
    super.key,
    required this.items,
    required this.onSelected,
    this.label = 'More',
    this.icon,
    this.tooltip,
  });

  final List<GmwfMenuItem<T>> items;
  final ValueChanged<T> onSelected;
  final String label;
  final IconData? icon;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return PopupMenuButton<T>(
      tooltip: tooltip ?? label,
      onSelected: onSelected,
      position: PopupMenuPosition.under,
      itemBuilder: (ctx) => [
        for (final it in items)
          PopupMenuItem<T>(
            value: it.value,
            enabled: it.enabled,
            height: 38,
            child: Row(children: [
              if (it.icon != null) ...[
                Icon(it.icon, size: 16, color: it.tone ?? ctx.comfort.textSecondary),
                const SizedBox(width: 10),
              ],
              Flexible(child: Text(it.label, style: GText.body2(it.tone ?? ctx.comfort.textPrimary))),
            ]),
          ),
      ],
      // The child is drawn like an OutlinedButton so it sits well next to other buttons.
      child: Container(
        height: 36,
        padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 8, 0),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.borderStrong),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: c.textSecondary),
            const SizedBox(width: 6),
          ],
          Text(label, style: GText.body2(c.textPrimary).copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(width: 2),
          Icon(GIcons.chevronDown, size: 18, color: c.textSecondary),
        ]),
      ),
    );
  }
}
