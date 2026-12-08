// lib/widgets/file_action_helper.dart

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:open_filex/open_filex.dart';
import 'package:share_plus/share_plus.dart';
import 'package:printing/printing.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/services.dart';
import 'package:gmwf/services/whatsapp_desktop_sender.dart';
import 'package:gmwf/widgets/whatsapp_send_confirm.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_option_card.dart';

class FileActionHelper {
  static const MethodChannel _whatsappChannel = MethodChannel('com.gmwf.app/whatsapp_share');

  /// Resolves a usable local file path for bytes if direct save path is null or unsupported.
  static Future<String> getTempFilePath(String fileName, Uint8List bytes) async {
    Directory targetDir;
    try {
      if (Platform.isWindows) {
        targetDir = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
        final outDir = Directory('${targetDir.path}/GMWF_Prescriptions');
        if (!outDir.existsSync()) {
          await outDir.create(recursive: true);
        }
        final file = File('${outDir.path}/$fileName');
        await file.writeAsBytes(bytes, flush: true);
        return file.path;
      }
    } catch (e, st) { logQuiet(e, st, 'file_action_helper#1'); }

    final tempDir = await getTemporaryDirectory();
    final file = File('${tempDir.path}/$fileName');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  /// Displays an interactive modal sheet providing instant Open, WhatsApp Share, Folder, and Print options.
  static Future<void> showFileOptions(
    BuildContext context, {
    required String? filePath,
    required Uint8List? bytes,
    required String fileName,
    String title = 'Document Ready',
    String? phoneNumber,
    String? shareText,

    /// Patient / donor documents (user, 2026-12-03): WhatsApp is disabled without a phone
    /// number, and with one the user confirms person + number, then the app sends it.
    String? recipientName,
    bool personalDocument = false,
  }) async {
    String? resolvedPath = filePath;
    if (bytes != null && bytes.isNotEmpty && !kIsWeb) {
      try {
        if (resolvedPath != null && resolvedPath.isNotEmpty) {
          final file = File(resolvedPath);
          await file.writeAsBytes(bytes, flush: true);
        } else {
          resolvedPath = await getTempFilePath(fileName, bytes);
        }
      } catch (e) {
        debugPrint('[FileActionHelper] Save to $resolvedPath failed: $e, using temp file path');
        try {
          resolvedPath = await getTempFilePath(fileName, bytes);
        } catch (e, st) { logQuiet(e, st, 'file_action_helper#2'); }
      }
    }

    final bool isPdf = fileName.toLowerCase().endsWith('.pdf') || (resolvedPath?.toLowerCase().endsWith('.pdf') ?? false);
    if (!context.mounted) return;

    // Shared dialog look (user, 2026-12-07: "the new shared design for the whole app"):
    // GmwfDialog header (icon tile + title + file name), one card per choice, Close below.
    final comfort = context.comfort;
    final canWhatsApp = !personalDocument || WhatsAppSendConfirm.hasPhone(phoneNumber);
    final hasFile = resolvedPath != null && resolvedPath.isNotEmpty && !kIsWeb;

    Future<void> sendWhatsApp() async {
      Uint8List? rawBytes = bytes;
      if (rawBytes == null && resolvedPath != null && File(resolvedPath).existsSync()) {
        rawBytes = await File(resolvedPath).readAsBytes();
      }
      final readyBytes = rawBytes;
      if (personalDocument && readyBytes != null && context.mounted) {
        // Confirm person + number, then the app sends it.
        await WhatsAppSendConfirm.confirmAndSend(
          context,
          recipientName: recipientName ?? 'Patient',
          phone: phoneNumber!,
          document: title,
          fileName: fileName,
          text: shareText ?? 'Assalam-o-Alaikum, here is your medical prescription document from Gulzar Madina Free Dispensary.',
          buildPdf: () async => readyBytes,
          fallback: (b) => sharePdfToWhatsApp(bytes: b, fileName: fileName, phoneNumber: phoneNumber, text: shareText ?? ''),
        );
        return;
      }
      if (rawBytes != null) {
        await sharePdfToWhatsApp(
          bytes: rawBytes,
          fileName: fileName,
          phoneNumber: phoneNumber,
          text: shareText ?? 'Assalam-o-Alaikum, here is your medical prescription document from Gulzar Madina Free Dispensary.',
        );
      }
    }

    Future<void> openFile() async {
      final res = await OpenFilex.open(resolvedPath!);
      if (res.type != ResultType.done && context.mounted) {
        AppToast.show(message: 'Could not open the file: ${res.message}', kind: GToastKind.error);
      }
    }

    Future<void> showInFolder() async {
      try {
        await Process.run('explorer.exe', ['/select,', resolvedPath!]);
      } catch (_) {
        try {
          await OpenFilex.open(File(resolvedPath!).parent.path);
        } catch (e, st) { logQuiet(e, st, 'file_action_helper#3'); }
      }
    }

    Future<void> printFile() async {
      try {
        if (bytes != null) {
          await Printing.layoutPdf(onLayout: (_) async => bytes);
        } else if (resolvedPath != null && File(resolvedPath).existsSync()) {
          final fBytes = await File(resolvedPath).readAsBytes();
          await Printing.layoutPdf(onLayout: (_) async => fBytes);
        }
      } catch (e) {
        AppToast.show(message: 'Printing failed: $e', kind: GToastKind.error);
      }
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        // Closes this dialog first, then runs the choice.
        VoidCallback run(Future<void> Function() action) => () {
              Navigator.of(ctx).pop();
              action();
            };
        return GmwfDialog(
          icon: isPdf ? Icons.picture_as_pdf_rounded : Icons.insert_drive_file_rounded,
          title: title,
          subtitle: fileName,
          maxWidth: 460,
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Close')),
          ],
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              GmwfOptionCard(
                leading: WhatsAppSendConfirm.icon(ctx, size: 20, color: canWhatsApp ? comfort.success : comfort.textMuted),
                tone: comfort.success,
                title: 'Send on WhatsApp',
                subtitle: !canWhatsApp
                    ? 'No phone number on record'
                    : (phoneNumber != null && phoneNumber.isNotEmpty
                        ? 'To ${WhatsAppSendConfirm.readable(phoneNumber)}'
                        : 'Opens the chat with the PDF attached'),
                primary: canWhatsApp,
                onTap: canWhatsApp ? run(sendWhatsApp) : null,
              ),
              if (isPdf)
                GmwfOptionCard(
                  leading: Icon(Icons.print_rounded, size: 20, color: comfort.info),
                  tone: comfort.info,
                  title: 'Print',
                  subtitle: 'Choose a printer',
                  onTap: run(printFile),
                ),
              if (hasFile)
                GmwfOptionCard(
                  leading: Icon(Icons.open_in_new_rounded, size: 20, color: comfort.brand),
                  tone: comfort.brand,
                  title: 'Open',
                  subtitle: 'In the PDF reader on this PC',
                  onTap: run(openFile),
                ),
              if (hasFile && Platform.isWindows)
                GmwfOptionCard(
                  leading: Icon(Icons.folder_open_rounded, size: 20, color: comfort.warning),
                  tone: comfort.warning,
                  title: 'Show in folder',
                  subtitle: 'Find the file in Windows Explorer',
                  onTap: run(showInFolder),
                ),
            ],
          ),
        );
      },
    );
  }

  /// Generates, saves, and attaches the PDF to share via WhatsApp directly to the patient's phone number.
  static Future<void> sharePdfToWhatsApp({
    required Uint8List bytes,
    required String fileName,
    String? phoneNumber,
    String text = '',

    /// Branch whose "WhatsApp number for reports" is used when [phoneNumber] is empty.
    String? branchId,
  }) async {
    final cleanName = fileName.toLowerCase().endsWith('.pdf') ? fileName : '$fileName.pdf';

    if (kIsWeb) {
      await Printing.sharePdf(bytes: bytes, filename: cleanName);
      return;
    }

    // Windows desks (user, 2026-12-03): open the chat with the PDF already pasted — the
    // user only presses Send. No Explorer window stealing focus from WhatsApp.
    if (Platform.isWindows) {
      final r = await WhatsAppDesktopSender.sendPdf(
        bytes: bytes,
        fileName: cleanName,
        phone: phoneNumber,
        branchId: branchId,
        text: text,
      );
      if (r != WhatsAppSendResult.notWindows) return;
    }

    String? cleanPhone;
    if (phoneNumber != null && phoneNumber.trim().isNotEmpty) {
      cleanPhone = phoneNumber.replaceAll(RegExp(r'\D'), '');
      if (cleanPhone.startsWith('0')) {
        cleanPhone = '92${cleanPhone.substring(1)}';
      } else if (!cleanPhone.startsWith('92') && cleanPhone.length == 10) {
        cleanPhone = '92$cleanPhone';
      }
    }

    // Windows Desktop: Save PDF to Downloads, open WhatsApp Web/Desktop chat, and highlight file in Explorer
    if (Platform.isWindows) {
      try {
        Directory? targetDir;
        try {
          targetDir = await getDownloadsDirectory();
        } catch (e, st) { logQuiet(e, st, 'file_action_helper#4'); }
        targetDir ??= await getApplicationDocumentsDirectory();

        final outDir = Directory('${targetDir.path}/GMWF_Prescriptions');
        if (!outDir.existsSync()) {
          await outDir.create(recursive: true);
        }
        final destFile = File('${outDir.path}/$cleanName');
        await destFile.writeAsBytes(bytes, flush: true);

        // 1. Copy the PDF file itself to the Windows Clipboard (CF_HDROP) so pressing Ctrl+V in WhatsApp instantly attaches the document!
        final winPath = destFile.path.replaceAll('/', '\\');
        try {
          await Process.run('powershell', ['-NoProfile', '-Command', 'Set-Clipboard -Path "$winPath"']);
        } catch (e, st) { logQuiet(e, st, 'file_action_helper#5'); }

        // 2. Open WhatsApp (Windows Native Desktop App or Web)
        final encodedText = Uri.encodeComponent(text);
        bool launchedNative = false;

        final nativeUriStr = (cleanPhone != null && cleanPhone.isNotEmpty)
            ? 'whatsapp://send?phone=$cleanPhone&text=$encodedText'
            : 'whatsapp://send?text=$encodedText';

        try {
          final nativeAppUri = Uri.parse(nativeUriStr);
          launchedNative = await launchUrl(nativeAppUri, mode: LaunchMode.externalApplication);
        } catch (e, st) { logQuiet(e, st, 'file_action_helper#6'); }

        if (!launchedNative) {
          try {
            // Also attempt cmd start protocol handler on Windows
            final res = await Process.run('cmd.exe', ['/c', 'start', '', nativeUriStr]);
            if (res.exitCode == 0) {
              launchedNative = true;
            }
          } catch (e, st) { logQuiet(e, st, 'file_action_helper#7'); }
        }

        // Fallback to WhatsApp Web only if Desktop protocol is not available
        if (!launchedNative) {
          final waUrlStr = (cleanPhone != null && cleanPhone.isNotEmpty)
              ? 'https://web.whatsapp.com/send?phone=$cleanPhone&text=$encodedText'
              : 'https://web.whatsapp.com/send?text=$encodedText';
          try {
            await launchUrl(Uri.parse(waUrlStr), mode: LaunchMode.externalApplication);
          } catch (e) {
            try {
              final fallbackWaMe = Uri.parse('https://wa.me/${cleanPhone ?? ''}?text=$encodedText');
              await launchUrl(fallbackWaMe, mode: LaunchMode.externalApplication);
            } catch (e2) {
              debugPrint('[FileActionHelper] WhatsApp launch error: $e2');
            }
          }
        }

        // 3. Highlight PDF in Explorer for drag-and-drop fallback
        try {
          await Process.run('explorer.exe', ['/select,$winPath']);
        } catch (_) {
          try {
            await OpenFilex.open(outDir.path);
          } catch (e, st) { logQuiet(e, st, 'file_action_helper#8'); }
        }
        return;
      } catch (e) {
        debugPrint('[FileActionHelper] Windows WhatsApp share error: $e');
      }
    }

    final tempDir = await getTemporaryDirectory();
    final file = File('${tempDir.path}/$cleanName');
    await file.writeAsBytes(bytes, flush: true);

    if (Platform.isAndroid) {
      try {
        final bool? success = await _whatsappChannel.invokeMethod<bool>('sharePdfToWhatsAppNumber', {
          'filePath': file.path,
          'phone': cleanPhone,
          'text': text,
        });
        if (success == true) return;
      } catch (e) {
        debugPrint('[FileActionHelper] Direct WhatsApp share failed: $e');
      }
    }

    await Share.shareXFiles(
      [XFile(file.path, mimeType: 'application/pdf', name: cleanName)],
      text: text,
    );
  }
}

