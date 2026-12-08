// lib/theme/role_theme_provider.dart

import 'package:gmwf/utils/quiet_log.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' as ui show GTheme;
import 'package:hive/hive.dart';
import 'app_theme.dart';
import '../design/tokens/comfort_colors.dart' show GComfortColors, GmwfThemeChoice;
import '../design/tokens/shadows.dart';
import '../design/tokens/typography.dart';
import '../services/user_theme_service.dart';


class RoleThemeScope extends InheritedNotifier<ValueNotifier<bool>> {
  final RoleTheme role;

  RoleThemeScope({
    super.key,
    required this.role,
    required Widget child,
  }) : super(notifier: UserThemeService.currentThemeNotifier, child: child);

  static RoleTheme of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<RoleThemeScope>();
    return scope?.role ?? RoleTheme.admin;
  }

  static RoleTheme roleOf(BuildContext context) => of(context);


  // Speed (user, 2026-12-03): dataOf is called in ~57 places, often once per list row, and
  // each call parsed the accent and built a whole colour set. Results are now reused per
  // (role, brightness, theme, accent).
  static final Map<String, RoleThemeData> _dataCache = {};
  static String? _accentRaw;
  static Color? _accentParsed;

  static Color? _savedAccent() {
    if (!Hive.isBoxOpen('app_settings')) return null;
    final raw = Hive.box('app_settings').get('custom_accent_color') as String?;
    if (raw == _accentRaw) return _accentParsed;
    _accentRaw = raw;
    _accentParsed = null;
    if (raw != null && raw.isNotEmpty) {
      try {
        _accentParsed = Color(int.parse('FF${raw.replaceAll('#', '')}', radix: 16));
      } catch (e, st) { logQuiet(e, st, 'role_theme_provider#1'); }
    }
    return _accentParsed;
  }

  static RoleThemeData dataOf(BuildContext context, [Color? customColor, String? explicitUserKey]) {
    final resolvedColor = customColor ?? _savedAccent();
    final role = of(context);
    if (explicitUserKey == null) {
      final theme = Theme.of(context);
      final active = theme.extension<GmwfThemeChoice>();
      if (active != null) {
        final key = '$role|${theme.brightness}|${active.choice.name}|${resolvedColor?.toARGB32()}';
        final hit = _dataCache[key];
        if (hit != null) return hit;
        if (_dataCache.length > 64) _dataCache.clear();
        final isDark = theme.brightness == Brightness.dark;
        final colors = ui.GTheme.colors(theme.brightness, family: active.choice.family, brandOverride: resolvedColor);
        return _dataCache[key] = RoleThemeData.of(role).withDesignSystem(
          colors,
          isDark: isDark,
          legacyPreset: UserThemeService.legacyPresetFor(active.choice, isDark),
        );
      }
    }
    return _dataOfUncached(context, resolvedColor, explicitUserKey);
  }

  /// No design-system theme above (e.g. the pre-start screen) or another user's settings
  /// asked for: read the saved settings.
  static RoleThemeData _dataOfUncached(BuildContext context, Color? resolvedColor, String? explicitUserKey) {
    final isDarkMode = UserThemeService.isDarkMode(explicitUserKey);
    final visualTheme = UserThemeService.getVisualTheme(explicitUserKey);
    return RoleThemeData.of(of(context)).withVisualTheme(
      visualTheme,
      customAccent: resolvedColor,
      isDark: isDarkMode,
    );
  }

  @override
  bool updateShouldNotify(RoleThemeScope oldWidget) => role != oldWidget.role || notifier != oldWidget.notifier;
}

// ─────────────────────────────────────────────────────────────────────────────
// Themed scaffold helper shared across all role-aware pages
// ─────────────────────────────────────────────────────────────────────────────

class RolePageScaffold extends StatelessWidget {
  final Widget child;
  final String? title;
  final List<Widget>? actions;
  final bool showBack;

  const RolePageScaffold({
    super.key,
    required this.child,
    this.title,
    this.actions,
    this.showBack = true,
  });

  @override
  Widget build(BuildContext context) {
    final t = RoleThemeScope.dataOf(context);

    return Scaffold(
      backgroundColor: t.bg,
      appBar: title != null
          ? AppBar(
              backgroundColor: t.bgCard,
              elevation: 0,
              surfaceTintColor: Colors.transparent,
              leading: showBack
                  ? IconButton(
                      icon: Icon(Icons.arrow_back_rounded, color: t.textSecondary, size: 22),
                      onPressed: () => Navigator.maybePop(context),
                    )
                  : null,
              title: Text(
                title!,
                style: GText.h3(t.textPrimary).copyWith(fontSize: 17),
              ),
              actions: actions,
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(1),
                child: Container(height: 1, color: t.bgRule),
              ),
            )
          : null,
      body: child,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Role card — flat surface, 1px hairline, soft shadow (Design System v2)
// ─────────────────────────────────────────────────────────────────────────────

class RoleCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double radius;
  final bool showGlow;
  final VoidCallback? onTap;
  final Gradient? gradient;

  const RoleCard({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.radius = 16,
    this.showGlow = false,
    this.onTap,
    this.gradient,
  });

  @override
  Widget build(BuildContext context) {
    final t = RoleThemeScope.dataOf(context);
    double resolvedRadius = radius;
    if (radius == 16 && Hive.isBoxOpen('app_settings')) {
      resolvedRadius = Hive.box('app_settings').get('card_radius', defaultValue: 16.0) as double;
    }

    final isDark = t.isDarkCanvas;

    // v2: flat surface on a 1px hairline; the shadow only hints at depth.
    final List<BoxShadow> neumorphicShadows = showGlow
        ? GShadow.s3(isDark, t.accent)
        : GShadow.s1(isDark);

    final cardContent = AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      margin: margin,
      padding: padding ?? const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: gradient == null ? t.bgCard : null,
        gradient: gradient,
        borderRadius: BorderRadius.circular(resolvedRadius),
        border: Border.all(
          color: t.bgRule,
          width: 1,
        ),
        boxShadow: neumorphicShadows,
      ),
      child: child,
    );

    if (onTap != null) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(resolvedRadius),
        child: cardContent,
      );
    }

    return cardContent;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Reusable Neumorphic 3D Container
// ─────────────────────────────────────────────────────────────────────────────

class NeumorphicContainer extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double radius;
  final bool showGlow;
  final VoidCallback? onTap;
  final Color? color;

  const NeumorphicContainer({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.radius = 16,
    this.showGlow = false,
    this.onTap,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final t = RoleThemeScope.dataOf(context);
    final isDark = t.isDarkCanvas;
    double resolvedRadius = radius;
    if (radius == 16 && Hive.isBoxOpen('app_settings')) {
      resolvedRadius = Hive.box('app_settings').get('card_radius', defaultValue: 16.0) as double;
    }

    final dec = Neumorphic3DStyle.raisedDecoration(
      isDark: isDark,
      backgroundColor: color ?? t.bgCard,
      borderRadius: resolvedRadius,
      borderColor: t.bgRule,
      accentColor: t.accent,
      showGlow: showGlow,
    );

    final content = AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      margin: margin,
      padding: padding ?? const EdgeInsets.all(16),
      decoration: dec,
      child: child,
    );

    if (onTap != null) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(resolvedRadius),
        child: content,
      );
    }
    return content;
  }
}


// ─────────────────────────────────────────────────────────────────────────────
// Themed text field decoration
// ─────────────────────────────────────────────────────────────────────────────

InputDecoration roleInputDecoration(
  BuildContext context, {
  required String label,
  required IconData icon,
  bool required = false,
}) {
  final t = RoleThemeScope.dataOf(context);
  final radius = Hive.isBoxOpen('app_settings')
      ? ((Hive.box('app_settings').get('card_radius', defaultValue: 16.0) as num) * 0.625).clamp(6.0, 14.0).toDouble()
      : 10.0;
  // v2: a visible-but-quiet resting border; the accent only on focus.
  final rest = t.isDarkCanvas ? t.bgRule : GComfortColors.of(context).borderStrong;

  return InputDecoration(
    labelText: required ? '$label *' : label,
    labelStyle: TextStyle(fontSize: 13.5, color: t.textSecondary),
    floatingLabelStyle: TextStyle(fontSize: 12, color: t.accent, fontWeight: FontWeight.w600),
    prefixIcon: Icon(icon, color: t.textTertiary, size: 20),
    filled: true,
    fillColor: t.bgCardAlt,
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(radius),
      borderSide: BorderSide(color: rest, width: 1),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(radius),
      borderSide: BorderSide(color: rest, width: 1),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(radius),
      borderSide: BorderSide(color: t.accent, width: 1.6),
    ),
    errorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(radius),
      borderSide: BorderSide(color: t.danger, width: 1.5),
    ),
    focusedErrorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(radius),
      borderSide: BorderSide(color: t.danger, width: 2),
    ),
    errorStyle: const TextStyle(fontSize: 11.5),
    counterText: '',
  );
}
