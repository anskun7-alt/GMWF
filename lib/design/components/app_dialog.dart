// lib/design/components/app_dialog.dart
//
// ── AppConfirmDialog & showLogoutDialog — Unified Design System Dialogs ──────
// Standardized confirmation and destructive dialogs for the entire application.
// Follows the user's theme (GMWF / Nexus / Twilight, light or dark): the
// dialog surface, border and corners come from the theme's dialogTheme, and
// every colour comes from `context.comfort` tokens.
//   • Destructive actions (Log Out, Delete) use a FilledButton in `c.danger`.
//   • Cancel is a plain TextButton.
// ─────────────────────────────────────────────────────────────────────────────

import 'package:flutter/material.dart';
import '../tokens/comfort_colors.dart';

/// Shows a standardized confirmation dialog across the application.
Future<bool> showAppConfirmDialog({
  required BuildContext context,
  required String title,
  required String message,
  String confirmLabel = 'Confirm',
  String cancelLabel = 'Cancel',
  IconData? icon,
  bool isDanger = false,
  Widget? extraContent,
  String? warningNotice,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogCtx) {
      final c = dialogCtx.comfort;
      final accentColor = isDanger ? c.danger : c.brand;
      return AlertDialog(
        title: Row(
          children: [
            if (icon != null) ...[
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, color: accentColor, size: 18),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(child: Text(title)),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message,
                  style: TextStyle(fontSize: 13.5, height: 1.5, color: c.textSecondary),
                ),
                if (warningNotice != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: c.warning.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.warning.withValues(alpha: 0.35)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.warning_amber_rounded, color: c.warning, size: 18),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            warningNotice,
                            style: TextStyle(fontSize: 12.5, color: c.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (extraContent != null) ...[
                  const SizedBox(height: 14),
                  extraContent,
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(cancelLabel),
          ),
          FilledButton(
            style: isDanger
                ? FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand)
                : null,
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      );
    },
  );

  return result == true;
}

/// Standardized Log Out confirmation dialog for the entire application.
/// Used everywhere a user attempts to log out (danger-toned confirm button).
Future<bool> showLogoutDialog(
  BuildContext context, {
  String? subtitle,
  String? warningNotice,
}) {
  return showAppConfirmDialog(
    context: context,
    title: 'Log Out',
    message: subtitle ?? 'Are you sure you want to log out of GMWF?',
    confirmLabel: 'Log Out',
    cancelLabel: 'Cancel',
    icon: Icons.logout_rounded,
    isDanger: true,
    warningNotice: warningNotice,
  );
}
