// lib/widgets/gmwf_logout.dart
//
// One "Log out" for the whole app (user, 2026-12-07: "why do we have different
// log out button in different places? with different styles and names").
//
//   GmwfLogoutButton(onPressed: _logout)            // the one button shape
//   if (!await confirmLogout(context)) return;      // the one question
//   GmwfLogoutMenuRow()                             // the one row inside a menu
//
// The name is always "Log out" («لاگ آؤٹ» in Urdu). The button is a filled brand-colour
// button with the icon and the word, never an icon alone. Each screen keeps its
// own sign-out steps; only the look and the question are shared.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;

import 'gmwf_dialog.dart';

class GmwfLogout {
  GmwfLogout._();

  static const String label = 'Log out';
  static const String labelUrdu = 'لاگ آؤٹ';
  static const String question = 'Are you sure you want to log out of GMWF?';
  static const String questionUrdu = 'کیا آپ واقعی لاگ آؤٹ کرنا چاہتے ہیں؟';
  static const String cancelUrdu = 'منسوخ';
  static const String urduFont = 'Noori';

  static String labelFor(bool urdu) => urdu ? labelUrdu : label;
}

/// Asks "Log out?" in the shared dialog. True only when the user confirmed.
///
/// [warning] is an extra amber note (the server PC: logging out stops the server).
Future<bool> confirmLogout(
  BuildContext context, {
  String? message,
  String? warning,
  bool urdu = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final c = ctx.comfort;
      final font = urdu ? GmwfLogout.urduFont : null;
      final dialog = GmwfDialog(
        icon: GIcons.logout,
        tone: c.danger,
        title: GmwfLogout.labelFor(urdu),
        maxWidth: 420,
        onClose: () => Navigator.pop(ctx, false),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message ?? (urdu ? GmwfLogout.questionUrdu : GmwfLogout.question),
              style: GText.body2(c.textSecondary).copyWith(height: urdu ? 1.9 : 1.4, fontFamily: font),
            ),
            if (warning != null && warning.trim().isNotEmpty) ...[
              const SizedBox(height: Gsp.sp3),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(Gsp.sp3),
                decoration: BoxDecoration(
                  color: c.warning.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(Gr.r2),
                  border: Border.all(color: c.warning.withValues(alpha: 0.35)),
                ),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(GIcons.warning, size: 18, color: c.warning),
                  const SizedBox(width: Gsp.sp2),
                  Expanded(child: Text(warning, style: GText.body2(c.textPrimary).copyWith(height: 1.35))),
                ]),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(urdu ? GmwfLogout.cancelUrdu : 'Cancel', style: TextStyle(fontFamily: font)),
          ),
          GmwfPrimaryButton(
            label: GmwfLogout.labelFor(urdu),
            icon: GIcons.logout,
            danger: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      );
      return urdu ? Directionality(textDirection: TextDirection.rtl, child: dialog) : dialog;
    },
  );
  return result == true;
}

/// The one log-out button: filled RED (user, 2026-12-08), icon and the word "Log out".
class GmwfLogoutButton extends StatelessWidget {
  const GmwfLogoutButton({
    super.key,
    required this.onPressed,
    this.urdu = false,
    this.compact = false,
    this.expand = false,
    this.busy = false,
  });

  final VoidCallback? onPressed;

  /// Show «لاگ آؤٹ» in Nastaliq.
  final bool urdu;

  /// Short height for title bars and toolbars.
  final bool compact;

  /// Take the full width (bottom of a phone page or a card).
  final bool expand;

  /// Show a small spinner while the screen is signing out.
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    // Filled, in the danger colour (user, 2026-12-08: the log out button is red;
    // filled since 2026-12-07: the filled one shows the
    // prominence, and the app's main buttons are filled).
    final button = FilledButton.icon(
      onPressed: busy ? null : onPressed,
      icon: busy
          ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
          : Icon(GIcons.logout, size: compact ? 16 : 18, color: c.onBrand),
      label: Text(
        GmwfLogout.labelFor(urdu),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: GText.label(c.onBrand).copyWith(fontFamily: urdu ? GmwfLogout.urduFont : null),
      ),
      style: FilledButton.styleFrom(
        backgroundColor: c.danger,
        foregroundColor: c.onBrand,
        disabledBackgroundColor: c.danger.withValues(alpha: 0.7),
        disabledForegroundColor: c.onBrand,
        visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
        minimumSize: Size(0, compact ? 34 : 44),
        padding: EdgeInsets.symmetric(horizontal: compact ? Gsp.sp3 : Gsp.sp4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Gr.r2)),
      ),
    );
    return expand ? SizedBox(width: double.infinity, child: button) : button;
  }
}

/// The one "Log out" row for pop-up menus and sheets (icon + word, red).
class GmwfLogoutMenuRow extends StatelessWidget {
  const GmwfLogoutMenuRow({super.key, this.urdu = false});

  final bool urdu;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(GIcons.logout, size: 18, color: c.danger),
      const SizedBox(width: Gsp.sp3),
      Flexible(
        child: Text(
          GmwfLogout.labelFor(urdu),
          style: GText.body2(c.danger).copyWith(fontWeight: FontWeight.w600, fontFamily: urdu ? GmwfLogout.urduFont : null),
        ),
      ),
    ]);
  }
}
