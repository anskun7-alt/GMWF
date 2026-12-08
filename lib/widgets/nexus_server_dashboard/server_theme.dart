import 'package:gmwf/utils/quiet_log.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GComfortColors, GTheme, GThemeChoice, GThemeFamily;
import 'package:hive_flutter/hive_flutter.dart';

import '../../services/user_theme_service.dart';

/// Available themes for the Server Management Dashboard
enum ServerDashboardTheme {
  midnightPlumHybrid,
  midnightPlumDark,
  nexusCoreHybrid,
  nexusCoreDark,
}

/// Token collection defining every color used across the Server Control Center.
///
/// Since 2026-12-03 no colour here is fixed: every token is read from the app's
/// own theme (gmwf_ui `GComfortColors`: GMWF / Nexus / Twilight, light or dark).
/// By default the dashboard follows the user's app theme and dark-mode setting;
/// the server theme picker still works as a per-PC choice, where "Midnight
/// Plum" is the Twilight theme and "Nexus Core" the Nexus theme
/// ("Hybrid" = light, "Dark" = dark).
class ServerThemeTokens {
  final String name;
  final String description;
  final bool isDark;

  // Sidebar
  final Color sidebarBg;
  final Color sidebarSecondary;
  final Color sidebarBorder;
  final Color sidebarText;
  final Color sidebarTextActive;
  final Color sidebarActiveLine;
  final Color sidebarActiveBg;

  // Main Canvas & Cards
  final Color mainBg;
  final Color cardBg;
  final Color cardBorder;
  final Color mutedBg;

  // Accents
  final Color primary;
  final Color primaryHover;
  final Color primaryMuted;
  final Color secondaryAccent;

  // Typography
  final Color textMain;
  final Color textSecondary;
  final Color textMuted;
  /// Text / icons drawn ON a primary-filled surface (button, selected chip).
  final Color onPrimary;
  /// Text / icons drawn ON a warning-filled surface.
  final Color onWarning;

  // Semantic
  final Color success;
  final Color successMuted;
  final Color successBorder;

  final Color warning;
  final Color warningMuted;
  final Color warningBorder;

  final Color error;
  final Color errorMuted;
  final Color errorBorder;

  // Dedicated Resource Accents
  final Color cpuAccent;
  final Color ramAccent;
  final Color diskAccent;
  final Color networkAccent;

  const ServerThemeTokens({
    required this.name,
    required this.description,
    required this.isDark,
    required this.sidebarBg,
    required this.sidebarSecondary,
    required this.sidebarBorder,
    required this.sidebarText,
    required this.sidebarTextActive,
    required this.sidebarActiveLine,
    required this.sidebarActiveBg,
    required this.mainBg,
    required this.cardBg,
    required this.cardBorder,
    required this.mutedBg,
    required this.primary,
    required this.primaryHover,
    required this.primaryMuted,
    required this.secondaryAccent,
    required this.textMain,
    required this.textSecondary,
    required this.textMuted,
    required this.onPrimary,
    required this.onWarning,
    required this.success,
    required this.successMuted,
    required this.successBorder,
    required this.warning,
    required this.warningMuted,
    required this.warningBorder,
    required this.error,
    required this.errorMuted,
    required this.errorBorder,
    required this.cpuAccent,
    required this.ramAccent,
    required this.diskAccent,
    required this.networkAccent,
  });

  /// Maps the app theme's semantic colours onto the dashboard's token names.
  factory ServerThemeTokens.fromComfort(
    GComfortColors c, {
    required String name,
    required String description,
    required bool isDark,
  }) {
    Color edge(Color soft, Color strong) => Color.lerp(soft, strong, 0.35) ?? strong;
    return ServerThemeTokens(
      name: name,
      description: description,
      isDark: isDark,
      sidebarBg: c.sidebarBg,
      sidebarSecondary: c.sidebarBgAlt,
      sidebarBorder: c.sidebarBorder,
      sidebarText: c.sidebarText,
      sidebarTextActive: c.sidebarTextActive,
      sidebarActiveLine: c.sidebarActiveLine,
      sidebarActiveBg: c.sidebarActiveBg,
      mainBg: c.background,
      cardBg: c.surface,
      cardBorder: c.border,
      mutedBg: c.surfaceSunken,
      primary: c.brand,
      primaryHover: c.brandStrong,
      primaryMuted: c.brandSoft,
      secondaryAccent: c.accentSoft,
      textMain: c.textPrimary,
      textSecondary: c.textSecondary,
      textMuted: c.textMuted,
      onPrimary: c.onBrand,
      onWarning: c.surface,
      success: c.success,
      successMuted: c.successBg,
      successBorder: edge(c.successBg, c.success),
      warning: c.warning,
      warningMuted: c.warningBg,
      warningBorder: edge(c.warningBg, c.warning),
      error: c.danger,
      errorMuted: c.dangerBg,
      errorBorder: edge(c.dangerBg, c.danger),
      cpuAccent: c.chart1,
      ramAccent: c.chart2,
      diskAccent: c.chart3,
      networkAccent: c.chart4,
    );
  }

  /// Tokens of a gmwf_ui theme family at a brightness (built once, then reused:
  /// the dashboard reads these on every rebuild).
  static ServerThemeTokens forFamily(
    GThemeFamily family,
    bool isDark, {
    required String name,
    required String description,
  }) {
    final key = '${family.name}|$isDark|$name';
    return _familyCache[key] ??= ServerThemeTokens.fromComfort(
      GTheme.colors(isDark ? Brightness.dark : Brightness.light, family: family),
      name: name,
      description: description,
      isDark: isDark,
    );
  }

  static final Map<String, ServerThemeTokens> _familyCache = {};

  // ── 1. Midnight Plum — Hybrid = Twilight theme, light ─────────────────────
  static ServerThemeTokens get midnightPlumHybrid => forFamily(
        GThemeFamily.twilight,
        false,
        name: 'Midnight Plum (Hybrid)',
        description: 'Dark plum sidebar, cloud lilac workspace, pure white cards, soft lavender accents',
      );

  // ── 2. Midnight Plum — Dark = Twilight theme, dark ────────────────────────
  static ServerThemeTokens get midnightPlumDark => forFamily(
        GThemeFamily.twilight,
        true,
        name: 'Midnight Plum (Dark)',
        description: 'Deep aubergine night surfaces with luminous lavender and violet highlights',
      );

  // ── 3. Nexus Core — Hybrid = Nexus theme, light ───────────────────────────
  static ServerThemeTokens get nexusCoreHybrid => forFamily(
        GThemeFamily.nexus,
        false,
        name: 'Nexus Core (Hybrid)',
        description: 'Dark graphite sidebar, light grey workspace, white cards, electric-blue accents',
      );

  // ── 4. Nexus Core — Dark = Nexus theme, dark ──────────────────────────────
  static ServerThemeTokens get nexusCoreDark => forFamily(
        GThemeFamily.nexus,
        true,
        name: 'Nexus Core (Dark)',
        description: 'Deep obsidian and graphite surfaces with vivid indigo and cyan highlights',
      );

  /// The user's app theme (GMWF / Nexus / Twilight + dark mode).
  static ServerThemeTokens appTheme(GThemeChoice choice, bool isDark) => forFamily(
        choice.family,
        isDark,
        name: '${choice.label} (${isDark ? 'Dark' : 'Light'})',
        description: 'Follows the app theme chosen in Settings',
      );
}

/// Central controller managing the current Server Management Dashboard theme.
///
/// With no theme picked on this PC (`server_dashboard_theme` not saved) the
/// dashboard follows the user's app theme and dark mode, and changes with them.
/// A theme picked with the dashboard's own picker is kept per PC, as before.
class ServerThemeController extends ChangeNotifier {
  static final ServerThemeController instance = ServerThemeController._();

  ServerDashboardTheme _currentTheme = ServerDashboardTheme.midnightPlumHybrid;
  bool _followApp = true;
  ServerThemeTokens? _appTokens;
  GThemeChoice? _appChoice;
  DateTime _appReadAt = DateTime.fromMillisecondsSinceEpoch(0);

  ServerThemeController._() {
    _loadFromStorage();
    UserThemeService.currentThemeNotifier.addListener(_onAppThemeChanged);
  }

  /// True while the dashboard follows the app theme (nothing picked on this PC).
  bool get followsAppTheme => _followApp;

  ServerDashboardTheme get currentTheme {
    if (!_followApp) return _currentTheme;
    final t = _resolveAppTokens();
    if (_appChoice == GThemeChoice.nexus) return t.isDark ? ServerDashboardTheme.nexusCoreDark : ServerDashboardTheme.nexusCoreHybrid;
    return t.isDark ? ServerDashboardTheme.midnightPlumDark : ServerDashboardTheme.midnightPlumHybrid;
  }

  ServerThemeTokens get currentTokens {
    if (_followApp) return _resolveAppTokens();
    switch (_currentTheme) {
      case ServerDashboardTheme.midnightPlumHybrid:
        return ServerThemeTokens.midnightPlumHybrid;
      case ServerDashboardTheme.midnightPlumDark:
        return ServerThemeTokens.midnightPlumDark;
      case ServerDashboardTheme.nexusCoreHybrid:
        return ServerThemeTokens.nexusCoreHybrid;
      case ServerDashboardTheme.nexusCoreDark:
        return ServerThemeTokens.nexusCoreDark;
    }
  }

  void setTheme(ServerDashboardTheme theme) {
    if (!_followApp && _currentTheme == theme) return;
    _currentTheme = theme;
    _followApp = false;
    _saveToStorage();
    notifyListeners();
  }

  /// Read once and kept until the app theme changes (the getters above run on
  /// every rebuild, so they must not read Hive each time).
  /// Re-read at most every few seconds as well, for changes that do not fire
  /// [UserThemeService.currentThemeNotifier] (e.g. another user signing in).
  ServerThemeTokens _resolveAppTokens() {
    final cached = _appTokens;
    final now = DateTime.now();
    if (cached != null && now.difference(_appReadAt) < const Duration(seconds: 3)) return cached;
    final choice = UserThemeService.getThemeChoice();
    _appChoice = choice;
    _appReadAt = now;
    return _appTokens = ServerThemeTokens.appTheme(choice, UserThemeService.isDarkMode());
  }

  void _onAppThemeChanged() {
    _appTokens = null;
    _appChoice = null;
    if (_followApp) notifyListeners();
  }

  void _loadFromStorage() {
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final raw = box.get('server_dashboard_theme')?.toString();
        if (raw != null) {
          _followApp = false;
          switch (raw) {
            case 'midnight_plum_dark':
              _currentTheme = ServerDashboardTheme.midnightPlumDark;
              break;
            case 'nexus_core_hybrid':
              _currentTheme = ServerDashboardTheme.nexusCoreHybrid;
              break;
            case 'nexus_core_dark':
              _currentTheme = ServerDashboardTheme.nexusCoreDark;
              break;
            case 'midnight_plum_hybrid':
            default:
              _currentTheme = ServerDashboardTheme.midnightPlumHybrid;
              break;
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'server_theme#1'); }
  }

  void _saveToStorage() {
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final String key;
        switch (_currentTheme) {
          case ServerDashboardTheme.midnightPlumDark:
            key = 'midnight_plum_dark';
            break;
          case ServerDashboardTheme.nexusCoreHybrid:
            key = 'nexus_core_hybrid';
            break;
          case ServerDashboardTheme.nexusCoreDark:
            key = 'nexus_core_dark';
            break;
          case ServerDashboardTheme.midnightPlumHybrid:
            key = 'midnight_plum_hybrid';
            break;
        }
        box.put('server_dashboard_theme', key);
      }
    } catch (e, st) { logQuiet(e, st, 'server_theme#2'); }
  }
}
