import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import '../../../theme/role_theme_provider.dart';
import '../../../widgets/read_only_document_tile.dart';
import '../../../services/image_upload_service.dart';
import '../../../services/local_storage_service.dart';
import '../utils/madrassa_local_storage.dart';
import '../models/madrassa_hifz_progress.dart';
import '../student_fee_ledger.dart';
import '../dialogs/enrollment_dialog.dart';
import '../dialogs/change_student_branch_dialog.dart';
import '../widgets/madrassa_status_menu.dart';
import '../widgets/madrassa_erp.dart';
import 'dart:async';
import '../../../services/sync_service.dart';
import '../../../realtime/realtime_manager.dart';
import '../../../realtime/realtime_events.dart';
import '../madrassa_strings.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons, GText, Gsp;
import '../../../services/photo_thumb_cache.dart';
import '../../../widgets/photo_viewer.dart';

class StudentDetailPage extends StatefulWidget {
  final Map<String, dynamic> studentData;
  final String branchId;
  final bool isAdmin;
  final String username;
  final String role;

  const StudentDetailPage({
    super.key,
    required this.studentData,
    required this.branchId,
    required this.isAdmin,
    required this.username,
    this.role = 'Madrassa Teacher',
  });

  @override
  State<StudentDetailPage> createState() => _StudentDetailPageState();
}

class _StudentDetailPageState extends State<StudentDetailPage> {
  late Map<String, dynamic> _data;

  bool get _effectiveIsAdmin {
    final r = widget.role.toLowerCase().trim();
    return widget.isAdmin ||
        r.contains('admin') ||
        r.contains('chairman') ||
        r.contains('hq') ||
        r.contains('hq manager') ||
        r.contains('hqmanager') ||
        r.contains('hq_manager') ||
        r.contains('ceo') ||
        r.contains('principal') ||
        r.contains('manager') ||
        r.contains('director') ||
        r.contains('supervisor') ||
        r.contains('global');
  }

  bool get _isHQManager {
    final r = widget.role.toLowerCase().trim();
    return r.contains('hqmanager') ||
        r.contains('hq manager') ||
        r.contains('hq_manager') ||
        r == 'hq' ||
        r.contains('admin') ||
        r.contains('superadmin') ||
        r.contains('director') ||
        r.contains('chairman') ||
        r.contains('ceo');
  }

  String get _effectiveBranch => MadrassaLocalStorage.normalizeBranch(widget.branchId);

  @override
  void initState() {
    super.initState();
    _data = Map<String, dynamic>.from(widget.studentData);
  }

  /// Urdu text under [child] falls back to Noori Nastaliq (dialogs are new routes).
  static Widget _urduSafe(Widget child) => Builder(builder: (context) {
        final theme = Theme.of(context);
        return Theme(
          data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
          child: DefaultTextStyle.merge(style: const TextStyle(fontFamilyFallback: ['Noori']), child: child),
        );
      });

  Future<void> _showRevertQaidaDialog(BuildContext context, String studentId) async {
    final studentName = _data['name'] ?? 'Student';
    String selectedLesson = '21';

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (dialogCtx, setDialogState) {
            final isUrdu = ctx.isUrdu;
            final c = dialogCtx.comfort;
            return _urduSafe(AlertDialog(
              backgroundColor: c.surface,
              surfaceTintColor: Colors.transparent,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: c.border)),
              titlePadding: const EdgeInsetsDirectional.fromSTEB(18, 18, 18, 8),
              contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
              actionsPadding: const EdgeInsetsDirectional.fromSTEB(18, 8, 18, 14),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(color: c.warning.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                    child: Icon(Icons.undo_rounded, color: c.warning, size: 18),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      isUrdu ? 'قاعدہ تکمیل منسوخ کریں' : 'Revert Qaida Completion',
                      style: ctx.urduStyle(style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: c.textPrimary)),
                    ),
                  ),
                ],
              ),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isUrdu
                          ? 'کیا آپ $studentName کے لیے قاعدہ کی تکمیل منسوخ کرنا چاہتے ہیں؟ موجودہ تختی / سبق منتخب کریں:'
                          : 'Revert accidental Qaida completion for $studentName. Select current lesson to resume from:',
                      style: ctx.urduStyle(style: TextStyle(fontSize: 13, color: c.textSecondary)),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      isUrdu ? 'سبق / تختی:' : 'Qaida Lesson (1–21):',
                      style: ctx.urduStyle(style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.textMuted)),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: c.surfaceSunken,
                        border: Border.all(color: c.border),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: selectedLesson,
                          isExpanded: true,
                          dropdownColor: c.surface,
                          items: [
                            for (int i = 21; i >= 1; i--)
                              DropdownMenuItem<String>(
                                value: '$i',
                                child: Text(
                                  isUrdu ? 'سبق $i (تختی $i)' : 'Lesson $i',
                                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: c.textPrimary),
                                ),
                              ),
                          ],
                          onChanged: (val) {
                            if (val != null) {
                              setDialogState(() {
                                selectedLesson = val;
                              });
                            }
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                OutlinedButton(
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 36)),
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(isUrdu ? 'منسوخ' : 'Cancel'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(0, 36),
                    backgroundColor: c.warning,
                    foregroundColor: c.onBrand,
                  ),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(isUrdu ? 'منسوخ اور محفوظ کریں' : 'Revert & Save'),
                ),
              ],
            ));
          },
        );
      },
    );

    if (confirm == true) {
      final studentCache = MadrassaLocalStorage.getStudentCached(_effectiveBranch, studentId) ?? Map<String, dynamic>.from(_data);
      studentCache['qaidaCompleted'] = false;
      studentCache['qaidaSabak'] = selectedLesson;
      studentCache['lastUpdatedAt'] = DateTime.now().toIso8601String();

      final auditList = List<Map<String, dynamic>>.from(
        (studentCache['auditLog'] as List? ?? []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
      );
      auditList.add({
        'status': studentCache['status'] ?? 'active',
        'type': 'qaida_reverted',
        'date': DateTime.now().toIso8601String(),
        'reason': 'Reverted Qaida completion to Lesson $selectedLesson',
      });
      studentCache['auditLog'] = auditList;

      await MadrassaLocalStorage.cacheStudent(_effectiveBranch, studentId, studentCache);

      setState(() {
        _data['qaidaCompleted'] = false;
        _data['qaidaSabak'] = selectedLesson;
      });

      // Broadcast LAN
      try {
        final payload = RealtimeEvents.payload(
          type: RealtimeEvents.saveMadrassaStudent,
          data: {
            ...studentCache,
            'studentId': studentId,
          },
          branchId: _effectiveBranch,
        );
        RealtimeManager().sendMessage(payload);
      } catch (e) {
        debugPrint('[StudentDetailPage] LAN broadcast error: $e');
      }

      // Enqueue sync & upload
      try {
        await LocalStorageService.enqueueSync({
          'type': 'save_madrassa_student',
          'branchId': _effectiveBranch,
          'studentId': studentId,
          'data': studentCache,
        });
        unawaited(SyncService().triggerUpload());
      } catch (e) {
        debugPrint('[StudentDetailPage] enqueueSync error: $e');
      }

      await MadrassaAuditService.logAction(
        branchId: _effectiveBranch,
        editor: widget.username,
        role: widget.role,
        type: 'qaida_reverted',
        message: 'Reverted Qaida completion for $studentName to Lesson $selectedLesson by ${widget.username} (${widget.role}).',
        studentId: studentId,
        studentName: studentName,
      );

      if (context.mounted) {
        AppToast.showSnackBar(context,
          SnackBar(
            content: Text(
              context.isUrdu
                  ? '$studentName کے لیے قاعدہ تکمیل منسوخ ہو گئی (سبق $selectedLesson)'
                  : 'Qaida completion reverted for $studentName to Lesson $selectedLesson',
            ),
            backgroundColor: context.comfort.warning,
          ),
        );
      }
    }
  }

  DateTime _parseDate(dynamic val) {
    if (val is Timestamp) return val.toDate();
    if (val is String) return DateTime.tryParse(val) ?? DateTime.now();
    return DateTime.now();
  }

  bool _photoBusy = false;

  /// Takes / picks a new photo and saves it the same way as the daily log and
  /// student list do (cache, LAN, upload queue). Only the photo fields change.
  Future<void> _changePhoto(String studentId) async {
    final source = await GmwfPhotoSource.pick(context, title: context.isUrdu ? 'طالب علم کی تصویر' : 'Update student photo', urdu: context.isUrdu);
    if (source == null || !mounted) return;
    setState(() => _photoBusy = true);
    try {
      final b64 = await ImageUploadService.pickAndProcessImage(source: source);
      if (b64 == null || b64.isEmpty) return;
      final student = MadrassaLocalStorage.getStudentCached(_effectiveBranch, studentId) ?? <String, dynamic>{..._data, 'id': studentId};
      student['photoUrl'] = b64;
      student['photoBase64'] = b64;
      student['studentPhotoBase64'] = b64;
      await MadrassaLocalStorage.cacheStudent(_effectiveBranch, studentId, student);
      try {
        RealtimeManager().sendMessage(RealtimeEvents.payload(
          type: RealtimeEvents.saveMadrassaStudent,
          data: student,
          branchId: _effectiveBranch,
        ));
      } catch (_) {}
      await LocalStorageService.enqueueSync({
        'type': 'save_madrassa_student',
        'branchId': _effectiveBranch,
        'studentId': studentId,
        'data': student,
      });
      unawaited(SyncService().triggerUpload());
      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(content: Text(context.isUrdu ? 'تصویر محفوظ ہو گئی' : 'Photo saved'), backgroundColor: context.comfort.brand));
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(content: Text('Photo not saved: $e'), backgroundColor: context.comfort.danger));
      }
    } finally {
      if (mounted) setState(() => _photoBusy = false);
    }
  }

  Widget _buildAvatarFallback(String? name) {
    final c = context.comfort;
    final n = name ?? '';
    return Container(
      color: c.brandSoft,
      alignment: Alignment.center,
      child: (n.isEmpty || MadrassaErp.isUrduText(n))
          ? Icon(Icons.person_rounded, size: 30, color: c.brand)
          : Text(n[0].toUpperCase(), style: TextStyle(color: c.brand, fontSize: 24, fontWeight: FontWeight.bold)),
    );
  }

  /// One label · value line inside an info card (dense, wraps long values).
  Widget _buildDetailRow(IconData icon, String label, String value) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: c.textMuted),
          const SizedBox(width: 10),
          Expanded(
            flex: 5,
            child: Text(label, style: GText.body2(c.textMuted).copyWith(fontFamilyFallback: const ['Noori'])),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 6,
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: GText.label(c.textPrimary).copyWith(fontFamilyFallback: const ['Noori']),
            ),
          ),
        ],
      ),
    );
  }

  static String _titleStatus(String s) => s.replaceAll('_', ' ').split(' ').where((w) => w.isNotEmpty).map((w) => '${w[0].toUpperCase()}${w.substring(1)}').join(' ');

  Widget _statusPill(String status) {
    final c = context.comfort;
    final Color tone;
    switch (status) {
      case 'active':
        tone = c.success;
        break;
      case 'hifz_completed':
        tone = c.brand;
        break;
      case 'nazra_completed':
        tone = c.info;
        break;
      case 'archived':
        tone = c.warning;
        break;
      case 'left':
      case 'dropped':
      case 'dropped_out':
        tone = c.danger;
        break;
      default:
        tone = c.textMuted;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
      child: Text(
        _titleStatus(status),
        style: GText.caption(tone).copyWith(fontWeight: FontWeight.w700),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final studentId = _data['id']?.toString() ?? '';
    if (!Hive.isBoxOpen(LocalStorageService.madrassaStudentsBox)) {
      return FutureBuilder<Box>(
        future: LocalStorageService.ensureBoxOpen(LocalStorageService.madrassaStudentsBox),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return Scaffold(
              backgroundColor: context.comfort.background,
              body: Center(child: CircularProgressIndicator(color: context.comfort.brand)),
            );
          }
          return _buildDetailPageWithBox(context, snapshot.data!, studentId);
        },
      );
    }
    return _buildDetailPageWithBox(context, Hive.box(LocalStorageService.madrassaStudentsBox), studentId);
  }

  Widget _buildDetailPageWithBox(BuildContext context, Box studentsBox, String studentId) {
    return ValueListenableBuilder(
      valueListenable: studentsBox.listenable(),
      builder: (context, Box box, _) {
        final cached = MadrassaLocalStorage.getStudentCached(_effectiveBranch, studentId);
        if (cached != null) {
          _data = {'id': studentId, ...cached};
        }

        final name = (_data['name'] ?? 'Student').toString();
        final rollNumber = (_data['rollNumber'] ?? '?').toString();
        final className = _data['class'] ?? 'Hifz';
        final photoUrl = (_data['photoUrl'] ??
                _data['photo_url'] ??
                _data['photoBase64'] ??
                _data['studentPhotoBase64'] ??
                _data['avatarUrl'] ??
                _data['imageUrl'] ??
                _data['profileImage'])
            ?.toString();
        final status = (_data['status'] ?? 'active').toString();

        final isNazra = (_data['isNazra'] == true) ||
            (_data['program']?.toString().toLowerCase() == 'nazra') ||
            (_data['class']?.toString().toLowerCase() == 'nazra') ||
            LocalStorageService.isMadrassaNazraOnly(_effectiveBranch);
        // Lines here = every day's new lines in the log; total = before joining + here
        // ("Hifz completed" = all 8,640). MadrassaHifzProgress, not the running counter.
        final currentLines = MadrassaHifzProgress.hereOf(_data);
        final prevLines = isNazra ? 0 : MadrassaHifzProgress.linesBefore(_data);
        final totalLines = isNazra
            ? currentLines
            : MadrassaHifzProgress.total(_data, currentLines);
        const maxLines = MadrassaHifzProgress.fullLines;
        final pct = ((totalLines / maxLines) * 100).clamp(0.0, 100.0).toStringAsFixed(1);
        final isQaidaComp = _data['qaidaCompleted'] == true || _data['qaidaSabak'] == 'completed';
        final qaidaLesson = int.tryParse(_data['qaidaSabak']?.toString() ?? '1') ?? 1;

        final String? bFormUrl = _data['bFormUrl'] ?? _data['bFormBase64'];
        final String? guardianCnicUrl = _data['guardianCnicUrl'] ?? _data['guardianCnicBase64'];
        final String? hifzCertificateUrl = _data['hifzCertificateUrl'] ?? _data['hifzCertificateBase64'];

        final c = context.comfort;
        final narrow = MadrassaErp.narrow(context);
        final progressColor = isNazra && isQaidaComp ? c.success : c.brand;

        void openLedger() {
          final feeVal = double.tryParse(_data['monthlyFee']?.toString() ?? '0') ?? 0.0;
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => StudentFeeLedgerScreen(
                branchId: _effectiveBranch,
                studentId: studentId,
                studentName: name,
                fatherName: _data['fatherName']?.toString(),
                rollNumber: rollNumber,
                monthlyFee: feeVal,
              ),
            ),
          );
        }

        void openEdit() => showAddStudentDialog(
              context,
              _effectiveBranch,
              student: _data,
              username: widget.username,
              role: widget.role,
            );

        void openBranchChange() => showChangeStudentBranchDialog(
              context,
              student: _data,
              currentBranch: _effectiveBranch,
              username: widget.username,
              role: widget.role,
              onTransferred: () {
                Navigator.pop(context);
              },
            );

        // Photo: tap = full size with "Change photo"; no photo = pick one.
        // Small copy from PhotoThumbCache; the full photo only in the viewer.
        final photo = photoUrl?.trim();
        final hasPhoto = PhotoThumbCache.isPhoto(photo);
        final avatar = Tooltip(
          message: hasPhoto ? (context.isUrdu ? 'تصویر دیکھیں' : 'View photo') : (context.isUrdu ? 'تصویر لگائیں' : 'Add photo'),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: _photoBusy
                ? null
                : () => hasPhoto
                    ? GmwfPhotoViewer.show(context,
                        source: photo!, title: name, subtitle: 'Roll # $rollNumber', urdu: context.isUrdu, onChange: () => _changePhoto(studentId))
                    : _changePhoto(studentId),
            child: SizedBox(
              width: 76,
              height: 76,
              child: Stack(children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: c.border, width: 2)),
                  child: ClipOval(
                    child: _photoBusy
                        ? Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)))
                        : hasPhoto
                            ? PhotoThumb(source: photo!, size: 72, placeholder: _buildAvatarFallback(name))
                            : SizedBox(width: 72, height: 72, child: _buildAvatarFallback(name)),
                  ),
                ),
                PositionedDirectional(
                  end: 0,
                  bottom: 0,
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(color: c.brand, shape: BoxShape.circle, border: Border.all(color: c.surface, width: 2)),
                    child: Icon(hasPhoto ? GIcons.edit : GIcons.add, size: 14, color: c.onBrand),
                  ),
                ),
              ]),
            ),
          ),
        );
        // Progress card body
        final Widget progressBody;
        if (isNazra) {
          progressBody = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(color: progressColor.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
                child: Text(
                  isQaidaComp ? 'قاعدہ مکمل' : 'سبق نمبر $qaidaLesson / ۲۱',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: progressColor, fontFamilyFallback: const ['Noori']),
                ),
              ),
              const Spacer(),
              Text(
                isQaidaComp ? '100%' : '${((qaidaLesson / 21) * 100).clamp(0, 100).toStringAsFixed(0)}%',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: progressColor),
              ),
            ]),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: isQaidaComp ? 1.0 : (qaidaLesson / 21).clamp(0.0, 1.0),
                backgroundColor: c.surfaceSunken,
                valueColor: AlwaysStoppedAnimation<Color>(progressColor),
                minHeight: 8,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(
                    'Qaida Status: ${isQaidaComp ? "Completed / مکمل" : "Lesson $qaidaLesson of 21"}',
                    style: TextStyle(fontSize: 12, color: c.textMuted, fontFamilyFallback: const ['Noori']),
                  ),
                  if (isQaidaComp) ...[
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        minimumSize: const Size(0, 28),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        foregroundColor: c.warning,
                        side: BorderSide(color: c.warning.withValues(alpha: 0.5)),
                      ),
                      onPressed: () => _showRevertQaidaDialog(context, studentId),
                      icon: const Icon(Icons.undo_rounded, size: 14),
                      label: const Text('Revert', style: TextStyle(fontSize: 11)),
                    ),
                  ],
                ]),
                Text('Nazra Sabak: $currentLines lines', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.textPrimary)),
              ],
            ),
          ]);
        } else {
          progressBody = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Text('$totalLines of $maxLines lines', style: GText.label(c.textSecondary)),
              const Spacer(),
              Text('$pct%', style: GText.h3(progressColor)),
            ]),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: (totalLines / maxLines).clamp(0.0, 1.0),
                backgroundColor: c.surfaceSunken,
                valueColor: AlwaysStoppedAnimation<Color>(progressColor),
                minHeight: 8,
              ),
            ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: MadrassaMetric(label: 'Current', value: '$currentLines lines')),
              const SizedBox(width: 8),
              Expanded(child: MadrassaMetric(label: 'Prior Hifz', value: '$prevLines lines')),
              const SizedBox(width: 8),
              Expanded(child: MadrassaMetric(label: 'Total', value: '$totalLines / $maxLines')),
            ]),
          ]);
        }

        final personal = MadrassaCard(
          icon: Icons.person_outline_rounded,
          title: 'Student Personal Details',
          child: Column(children: [
            _buildDetailRow(
              Icons.credit_card_rounded,
              'Student CNIC / B-Form #',
              _data['studentCnic']?.toString().isNotEmpty == true ? _data['studentCnic'].toString() : 'Not Provided',
            ),
            _buildDetailRow(Icons.category_rounded, 'Program / Class', isNazra ? 'Nazra (ناظرہ قرآن)' : 'Hifz (حفظ قرآن)'),
            _buildDetailRow(
              Icons.schedule_rounded,
              'Shift / Session',
              (_data['session']?.toString().toLowerCase() == 'evening')
                  ? 'Evening Shift'
                  : (_data['session']?.toString().toLowerCase() == 'night')
                      ? 'Night Shift'
                      : 'Morning Shift',
            ),
            _buildDetailRow(
              Icons.person_rounded,
              'Gender',
              (_data['gender']?.toString().toLowerCase() == 'female' || _data['gender']?.toString().toLowerCase() == 'girl')
                  ? 'Girl (Female)'
                  : 'Boy (Male)',
            ),
            _buildDetailRow(
              Icons.calendar_today_rounded,
              'Join Date',
              _data['joinDate'] != null ? DateFormat('dd MMMM yyyy').format(_parseDate(_data['joinDate'])) : 'Not Provided',
            ),
            if (_data['hasPrevMadrassa'] == true && !isNazra)
              _buildDetailRow(Icons.school_outlined, 'Previous Madrassa', (_data['prevMadrassaName'] ?? 'Not Provided').toString()),
          ]),
        );

        final guardian = MadrassaCard(
          icon: Icons.family_restroom_rounded,
          title: 'Guardian / Parent Details',
          child: Column(children: [
            _buildDetailRow(Icons.badge_outlined, 'Guardian Name', (_data['guardianName'] ?? 'Not Provided').toString()),
            _buildDetailRow(Icons.credit_card_outlined, 'Guardian CNIC', (_data['guardianCnic'] ?? 'Not Provided').toString()),
            _buildDetailRow(Icons.phone_outlined, 'Contact Phone', (_data['contactPhone'] ?? _data['phone'] ?? 'Not Provided').toString()),
          ]),
        );

        final documents = MadrassaCard(
          icon: Icons.folder_shared_outlined,
          title: 'Student & Guardian Documents',
          trailing: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(20)),
            child: Text('Read Only', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: c.textMuted)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ReadOnlyDocumentTile(label: 'Guardian CNIC Document', icon: Icons.badge_outlined, documentUri: guardianCnicUrl),
            const SizedBox(height: 8),
            ReadOnlyDocumentTile(label: 'B-Form / Birth Certificate', icon: Icons.assignment_ind_outlined, documentUri: bFormUrl),
            if (hifzCertificateUrl != null && hifzCertificateUrl.isNotEmpty) ...[
              const SizedBox(height: 8),
              ReadOnlyDocumentTile(
                label: 'Certificate of Hifz Completion',
                icon: Icons.workspace_premium_outlined,
                documentUri: hifzCertificateUrl,
              ),
            ],
          ]),
        );

        const gap = SizedBox(height: 12, width: 12);
        return _urduSafe(Scaffold(
          backgroundColor: c.background,
          appBar: AppBar(
            backgroundColor: c.surface,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            toolbarHeight: 52,
            shape: Border(bottom: BorderSide(color: c.border, width: 1)),
            leading: IconButton(
              icon: Icon(Icons.arrow_back_rounded, color: c.textPrimary),
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              onPressed: () => Navigator.pop(context),
            ),
            titleSpacing: 0,
            title: MadrassaUrduAwareText(name, color: c.textPrimary, size: 16),
            actions: [
              if (!narrow) ...[
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 34)),
                  onPressed: openLedger,
                  icon: const Icon(Icons.receipt_long_rounded, size: 16),
                  label: const Text('Fee Ledger'),
                ),
                const SizedBox(width: 6),
                FilledButton.icon(
                  style: FilledButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 34)),
                  onPressed: openEdit,
                  icon: const Icon(Icons.edit_rounded, size: 16),
                  label: const Text('Edit'),
                ),
                if (_isHQManager) ...[
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 34)),
                    onPressed: openBranchChange,
                    icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                    label: Text(context.isUrdu ? 'برانچ تبدیل' : 'Change Branch'),
                  ),
                ],
              ] else ...[
                IconButton(
                  icon: Icon(Icons.receipt_long_rounded, color: c.textSecondary),
                  tooltip: 'Student Fee Ledger & Receipts',
                  onPressed: openLedger,
                ),
                IconButton(
                  icon: Icon(Icons.edit_rounded, color: c.brand),
                  tooltip: 'Edit Student Details',
                  onPressed: openEdit,
                ),
                if (_isHQManager)
                  IconButton(
                    icon: Icon(Icons.swap_horiz_rounded, color: c.textSecondary),
                    tooltip: context.isUrdu ? 'طالب علم کی برانچ تبدیل کریں' : 'Change Student Branch',
                    onPressed: openBranchChange,
                  ),
              ],
              StatusActionMenu(
                student: _data,
                branchId: _effectiveBranch,
                isAdmin: _effectiveIsAdmin,
                t: RoleThemeScope.dataOf(context),
                username: widget.username,
                role: widget.role,
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: SingleChildScrollView(
            padding: EdgeInsets.all(narrow ? 12 : 20),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 980),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Identity
                    MadrassaCard(
                      child: Row(
                        children: [
                          avatar,
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                MadrassaUrduAwareText(name, color: c.textPrimary, size: 18),
                                const SizedBox(height: 4),
                                Text(
                                  'Roll # $rollNumber  ·  Class: $className',
                                  style: GText.body2(c.textMuted).copyWith(fontFamilyFallback: const ['Noori']),
                                ),
                                const SizedBox(height: 6),
                                _statusPill(status),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    gap,
                    MadrassaCard(
                      icon: isNazra ? Icons.auto_stories_rounded : Icons.menu_book_rounded,
                      title: isNazra ? 'Qaida & Nazra Progress' : 'Memorization Progress',
                      child: progressBody,
                    ),
                    gap,
                    if (narrow) ...[
                      personal,
                      gap,
                      guardian,
                    ] else
                      IntrinsicHeight(
                        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Expanded(child: personal),
                          gap,
                          Expanded(child: guardian),
                        ]),
                      ),
                    gap,
                    documents,
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ),
          ),
        ));
      },
    );
  }
}
