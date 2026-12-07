// lib/widgets/gmwf_option_card.dart
//
// One choice inside a shared dialog (user, 2026-12-07: "the new shared design for the whole
// app"): icon tile, title, one plain line, arrow. Used by the file dialog (Report / PDF
// ready) and the donation "Share receipt" dialog. [primary] = the main choice (tinted);
// a null [onTap] shows it greyed out; [busy] shows a small spinner instead of the arrow.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import 'package:gmwf/design/tokens/comfort_colors.dart';

class GmwfOptionCard extends StatelessWidget {
  const GmwfOptionCard({
    super.key,
    required this.leading,
    required this.tone,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.primary = false,
    this.busy = false,
  });

  /// Usually an Icon (size 20) or a small logo image.
  final Widget leading;
  final Color tone;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final bool primary;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final on = onTap != null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: primary && on ? tone.withValues(alpha: 0.08) : c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: primary && on ? tone.withValues(alpha: 0.45) : c.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: busy ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: (on ? tone : c.textMuted).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Opacity(opacity: on ? 1 : 0.5, child: leading),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title,
                          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: on ? c.textPrimary : c.textMuted)),
                      const SizedBox(height: 2),
                      Text(subtitle, style: TextStyle(fontSize: 12, color: on ? c.textSecondary : c.textMuted)),
                    ],
                  ),
                ),
                if (busy)
                  SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: tone))
                else if (on)
                  Icon(GIcons.chevronRight, color: c.textMuted, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
