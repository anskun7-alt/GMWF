// lib/widgets/modern_dialog.dart
import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';

/// A themed dialog template: optional tinted icon badge, title + subtitle,
/// content and right-aligned actions. Surface, border and corners come from
/// the app theme's dialogTheme (GMWF / Nexus / Twilight, light or dark).
class AppModernDialog extends StatelessWidget {
  final Widget? icon;
  final Color? iconColor;
  final Color? iconBackgroundColor;
  final String title;
  final String? subtitle;
  final Widget? content;
  final List<Widget>? actions;
  final double maxWidth;
  final bool showCloseButton;
  final VoidCallback? onClose;

  const AppModernDialog({
    super.key,
    this.icon,
    this.iconColor,
    this.iconBackgroundColor,
    required this.title,
    this.subtitle,
    this.content,
    this.actions,
    this.maxWidth = 460,
    this.showCloseButton = true,
    this.onClose,
  });

  /// Quick helper to show this dialog.
  static Future<T?> show<T>({
    required BuildContext context,
    Widget? icon,
    Color? iconColor,
    Color? iconBackgroundColor,
    required String title,
    String? subtitle,
    Widget? content,
    List<Widget>? actions,
    double maxWidth = 460,
    bool barrierDismissible = true,
  }) {
    return showDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      builder: (ctx) => AppModernDialog(
        icon: icon,
        iconColor: iconColor,
        iconBackgroundColor: iconBackgroundColor,
        title: title,
        subtitle: subtitle,
        content: content,
        actions: actions,
        maxWidth: maxWidth,
        onClose: () => Navigator.of(ctx).pop(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final accent = iconColor ?? c.brand;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 12, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (icon != null) ...[
                    Container(
                      width: 32,
                      height: 32,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: iconBackgroundColor ?? accent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: IconTheme(
                        data: IconThemeData(color: accent, size: 18),
                        child: icon!,
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: c.textPrimary,
                          ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            subtitle!,
                            style: TextStyle(fontSize: 13, color: c.textSecondary, height: 1.35),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (showCloseButton)
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20),
                      color: c.textMuted,
                      visualDensity: VisualDensity.compact,
                      tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                      onPressed: onClose ?? () => Navigator.of(context).maybePop(),
                    ),
                ],
              ),
            ),

            // Content
            if (content != null)
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: content!,
                ),
              ),

            // Actions
            if (actions != null && actions!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: actions!,
                ),
              )
            else
              const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }
}
