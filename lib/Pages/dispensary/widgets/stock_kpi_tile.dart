// Shared look of the stock screens (Update Stock, Add Medicine): the stat tile row at the
// top and the medicine-type filter pills with their coloured icons. One look, so the
// screens match (user, 2026-12-05: "these visuals do not match the other screens").

import 'package:flutter/material.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/pages/dispensary/widgets/medicine_icon_badge.dart';

/// A stat tile: coloured icon box, big value (or [valueWidget]), label below.
class StockKpiTile extends StatelessWidget {
  const StockKpiTile({
    super.key,
    required this.icon,
    required this.accent,
    required this.tint,
    required this.label,
    this.value,
    this.valueWidget,
    this.badge,
    this.active = false,
    this.onTap,
  });

  final IconData icon;
  final Color accent;
  final Color tint;
  final String label;
  final String? value;
  final Widget? valueWidget;
  final String? badge;
  final bool active;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: active ? tint : c.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: active ? accent : c.border, width: active ? 1.4 : 1.0),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: active ? accent.withValues(alpha: 0.22) : tint,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: accent.withValues(alpha: 0.24)),
                ),
                child: Icon(icon, color: accent, size: 19),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        if (valueWidget != null)
                          Expanded(child: valueWidget!)
                        else
                          Flexible(
                            child: Text(
                              value ?? '',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: c.textPrimary,
                                fontSize: 17.5,
                                fontWeight: FontWeight.w800,
                                height: 1.1,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                        if (badge != null && badge!.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              badge!,
                              style: TextStyle(color: accent, fontSize: 9.5, fontWeight: FontWeight.w800),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: active ? accent : c.textSecondary,
                        fontSize: 11.5,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tiles in one row on wide screens, two per row below [twoRowsBelow].
class StockKpiRow extends StatelessWidget {
  const StockKpiRow({super.key, required this.tiles, this.trailing, this.twoRowsBelow = 760});

  final List<Widget> tiles;
  /// Shown at the end of the row (e.g. a mode switch); under the tiles on narrow screens.
  final Widget? trailing;
  final double twoRowsBelow;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth < twoRowsBelow) {
        final rows = <Widget>[];
        for (var i = 0; i < tiles.length; i += 2) {
          if (i > 0) rows.add(const SizedBox(height: 8));
          rows.add(Row(children: [
            Expanded(child: tiles[i]),
            const SizedBox(width: 8),
            Expanded(child: i + 1 < tiles.length ? tiles[i + 1] : const SizedBox.shrink()),
          ]));
        }
        if (trailing != null) {
          rows
            ..add(const SizedBox(height: 8))
            ..add(Align(alignment: AlignmentDirectional.centerStart, child: trailing!));
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
      }
      return Row(children: [
        for (var i = 0; i < tiles.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: tiles[i]),
        ],
        if (trailing != null) ...[const SizedBox(width: 8), trailing!],
      ]);
    });
  }
}

/// One medicine-type filter pill: coloured type icon, name, optional count.
class StockTypePill extends StatelessWidget {
  const StockTypePill({super.key, required this.type, required this.selected, required this.onTap, this.count});

  final String type;
  final bool selected;
  final VoidCallback onTap;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final raw = type == 'All' ? c.brand : MedicineIconBadge.typeColor(type.trim(), dark: dark);
    final iconCol = selected ? c.onBrand : raw;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(
          color: selected ? c.brand : c.surfaceSunken,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: selected ? c.brand : c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            MedicineTypeIcon(type: type, size: 15, color: iconCol),
            const SizedBox(width: 6),
            Text(
              type,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: selected ? c.onBrand : c.textPrimary,
              ),
            ),
            if (count != null) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: selected ? c.onBrand.withValues(alpha: 0.22) : c.surface,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: selected ? c.onBrand : c.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The pills in one sideways-scrolling row.
class StockTypePills extends StatelessWidget {
  const StockTypePills({super.key, required this.types, required this.selected, required this.onSelect, this.counts});

  final List<String> types;
  final String selected;
  final ValueChanged<String> onSelect;
  final Map<String, int>? counts;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < types.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            StockTypePill(
              type: types[i],
              selected: selected == types[i],
              count: counts?[types[i]],
              onTap: () => onSelect(types[i]),
            ),
          ],
        ],
      ),
    );
  }
}
