// lib/widgets/nexus_server_dashboard/server_erp_theme.dart
//
// The Server dashboard has its own theme (Midnight Plum / Nexus Core, hybrid or
// dark: server_theme.dart). The Office ERP pages inside it read gmwf_ui colours
// (context.comfort), so this builds a gmwf_ui theme from the server theme's own
// colours. Every page in the content area then matches the sidebar and top bar,
// and changes with the theme picker.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import 'server_theme.dart';

ServerThemeTokens? _cachedFor;
ThemeData? _cached;

/// Built once per server theme (the dashboard rebuilds often).
ThemeData serverErpTheme(ServerThemeTokens t) {
  if (identical(t, _cachedFor) && _cached != null) return _cached!;
  _cachedFor = t;
  return _cached = _build(t);
}

ThemeData _build(ServerThemeTokens t) {
  final base = GTheme.build(
    brightness: t.isDark ? Brightness.dark : Brightness.light,
    family: GThemeFamily.nexus,
    brandOverride: t.primary,
  );
  final c = base.extension<GComfortColors>()!;
  final mapped = c.copyWith(
    background: t.mainBg,
    surface: t.cardBg,
    surfaceRaised: t.cardBg,
    surfaceSunken: t.mutedBg,
    border: t.cardBorder,
    borderStrong: Color.lerp(t.cardBorder, t.textMuted, 0.35),
    textPrimary: t.textMain,
    textSecondary: t.textSecondary,
    textMuted: t.textMuted,
    brand: t.primary,
    brandStrong: t.primaryHover,
    brandSoft: t.primaryMuted,
    onBrand: t.onPrimary,
    sidebarBg: t.sidebarBg,
    sidebarBgAlt: t.sidebarSecondary,
    sidebarBorder: t.sidebarBorder,
    sidebarText: t.sidebarText,
    sidebarTextActive: t.sidebarTextActive,
    sidebarActiveBg: t.sidebarActiveBg,
    sidebarActiveLine: t.sidebarActiveLine,
    chart1: t.cpuAccent,
    chart2: t.ramAccent,
    chart3: t.diskAccent,
    chart4: t.networkAccent,
    success: t.success,
    successBg: t.successMuted,
    warning: t.warning,
    warningBg: t.warningMuted,
    danger: t.error,
    dangerBg: t.errorMuted,
  );
  return base.copyWith(
    scaffoldBackgroundColor: t.mainBg,
    canvasColor: t.cardBg,
    dividerColor: t.cardBorder,
    colorScheme: base.colorScheme.copyWith(
      primary: t.primary,
      onPrimary: t.onPrimary,
      surface: t.cardBg,
      onSurface: t.textMain,
      outline: t.cardBorder,
      outlineVariant: t.cardBorder,
      error: t.error,
    ),
    extensions: [
      for (final e in base.extensions.values)
        if (e is! GComfortColors) e,
      mapped,
    ],
  );
}
