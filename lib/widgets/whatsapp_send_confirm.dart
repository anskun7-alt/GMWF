// lib/widgets/whatsapp_send_confirm.dart
//
// "Send on WhatsApp?" confirmation before the app sends a PDF by itself (user, 2026-12-03):
// the user checks the person and the number, then the app opens the chat, attaches the PDF
// and presses Send. Without a number the WhatsApp button is disabled (callers use
// [WhatsAppSendConfirm.hasPhone]).

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../design/tokens/comfort_colors.dart';
import '../services/whatsapp_desktop_sender.dart';

class WhatsAppSendConfirm {
  WhatsAppSendConfirm._();

  /// The WhatsApp mark used on every WhatsApp button (user, 2026-12-03).
  static Widget icon(BuildContext context, {double size = 18, Color? color}) =>
      FaIcon(FontAwesomeIcons.whatsapp, size: size, color: color ?? context.comfort.success);

  static bool hasPhone(String? phone) => WhatsAppDesktopSender.normalizePhone(phone) != null;

  /// "+92 300 1234567" for reading back to the user.
  static String readable(String phone) {
    final p = WhatsAppDesktopSender.normalizePhone(phone) ?? phone;
    if (p.length == 12 && p.startsWith('92')) return '+92 ${p.substring(2, 5)} ${p.substring(5)}';
    return '+$p';
  }

  /// Asks the user to confirm person + number; true = send.
  static Future<bool> confirm(
    BuildContext context, {
    required String recipientName,
    required String phone,
    required String document,
  }) async {
    final number = readable(phone);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        Widget row(String label, String value, {bool strong = false}) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 96, child: Text(label, style: TextStyle(fontSize: 12.5, color: c.textSecondary))),
                Expanded(
                  child: Text(value,
                      style: TextStyle(
                        fontSize: strong ? 16 : 13.5,
                        fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
                        color: c.textPrimary,
                        letterSpacing: strong ? 0.3 : null,
                        fontFamilyFallback: const ['Noori'],
                      )),
                ),
              ]),
            );
        return Dialog(
          backgroundColor: c.surfaceRaised,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: c.border)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(
                padding: const EdgeInsetsDirectional.fromSTEB(18, 14, 8, 12),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
                child: Row(children: [
                  Container(
                    width: 34,
                    height: 34,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: c.successBg, borderRadius: BorderRadius.circular(8)),
                    child: icon(ctx, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text('Send on WhatsApp?',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.textPrimary)),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(ctx, false),
                    icon: Icon(Icons.close_rounded, color: c.textSecondary, size: 20),
                  ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 6),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  row('To', recipientName),
                  row('Number', number, strong: true),
                  row('Document', document),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: c.warningBg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.warning.withValues(alpha: 0.35)),
                    ),
                    child: Text(
                      'Check that this number belongs to this person. The app will open the chat, '
                      'attach the PDF and press Send by itself. Keep your hands off the keyboard '
                      'for a few seconds.',
                      style: TextStyle(fontSize: 12, color: c.textPrimary, height: 1.35),
                    ),
                  ),
                ]),
              ),
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
                child: Row(children: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                  const Spacer(),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: c.success, foregroundColor: c.onBrand),
                    onPressed: () => Navigator.pop(ctx, true),
                    icon: FaIcon(FontAwesomeIcons.whatsapp, size: 16, color: c.onBrand),
                    label: Text('Send to $number'),
                  ),
                ]),
              ),
            ]),
          ),
        );
      },
    );
    return ok == true;
  }

  /// Confirm, then build the PDF and send it (Windows: the app presses Send; other
  /// platforms: the caller's [fallback], e.g. the system share sheet).
  static Future<void> confirmAndSend(
    BuildContext context, {
    required String recipientName,
    required String phone,
    required String document,
    required String fileName,
    required Future<Uint8List> Function() buildPdf,
    String text = '',
    Future<void> Function(Uint8List bytes)? fallback,
  }) async {
    if (!hasPhone(phone)) return;
    final ok = await confirm(context, recipientName: recipientName, phone: phone, document: document);
    if (!ok) return;
    final bytes = await buildPdf();
    final r = await WhatsAppDesktopSender.sendPdf(
      bytes: bytes,
      fileName: fileName,
      phone: phone,
      text: text,
      autoSend: true,
    );
    if (r == WhatsAppSendResult.notWindows && fallback != null) await fallback(bytes);
  }
}
