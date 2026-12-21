// lib/widgets/gmwf_dialog.dart
//
// One dialog shell for the whole app (user, 2026-12-05: "filters, drop downs,
// calendars, dialogs, pop-ups … shared across the whole app to maintain
// consistency"). Same look as the Office dialogs it replaces
// (employee_management_tab `_dialogShell`, offboard_dialog): icon tile + title
// (+ subtitle) in a header with a Close button, a scrollable body, and a footer
// with the actions. Solid surface from the theme (`context.comfort.surface`),
// follows light / dark and Urdu right-to-left. On phones (< 600 px) the dialog
// is full width with small insets.
//
//   GmwfDialog.show(context, icon: GIcons.edit, title: 'Edit note', body: ..., actions: [...]);
//   final ok = await confirmGmwf(context, title: 'Delete?', message: '...', confirmLabel: 'Delete', danger: true);
//   GmwfPrimaryButton(label: 'Save', busy: _saving, onPressed: _save)
//
// Never hand-build a one-off Dialog shell: use these.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind, GBreakpoint;
import '../design/tokens/breakpoints.dart';

class GmwfDialog extends StatelessWidget {
  const GmwfDialog({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    this.tone,
    this.subtitle,
    this.titleTrailing,
    this.headerActions = const [],
    this.belowHeader,
    this.actions = const [],
    this.footerLeading,
    this.maxWidth = 480,
    this.maxHeight = 720,
    this.scrollBody = true,
    this.fillHeight = false,
    this.bodyPadding = const EdgeInsets.all(20),
    this.bodyColor,
    this.showClose = true,
    this.onClose,
  });

  /// Icon in the header tile.
  final IconData icon;

  /// Colour of the icon tile; the brand colour when null (danger / warning for risky actions).
  final Color? tone;
  final String title;
  final String? subtitle;

  /// Optional widget after the title (e.g. a name field); it takes the free width.
  final Widget? titleTrailing;

  /// Small controls shown before the Close button.
  final List<Widget> headerActions;

  /// Optional strip under the header (tabs), full width, no padding.
  final Widget? belowHeader;
  final Widget body;

  /// Footer buttons, end-aligned (Cancel first, primary last).
  final List<Widget> actions;

  /// Optional status text at the start of the footer ("Saved", "Changes not saved yet").
  final Widget? footerLeading;
  final double maxWidth;
  final double maxHeight;

  /// Wrap [body] in a scroll view (default). Turn off when the body scrolls itself.
  final bool scrollBody;

  /// Always use the full [maxHeight] (tabbed editors), instead of shrinking to the content.
  final bool fillHeight;
  final EdgeInsetsGeometry bodyPadding;

  /// Background of the body area; the dialog surface when null.
  final Color? bodyColor;
  final bool showClose;

  /// Close button action; `Navigator.pop(context)` when null.
  final VoidCallback? onClose;

  /// Width below which the dialog is full width (phones).
  static const double phoneWidth = 600;

  /// Shows [GmwfDialog] (or any widget built with it) as a modal dialog.
  static Future<T?> show<T>(
    BuildContext context, {
    required IconData icon,
    required String title,
    required Widget body,
    Color? tone,
    String? subtitle,
    List<Widget> actions = const [],
    List<Widget> headerActions = const [],
    double maxWidth = 480,
    double maxHeight = 720,
    bool scrollBody = true,
    bool barrierDismissible = true,
  }) {
    return showDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      builder: (_) => GmwfDialog(
        icon: icon,
        title: title,
        body: body,
        tone: tone,
        subtitle: subtitle,
        actions: actions,
        headerActions: headerActions,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
        scrollBody: scrollBody,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final t = tone ?? c.brand;
    final size = MediaQuery.sizeOf(context);
    final phone = size.width < phoneWidth;
    final width = phone
        ? (size.width - 24).clamp(0.0, double.infinity)
        : GBreakpoint.dialogMaxWidth(context, base: maxWidth);

    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: GText.body1Bold(c.textPrimary), maxLines: 2, overflow: TextOverflow.ellipsis),
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(subtitle!, style: GText.caption(c.textSecondary), maxLines: 3, overflow: TextOverflow.ellipsis),
        ],
      ],
    );

    final header = Container(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 14, 12, 12),
      decoration: BoxDecoration(border: belowHeader == null ? Border(bottom: BorderSide(color: c.border)) : null),
      child: Row(
        children: [
          GmwfIconTile(icon: icon, tone: t),
          const SizedBox(width: 12),
          Expanded(
            child: titleTrailing == null
                ? titleBlock
                : Row(children: [
                    Flexible(child: titleBlock),
                    const SizedBox(width: 12),
                    Expanded(child: titleTrailing!),
                  ]),
          ),
          ...headerActions,
          if (showClose)
            IconButton(
              tooltip: 'Close',
              onPressed: onClose ?? () => Navigator.pop(context),
              icon: Icon(GIcons.close, color: c.textSecondary),
            ),
        ],
      ),
    );

    Widget content = scrollBody
        ? SingleChildScrollView(padding: bodyPadding, child: body)
        : Padding(padding: bodyPadding, child: body);
    if (bodyColor != null) content = ColoredBox(color: bodyColor!, child: content);

    final footer = actions.isEmpty && footerLeading == null
        ? null
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
            child: footerLeading == null
                ? Wrap(alignment: WrapAlignment.end, spacing: 12, runSpacing: 8, children: actions)
                : Row(children: [
                    Expanded(child: footerLeading!),
                    for (final (i, a) in actions.indexed) ...[
                      if (i > 0) const SizedBox(width: 8),
                      a,
                    ],
                  ]),
          );

    return Dialog(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      insetPadding: phone
          ? const EdgeInsets.symmetric(horizontal: 12, vertical: 16)
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: phone ? width : 0,
          maxWidth: width,
          maxHeight: maxHeight,
        ),
        child: Column(
          mainAxisSize: fillHeight ? MainAxisSize.max : MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            if (belowHeader != null)
              DecoratedBox(
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
                child: belowHeader!,
              ),
            if (fillHeight) Expanded(child: content) else Flexible(child: content),
            ?footer,
          ],
        ),
      ),
    );
  }
}

/// Rounded tinted square with an icon: dialog headers and section headers.
class GmwfIconTile extends StatelessWidget {
  const GmwfIconTile({super.key, required this.icon, this.tone, this.size = 32});
  final IconData icon;
  final Color? tone;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = tone ?? context.comfort.brand;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: t.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(size / 4)),
      child: Icon(icon, color: t, size: size * 0.56),
    );
  }
}

/// The main footer button: filled, optional icon, and a spinner + [busyLabel]
/// while [busy] (the button is disabled then, so a save never runs twice).
class GmwfPrimaryButton extends StatelessWidget {
  const GmwfPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.busy = false,
    this.busyLabel,
    this.danger = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool busy;
  final String? busyLabel;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final bg = danger ? c.danger : c.brand;
    final style = FilledButton.styleFrom(backgroundColor: bg, foregroundColor: c.onBrand);
    final text = Text(busy ? (busyLabel ?? label) : label);
    if (busy) {
      return FilledButton.icon(
        onPressed: null,
        style: style,
        icon: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.textMuted)),
        label: text,
      );
    }
    if (icon == null) return FilledButton(onPressed: onPressed, style: style, child: text);
    return FilledButton.icon(onPressed: onPressed, style: style, icon: Icon(icon, size: 18), label: text);
  }
}

/// Yes / no question in the shared shell. Returns true only when the user
/// presses [confirmLabel]; Cancel, Close and tapping outside return false.
Future<bool> confirmGmwf(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Confirm',
  String cancelLabel = 'Cancel',
  bool danger = false,
  IconData? icon,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final c = ctx.comfort;
      return GmwfDialog(
        icon: icon ?? (danger ? GIcons.warning : GIcons.info),
        tone: danger ? c.danger : c.brand,
        title: title,
        onClose: () => Navigator.pop(ctx, false),
        body: Text(message, style: GText.body2(c.textSecondary).copyWith(height: 1.4)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(cancelLabel)),
          GmwfPrimaryButton(label: confirmLabel, danger: danger, onPressed: () => Navigator.pop(ctx, true)),
        ],
      );
    },
  );
  return result == true;
}
