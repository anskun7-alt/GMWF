// lib/pages/home/home_widgets.dart
//
// Layout helpers for the home. The card (GSection), KPI tile (GKpiTile) and
// list (GDataList) all come from gmwf_ui, so every screen shares one look.
//   HomeEmpty  — quiet empty note inside a card
//   homeRow    — flex-weighted row of equal-height cards (stacked when narrow)
//   homeGrid   — even tile grid that never ends ragged

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

/// Quiet empty note for a card body.
class HomeEmpty extends StatelessWidget {
  const HomeEmpty(
    this.text, {
    super.key,
    this.icon = GIcons.inbox,
    this.illustration,
    this.size = 76,
  });

  final String text;
  final IconData icon;
  final GEmptyIllustrationKind? illustration;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final kind = illustration ??
        GEmptyIllustrationKind.infer(icon: icon, title: text);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Gsp.sp4, horizontal: Gsp.sp3),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          GEmptyIllustration(kind, size: size, fallbackIcon: icon),
          const SizedBox(height: Gsp.sp2),
          Text(text, style: GText.body2(c.textMuted), textAlign: TextAlign.center),
        ]),
      ),
    );
  }
}

/// Lays [children] in a [flex]-weighted row on wide screens (all [height]
/// tall, so cards line up), stacked when narrow; each keeps [height].
Widget homeRow(double width, List<(int, Widget)> children, {double? height}) {
  if (width < 900) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (i, (_, w)) in children.indexed) ...[
        if (i > 0) const SizedBox(height: Gsp.sp4),
        height == null ? w : SizedBox(height: height, child: w),
      ],
    ]);
  }
  final row = Row(crossAxisAlignment: height != null ? CrossAxisAlignment.stretch : CrossAxisAlignment.start, children: [
    for (final (i, (f, w)) in children.indexed) ...[if (i > 0) const SizedBox(width: Gsp.sp4), Expanded(flex: f, child: w)],
  ]);
  return height == null ? row : SizedBox(height: height, child: row);
}

/// Even columns that divide [tiles] (8 → 4/2/1; scales up to 6/8 on 1080p/2K+),
/// so rows never end ragged or wrap early.
Widget homeGrid(double width, List<Widget> tiles, {double min = 220, int? max}) {
  if (tiles.isEmpty) return const SizedBox.shrink();
  // Phones: two figures per row (user, 2026-12-08: one tile per row was "way too big"
  // and showed too little); an odd last tile takes the full row.
  if (width < 600 && tiles.length >= 2) {
    final rows = <Widget>[];
    for (var i = 0; i < tiles.length; i += 2) {
      if (i > 0) rows.add(const SizedBox(height: Gsp.sp3));
      if (i + 1 < tiles.length) {
        rows.add(Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: tiles[i]),
            const SizedBox(width: Gsp.sp3),
            Expanded(child: tiles[i + 1]),
          ],
        ));
      } else {
        rows.add(tiles[i]);
      }
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }
  final maxCols = max ?? (width >= 2400 ? 8 : (width >= 1650 ? 6 : 4));
  final fit = (width / min).floor().clamp(1, maxCols);
  final cols = [8, 6, 4, 3, 2, 1].firstWhere((n) => n <= fit && tiles.length % n == 0, orElse: () => fit.clamp(1, tiles.length));
  final rows = <Widget>[];
  for (var i = 0; i < tiles.length; i += cols) {
    if (i > 0) rows.add(const SizedBox(height: Gsp.sp4));
    rows.add(Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var j = 0; j < cols; j++) ...[
          if (j > 0) const SizedBox(width: Gsp.sp4),
          Expanded(child: i + j < tiles.length ? tiles[i + j] : const SizedBox.shrink()),
        ],
      ],
    ));
  }
  return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
}
