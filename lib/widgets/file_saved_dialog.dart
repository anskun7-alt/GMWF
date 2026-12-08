// "Report saved" dialog: one look for every place that saves a file and tells the user where
// (user, 2026-12-05, screenshot). The old madrassa box had plain caps text buttons and the whole
// path in a grey box, where an Urdu file name flipped the order of the line.
//
// Now: success icon + title; the FILE NAME as the main line (Urdu / Arabic names are shown
// right-to-left on their own line, never mixed into the path); the folder small below, always
// left-to-right; buttons Open file (main), Show in folder, Copy path, Close. Phones: "Report
// generated" with Open / share.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

class FileSavedDialog {
  FileSavedDialog._();

  static final RegExp _rtl = RegExp(r'[؀-ۿݐ-ݿﭐ-﷿ﹰ-﻿]');

  /// Whether [text] holds Urdu / Arabic letters (shown right-to-left).
  static bool isRtl(String text) => _rtl.hasMatch(text);

  static String _mimeFor(String fileName) {
    final f = fileName.toLowerCase();
    if (f.endsWith('.pdf')) return 'application/pdf';
    if (f.endsWith('.xlsx')) return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    if (f.endsWith('.csv')) return 'text/csv';
    return 'application/octet-stream';
  }

  /// Shows the dialog for the file saved at [path]. [isMobile] = phone wording and Open / share.
  static Future<void> show(BuildContext context, {required String path, required bool isMobile}) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => _FileSavedDialogBody(path: path, isMobile: isMobile),
    );
  }
}

class _FileSavedDialogBody extends StatelessWidget {
  const _FileSavedDialogBody({required this.path, required this.isMobile});

  final String path;
  final bool isMobile;

  bool get _canShowInFolder => !kIsWeb && !isMobile && Platform.isWindows;

  Future<void> _open(BuildContext context) async {
    final name = p.basename(path);
    if (isMobile) {
      await Share.shareXFiles([XFile(path, mimeType: FileSavedDialog._mimeFor(name))], text: name);
    } else {
      await launchUrl(Uri.file(path), mode: LaunchMode.externalApplication);
    }
  }

  Future<void> _showInFolder() async {
    try {
      await Process.run('explorer.exe', ['/select,', path]);
    } catch (_) {
      try {
        await launchUrl(Uri.file(p.dirname(path)), mode: LaunchMode.externalApplication);
      } catch (e, st) { logQuiet(e, st, 'file_saved_dialog#1'); }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final name = p.basename(path);
    final folder = p.dirname(path);
    final rtlName = FileSavedDialog.isRtl(name);
    final isPdf = name.toLowerCase().endsWith('.pdf');

    return Dialog(
      backgroundColor: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(color: c.success.withValues(alpha: 0.12), shape: BoxShape.circle),
                    child: Icon(GIcons.checkCircle, color: c.success, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isMobile ? 'Report generated' : 'Report saved',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.textPrimary),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          isMobile ? 'Saved on this device' : 'Saved in your Downloads folder',
                          style: TextStyle(fontSize: 12.5, color: c.textMuted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              // The file: name as the main line, folder small below.
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.surfaceSunken,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.border),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(isPdf ? Icons.picture_as_pdf_rounded : Icons.insert_drive_file_rounded,
                        color: c.brand, size: 26),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Directionality(
                            textDirection: rtlName ? TextDirection.rtl : TextDirection.ltr,
                            child: SelectableText(
                              name,
                              textAlign: rtlName ? TextAlign.right : TextAlign.left,
                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.textPrimary),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Directionality(
                            textDirection: TextDirection.ltr,
                            child: SelectableText(
                              folder,
                              style: TextStyle(fontSize: 11.5, color: c.textMuted),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Close'),
                  ),
                  if (!isMobile)
                    OutlinedButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: path));
                        AppToast.showSnackBar(context, const SnackBar(content: Text('Path copied')));
                      },
                      icon: Icon(GIcons.copy, size: 18),
                      label: const Text('Copy path'),
                    ),
                  if (_canShowInFolder)
                    OutlinedButton.icon(
                      onPressed: _showInFolder,
                      icon: const Icon(Icons.folder_open_rounded, size: 18),
                      label: const Text('Show in folder'),
                    ),
                  FilledButton.icon(
                    onPressed: () => _open(context),
                    icon: Icon(isMobile ? GIcons.share : GIcons.openExternal, size: 18),
                    label: Text(isMobile ? 'Open / share' : 'Open file'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
