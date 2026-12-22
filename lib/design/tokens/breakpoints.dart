// lib/design/tokens/breakpoints.dart
//
// ── GBreakpoint ───────────────────────────────────────────────────────────────
// Single source of truth for responsive layout.
// Replaces the 9 different inline isMobile/isTablet/isDesktop thresholds
// scattered across 40+ files in the codebase.
//
// Old patterns to migrate:
//   size.width < 600   → GBreakpoint.isMobile(ctx)
//   size.width < 760   → GBreakpoint.isMobile(ctx)   (gmwf_app_bar)
//   size.width < 850   → GBreakpoint.isCompact(ctx)  (donations_screen)
//   size.width >= 900  → GBreakpoint.isDesktop(ctx)
//   size.width < 1050  → GBreakpoint.isCompact(ctx)  (gmwf_app_bar isCompact)
// ─────────────────────────────────────────────────────────────────────────────

import 'package:gmwf/utils/quiet_log.dart';
import 'package:flutter/material.dart';

class GBreakpoint {
  GBreakpoint._(); // prevent instantiation

  // ── Canonical thresholds ──────────────────────────────────────────────────
  /// Width below which layout is treated as mobile (phones in portrait).
  static const double mobile = 600;

  /// Width below which layout is treated as compact / handheld.
  static const double compact = 800;

  /// Width at or above which layout is treated as tablet.
  static const double tablet = 900;

  /// Width at or above which layout is treated as desktop/wide.
  static const double desktop = 1280;

  /// Width at or above which layout is treated as Full HD (1080p).
  static const double fhd = 1920;

  /// Width at or above which layout is treated as 2K / QHD.
  static const double qhd = 2560;

  /// Width at or above which layout is treated as 4K / UHD / ultrawide.
  static const double uhd = 3400;

  // ── Safe screen width resolver (never throws even without MediaQuery ancestor) ──
  static double widthOf(BuildContext ctx) {
    try {
      final mq = MediaQuery.maybeOf(ctx);
      if (mq != null) return mq.size.width;
      final s = MediaQuery.maybeSizeOf(ctx);
      if (s != null) return s.width;
    } catch (e, st) { logQuiet(e, st, 'breakpoints#1'); }
    return 1024.0;
  }

  // ── BuildContext helpers (use in StatelessWidget / build()) ───────────────
  static bool isMobile(BuildContext ctx) => widthOf(ctx) < mobile;

  static bool isTablet(BuildContext ctx) {
    final w = widthOf(ctx);
    return w >= mobile && w < tablet;
  }

  static bool isDesktop(BuildContext ctx) => widthOf(ctx) >= tablet;

  /// True when width < 900 (tablet OR mobile) — use for 2-column vs 1-column
  /// decisions where tablet and mobile share the same compact layout.
  static bool isCompact(BuildContext ctx) => widthOf(ctx) < tablet;

  /// True when width >= 900 — mirror of isDesktop, named for readability.
  static bool isWide(BuildContext ctx) => widthOf(ctx) >= tablet;

  static bool isFhd(BuildContext ctx) => widthOf(ctx) >= fhd;
  static bool isQhd(BuildContext ctx) => widthOf(ctx) >= qhd;
  static bool isUhd(BuildContext ctx) => widthOf(ctx) >= uhd;

  // ── BoxConstraints helpers (use inside LayoutBuilder) ────────────────────
  static bool isMobileC(BoxConstraints c) => c.maxWidth < mobile;
  static bool isTabletC(BoxConstraints c) =>
      c.maxWidth >= mobile && c.maxWidth < tablet;
  static bool isDesktopC(BoxConstraints c) => c.maxWidth >= tablet;
  static bool isCompactC(BoxConstraints c) => c.maxWidth < tablet;
  static bool isFhdC(BoxConstraints c) => c.maxWidth >= fhd;
  static bool isQhdC(BoxConstraints c) => c.maxWidth >= qhd;
  static bool isUhdC(BoxConstraints c) => c.maxWidth >= uhd;

  // ── Adaptive value helper ─────────────────────────────────────────────────
  /// Returns one of up to six values based on the current screen width.
  static T value<T>(
    BuildContext ctx, {
    required T mobile,
    required T tablet,
    required T desktop,
    T? fhd,
    T? qhd,
    T? uhd,
  }) {
    final w = widthOf(ctx);
    if (w >= GBreakpoint.uhd && uhd != null) return uhd;
    if (w >= GBreakpoint.qhd && (qhd != null || uhd != null)) return qhd ?? desktop;
    if (w >= GBreakpoint.fhd && (fhd != null || qhd != null || uhd != null)) return fhd ?? desktop;
    if (w >= GBreakpoint.tablet) return desktop;
    if (w >= GBreakpoint.mobile) return tablet;
    return mobile;
  }

  /// Same as [value] but operates on [BoxConstraints] (for LayoutBuilder).
  static T valueC<T>(
    BoxConstraints c, {
    required T mobile,
    required T tablet,
    required T desktop,
    T? fhd,
    T? qhd,
    T? uhd,
  }) {
    final w = c.maxWidth;
    if (w >= GBreakpoint.uhd && uhd != null) return uhd;
    if (w >= GBreakpoint.qhd && (qhd != null || uhd != null)) return qhd ?? desktop;
    if (w >= GBreakpoint.fhd && (fhd != null || qhd != null || uhd != null)) return fhd ?? desktop;
    if (w >= GBreakpoint.tablet) return desktop;
    if (w >= GBreakpoint.mobile) return tablet;
    return mobile;
  }

  /// Scales a standard dialog width up on 1080p / 2K / 4K displays so dialogs
  /// remain proportional to the screen.
  ///
  /// A dialog that asks for more than the cap keeps its own width. (`clamp(base, 740)` threw
  /// "Invalid argument(s): 760.0" for every dialog wider than 740 px, on every screen size,
  /// because all the values are worked out before one is picked: Family Fix, the batches
  /// window, Edit facilities, the ledger day window and others could not open.)
  static double dialogMaxWidth(BuildContext ctx, {double base = 480}) => value(
        ctx,
        mobile: base,
        tablet: base,
        desktop: base,
        fhd: _grown(base, 1.25, 740.0),
        qhd: _grown(base, 1.45, 840.0),
        uhd: _grown(base, 1.65, 960.0),
      );

  /// [base] × [factor], at most [cap], never less than [base].
  static double _grown(double base, double factor, double cap) {
    final grown = base * factor;
    final capped = grown > cap ? cap : grown;
    return capped < base ? base : capped;
  }

  // ── Grid column counts ────────────────────────────────────────────────────
  /// Standard stat-card grid column count.
  static int gridColumns(BuildContext ctx) => value(
        ctx,
        mobile: 2,
        tablet: 3,
        desktop: 4,
        fhd: 6,
        qhd: 8,
      );

  /// Horizontal screen padding scaled by breakpoint.
  static double screenPadding(BuildContext ctx) => value(
        ctx,
        mobile: 16.0,
        tablet: 24.0,
        desktop: 40.0,
        fhd: 48.0,
        qhd: 64.0,
      );
}
