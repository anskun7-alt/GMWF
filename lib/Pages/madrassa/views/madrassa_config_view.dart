import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import 'holiday_management_view.dart';
import '../madrassa_strings.dart';
import '../utils/madrassa_csv_service.dart';
import '../utils/madrassa_local_storage.dart';
import '../widgets/madrassa_erp.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/user_theme_service.dart';
import '../../../design/design_system.dart';

// Breakpoints for responsive configuration sizing
const double kConfigMobileBreakpoint = GBreakpoint.compact;

class MadrassaConfigView extends StatefulWidget {
  final String branchId;
  final String username;
  final String role;
  const MadrassaConfigView({
    super.key,
    required this.branchId,
    required this.username,
    this.role = 'Madrassa Admin',
  });

  @override
  State<MadrassaConfigView> createState() => _MadrassaConfigViewState();
}

class _MadrassaConfigViewState extends State<MadrassaConfigView> {
  int _year = DateTime.now().year;
  int _month = DateTime.now().month;
  int _ptmDay = 0;
  
  final _baseFeeController = TextEditingController();
  final _ptmDeductionController = TextEditingController();
  final _msgDeductionController = TextEditingController();
  final _maxAttDeductionController = TextEditingController();
  final _maxUniDeductionController = TextEditingController();
  
  int _initialPtmDay = 0;
  bool _isSaving = false;
  bool _isExporting = false;
  bool _isImporting = false;
  Widget? _publishedSlot;

  String? _baseFeeError;
  String? _ptmDeductionError;
  String? _msgDeductionError;
  String? _maxAttDeductionError;
  String? _maxUniDeductionError;

  @override
  void initState() {
    super.initState();
    _loadCurrent();
  }

  @override
  void dispose() {
    _baseFeeController.dispose();
    _ptmDeductionController.dispose();
    _msgDeductionController.dispose();
    _maxAttDeductionController.dispose();
    _maxUniDeductionController.dispose();
    if (_publishedSlot != null && identical(MadrassaHubSlot.toolbar.value, _publishedSlot)) {
      MadrassaHubSlot.toolbar.value = null;
    }
    super.dispose();
  }

  Future<void> _loadCurrent() async {
    // 1. Try local cache first (instant load, zero Firestore reads)
    try {
      final box = await LocalStorageService.ensureBoxOpen(MadrassaLocalStorage.studentsBox);
      final key = '${widget.branchId.toLowerCase().trim()}__config__current';
      final cached = box.get(key);
      if (cached is Map && mounted) {
        final data = Map<String, dynamic>.from(cached);
        setState(() {
          _year = data['year'] ?? _year;
          _month = data['month'] ?? _month;
          _ptmDay = data['ptmDay'] ?? 0;
          _initialPtmDay = _ptmDay;
          _baseFeeController.text = (data['baseFee'] ?? 3000).toString();
          _ptmDeductionController.text = (data['ptmDeduction'] ?? 700).toString();
          _msgDeductionController.text = (data['messageTotalDeduction'] ?? 1300).toString();
          _maxAttDeductionController.text = (data['attendanceMaxDeduction'] ?? 500).toString();
          _maxUniDeductionController.text = (data['uniformMaxDeduction'] ?? 500).toString();
        });
      }
    } catch (_) {}

    // 2. Refresh from Firestore if network is available
    try {
      final doc = await FirebaseFirestore.instance
          .collection('branches')
          .doc(widget.branchId)
          .collection('madrassa_config')
          .doc('current')
          .get();
      if (doc.exists && mounted && doc.data() != null) {
        final data = doc.data()!;
        final box = await LocalStorageService.ensureBoxOpen(MadrassaLocalStorage.studentsBox);
        final key = '${widget.branchId.toLowerCase().trim()}__config__current';
        await box.put(key, LocalStorageService.sanitize(data));
        setState(() {
          _year = data['year'] ?? _year;
          _month = data['month'] ?? _month;
          _ptmDay = data['ptmDay'] ?? 0;
          _initialPtmDay = _ptmDay;
          _baseFeeController.text = (data['baseFee'] ?? 3000).toString();
          _ptmDeductionController.text = (data['ptmDeduction'] ?? 700).toString();
          _msgDeductionController.text = (data['messageTotalDeduction'] ?? 1300).toString();
          _maxAttDeductionController.text = (data['attendanceMaxDeduction'] ?? 500).toString();
          _maxUniDeductionController.text = (data['uniformMaxDeduction'] ?? 500).toString();
        });
      }
    } catch (_) {}
  }

  DateTime _getFirstFriday(int year, int month) {
    DateTime date = DateTime(year, month, 1);
    while (date.weekday != DateTime.friday) {
      date = date.add(const Duration(days: 1));
    }
    return date;
  }

  DateTime getPtmDate() {
    if (_ptmDay > 0) return DateTime(_year, _month, _ptmDay);
    return _getFirstFriday(_year, _month);
  }

  Future<void> _migratePtmAttendance(int oldDay, int newDay, int year, int month) async {
    final oldDate = oldDay == 0 ? _getFirstFriday(year, month) : DateTime(year, month, oldDay);
    final newDate = newDay == 0 ? _getFirstFriday(year, month) : DateTime(year, month, newDay);
    
    final oldDateStr = DateFormat('yyyy-MM-dd').format(oldDate);
    final newDateStr = DateFormat('yyyy-MM-dd').format(newDate);

    if (oldDateStr == newDateStr) return;

    final oldDocRef = FirebaseFirestore.instance
        .collection('branches')
        .doc(widget.branchId)
        .collection('madrassa_daily_logs')
        .doc(oldDateStr);

    final newDocRef = FirebaseFirestore.instance
        .collection('branches')
        .doc(widget.branchId)
        .collection('madrassa_daily_logs')
        .doc(newDateStr);

    try {
      final oldSnap = await oldDocRef.get();
      if (!oldSnap.exists) return;

      final oldData = oldSnap.data() ?? {};
      final Map<String, dynamic> oldUpdates = {};
      final Map<String, dynamic> newUpdates = {};

      bool hasChanges = false;
      oldData.forEach((studentId, studentLog) {
        if (studentLog is Map<String, dynamic> && studentLog.containsKey('ptm')) {
          final ptmVal = studentLog['ptm'];
          newUpdates[studentId] = {
            ...studentLog,
            'ptm': ptmVal,
          };
          final updatedStudentLog = Map<String, dynamic>.from(studentLog);
          updatedStudentLog.remove('ptm');
          oldUpdates[studentId] = updatedStudentLog;
          hasChanges = true;
        }
      });

      if (hasChanges) {
        final batch = FirebaseFirestore.instance.batch();
        batch.set(oldDocRef, oldUpdates, SetOptions(merge: true));
        batch.set(newDocRef, newUpdates, SetOptions(merge: true));
        await batch.commit();
      }
    } catch (e) {
      debugPrint('Error migrating PTM attendance: $e');
    }
  }

  Future<void> _save() async {
    bool hasError = false;
    
    setState(() {
      _baseFeeError = null;
      _ptmDeductionError = null;
      _msgDeductionError = null;
      _maxAttDeductionError = null;
      _maxUniDeductionError = null;
    });

    final bool isFeeEnabled = LocalStorageService.isMadrassaFeeEnabled(widget.branchId);

    double? base, ptm, msg, att, uni;

    if (isFeeEnabled) {
      final baseVal = _baseFeeController.text.trim();
      final ptmVal = _ptmDeductionController.text.trim();
      final msgVal = _msgDeductionController.text.trim();
      final attVal = _maxAttDeductionController.text.trim();
      final uniVal = _maxUniDeductionController.text.trim();

      if (baseVal.isEmpty) {
        setState(() => _baseFeeError = 'Base points are required');
        hasError = true;
      }
      if (ptmVal.isEmpty) {
        setState(() => _ptmDeductionError = 'PTM deduction is required');
        hasError = true;
      }
      if (msgVal.isEmpty) {
        setState(() => _msgDeductionError = 'Message deduction is required');
        hasError = true;
      }
      if (attVal.isEmpty) {
        setState(() => _maxAttDeductionError = 'Max attendance deduction is required');
        hasError = true;
      }
      if (uniVal.isEmpty) {
        setState(() => _maxUniDeductionError = 'Max uniform deduction is required');
        hasError = true;
      }

      base = double.tryParse(baseVal);
      ptm = double.tryParse(ptmVal);
      msg = double.tryParse(msgVal);
      att = double.tryParse(attVal);
      uni = double.tryParse(uniVal);

      if (baseVal.isNotEmpty && base == null) {
        setState(() => _baseFeeError = 'Enter a valid number');
        hasError = true;
      }
      if (ptmVal.isNotEmpty && ptm == null) {
        setState(() => _ptmDeductionError = 'Enter a valid number');
        hasError = true;
      }
      if (msgVal.isNotEmpty && msg == null) {
        setState(() => _msgDeductionError = 'Enter a valid number');
        hasError = true;
      }
      if (attVal.isNotEmpty && att == null) {
        setState(() => _maxAttDeductionError = 'Enter a valid number');
        hasError = true;
      }
      if (uniVal.isNotEmpty && uni == null) {
        setState(() => _maxUniDeductionError = 'Enter a valid number');
        hasError = true;
      }

      if (hasError) {
        if (mounted) {
          AppToast.showSnackBar(context, 
            SnackBar(
              backgroundColor: context.comfort.danger,
              content: Text('Please correct all validation errors to continue'),
            ),
          );
        }
        return;
      }

      if ((ptm! + msg! + att! + uni!) != base!) {
        if (mounted) {
          AppToast.showSnackBar(context, 
            SnackBar(
              backgroundColor: context.comfort.danger,
              content: Text('Sum of deductions ($ptm + $msg + $att + $uni = ${ptm + msg + att + uni}) must equal Base Points ($base)'),
            ),
          );
        }
        return;
      }
    }

    setState(() => _isSaving = true);

    try {
      final Map<String, dynamic> updateData = {
        'year': _year,
        'month': _month,
        'ptmDay': _ptmDay,
      };

      if (isFeeEnabled && base != null) {
        updateData.addAll({
          'baseFee': base,
          'ptmDeduction': ptm,
          'messageTotalDeduction': msg,
          'attendanceMaxDeduction': att,
          'uniformMaxDeduction': uni,
        });
      }

      bool isRescheduled = _ptmDay != _initialPtmDay;
      int oldPtmDay = _initialPtmDay;

      if (isRescheduled) {
        final oldDate = oldPtmDay == 0 ? 'Auto (1st Fri)' : 'Day $oldPtmDay';
        final newDate = _ptmDay == 0 ? 'Auto (1st Fri)' : 'Day $_ptmDay';
        
        updateData['auditLog'] = FieldValue.arrayUnion([
          {
            'type': 'ptm_reschedule',
            'oldValue': oldDate,
            'newValue': newDate,
            'timestamp': Timestamp.now(),
            'month': _month,
            'year': _year,
          }
        ]);
      }

      await FirebaseFirestore.instance
          .collection('branches')
          .doc(widget.branchId)
          .collection('madrassa_config')
          .doc('current')
          .set(updateData, SetOptions(merge: true))
          .timeout(const Duration(seconds: 5));

      // Cache locally in Hive for instant future offline/local-first loading
      try {
        final box = await LocalStorageService.ensureBoxOpen(MadrassaLocalStorage.studentsBox);
        final key = '${widget.branchId.toLowerCase().trim()}__config__current';
        final cached = box.get(key);
        final merged = cached is Map ? Map<String, dynamic>.from(cached) : <String, dynamic>{};
        updateData.forEach((k, v) {
          if (k != 'auditLog') merged[k] = v;
        });
        await box.put(key, LocalStorageService.sanitize(merged));
      } catch (_) {}

      if (isRescheduled) {
        await _migratePtmAttendance(oldPtmDay, _ptmDay, _year, _month);
        _initialPtmDay = _ptmDay;
      }

      final oldDate = oldPtmDay == 0 ? 'Auto' : 'Day $oldPtmDay';
      final newDate = _ptmDay == 0 ? 'Auto' : 'Day $_ptmDay';
      String auditMessage = (isFeeEnabled && base != null)
          ? 'Madrassa configuration updated. Base: Rs. ${base.toInt()}, PTM: $newDate'
          : 'Madrassa configuration updated. PTM: $newDate';
      if (isRescheduled) {
        auditMessage += ' (PTM Rescheduled from $oldDate to $newDate)';
      }

      await MadrassaAuditService.logAction(
        branchId: widget.branchId,
        editor: widget.username,
        role: widget.role,
        type: isRescheduled ? 'ptm_reschedule' : 'config_change',
        message: auditMessage,
      );

      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text(context.l.configSaved)),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Error saving: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _exportCsv(MadrassaCsvType type) async {
    setState(() => _isExporting = true);
    try {
      final saved = type == MadrassaCsvType.unknown
          ? await MadrassaCsvService.exportAll(widget.branchId)
          : await MadrassaCsvService.exportSingle(widget.branchId, type);

      if (!mounted) return;
      if (saved == 0) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text(context.l.exportCancelled)),
        );
      } else {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text(
              type == MadrassaCsvType.unknown
                  ? context.l.exportAllSuccess
                  : context.l.exportSuccess,
            ),
            backgroundColor: context.comfort.success,
          ),
        );

        await MadrassaAuditService.logAction(
          branchId: widget.branchId,
          editor: widget.username,
          role: widget.role,
          type: 'csv_export',
          message: 'Madrassa CSV export (${type.name}) completed.',
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Export failed: $e'), backgroundColor: context.comfort.danger),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _importCsv() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['csv'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;

      final bytes = result.files.first.bytes;
      if (bytes == null) return;
      final csvText = utf8.decode(bytes);
      final detectedType = MadrassaCsvService.detectCsvType(csvText);

      if (!mounted) return;
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            context.l.importCsvTitle,
            style: context.urduStyle(style: const TextStyle(fontWeight: FontWeight.bold)),
          ),
          content: Text(
            '${context.l.importCsvBody}\n\nDetected: ${detectedType.name}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(context.l.cancel, style: context.urduStyle()),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: context.comfort.brand, foregroundColor: context.comfort.onBrand),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                context.l.importCsv,
                style: context.urduStyle(style: TextStyle(color: context.comfort.onBrand)),
              ),
            ),
          ],
        ),
      );
      if (confirm != true) return;

      setState(() => _isImporting = true);
      final importResult = await MadrassaCsvService.importCsv(
  branchId: widget.branchId,
  csvText: csvText,
  editor: widget.username,
);

      await MadrassaAuditService.logAction(
        branchId: widget.branchId,
        editor: widget.username,
        role: widget.role,
        type: 'csv_import',
        message: importResult.message,
      );
// Re-download/sync the local cache for any successfully parsed DailyLogs or Students CSV import,
// even if Firestore skipped writing identical rows (so that local Hive matches Firestore).
if (importResult.type == MadrassaCsvType.dailyLogs) {
  final monthsToSync = <String>{};
  final allRows = MadrassaCsvService.parseCsvRows(csvText);
  for (final row in allRows) {
    final d = row['date']?.trim();
    if (d != null && d.length >= 7) {
      monthsToSync.add(d.substring(0, 7));
    }
  }
  for (final ym in monthsToSync) {
    final parts = ym.split('-');
    if (parts.length == 2) {
      final y = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      if (y != null && m != null) {
        await MadrassaLocalStorage.downloadLogsForMonth(widget.branchId, y, m);
      }
    }
  }
} else if (importResult.type == MadrassaCsvType.students) {
  await MadrassaLocalStorage.downloadStudents(widget.branchId);
}
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('${context.l.importSuccess}: ${importResult.message}'),
            backgroundColor: (importResult.imported > 0 || importResult.skipped > 0) ? context.comfort.success : context.comfort.warning,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('${context.l.importFailed}: $e'),
            backgroundColor: context.comfort.danger,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Look: a tidy settings page. The Madrassa hub already draws the header, so
  // this screen adds only a slim row (or the hub's top bar on desktop), then
  // grouped MadrassaCard sections with compact fields.
  // ---------------------------------------------------------------------------

  /// The UI font has no Urdu letters: Urdu under [child] falls back to Noori.
  static Widget _urduSafe(Widget child) => Builder(builder: (context) {
        final theme = Theme.of(context);
        return Theme(
          data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
          child: DefaultTextStyle.merge(style: const TextStyle(fontFamilyFallback: ['Noori']), child: child),
        );
      });

  void _openHolidays() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => HolidayManagementView(branchId: widget.branchId)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: UserThemeService.listenable(widget.username),
      builder: (context, _, child) {
        final c = context.comfort;
        return _urduSafe(Container(
          color: c.background,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _buildControls(context),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isMobile = constraints.maxWidth < kConfigMobileBreakpoint;
                  const maxContent = 1200.0;
                  final pad = isMobile ? Gsp.sp3 : Gsp.sp5;
                  // Width the cards really get (page padding off, capped at maxContent).
                  final contentW = (constraints.maxWidth - 2 * pad).clamp(0.0, maxContent);
                  const cardInset = 28.0; // MadrassaCard padding (14 each side)
                  const gap = SizedBox(height: Gsp.sp4);

                  // Desktop: Active Period and Deduction Params side by side with equal
                  // heights (IntrinsicHeight + stretch), so no empty band under the
                  // shorter card. The cards then receive explicit layout flags instead
                  // of LayoutBuilders (those cannot report intrinsic sizes).
                  final sideBySide = !isMobile && contentW >= 900;
                  final Widget rules;
                  if (sideBySide) {
                    rules = IntrinsicHeight(
                      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Expanded(flex: 4, child: _buildActivePeriodCard(context, stackPtm: true)),
                        const SizedBox(width: Gsp.sp4),
                        Expanded(flex: 6, child: _buildDeductionsCard(context, twoCol: true)),
                      ]),
                    );
                  } else {
                    final cardW = contentW - cardInset;
                    rules = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      _buildActivePeriodCard(context, stackPtm: cardW < 420),
                      gap,
                      _buildDeductionsCard(context, twoCol: cardW >= 360),
                    ]);
                  }

                  return SingleChildScrollView(
                    padding: EdgeInsets.all(pad),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: maxContent),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (isMobile)
                              _sectionTitle(context, context.isUrdu ? 'ماہانہ قواعد' : 'Monthly rules')
                            else
                              _buildRulesHeader(context),
                            rules,
                            if (isMobile) ...[
                              const SizedBox(height: Gsp.sp3),
                              _buildSaveConfigBar(context, isMobile: true),
                            ],
                            const SizedBox(height: Gsp.sp5),
                            _sectionTitle(context, context.isUrdu ? 'ڈیٹا' : 'Data'),
                            _buildDataImportExportCard(context, wide: !isMobile && contentW >= 1000),
                            if (isMobile) ...[
                              const SizedBox(height: Gsp.sp5),
                              _sectionTitle(context, context.isUrdu ? 'اکاؤنٹ' : 'Account'),
                              _buildAccountCard(context),
                            ],
                            const SizedBox(height: Gsp.sp4),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ]),
        ));
      },
    );
  }

  Widget _buildControls(BuildContext context) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final narrow = MadrassaErp.narrow(context);
    final caption = urdu
        ? 'فعال ماہ: ${DateFormat('MMMM yyyy').format(DateTime(_year, _month))}  ·  PTM ${DateFormat('d MMM').format(getPtmDate())}'
        : 'Active month: ${DateFormat('MMMM yyyy').format(DateTime(_year, _month))}  ·  PTM ${DateFormat('EEE d MMM').format(getPtmDate())}';
    final holidaysBtn = OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        minimumSize: const Size(0, 34),
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
      ),
      onPressed: _openHolidays,
      icon: const Icon(GIcons.event, size: 16),
      label: Text(urdu ? 'چھٹیاں' : 'Manage holidays'),
    );

    if (MadrassaHubSlot.available(context) && !narrow) {
      final slot = _urduSafe(Row(children: [
        Flexible(child: Text(caption, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted))),
        const Spacer(),
        holidaysBtn,
      ]));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _publishedSlot = slot;
          MadrassaHubSlot.toolbar.value = slot;
        }
      });
      return const SizedBox.shrink();
    }
    return MadrassaErpControlBar(caption: caption, trailing: [holidaysBtn]);
  }

  Widget _sectionTitle(BuildContext context, String text) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 2, bottom: Gsp.sp2),
      child: Text(text, style: GText.label(c.textMuted).copyWith(letterSpacing: 0.3, fontFamilyFallback: const ['Noori'])),
    );
  }

  /// Desktop / tablet: the "Monthly rules" section title with the save note under
  /// it and Save as the section's own header action (no separate bar below).
  Widget _buildRulesHeader(BuildContext context) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 2, bottom: Gsp.sp3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(
              context.isUrdu ? 'ماہانہ قواعد' : 'Monthly rules',
              style: GText.label(c.textMuted).copyWith(letterSpacing: 0.3, fontFamilyFallback: const ['Noori']),
            ),
            const SizedBox(height: 2),
            Row(children: [
              Icon(GIcons.info, size: 14, color: c.textMuted),
              const SizedBox(width: Gsp.sp1),
              Flexible(child: _saveNote(context)),
            ]),
          ]),
        ),
        const SizedBox(width: Gsp.sp4),
        _saveButton(context),
      ]),
    );
  }

  Widget _saveNote(BuildContext context) => Text(
        context.isUrdu
            ? 'تعلیمی سیشن اور کٹوتی کے قواعد محفوظ کرنے پر فوراً لاگو ہوں گے۔'
            : 'The active month, PTM day and deduction rules apply as soon as you save.',
        style: GText.caption(context.comfort.textMuted).copyWith(fontFamilyFallback: const ['Noori']),
      );

  Widget _saveButton(BuildContext context) {
    final c = context.comfort;
    return FilledButton.icon(
      onPressed: _isSaving ? null : _save,
      style: FilledButton.styleFrom(
        visualDensity: VisualDensity.compact,
        minimumSize: const Size(0, 38),
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4),
      ),
      icon: _isSaving
          ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
          : const Icon(GIcons.save, size: 18),
      label: Text(context.l.save),
    );
  }

  /// Phones: the save note and a full-width Save under the rules cards.
  Widget _buildSaveConfigBar(BuildContext context, {required bool isMobile}) {
    final c = context.comfort;
    final saveButton = _saveButton(context);
    final note = _saveNote(context);

    if (isMobile) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        note,
        const SizedBox(height: Gsp.sp2),
        saveButton,
      ]);
    }
    return Row(children: [
      Icon(GIcons.info, size: 16, color: c.textMuted),
      const SizedBox(width: Gsp.sp2),
      Expanded(child: note),
      const SizedBox(width: Gsp.sp4),
      saveButton,
    ]);
  }

  Widget _buildAccountCard(BuildContext context) {
    final c = context.comfort;

    return MadrassaCard(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.12), shape: BoxShape.circle),
            alignment: Alignment.center,
            child: MadrassaErp.isUrduText(widget.username) || widget.username.isEmpty
                ? Icon(GIcons.profile, size: 18, color: c.brand)
                : Text(widget.username[0].toUpperCase(), style: GText.body2Bold(c.brand)),
          ),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                MadrassaUrduAwareText(widget.username, color: c.textPrimary, size: 14, bold: true),
                Text(
                  '${widget.branchId.toUpperCase()} • ${widget.role.toUpperCase()}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GText.caption(c.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: Gsp.sp2),
          OutlinedButton.icon(
            onPressed: () async {
              final confirm = await showDialog<bool>(
                context: context,
                builder: (ctx) => _urduSafe(AlertDialog(
                  backgroundColor: c.surface,
                  surfaceTintColor: Colors.transparent,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: c.border)),
                  title: Text(context.isUrdu ? 'لاگ آؤٹ' : 'Sign Out', style: GText.body1Bold(c.textPrimary)),
                  content: Text(
                    context.isUrdu ? 'کیا آپ واقعی لاگ آؤٹ کرنا چاہتے ہیں؟' : 'Are you sure you want to sign out?',
                    style: GText.body2(c.textSecondary),
                  ),
                  actions: [
                    OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: Text(context.l.cancel)),
                    FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(context.isUrdu ? 'لاگ آؤٹ' : 'Sign Out'),
                    ),
                  ],
                )),
              );

              if (confirm == true) {
                if (!context.mounted) return;
                final navigator = Navigator.of(context);
                await FirebaseAuth.instance.signOut();
                navigator.pushNamedAndRemoveUntil('/login', (_) => false);
              }
            },
            icon: Icon(GIcons.logout, size: 16, color: c.danger),
            label: Text(context.isUrdu ? 'لاگ آؤٹ' : 'Sign Out', style: GText.label(c.danger)),
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              side: BorderSide(color: c.danger.withValues(alpha: 0.35)),
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
            ),
          ),
        ],
      ),
    );
  }

  /// [stackPtm]: Year | Month on one row and PTM day under them (desktop side
  /// column and phones); otherwise all three on one row (tablet, full width).
  Widget _buildActivePeriodCard(BuildContext context, {required bool stackPtm}) {
    final c = context.comfort;
    final urdu = context.isUrdu;

    final year = _dropdownField(
      context,
      context.l.year,
      _year,
      List.generate(5, (i) => 2024 + i),
      (v) => setState(() => _year = v!),
    );
    final month = _dropdownField(
      context,
      context.l.month,
      _month,
      List.generate(12, (i) => i + 1),
      (v) => setState(() => _month = v!),
      isMonth: true,
    );
    final ptm = _dropdownField(
      context,
      context.l.ptmDay,
      _ptmDay,
      List.generate(32, (i) => i),
      (v) => setState(() => _ptmDay = v!),
      isPtmDay: true,
    );

    return MadrassaCard(
      icon: GIcons.calendar,
      title: context.l.activePeriod,
      subtitle: urdu ? 'فعال سال، مہینہ اور پی ٹی ایم کا دن' : 'Active year, month and PTM day',
      trailing: TextButton.icon(
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
        onPressed: () {
          setState(() {
            _year = DateTime.now().year;
            _month = DateTime.now().month;
          });
          AppToast.showSnackBar(
            context,
            SnackBar(
              content: Text('Detected current period: ${DateFormat('MMMM yyyy').format(DateTime.now())}'),
              duration: const Duration(seconds: 2),
            ),
          );
        },
        icon: const Icon(GIcons.refresh, size: 16),
        label: Text(urdu ? 'موجودہ ماہ' : 'This month'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (stackPtm)
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: year),
                const SizedBox(width: Gsp.sp3),
                Expanded(child: month),
              ]),
              const SizedBox(height: Gsp.sp3),
              ptm,
            ])
          else
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: year),
              const SizedBox(width: Gsp.sp3),
              Expanded(child: month),
              const SizedBox(width: Gsp.sp3),
              Expanded(child: ptm),
            ]),
          const SizedBox(height: Gsp.sp3),
          // PTM date + the holidays action in one strip (holidays decide whether
          // the PTM day is usable, so they sit together).
          Container(
            padding: const EdgeInsetsDirectional.only(start: Gsp.sp3, end: Gsp.sp1, top: 2, bottom: 2),
            constraints: const BoxConstraints(minHeight: 36),
            decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(8)),
            child: Row(children: [
              Icon(GIcons.event, size: 15, color: c.brand),
              const SizedBox(width: Gsp.sp2),
              Expanded(
                child: Text(
                  urdu
                      ? 'پی ٹی ایم: ${DateFormat('EEEE d MMMM yyyy').format(getPtmDate())}'
                      : 'PTM falls on ${DateFormat('EEEE d MMMM yyyy').format(getPtmDate())}',
                  style: GText.caption(c.textSecondary).copyWith(fontFamilyFallback: const ['Noori']),
                ),
              ),
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2),
                ),
                onPressed: _openHolidays,
                icon: const Icon(GIcons.calendar, size: 15),
                label: Text(urdu ? 'چھٹیاں' : 'Holidays'),
              ),
            ]),
          ),
          StreamBuilder<List<Map<String, dynamic>>>(
            stream: MadrassaLocalStorage.streamHolidaysCached(widget.branchId),
            builder: (context, snapshot) {
              if (!snapshot.hasData) return const SizedBox.shrink();
              final ptmDate = getPtmDate();
              final hasHoliday = snapshot.data!.any((doc) {
                final dateObj = doc['date'];
                DateTime? d;
                if (dateObj is Timestamp) {
                  d = dateObj.toDate();
                } else if (dateObj is String) {
                  d = DateTime.tryParse(dateObj);
                } else if (dateObj is DateTime) {
                  d = dateObj;
                }
                if (d != null) {
                  return d.year == ptmDate.year && d.month == ptmDate.month && d.day == ptmDate.day;
                }
                return false;
              });

              if (!hasHoliday) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: Gsp.sp2),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                  decoration: BoxDecoration(
                    color: c.danger.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: c.danger.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    children: [
                      Icon(GIcons.warning, size: 16, color: c.danger),
                      const SizedBox(width: Gsp.sp2),
                      Expanded(
                        child: Text(
                          urdu ? 'منتخب پی ٹی ایم کی تاریخ چھٹی کے دن ہے۔' : 'Warning: Selected PTM date falls on a holiday.',
                          style: GText.caption(c.danger).copyWith(fontWeight: FontWeight.w600, fontFamilyFallback: const ['Noori']),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  /// [wide]: export (left) and import (right) side by side, each a single row
  /// of actions; otherwise export above import, as on phones.
  Widget _buildDataImportExportCard(BuildContext context, {required bool wide}) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final busy = _isExporting || _isImporting;
    final style = OutlinedButton.styleFrom(
      visualDensity: VisualDensity.compact,
      minimumSize: const Size(0, 36),
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
    );

    Widget exportBtn(String label, IconData icon, MadrassaCsvType type) => OutlinedButton.icon(
          style: style,
          onPressed: busy ? null : () => _exportCsv(type),
          icon: Icon(icon, size: 16),
          label: Text(label),
        );

    final exportPane = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
          Text(urdu ? 'CSV میں برآمد کریں' : 'Export to CSV', style: GText.label(c.textSecondary)),
          const SizedBox(height: Gsp.sp2),
          Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
            exportBtn(context.l.exportStudents, GIcons.student, MadrassaCsvType.students),
            exportBtn(context.l.exportDailyLogs, GIcons.attendance, MadrassaCsvType.dailyLogs),
            exportBtn(context.l.exportAuditLog, GIcons.history, MadrassaCsvType.auditLog),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(0, 36),
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
              ),
              onPressed: busy ? null : () => _exportCsv(MadrassaCsvType.unknown),
              icon: const Icon(GIcons.download, size: 16),
              label: Text(context.l.exportAllCsv),
            ),
          ]),
          if (_isExporting) ...[
            const SizedBox(height: Gsp.sp2),
            LinearProgressIndicator(color: c.brand, backgroundColor: c.surfaceSunken),
          ],
      ],
    );

    final importPane = Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(context.l.importCsv, style: GText.label(c.textSecondary).copyWith(fontFamilyFallback: const ['Noori'])),
                    Text(
                      urdu ? 'CSV فائل سے طلباء یا لاگز بحال کریں' : 'Restore students, daily logs or audit records from a CSV file',
                      style: GText.caption(c.textMuted).copyWith(fontFamilyFallback: const ['Noori']),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Gsp.sp3),
              OutlinedButton.icon(
                style: style,
                onPressed: busy ? null : _importCsv,
                icon: _isImporting
                    ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand))
                    : const Icon(GIcons.upload, size: 16),
                label: Text(urdu ? 'فائل چنیں' : 'Choose file'),
              ),
            ],
    );

    return MadrassaCard(
      icon: GIcons.download,
      title: context.l.dataImportExport,
      subtitle: context.l.dataImportExportSubtitle,
      child: wide
          ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: 3, child: exportPane),
              const SizedBox(width: Gsp.sp4),
              Expanded(
                flex: 2,
                child: Container(
                  padding: const EdgeInsetsDirectional.only(start: Gsp.sp4),
                  decoration: BoxDecoration(border: BorderDirectional(start: BorderSide(color: c.border))),
                  child: importPane,
                ),
              ),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              exportPane,
              const SizedBox(height: Gsp.sp3),
              Divider(height: 1, color: c.border),
              const SizedBox(height: Gsp.sp3),
              importPane,
            ]),
    );
  }

  /// [twoCol]: the five amounts as a two-column grid with the sum check in the
  /// sixth cell; otherwise one column with the check at the foot (phones).
  Widget _buildDeductionsCard(BuildContext context, {required bool twoCol}) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final bool isFeeEnabled = LocalStorageService.isMadrassaFeeEnabled(widget.branchId);

    double v(TextEditingController ctrl) => double.tryParse(ctrl.text.trim()) ?? 0;
    final base = v(_baseFeeController);
    final sum = v(_ptmDeductionController) + v(_msgDeductionController) + v(_maxAttDeductionController) + v(_maxUniDeductionController);
    final balanced = sum == base;

    Widget field(String label, TextEditingController ctrl, String? error, VoidCallback clearError) => _textField(
          context,
          label,
          ctrl,
          isRequired: true,
          errorText: error,
          onChanged: (_) => setState(() {
            if (error != null) clearError();
          }),
        );

    final baseF = field(context.l.baseFee, _baseFeeController, _baseFeeError, () => _baseFeeError = null);
    final ptmF = field(context.l.ptmDeduction, _ptmDeductionController, _ptmDeductionError, () => _ptmDeductionError = null);
    final msgF = field(context.l.messageDeduction, _msgDeductionController, _msgDeductionError, () => _msgDeductionError = null);
    final attF = field(context.l.maxAttSavings, _maxAttDeductionController, _maxAttDeductionError, () => _maxAttDeductionError = null);
    final uniF = field(context.l.maxUniSavings, _maxUniDeductionController, _maxUniDeductionError, () => _maxUniDeductionError = null);

    Widget pair(Widget a, Widget b) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: a),
          const SizedBox(width: Gsp.sp3),
          Expanded(child: b),
        ]);

    final sumCheck = Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      constraints: const BoxConstraints(minHeight: 40),
      decoration: BoxDecoration(
        color: (balanced ? c.success : c.warning).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(children: [
        Icon(balanced ? GIcons.checkCircle : GIcons.warning, size: 15, color: balanced ? c.success : c.warning),
        const SizedBox(width: Gsp.sp2),
        Expanded(
          child: Text(
            urdu
                ? 'کٹوتیوں کا مجموعہ ${sum.toStringAsFixed(0)} — بنیادی فیس ${base.toStringAsFixed(0)} کے برابر ہونا چاہیے'
                : 'Deductions add up to ${sum.toStringAsFixed(0)}; they must equal the base ${base.toStringAsFixed(0)}',
            style: GText.caption(balanced ? c.success : c.warning).copyWith(fontWeight: FontWeight.w600, fontFamilyFallback: const ['Noori']),
          ),
        ),
      ]),
    );

    return MadrassaCard(
      icon: GIcons.fees,
      tone: isFeeEnabled ? null : c.warning,
      title: context.l.deductionParams,
      subtitle: isFeeEnabled
          ? (urdu ? 'واجبات کے حساب کے قواعد' : 'Rules for calculating pro-rated dues')
          : (urdu ? 'برانچ کی سہولیات میں فیس بند ہے' : 'Fees are turned off in Branch Facilities'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!isFeeEnabled) ...[
            Text(
              'Money Factor is disabled for this branch in Branch Facilities. Fee dues and deduction savings are turned off and hidden across all Parent, Teacher, and Principal screens.',
              style: GText.caption(c.textSecondary),
            ),
            const SizedBox(height: Gsp.sp3),
          ],
          if (twoCol)
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              pair(baseF, ptmF),
              const SizedBox(height: Gsp.sp3),
              pair(msgF, attF),
              const SizedBox(height: Gsp.sp3),
              pair(
                uniF,
                // Sum check sits beside the last field, level with its input box.
                isFeeEnabled
                    ? Padding(padding: const EdgeInsets.only(top: 20), child: sumCheck)
                    : const SizedBox.shrink(),
              ),
            ])
          else
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              baseF,
              const SizedBox(height: Gsp.sp3),
              ptmF,
              const SizedBox(height: Gsp.sp3),
              msgF,
              const SizedBox(height: Gsp.sp3),
              attF,
              const SizedBox(height: Gsp.sp3),
              uniF,
              if (isFeeEnabled) ...[
                const SizedBox(height: Gsp.sp3),
                sumCheck,
              ],
            ]),
        ],
      ),
    );
  }

  InputDecoration _inputDecoration(BuildContext context, {String? errorText}) {
    final c = context.comfort;
    OutlineInputBorder b(Color color, [double w = 1]) =>
        OutlineInputBorder(borderRadius: MadrassaErp.radius, borderSide: BorderSide(color: color, width: w));
    return InputDecoration(
      isDense: true,
      errorText: errorText,
      contentPadding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 10),
      border: b(c.border),
      enabledBorder: b(errorText != null ? c.danger : c.border),
      focusedBorder: b(c.brand, 1.5),
      filled: true,
      fillColor: c.surfaceSunken,
    );
  }

  Widget _fieldLabel(BuildContext context, String label, {bool isRequired = false}) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsetsDirectional.only(bottom: 4),
      child: Text.rich(
        TextSpan(children: [
          TextSpan(text: label, style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600, fontFamilyFallback: const ['Noori'])),
          if (isRequired) TextSpan(text: ' *', style: GText.caption(c.danger).copyWith(fontWeight: FontWeight.w700)),
        ]),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _textField(
    BuildContext context,
    String label,
    TextEditingController controller, {
    String? errorText,
    bool isRequired = false,
    ValueChanged<String>? onChanged,
  }) {
    final c = context.comfort;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _fieldLabel(context, label, isRequired: isRequired),
        TextFormField(
          controller: controller,
          keyboardType: TextInputType.number,
          onChanged: onChanged,
          style: GText.body2(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          decoration: _inputDecoration(context, errorText: errorText),
        ),
      ],
    );
  }

  Widget _dropdownField(
    BuildContext context,
    String label,
    int value,
    List<int> items,
    ValueChanged<int?> onChanged, {
    bool isMonth = false,
    bool isPtmDay = false,
  }) {
    final c = context.comfort;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _fieldLabel(context, label),
        DropdownButtonFormField<int>(
          // Keyed by value: the saved settings load after the first frame, and
          // initialValue alone would keep showing the old choice.
          key: ValueKey('$label-$value'),
          initialValue: items.contains(value) ? value : items.first,
          isExpanded: true,
          isDense: true,
          dropdownColor: c.surface,
          items: items.map((i) {
            String text = '$i';
            if (isMonth) text = DateFormat('MMMM').format(DateTime(2024, i));
            if (isPtmDay) text = i == 0 ? 'Auto (1st Friday)' : 'Day $i';
            return DropdownMenuItem(value: i, child: Text(text, overflow: TextOverflow.ellipsis));
          }).toList(),
          onChanged: onChanged,
          style: GText.body2(c.textPrimary),
          decoration: _inputDecoration(context),
        ),
      ],
    );
  }
}
