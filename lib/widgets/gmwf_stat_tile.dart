// lib/widgets/gmwf_stat_tile.dart
//
// One stat tile for the app's summary rows (same look as the stock screens'
// StockKpiTile, 2026-12-05): coloured icon box, big value, a short label below
// and an optional small hint line. Values never get cut: they shrink to fit.
// A tappable tile shows a small arrow, so it is clear without hovering.
//
//   GmwfStatTileRow(tiles: [
//     GmwfStatTile(icon: GIcons.bank, tone: c.info, value: 'PKR 12,000',
//         label: 'Bank balance', hint: '2 accounts', onTap: ...),
//     ...
//   ])

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GComfortColorsContext, GIcons, GText, Gsp;

class GmwfStatTile extends StatelessWidget {
  const GmwfStatTile({
    super.key,
    required this.icon,
    required this.tone,
    required this.value,
    required this.label,
    this.hint,
    this.valueColor,
    this.onTap,
  });

  final IconData icon;

  /// Colour of the icon box.
  final Color tone;
  final String value;
  final String label;

  /// Small second line under the label (e.g. "2 accounts").
  final String? hint;

  /// Colour of the value (e.g. danger for a balance below zero).
  final Color? valueColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return LayoutBuilder(builder: (context, box) {
      final small = box.maxWidth < 210;
      // Phones, two tiles per row: a lower tile, so four figures take about the
      // height two used to (user, 2026-12-08: "way too big in the mobile view").
      final tight = box.maxWidth < 190;
      final iconBox = tight ? 28.0 : (small ? 32.0 : 38.0);
      return Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: small ? Gsp.sp3 - 2 : 14, vertical: tight ? 7 : 11),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: iconBox,
                  height: iconBox,
                  decoration: BoxDecoration(
                    color: tone.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: tone.withValues(alpha: 0.24)),
                  ),
                  child: Icon(icon, color: tone, size: tight ? 15 : (small ? 17 : 19)),
                ),
                SizedBox(width: small ? Gsp.sp2 + 2 : Gsp.sp3),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // The whole figure always shows: it shrinks instead of "…".
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          value,
                          maxLines: 1,
                          style: GText.h3(valueColor ?? c.textPrimary).copyWith(
                            fontSize: tight ? 15 : 18,
                            fontWeight: FontWeight.w800,
                            height: 1.15,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      SizedBox(height: tight ? 0 : 2),
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600),
                      ),
                      if (hint != null && hint!.isNotEmpty && !tight)
                        Text(
                          hint!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GText.caption(c.textMuted).copyWith(fontSize: 11),
                        ),
                    ],
                  ),
                ),
                if (onTap != null && !small) ...[
                  const SizedBox(width: Gsp.sp1),
                  Icon(GIcons.chevronRight, size: 16, color: c.textMuted),
                ],
              ],
            ),
          ),
        ),
      );
    });
  }
}

/// Tiles in one row when there is room ([oneRowFrom]), else two per row.\n/// Give every tile a [GmwfStatTile.hint] (or none) so they line up.
class GmwfStatTileRow extends StatelessWidget {
  const GmwfStatTileRow({super.key, required this.tiles, this.oneRowFrom = 880, this.gap = Gsp.sp2});

  final List<Widget> tiles;
  final double oneRowFrom;
  final double gap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth >= oneRowFrom) {
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (var i = 0; i < tiles.length; i++) ...[
            if (i > 0) SizedBox(width: gap),
            Expanded(child: tiles[i]),
          ],
        ]);
      }
      final rows = <Widget>[];
      for (var i = 0; i < tiles.length; i += 2) {
        if (i > 0) rows.add(SizedBox(height: gap));
        rows.add(Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: tiles[i]),
          SizedBox(width: gap),
          Expanded(child: i + 1 < tiles.length ? tiles[i + 1] : const SizedBox.shrink()),
        ]));
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
    });
  }
}
