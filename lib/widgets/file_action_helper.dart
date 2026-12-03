// lib/widgets/file_action_helper.dart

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
    } catch (_) {}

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
        } catch (_) {}
      }
    }

    final bool isPdf = fileName.toLowerCase().endsWith('.pdf') || (resolvedPath?.toLowerCase().endsWith('.pdf') ?? false);
    if (!context.mounted) return;

    // Theme-aware: the sheet surface, corners and drag handle come from the theme.
    final comfort = context.comfort;
    final accentColor = comfort.brand;
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        return SafeArea(
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: SingleChildScrollView(child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: accentColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        isPdf ? Icons.picture_as_pdf_rounded : Icons.insert_drive_file_rounded,
                        color: accentColor,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: comfort.textPrimary),
                          ),
                          Text(
                            fileName,
                            style: TextStyle(color: comfort.textMuted, fontSize: 12),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const Divider(height: 1),
                const SizedBox(height: 8),

                // 1. WhatsApp Share (WhatsApp logo; personal documents need a phone number)
                ListTile(
                  enabled: !personalDocument || WhatsAppSendConfirm.hasPhone(phoneNumber),
                  leading: WhatsAppSendConfirm.icon(ctx,
                      size: 22,
                      color: (!personalDocument || WhatsAppSendConfirm.hasPhone(phoneNumber)) ? comfort.success : comfort.textMuted),
                  title: const Text('Send via WhatsApp', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                  subtitle: Text(
                    personalDocument && !WhatsAppSendConfirm.hasPhone(phoneNumber)
                        ? 'No phone number on record'
                        : (phoneNumber != null && phoneNumber.isNotEmpty
                            ? 'Send to ${WhatsAppSendConfirm.readable(phoneNumber)}'
                            : 'Open chat with prefilled message & attached PDF'),
                    style: const TextStyle(fontSize: 11),
                  ),
                  onTap: () async {
                    Navigator.pop(ctx);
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
                  },
                ),

                // 2. Open Document
                if (resolvedPath != null && resolvedPath.isNotEmpty && !kIsWeb)
                  ListTile(
                    leading: Icon(Icons.open_in_new_rounded, color: accentColor),
                    title: const Text('Open Document', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                    subtitle: const Text('Open with system default PDF reader', style: TextStyle(fontSize: 11)),
                    onTap: () async {
                      Navigator.pop(ctx);
                      final res = await OpenFilex.open(resolvedPath!);
                      if (res.type != ResultType.done && context.mounted) {
                        AppToast.showSnackBar(context, 
                          SnackBar(content: Text('Could not open file: ${res.message}')),
                        );
                      }
                    },
                  ),

                // 3. Windows Explorer / Folder Location
                if (!kIsWeb && Platform.isWindows && resolvedPath != null && resolvedPath.isNotEmpty)
                  ListTile(
                    leading: Icon(Icons.folder_open_rounded, color: comfort.warning),
                    title: const Text('Show in Folder', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                    subtitle: const Text('Open file location in Windows Explorer for drag & drop', style: TextStyle(fontSize: 11)),
                    onTap: () async {
                      Navigator.pop(ctx);
                      try {
                        await Process.run('explorer.exe', ['/select,', resolvedPath!]);
                      } catch (_) {
                        try {
                          await OpenFilex.open(File(resolvedPath!).parent.path);
                        } catch (_) {}
                      }
                    },
                  ),

                // 4. Print Document (PDF only)
                if (isPdf)
                  ListTile(
                    leading: Icon(Icons.print_rounded, color: comfort.info),
                    title: const Text('Print Document', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                    subtitle: const Text('Send directly to local or network printer', style: TextStyle(fontSize: 11)),
                    onTap: () async {
                      Navigator.pop(ctx);
                      try {
                        if (bytes != null) {
                          await Printing.layoutPdf(onLayout: (_) async => bytes);
                        } else if (resolvedPath != null && File(resolvedPath).existsSync()) {
                          final fBytes = await File(resolvedPath).readAsBytes();
                          await Printing.layoutPdf(onLayout: (_) async => fBytes);
                        }
                      } catch (e) {
                        if (context.mounted) {
                          AppToast.showSnackBar(context, 
                            SnackBar(content: Text('Printing failed: $e')),
                          );
                        }
                      }
                    },
                  ),
                const SizedBox(height: 8),
              ],
            )),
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
        } catch (_) {}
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
        } catch (_) {}

        // 2. Open WhatsApp (Windows Native Desktop App or Web)
        final encodedText = Uri.encodeComponent(text);
        bool launchedNative = false;

        final nativeUriStr = (cleanPhone != null && cleanPhone.isNotEmpty)
            ? 'whatsapp://send?phone=$cleanPhone&text=$encodedText'
            : 'whatsapp://send?text=$encodedText';

        try {
          final nativeAppUri = Uri.parse(nativeUriStr);
          launchedNative = await launchUrl(nativeAppUri, mode: LaunchMode.externalApplication);
        } catch (_) {}

        if (!launchedNative) {
          try {
            // Also attempt cmd start protocol handler on Windows
            final res = await Process.run('cmd.exe', ['/c', 'start', '', nativeUriStr]);
            if (res.exitCode == 0) {
              launchedNative = true;
            }
          } catch (_) {}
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
          } catch (_) {}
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

