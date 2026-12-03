// lib/theme/theme_cache.dart
//
// One ThemeData per theme combination (user, 2026-12-03: "the whole app feels like a
// snail"). The module theme wrappers (Home, School, Madrassa) built a NEW ThemeData on
// every rebuild, with new extension objects that never compare equal; Flutter then treated
// the theme as changed and rebuilt every widget below it — the whole screen — on each sync
// tick, status update or keystroke. gmwf_perf.log: 8 % of the time blocked the evening
// before, 26–35 % after; samples in ThemeData.raw and heap allocation.
//
// Same combination → the SAME ThemeData object, so nothing below rebuilds for nothing.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' as ui;

import '../design/tokens/comfort_colors.dart' as app show GComfortColors, GmwfThemeChoice;

class ThemeCache {
  ThemeCache._();

  static final Map<String, ThemeData> _themes = {};

  /// `GTheme.forChoice` plus the app's own colour layer (`context.comfort` from lib/design,
  /// `GmwfThemeChoice`), built once per (choice, dark mode, brand colour).
  static ThemeData forChoice(ui.GThemeChoice choice, {required bool dark, Color? brand}) {
    final key = '${choice.name}|$dark|${brand?.toARGB32()}';
    final hit = _themes[key];
    if (hit != null) return hit;
    if (_themes.length > 24) _themes.clear();
    final theme = ui.GTheme.forChoice(choice, darkModeOn: dark, brandOverride: brand);
    final ds = theme.extension<ui.GComfortColors>();
    final data = ds == null
        ? theme
        : theme.copyWith(extensions: [
            ...theme.extensions.values,
            app.GmwfThemeChoice(choice, ds),
            app.GComfortColors.fromDesignSystem(ds),
          ]);
    return _themes[key] = data;
  }

  /// Generic memo for other theme builders (e.g. the app root): [key] must describe every
  /// input that changes the result.
  static ThemeData memo(String key, ThemeData Function() build) {
    final hit = _themes['root|$key'];
    if (hit != null) return hit;
    if (_themes.length > 24) _themes.clear();
    return _themes['root|$key'] = build();
  }
}
