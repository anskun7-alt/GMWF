// lib/widgets/gmwf_skeletons.dart
//
// Grey placeholder shapes shown while a table or a row of stat tiles loads, so the
// screen keeps its layout instead of jumping from a spinner to the real thing.
// Built on AppSkeleton (the shimmer); the shimmer is off when the device asks for
// no animations. Each one can carry a line saying WHAT is loading.
//
//   GmwfTableSkeleton(message: 'Loading patients…')          // ERP table rows
//   GmwfTileSkeleton(count: 4)                               // stat tiles
//   GmwfListSkeleton(rows: 6, message: 'Loading requests…')  // phone lists / cards

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GComfortColorsContext, GText, Gsp;

import 'app_skeleton.dart';

/// Shimmer unless the device asks for reduced motion.
Widget _shimmer(BuildContext context, Widget child) {
  final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  return still ? child : AppSkeleton(child: child);
}

Widget _caption(BuildContext context, String? message) {
  if (message == null || message.isEmpty) return const SizedBox.shrink();
  final c = context.comfort;
  return Padding(
    padding: const EdgeInsets.only(top: Gsp.sp3),
    child: Semantics(
      liveRegion: true,
      child: Text(message, textAlign: TextAlign.center, style: GText.caption(c.textSecondary)),
    ),
  );
}

/// Rows shaped like an ERP table (header line + [rows] rows of [columns] cells).
class GmwfTableSkeleton extends StatelessWidget {
  const GmwfTableSkeleton({
    super.key,
    this.rows = 8,
    this.columns = 5,
    this.rowHeight = 44,
    this.showHeader = true,
    this.message,
    this.padding = const EdgeInsets.all(Gsp.sp3),
  });

  final int rows;
  final int columns;
  final double rowHeight;
  final bool showHeader;

  /// What is loading, e.g. "Loading patients…".
  final String? message;
  final EdgeInsetsGeometry padding;

  // Cell widths as shares of the row, so the rows do not look like a solid block.
  static const _shares = [3, 2, 2, 1, 2, 1, 2, 1];

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    Widget line({required bool header, required int index}) {
      return Container(
        height: header ? 36 : rowHeight,
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
        decoration: BoxDecoration(
          color: header ? c.surfaceSunken : null,
          border: Border(bottom: BorderSide(color: c.border)),
        ),
        child: Row(
          children: [
            for (var i = 0; i < columns; i++)
              Expanded(
                flex: _shares[i % _shares.length],
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FractionallySizedBox(
                    // Vary the length a little from row to row.
                    widthFactor: header ? 0.5 : (0.55 + ((index + i) % 3) * 0.15),
                    child: AppSkeletonBox(
                      width: double.infinity,
                      height: header ? 9 : 11,
                      borderRadius: 6,
                      color: header ? c.border : c.surfaceSunken,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    final table = Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showHeader) line(header: true, index: 0),
          for (var r = 0; r < rows; r++) line(header: false, index: r),
        ],
      ),
    );

    return ExcludeSemantics(
      excluding: message == null,
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [_shimmer(context, table), _caption(context, message)],
        ),
      ),
    );
  }
}

/// Boxes shaped like `GmwfStatTile` (icon box, value, label), [count] in a row.
/// Wraps to more rows on a narrow screen.
class GmwfTileSkeleton extends StatelessWidget {
  const GmwfTileSkeleton({super.key, this.count = 4, this.message, this.minTileWidth = 170});

  final int count;
  final String? message;
  final double minTileWidth;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    Widget tile() => Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.border),
          ),
          child: Row(
            children: [
              AppSkeletonBox(width: 38, height: 38, borderRadius: 10, color: c.surfaceSunken),
              const SizedBox(width: Gsp.sp3),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppSkeletonBox(width: 64, height: 16, borderRadius: 6, color: c.surfaceSunken),
                    const SizedBox(height: 7),
                    AppSkeletonBox(width: 96, height: 9, borderRadius: 5, color: c.surfaceSunken),
                  ],
                ),
              ),
            ],
          ),
        );

    return ExcludeSemantics(
      excluding: message == null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LayoutBuilder(builder: (context, box) {
            const gap = Gsp.sp3;
            final width = box.maxWidth.isFinite ? box.maxWidth : minTileWidth * count;
            final perRow = (width / (minTileWidth + gap)).floor().clamp(1, count < 1 ? 1 : count);
            final tileWidth = (width - gap * (perRow - 1)) / perRow;
            return _shimmer(
              context,
              Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [for (var i = 0; i < count; i++) SizedBox(width: tileWidth, child: tile())],
              ),
            );
          }),
          _caption(context, message),
        ],
      ),
    );
  }
}

/// Rows shaped like a phone list (round picture, two lines, a small tag).
class GmwfListSkeleton extends StatelessWidget {
  const GmwfListSkeleton({
    super.key,
    this.rows = 6,
    this.showAvatar = true,
    this.message,
    this.padding = const EdgeInsets.all(Gsp.sp3),
  });

  final int rows;
  final bool showAvatar;
  final String? message;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    Widget row(int i) => Container(
          margin: const EdgeInsets.only(bottom: Gsp.sp2),
          padding: const EdgeInsets.all(Gsp.sp3),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.border),
          ),
          child: Row(
            children: [
              if (showAvatar) ...[
                AppSkeletonBox(width: 40, height: 40, borderRadius: 20, color: c.surfaceSunken),
                const SizedBox(width: Gsp.sp3),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FractionallySizedBox(
                      widthFactor: 0.45 + (i % 3) * 0.12,
                      child: AppSkeletonBox(width: double.infinity, height: 12, borderRadius: 6, color: c.surfaceSunken),
                    ),
                    const SizedBox(height: 8),
                    FractionallySizedBox(
                      widthFactor: 0.3 + (i % 2) * 0.15,
                      child: AppSkeletonBox(width: double.infinity, height: 9, borderRadius: 5, color: c.surfaceSunken),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Gsp.sp3),
              AppSkeletonBox(width: 48, height: 18, borderRadius: 9, color: c.surfaceSunken),
            ],
          ),
        );

    return ExcludeSemantics(
      excluding: message == null,
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _shimmer(context, Column(mainAxisSize: MainAxisSize.min, children: [for (var i = 0; i < rows; i++) row(i)])),
            _caption(context, message),
          ],
        ),
      ),
    );
  }
}
