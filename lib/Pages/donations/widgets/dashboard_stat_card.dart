// lib/pages/donations/widgets/dashboard_stat_card.dart
//
// One compact figure (label · PKR value · footer). Restyled 2026-12-02 to the
// Office ERP look: flat bordered cell, theme colours only (context.comfort),
// no hover lift or shadow. Constructor unchanged ([accentColor] / [barColor]
// are kept for callers; the tone now comes from the label as before).

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

class DashboardStatCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color accentColor;
  final Color barColor;
  final String? trendText;
  final bool isPositiveTrend;

  const DashboardStatCard({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.accentColor,
    required this.barColor,
    this.trendText,
    this.isPositiveTrend = true,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final cleanLabel = label.toUpperCase();

    final Color tone;
    final String footerText;
    if (cleanLabel.contains('TOTAL')) {
      tone = c.brand;
      footerText = trendText ?? 'All-time volume tracked';
    } else if (cleanLabel.contains('RECEIVED')) {
      tone = c.success;
      footerText = trendText ?? 'Successfully received';
    } else {
      tone = c.warning;
      footerText = trendText ?? 'Awaiting verification';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
            child: Icon(icon, color: tone, size: 16),
          ),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
                Text(
                  'PKR $value',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GText.body1Bold(c.textPrimary).copyWith(fontSize: 17, fontFeatures: const [FontFeature.tabularFigures()]),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(isPositiveTrend ? GIcons.trendUp : GIcons.trendDown, size: 11, color: c.textMuted),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(footerText, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
