// lib/constants/colors.dart
//
// Old colour names, kept for the screens that still use them. Since 2026-12-03
// every value comes from the user's theme (GMWF / Nexus / Twilight, from the
// shared design system) and their saved custom accent:
//   • surfaces, greys, text and the soft "…Light" tints follow dark mode too;
//   • the strong fill colours (primary, primaryMid, primaryDark, amber, red,
//     blue) use the theme's light-mode value, because callers put light text
//     on them (e.g. the error screen's button) and the dark-mode brand is a
//     light colour.
// They are getters now, not constants: prefer `context.comfort` in new code.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' as ui show GTheme, GComfortColors;

import '../services/user_theme_service.dart';
import '../theme/app_theme.dart' show RoleThemeData;

class AppColors {
  /// The design-system colours of the user's theme, in dark or light mode.
  // One colour set per (theme, mode, accent), reused (speed, 2026-12-03).
  static final Map<String, ui.GComfortColors> _sets = {};

  static ui.GComfortColors _set({required bool dark}) {
    final brightness = dark ? Brightness.dark : Brightness.light;
    try {
      final family = UserThemeService.getThemeChoice().family;
      final accent = RoleThemeData.savedCustomAccent();
      return _sets['$family|$dark|${accent?.toARGB32()}'] ??=
          ui.GTheme.colors(brightness, family: family, brandOverride: accent);
    } catch (_) {
      return ui.GTheme.colors(brightness);
    }
  }

  static bool get _dark {
    try {
      return UserThemeService.isDarkMode();
    } catch (_) {
      return false;
    }
  }

  /// Colours for the current mode (surfaces, text, tints).
  static ui.GComfortColors get _now => _set(dark: _dark);

  /// Light-mode colours, for strong fills that carry light text.
  static ui.GComfortColors get _fill => _set(dark: false);

  static Color get primary       => _fill.brand;
  static Color get primaryLight  => _now.brandSoft;
  static Color get primaryMid    => _fill.brand;
  static Color get primaryDark   => _fill.brandStrong;
  static Color get navy          => _now.textPrimary;

  static Color get gray50        => _now.surface;
  static Color get gray100       => _now.background;
  static Color get gray200       => _now.surfaceSunken;
  static Color get gray300       => _now.border;
  static Color get gray400       => _now.borderStrong;
  static Color get gray500       => _now.textMuted;
  static Color get gray600       => _now.textSecondary;
  static Color get gray700       => _now.textSecondary;
  static Color get gray800       => _now.textPrimary;
  static Color get gray900       => _now.textPrimary;

  static Color get amber         => _fill.warning;
  static Color get amberLight    => _now.warningBg;
  static Color get red           => _fill.danger;
  static Color get redLight      => _now.dangerBg;
  static Color get blue          => _fill.info;
  static Color get blueLight     => _now.infoBg;
}
