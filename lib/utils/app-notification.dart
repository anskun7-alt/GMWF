import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/design/components/flushbar_compat.dart';

class AppNotification {
  static void show(
    BuildContext context,
    String message, {
    Color? color,
    IconData icon = Icons.check_circle_outline,
    int seconds = 3,
  }) {
    // Theme colours (GMWF / Nexus / Twilight); success green unless a colour is given.
    final c = context.comfort;
    final bg = color ?? c.success;
    Flushbar(
      messageText: Text(
        message,
        style: TextStyle(
          color: c.onBrand,
          fontSize: 16,
          fontWeight: FontWeight.w500,
        ),
      ),
      duration: Duration(seconds: seconds),
      flushbarPosition: FlushbarPosition.TOP,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      borderRadius: BorderRadius.circular(50),
      backgroundColor: bg.withValues(alpha: 0.85),
      icon: Icon(icon, color: c.onBrand, size: 26),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      boxShadows: [
        BoxShadow(
          color: Theme.of(context).colorScheme.shadow.withValues(alpha: 0.25),
          blurRadius: 8,
          offset: const Offset(0, 4),
        ),
      ],
    ).show(context);
  }

  // ✅ Quick access helpers for consistency
  static void success(BuildContext context, String msg) =>
      show(context, msg, color: context.comfort.success, icon: Icons.check_circle_outline);

  static void error(BuildContext context, String msg) =>
      show(context, msg, color: context.comfort.danger, icon: Icons.error_outline);

  static void warning(BuildContext context, String msg) => show(context, msg,
      color: context.comfort.warning, icon: Icons.warning_amber_rounded);

  static void info(BuildContext context, String msg) =>
      show(context, msg, color: context.comfort.info, icon: Icons.info_outline);
}
