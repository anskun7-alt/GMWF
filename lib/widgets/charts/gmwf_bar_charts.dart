// lib/widgets/charts/gmwf_bar_charts.dart
//
// Plain bar charts for dashboards (user, 2026-12-05: the old smooth curves sat
// on top of each other and "flat lines with PKR 0" said nothing; "make it
// simple and easily understandable with the differences a lot more visible").
//
//   GmwfGroupedBarChart  one group of bars per day / month (one or more series),
//                        y-scale from 0, the figure on each bar when it fits,
//                        an optional small marker above a group, and a line
//                        under the chart that always shows one group's figures
//                        (the latest, or the one tapped / pointed at) — so no
//                        number is hover-only.
//   GmwfChangeBadge      green ▲ / red ▼ / grey "No change" pill.
//   PerfGaps             the "gaps" figures of Performance overview.
//   GmwfMonthBarsPanel   one measure per month: change badge, best month and
//                        bars, or the shared empty state when nothing is
//                        recorded.
//
// Theme tokens only (light + dark). Right-to-left: the time axis runs from the
// right and the scale sits on the right. No animation (GDecor.reduceMotion).

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;

import '../gmwf_empty_state.dart';

/// One measure drawn as bars.
class GmwfBarSeries {
  const GmwfBarSeries(this.label, this.values, this.color);

  final String label;
  final List<double> values;
  final Color color;
}

/// The differences Performance overview points out. Totals are added up the
/// same way as the legend chips (sum, then whole number), so the strip always
/// agrees with them.
class PerfGaps {
  const PerfGaps({
    required this.tokensWithoutPrescription,
    required this.prescriptionsNotDispensed,
    required this.dayShortfall,
  });

  /// Tokens total − prescriptions total (never below 0).
  final int tokensWithoutPrescription;

  /// Prescriptions total − dispensed total (never below 0).
  final int prescriptionsNotDispensed;

  /// Per day: prescriptions not dispensed, only when that is a large part of
  /// the day ([wellBelow]); otherwise 0.
  final List<int> dayShortfall;

  int get flaggedDays => dayShortfall.where((v) => v > 0).length;

  /// A day's dispensed is "well below" its prescriptions: at least 2 short and
  /// at least a fifth of the prescriptions.
  static bool wellBelow(double prescribed, double dispensed) {
    final gap = prescribed - dispensed;
    return gap >= 2 && gap >= prescribed * 0.2;
  }

  factory PerfGaps.of(List<double> tokens, List<double> prescribed, List<double> dispensed) {
    int total(List<double> l) => l.fold<double>(0.0, (a, b) => a + b).toInt();
    final t = total(tokens), p = total(prescribed), d = total(dispensed);
    return PerfGaps(
      tokensWithoutPrescription: math.max(0, t - p),
      prescriptionsNotDispensed: math.max(0, p - d),
      dayShortfall: [
        for (var i = 0; i < prescribed.length; i++)
          wellBelow(prescribed[i], i < dispensed.length ? dispensed[i] : 0)
              ? (prescribed[i] - (i < dispensed.length ? dispensed[i] : 0)).round()
              : 0,
      ],
    );
  }
}

String _defaultCount(double v) => GFormat.count(v);

/// A round scale top and step (1, 2, 5 × 10ⁿ), up to about 5 steps, with the
/// top close above the highest bar so differences stay large.
(double, double) gmwfNiceAxis(double rawMax) {
  if (rawMax <= 0) return (4, 1);
  final rough = rawMax / 5;
  final mag = math.pow(10, (math.log(rough) / math.ln10).floor()).toDouble();
  final n = rough / mag;
  final nice = n <= 1 ? 1.0 : (n <= 2 ? 2.0 : (n <= 5 ? 5.0 : 10.0));
  var interval = nice * mag;
  if (interval < 1) interval = 1;
  final top = (rawMax / interval).ceil() * interval;
  return (top, interval);
}

class GmwfGroupedBarChart extends StatefulWidget {
  const GmwfGroupedBarChart({
    super.key,
    required this.labels,
    required this.series,
    this.valueFormat,
    this.detailFormat,
    this.axisFormat,
    this.markers,
    this.markerColor,
    this.highlightIndex,
    this.maxValueLabelGroups = 14,
    this.showDetail = true,
    this.detailNote,
    this.latestWord = 'Latest',
  });

  /// One label per group (short: "5 Dec", "Aug").
  final List<String> labels;
  final List<GmwfBarSeries> series;

  /// Figure on top of a bar (short, e.g. "45.2K"). Defaults to a plain count.
  final String Function(double v)? valueFormat;

  /// Figure in the line under the chart (may be longer, e.g. "PKR 45,200").
  final String Function(double v)? detailFormat;

  /// Scale labels. Defaults to [valueFormat].
  final String Function(double v)? axisFormat;

  /// Optional short text above a group (null = none), drawn in [markerColor].
  final List<String?>? markers;
  final Color? markerColor;

  /// Group drawn at full strength while the others are softer (e.g. this month).
  final int? highlightIndex;

  /// Figures go on the bars only up to this many groups and only when every
  /// figure fits its bar; otherwise tap / point at a group to read it.
  final int maxValueLabelGroups;

  /// The line under the chart. When false it still appears while the figures
  /// do not fit on the bars, so a number is never hover-only.
  final bool showDetail;

  /// Extra words for a group in the line under the chart (e.g. "12 not dispensed").
  final String? Function(int index)? detailNote;

  /// Word in front of the last group's label when nothing is picked.
  final String latestWord;

  @override
  State<GmwfGroupedBarChart> createState() => _GmwfGroupedBarChartState();
}

class _GmwfGroupedBarChartState extends State<GmwfGroupedBarChart> {
  int? _hover;
  int? _picked;

  @override
  void didUpdateWidget(covariant GmwfGroupedBarChart old) {
    super.didUpdateWidget(old);
    if (old.labels.length != widget.labels.length) {
      _hover = null;
      _picked = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final n = widget.labels.length;
    if (n == 0 || widget.series.isEmpty) return const SizedBox.shrink();
    final valueFormat = widget.valueFormat ?? _defaultCount;
    final detailFormat = widget.detailFormat ?? valueFormat;
    final axisFormat = widget.axisFormat ?? valueFormat;

    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth.isFinite ? box.maxWidth : 600.0;
      final geo = _Geometry.compute(
        width: width,
        rtl: rtl,
        labels: widget.labels,
        series: widget.series,
        valueFormat: valueFormat,
        axisFormat: axisFormat,
        hasMarkers: widget.markers?.any((m) => m != null) ?? false,
        maxValueLabelGroups: widget.maxValueLabelGroups,
      );
      final selected = _hover ?? _picked;
      final detailIndex = (selected ?? n - 1).clamp(0, n - 1);
      final showDetail = widget.showDetail || !geo.showValues;

      final chart = MouseRegion(
        onHover: (e) {
          final i = geo.indexAt(e.localPosition.dx);
          if (i != _hover) setState(() => _hover = i);
        },
        onExit: (_) {
          if (_hover != null) setState(() => _hover = null);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) {
            final i = geo.indexAt(d.localPosition.dx);
            setState(() => _picked = (i == _picked) ? null : i);
          },
          child: CustomPaint(
            size: Size.infinite,
            painter: _BarsPainter(
              geo: geo,
              labels: widget.labels,
              series: widget.series,
              valueFormat: valueFormat,
              axisFormat: axisFormat,
              markers: widget.markers,
              markerColor: widget.markerColor ?? c.warning,
              highlightIndex: widget.highlightIndex,
              softAlpha: Theme.of(context).brightness == Brightness.dark ? 0.55 : 0.4,
              selected: selected,
              c: c,
            ),
          ),
        ),
      );

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Semantics(
              label: _semantics(detailFormat),
              child: chart,
            ),
          ),
          if (showDetail) ...[
            const SizedBox(height: Gsp.sp2),
            _detailLine(context, detailIndex, selected != null, detailFormat),
          ],
        ],
      );
    });
  }

  String _semantics(String Function(double) fmt) {
    final n = widget.labels.length;
    final parts = [
      for (final s in widget.series)
        '${s.label} ${fmt(s.values.fold<double>(0, (a, b) => a + b))}',
    ];
    return 'Bar chart, $n periods: ${parts.join(', ')}';
  }

  Widget _detailLine(BuildContext context, int i, bool picked, String Function(double) fmt) {
    final c = context.comfort;
    final note = widget.detailNote?.call(i);
    final head = picked ? widget.labels[i] : '${widget.latestWord}: ${widget.labels[i]}';
    return Wrap(
      spacing: Gsp.sp3,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(head, style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w700)),
        for (final s in widget.series)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: s.color, borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 5),
            Text(
              widget.series.length == 1 ? fmt(_at(s, i)) : '${s.label} ${fmt(_at(s, i))}',
              style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600),
            ),
          ]),
        if (note != null)
          Text(note, style: GText.caption(widget.markerColor ?? c.warning).copyWith(fontWeight: FontWeight.w700)),
        if (!picked)
          Text('Tap a bar to see its figures', style: GText.caption(c.textMuted)),
      ],
    );
  }

  static double _at(GmwfBarSeries s, int i) => i < s.values.length ? s.values[i] : 0;
}

/// Where everything goes; shared by the painter and the tap / hover lookup.
class _Geometry {
  _Geometry({
    required this.width,
    required this.rtl,
    required this.n,
    required this.k,
    required this.plotLeft,
    required this.plotRight,
    required this.plotTop,
    required this.markerBand,
    required this.groupW,
    required this.barW,
    required this.gap,
    required this.maxY,
    required this.interval,
    required this.showValues,
    required this.valueStyle,
    required this.labelStep,
  });

  final double width;
  final bool rtl;
  final int n, k;
  final double plotLeft, plotRight, plotTop, markerBand;
  final double groupW, barW, gap;
  final double maxY, interval;
  final bool showValues;
  final TextStyle valueStyle;
  final int labelStep;

  static const double bottomBand = 22;
  static const double valueBand = 15;

  static double textWidth(String s, TextStyle style) {
    final tp = TextPainter(text: TextSpan(text: s, style: style), textDirection: TextDirection.ltr, maxLines: 1)..layout();
    return tp.width;
  }

  static TextStyle axisStyle(Color color) =>
      GText.micro(color).copyWith(fontSize: 10, fontWeight: FontWeight.w500, letterSpacing: 0, height: 1.1);

  factory _Geometry.compute({
    required double width,
    required bool rtl,
    required List<String> labels,
    required List<GmwfBarSeries> series,
    required String Function(double) valueFormat,
    required String Function(double) axisFormat,
    required bool hasMarkers,
    required int maxValueLabelGroups,
  }) {
    final n = labels.length;
    final k = series.length;
    double rawMax = 0;
    for (final s in series) {
      for (final v in s.values) {
        if (v > rawMax) rawMax = v;
      }
    }
    final (maxY, interval) = gmwfNiceAxis(rawMax);

    final axis = axisStyle(const Color(0xFF000000));
    var axisW = 0.0;
    for (var v = 0.0; v <= maxY + 0.001; v += interval) {
      axisW = math.max(axisW, textWidth(axisFormat(v), axis));
    }
    axisW += 8;

    final plotLeft = rtl ? 4.0 : axisW;
    final plotRight = rtl ? width - axisW : width - 4.0;
    final plotW = math.max(1.0, plotRight - plotLeft);
    final groupW = plotW / n;
    // Narrow groups (phones) give the bars more of their room so figures still fit.
    final innerFrac = k == 1 ? 0.6 : (n <= 14 && groupW >= 60 ? 0.76 : 0.88);
    final gap = k == 1 ? 0.0 : (groupW * 0.035).clamp(0.5, 3.0);
    final barW = (((groupW * innerFrac) - gap * (k - 1)) / k).clamp(1.5, k == 1 ? 44.0 : 22.0);

    // Figures on the bars: few groups, and every figure fits its slot.
    final valueStyle = GText.micro(const Color(0xFF000000))
        .copyWith(fontSize: barW < 16 ? 9.5 : 10.5, fontWeight: FontWeight.w600, letterSpacing: 0, height: 1.1);
    var showValues = n <= maxValueLabelGroups;
    if (showValues) {
      final slot = k == 1 ? groupW - 4 : barW + gap;
      for (final s in series) {
        for (final v in s.values) {
          if (v <= 0 && k > 1) continue;
          if (textWidth(valueFormat(v), valueStyle) > slot) {
            showValues = false;
            break;
          }
        }
        if (!showValues) break;
      }
    }

    final markerBand = hasMarkers ? 18.0 : 0.0;
    final plotTop = markerBand + (showValues ? valueBand : 6.0);

    var labelW = 0.0;
    for (final l in labels) {
      labelW = math.max(labelW, textWidth(l, axis));
    }
    final labelStep = math.max(1, ((labelW + 8) / groupW).ceil());

    return _Geometry(
      width: width,
      rtl: rtl,
      n: n,
      k: k,
      plotLeft: plotLeft,
      plotRight: plotRight,
      plotTop: plotTop,
      markerBand: markerBand,
      groupW: groupW,
      barW: barW,
      gap: gap,
      maxY: maxY,
      interval: interval,
      showValues: showValues,
      valueStyle: valueStyle,
      labelStep: labelStep,
    );
  }

  double centerOf(int i) => rtl ? plotRight - groupW * (i + 0.5) : plotLeft + groupW * (i + 0.5);

  /// Left edge of series [s]'s bar in group [i]; series keep reading order.
  double barLeft(int i, int s) {
    final total = barW * k + gap * (k - 1);
    final c = centerOf(i);
    return rtl ? c + total / 2 - (s + 1) * barW - s * gap : c - total / 2 + s * (barW + gap);
  }

  int? indexAt(double dx) {
    if (dx < plotLeft - 2 || dx > plotRight + 2) return null;
    final raw = rtl ? (plotRight - dx) / groupW : (dx - plotLeft) / groupW;
    return raw.floor().clamp(0, n - 1);
  }

  bool labelled(int i) => (n - 1 - i) % labelStep == 0;
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({
    required this.geo,
    required this.labels,
    required this.series,
    required this.valueFormat,
    required this.axisFormat,
    required this.markers,
    required this.markerColor,
    required this.highlightIndex,
    required this.softAlpha,
    required this.selected,
    required this.c,
  });

  final _Geometry geo;
  final double softAlpha;
  final List<String> labels;
  final List<GmwfBarSeries> series;
  final String Function(double) valueFormat;
  final String Function(double) axisFormat;
  final List<String?>? markers;
  final Color markerColor;
  final int? highlightIndex;
  final int? selected;
  final GComfortColors c;

  TextPainter _tp(String s, TextStyle style) =>
      TextPainter(text: TextSpan(text: s, style: style), textDirection: TextDirection.ltr, maxLines: 1)..layout();

  @override
  void paint(Canvas canvas, Size size) {
    final bottom = size.height - _Geometry.bottomBand;
    final top = geo.plotTop;
    if (bottom - top < 8) return;
    final plotH = bottom - top;
    double yOf(double v) => bottom - (v / geo.maxY).clamp(0.0, 1.0) * plotH;

    // Selected group: a soft band behind its bars.
    if (selected != null) {
      final cx = geo.centerOf(selected!);
      final w = math.min(geo.groupW * 0.96, geo.groupW - 1);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTRB(cx - w / 2, geo.markerBand, cx + w / 2, bottom), const Radius.circular(6)),
        Paint()..color = c.textPrimary.withValues(alpha: 0.06),
      );
    }

    // Scale lines and figures.
    final axis = _Geometry.axisStyle(c.textMuted);
    for (var v = 0.0; v <= geo.maxY + 0.001; v += geo.interval) {
      final y = yOf(v);
      canvas.drawLine(
        Offset(geo.plotLeft, y),
        Offset(geo.plotRight, y),
        Paint()
          ..color = v == 0 ? c.borderStrong : c.border.withValues(alpha: 0.7)
          ..strokeWidth = 1,
      );
      final tp = _tp(axisFormat(v), axis);
      final x = geo.rtl ? geo.plotRight + 6 : geo.plotLeft - 6 - tp.width;
      tp.paint(canvas, Offset(x, y - tp.height / 2));
    }

    // Bars and their figures.
    for (var i = 0; i < geo.n; i++) {
      final soft = highlightIndex != null && i != highlightIndex;
      for (var s = 0; s < series.length; s++) {
        final values = series[s].values;
        final v = i < values.length ? values[i] : 0.0;
        final left = geo.barLeft(i, s);
        if (v > 0) {
          final y = math.min(yOf(v), bottom - 1.5);
          final r = math.min(3.0, geo.barW / 2);
          canvas.drawRRect(
            RRect.fromRectAndCorners(
              Rect.fromLTRB(left, y, left + geo.barW, bottom),
              topLeft: Radius.circular(r),
              topRight: Radius.circular(r),
            ),
            Paint()..color = soft ? series[s].color.withValues(alpha: softAlpha) : series[s].color,
          );
        }
        if (geo.showValues && (v > 0 || series.length == 1)) {
          final strong = highlightIndex != null && i == highlightIndex;
          final style = geo.valueStyle.copyWith(
            color: strong ? c.textPrimary : c.textSecondary,
            fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
          );
          final tp = _tp(valueFormat(v), style);
          final cx = left + geo.barW / 2;
          tp.paint(canvas, Offset(cx - tp.width / 2, (v > 0 ? yOf(v) : bottom) - tp.height - 2));
        }
      }

      // Marker above the group.
      final m = (markers != null && i < markers!.length) ? markers![i] : null;
      if (m != null) {
        final cx = geo.centerOf(i);
        final cy = geo.markerBand / 2;
        final tp = _tp(m, GText.micro(markerColor).copyWith(fontSize: 9.5, fontWeight: FontWeight.w800, letterSpacing: 0, height: 1.1));
        final pillW = tp.width + 10;
        if (pillW <= geo.groupW - 1) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, cy), width: pillW, height: 15), const Radius.circular(8)),
            Paint()..color = markerColor.withValues(alpha: 0.15),
          );
          tp.paint(canvas, Offset(cx - tp.width / 2, cy - tp.height / 2));
        } else {
          canvas.drawCircle(Offset(cx, cy), math.min(3.5, geo.groupW / 2.5), Paint()..color = markerColor);
        }
      }

      // Group label.
      if (geo.labelled(i)) {
        final strong = i == highlightIndex || i == selected;
        final tp = _tp(
          labels[i],
          axis.copyWith(
            color: strong ? c.textPrimary : c.textSecondary,
            fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
          ),
        );
        final cx = geo.centerOf(i);
        var x = cx - tp.width / 2;
        x = x.clamp(0.0, math.max(0.0, size.width - tp.width));
        tp.paint(canvas, Offset(x, bottom + 6));
      }
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.selected != selected ||
      old.series != series ||
      old.labels != labels ||
      old.c != c ||
      old.markers != markers ||
      old.highlightIndex != highlightIndex ||
      old.geo.width != geo.width ||
      old.geo.rtl != geo.rtl;
}

/// Change against the previous period: green ▲ up, red ▼ down, grey no change.
class GmwfChangeBadge extends StatelessWidget {
  const GmwfChangeBadge({super.key, required this.change, required this.format, this.suffix});

  final double change;
  final String Function(double v) format;

  /// Words after the amount, e.g. "vs Nov".
  final String? suffix;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final up = change > 0;
    final down = change < 0;
    final fg = up ? c.success : (down ? c.danger : c.textMuted);
    final bg = up ? c.successBg : (down ? c.dangerBg : c.surfaceSunken);
    final text = up || down ? format(change.abs()) : 'No change';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: Gr.chip),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (up || down) ...[
          Icon(up ? GIcons.trendUp : GIcons.trendDown, size: 14, color: fg),
          const SizedBox(width: 4),
        ],
        Text(text, style: GText.caption(fg).copyWith(fontWeight: FontWeight.w700)),
        if (suffix != null) ...[
          const SizedBox(width: 4),
          Text(suffix!, style: GText.caption(fg.withValues(alpha: 0.85))),
        ],
      ]),
    );
  }
}

/// One measure per month: change badge + best month, then bars with the figure
/// on each bar and the current month at full strength. Nothing recorded in
/// the range → the shared empty state instead of empty bars.
class GmwfMonthBarsPanel extends StatelessWidget {
  const GmwfMonthBarsPanel({
    super.key,
    required this.labels,
    required this.values,
    required this.color,
    required this.barFormat,
    required this.detailFormat,
    required this.emptyIllustration,
    required this.emptyTitle,
    this.seriesLabel = '',
    this.bestWord = 'Best month',
  });

  final List<String> labels;
  final List<double> values;
  final Color color;

  /// Short figure on a bar and on the scale ("45.2K").
  final String Function(double v) barFormat;

  /// Figure in the badge and the line under the chart ("PKR 45.2K").
  final String Function(double v) detailFormat;

  final GEmptyIllustrationKind emptyIllustration;

  /// Plain line, e.g. "No donations recorded since Aug".
  final String emptyTitle;
  final String seriesLabel;
  final String bestWord;

  bool get isEmpty => values.isEmpty || values.every((v) => v <= 0);

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (isEmpty) {
      return LayoutBuilder(builder: (context, box) {
        final state = GmwfEmptyState(illustration: emptyIllustration, title: emptyTitle, compact: true);
        if (!box.hasBoundedHeight) return state;
        return SizedBox(
          width: box.maxWidth,
          height: box.maxHeight,
          child: FittedBox(fit: BoxFit.scaleDown, child: SizedBox(width: math.min(box.maxWidth, 420), child: state)),
        );
      });
    }
    final n = values.length;
    var best = 0;
    for (var i = 1; i < n; i++) {
      if (values[i] > values[best]) best = i;
    }
    final summary = Wrap(
      spacing: Gsp.sp3,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (n >= 2)
          GmwfChangeBadge(
            change: values[n - 1] - values[n - 2],
            format: detailFormat,
            suffix: 'vs ${labels[n - 2]}',
          ),
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(GIcons.star, size: 14, color: c.accent),
          const SizedBox(width: 4),
          Text('$bestWord: ', style: GText.caption(c.textSecondary)),
          Text(labels[best], style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w700)),
        ]),
      ],
    );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      summary,
      const SizedBox(height: Gsp.sp2),
      Expanded(
        child: GmwfGroupedBarChart(
          labels: labels,
          series: [GmwfBarSeries(seriesLabel, values, color)],
          valueFormat: barFormat,
          detailFormat: detailFormat,
          highlightIndex: n - 1,
          maxValueLabelGroups: 14,
          showDetail: false,
        ),
      ),
    ]);
  }
}
