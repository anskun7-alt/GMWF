// lib/pages/madrassa/theme/madrassa_theme_scope.dart
//
// Applies the user's chosen gmwf_ui theme (GMWF / Nexus / Twilight, light or
// dark) around the Madrassa hub and its screens (2026-11-21). Adapted from the
// School theme scope (copied, not imported: madrassa never imports school code).
//
// Madrassa roles get the GMWF theme until the user picks another one in
// Settings; changing theme or dark mode there updates the screens at once.

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../../services/user_theme_service.dart';
import '../../../theme/theme_cache.dart';

class MadrassaThemeScope extends StatelessWidget {
  const MadrassaThemeScope({super.key, this.userKey, this.role, required this.child});

  /// The signed-in user whose theme settings apply (null = the active user).
  final String? userKey;
  final String? role;
  final Widget child;

  Widget _themed() {
    // The same theme as before (gmwf_ui theme + the app's own colour tokens), but built once
    // per (theme, dark mode) and reused (user 2026-12-03: app slow). A new ThemeData per
    // rebuild made every madrassa widget rebuild on each small update.
    final data = ThemeCache.forChoice(
      UserThemeService.getThemeChoice(userKey, role),
      dark: UserThemeService.isDarkMode(userKey),
    );
    return Theme(data: data, child: child);
  }

  @override
  Widget build(BuildContext context) {
    if (!Hive.isBoxOpen('app_settings')) return _themed();
    return ValueListenableBuilder<bool>(
      valueListenable: UserThemeService.currentThemeNotifier,
      builder: (context, _, _) => ValueListenableBuilder<Box>(
        valueListenable: UserThemeService.listenable(userKey),
        builder: (context, _, _) => _themed(),
      ),
    );
  }
}
