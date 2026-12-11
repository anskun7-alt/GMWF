// lib/pages/dispensary/widgets/ledger_download_button.dart
//
// "Download ▾" on every Medicine ledger view: Excel or PDF of what the view shows
// (LedgerExport). The file is saved where the user picks, then the usual file window opens
// (Open / Print / Show in folder / WhatsApp).

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:gmwf/services/stock/ledger_export.dart';
import 'package:gmwf/widgets/file_action_helper.dart';
import 'package:gmwf/widgets/gmwf_menu_button.dart';
import 'package:gmwf/widgets/gmwf_notify.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;

class LedgerDownloadButton extends StatefulWidget {
  const LedgerDownloadButton({super.key, required this.report, this.label = 'Download'});

  /// Builds the report when a format is picked (null = nothing to download yet).
  final Future<LedgerReport?> Function() report;
  final String label;

  @override
  State<LedgerDownloadButton> createState() => _LedgerDownloadButtonState();
}

class _LedgerDownloadButtonState extends State<LedgerDownloadButton> {
  bool _busy = false;

  Future<void> _download(LedgerExportFormat format) async {
    if (_busy) return;
    setState(() => _busy = true);
    final what = format == LedgerExportFormat.excel ? 'Excel file' : 'PDF';
    try {
      final report = await widget.report();
      if (report == null) {
        if (mounted) GmwfNotify.info(context, 'Nothing to download yet');
        return;
      }
      final bytes = format == LedgerExportFormat.excel
          ? LedgerExport.excelBytes(report)
          : await LedgerExport.pdfBytes(report);
      final name = LedgerExport.fileName(report, format);
      final out = await FilePicker.platform.saveFile(
        dialogTitle: 'Save the $what',
        bytes: bytes,
        fileName: name,
        type: FileType.custom,
        allowedExtensions: [format == LedgerExportFormat.excel ? 'xlsx' : 'pdf'],
      );
      if (out == null) return;
      if (!kIsWeb && !Platform.isAndroid && !Platform.isIOS) await File(out).writeAsBytes(bytes);
      if (!mounted) return;
      await FileActionHelper.showFileOptions(
        context,
        filePath: out,
        bytes: bytes,
        fileName: name,
        title: '${report.title} ready',
      );
    } catch (e) {
      if (mounted) GmwfNotify.failed(context, 'Could not save the $what', why: '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_busy) {
      return OutlinedButton.icon(
        onPressed: null,
        icon: Icon(GIcons.download, size: 16),
        label: const Text('Preparing…'),
        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
      );
    }
    return GmwfMenuButton<LedgerExportFormat>(
      label: widget.label,
      icon: GIcons.download,
      tooltip: 'Download what is shown, as Excel or PDF',
      items: const [
        GmwfMenuItem(LedgerExportFormat.excel, 'Excel (.xlsx)', icon: Icons.table_chart_rounded),
        GmwfMenuItem(LedgerExportFormat.pdf, 'PDF', icon: Icons.picture_as_pdf_rounded),
      ],
      onSelected: _download,
    );
  }
}
