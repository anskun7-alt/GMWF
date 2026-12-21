import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf/widgets/gmwf_notify.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import '../madrassa_strings.dart';
import '../../../theme/app_theme.dart';
import '../dialogs/enrollment_dialog.dart';
import '../dialogs/change_student_branch_dialog.dart';
import '../utils/madrassa_local_storage.dart';
import '../../../widgets/media_upload_tile.dart';
import '../../../realtime/realtime_manager.dart';
import '../../../realtime/realtime_events.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/sync_service.dart';
import 'dart:async';

/// The student's status in one spelling: lower case, "dropped_out" = "dropped", none = active.
String _statusOf(Map<String, dynamic> s) {
  final v = (s['status'] ?? '').toString().trim().toLowerCase();
  if (v.isEmpty || v == 'null') return 'active';
  if (v == 'dropped_out') return 'dropped';
  return v;
}

/// Urdu text inside a dialog / menu route falls back to Noori Nastaliq.
Widget _urduSafe(Widget child) => Builder(builder: (context) {
      final theme = Theme.of(context);
      return Theme(
        data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
        child: DefaultTextStyle.merge(style: const TextStyle(fontFamilyFallback: ['Noori']), child: child),
      );
    });

/// A small tinted icon square for dialog titles and menu rows.
Widget _toneIcon(IconData icon, Color tone, {double size = 16}) => Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
      child: Icon(icon, size: size, color: tone),
    );

class StatusActionMenu extends StatelessWidget {
  final dynamic student;
  final String branchId;
  final bool isAdmin;
  final RoleThemeData t;
  final String username;
  final String role;
  final VoidCallback? onStudentDeleted;

  const StatusActionMenu({
    super.key,
    required this.student,
    required this.branchId,
    required this.isAdmin,
    required this.t,
    required this.username,
    required this.role,
    this.onStudentDeleted,
  });

  Map<String, dynamic> _getStudentData() {
    if (student is DocumentSnapshot) {
      return _asStringMap((student as DocumentSnapshot).data()) ?? <String, dynamic>{};
    } else {
      return _asStringMap(student) ?? <String, dynamic>{};
    }
  }

  Future<void> _updateStatus(BuildContext context, String newStatus) async {
    final c = context.comfort;
    final sData = _getStudentData();
    final studentId = student is DocumentSnapshot ? (student as DocumentSnapshot).id : (student as Map)['id'].toString();
    final currentStatus = _statusOf(sData);
    if (newStatus == currentStatus) return;

    String statusLabelEn = '';
    if (newStatus == 'active') {
      statusLabelEn = context.l.statusActive;
    } else if (newStatus == 'archived') {
      statusLabelEn = context.l.statusArchived;
    } else if (newStatus == 'hifz_completed') {
      statusLabelEn = context.l.statusHifzCompleted;
    } else if (newStatus == 'nazra_completed') {
      statusLabelEn = context.l.statusNazraCompleted;
    } else if (newStatus == 'left') {
      statusLabelEn = context.l.statusLeft;
    } else if (newStatus == 'dropped') {
      statusLabelEn = context.isUrdu ? 'خارج' : 'Dropped Out';
    }

    // Statuses that carry their own event date, and the Firestore field it's stored in
    const dateFieldForStatus = {
      'archived': 'archivedDate',
      'hifz_completed': 'hifzCompletionDate',
      'nazra_completed': 'nazraCompletionDate',
      'left': 'leftDate',
      'dropped': 'droppedDate',
    };
    final isUnarchive = newStatus == 'active';
    final requiresDate = dateFieldForStatus.containsKey(newStatus);
    final dateFieldName = dateFieldForStatus[newStatus];

    String dialogTitle;
    if (isUnarchive) {
      dialogTitle = context.l.unarchiveStudent;
    } else if (newStatus == 'hifz_completed') {
      dialogTitle = context.isUrdu ? 'حفظ کی تکمیل' : 'Mark Hifz Completed';
    } else if (newStatus == 'nazra_completed') {
      dialogTitle = context.l.markNazraCompleted;
    } else if (newStatus == 'left') {
      dialogTitle = context.isUrdu ? 'طالب علم چھوڑ گیا' : 'Mark as Left';
    } else if (newStatus == 'dropped') {
      dialogTitle = context.isUrdu ? 'طالب علم خارج' : 'Mark as Dropped Out';
    } else {
      dialogTitle = context.l.archiveStudent;
    }

    Color confirmColor;
    IconData titleIcon;
    if (isUnarchive) {
      confirmColor = c.success;
      titleIcon = Icons.check_circle_rounded;
    } else if (newStatus == 'hifz_completed') {
      confirmColor = c.brand;
      titleIcon = Icons.workspace_premium_rounded;
    } else if (newStatus == 'nazra_completed') {
      confirmColor = c.info;
      titleIcon = Icons.menu_book_rounded;
    } else if (newStatus == 'left') {
      confirmColor = c.danger;
      titleIcon = Icons.exit_to_app_rounded;
    } else if (newStatus == 'dropped') {
      confirmColor = c.danger;
      titleIcon = Icons.person_off_rounded;
    } else {
      confirmColor = c.warning;
      titleIcon = Icons.archive_rounded;
    }

    final reasonCtrl = TextEditingController();
    // Required statuses default to today; unarchive starts empty (optional, opt-in)
    DateTime? selectedDate = requiresDate ? DateTime.now() : null;
    String? hifzCertBase64 = sData['hifzCertificateUrl'] ?? sData['hifzCertificateBase64'];
    String? nazraCertBase64 = sData['nazraCertificateUrl'] ?? sData['nazraCertificateBase64'];

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDs) {
          final c = ctx.comfort;
          return _urduSafe(GmwfDialog(
            icon: titleIcon,
            tone: confirmColor,
            title: dialogTitle,
            maxWidth: 480,
            onClose: () => Navigator.pop(ctx, false),
            body: SizedBox(
              child: SizedBox(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.l.confirmAction.replaceAll('{action}', statusLabelEn).replaceAll('{name}', sData['name'] ?? ''),
                      style: context.urduStyle(style: TextStyle(fontSize: 13, color: c.textSecondary)),
                    ),
                    if (requiresDate || isUnarchive) ...[
                      const SizedBox(height: 14),
                      Text(
                        isUnarchive
                            ? (ctx.isUrdu ? 'دوبارہ فعال ہونے کی تاریخ (اختیاری)' : 'Reactivation Date (optional)')
                            : (ctx.isUrdu ? 'واقعہ کی تاریخ' : 'Event Date'),
                        style: context.urduStyle(style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.textMuted)),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () async {
                                final picked = await showGmwfDatePicker(
                                  context: ctx,
                                  initialDate: selectedDate ?? DateTime.now(),
                                  firstDate: DateTime(2000),
                                  lastDate: DateTime.now(),
                                );
                                if (picked != null) {
                                  setDs(() => selectedDate = picked);
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                decoration: BoxDecoration(
                                  color: c.surfaceSunken,
                                  border: Border.all(color: c.border),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Row(
                                  children: [
                                    Icon(Icons.calendar_today_outlined, size: 16, color: c.brand),
                                    const SizedBox(width: 10),
                                    Text(
                                      selectedDate != null
                                          ? DateFormat('dd-MM-yyyy').format(selectedDate!)
                                          : (ctx.isUrdu ? 'کوئی تاریخ منتخب نہیں' : 'No date selected'),
                                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.textPrimary),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          // Only unarchive can clear back to "no date" — required statuses always keep one
                          if (isUnarchive && selectedDate != null) ...[
                            const SizedBox(width: 6),
                            IconButton(
                              icon: Icon(Icons.clear, size: 18, color: c.textMuted),
                              tooltip: 'Clear',
                              visualDensity: VisualDensity.compact,
                              onPressed: () => setDs(() => selectedDate = null),
                            ),
                          ],
                        ],
                      ),
                    ],
                    if (newStatus == 'hifz_completed') ...[
                      const SizedBox(height: 14),
                      MediaUploadTile(
                        label: 'Certificate of Hifz Completion',
                        icon: Icons.workspace_premium_outlined,
                        initialValue: hifzCertBase64,
                        isDocument: true,
                        onChanged: (val) => setDs(() => hifzCertBase64 = val),
                      ),
                    ],
                    if (newStatus == 'nazra_completed') ...[
                      const SizedBox(height: 14),
                      MediaUploadTile(
                        label: context.l.nazraCertificate,
                        icon: Icons.menu_book_rounded,
                        initialValue: nazraCertBase64,
                        isDocument: true,
                        onChanged: (val) => setDs(() => nazraCertBase64 = val),
                      ),
                    ],
                    const SizedBox(height: 14),
                    TextField(
                      controller: reasonCtrl,
                      style: TextStyle(fontSize: 13, color: c.textPrimary),
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: 'Custom Reason / Additional Notes',
                        hintText: 'e.g. Moved to another city',
                        prefixIcon: Icon(Icons.comment, size: 18, color: c.textMuted),
                        filled: true,
                        fillColor: c.surfaceSunken,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: c.border)),
                        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: c.border)),
                        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: c.brand, width: 1.5)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(context.l.cancel, style: context.urduStyle())),
              GmwfPrimaryButton(
                label: context.l.confirm,
                danger: newStatus == 'left' || newStatus == 'dropped',
                onPressed: () => Navigator.pop(ctx, true),
              ),
            ],
          ));
        },
      ),
    );

    if (confirm == true) {
      final now = Timestamp.now();
      final customReason = reasonCtrl.text.trim();
      String baseReason = statusLabelEn;
      if (requiresDate && selectedDate != null) {
        baseReason = '$statusLabelEn on ${DateFormat('dd-MM-yyyy').format(selectedDate!)}';
      }
      final finalReason = customReason.isEmpty ? baseReason : '$baseReason: $customReason';

      final updates = <String, dynamic>{
        'status': newStatus,
        'batch': newStatus,
        if (newStatus == 'hifz_completed' && hifzCertBase64 != null) ...{
          'hifzCertificateUrl': hifzCertBase64,
          'hifzCertificateBase64': hifzCertBase64,
        },
        if (newStatus == 'nazra_completed' && nazraCertBase64 != null) ...{
          'nazraCertificateUrl': nazraCertBase64,
          'nazraCertificateBase64': nazraCertBase64,
        },
        'auditLog': FieldValue.arrayUnion([
          {
            'status': newStatus,
            'type': 'status_change',
            'date': now,
            'reason': finalReason,
          }
        ]),
      };

      if (requiresDate && dateFieldName != null && selectedDate != null) {
        updates[dateFieldName] = Timestamp.fromDate(selectedDate!);
      }
      if (isUnarchive && selectedDate != null) {
        updates['reactivatedDate'] = Timestamp.fromDate(selectedDate!);
      }

      if (newStatus == 'left' || newStatus == 'dropped' || newStatus == 'archived') {
        // Full offboard: Hive first, unenroll PIN, revoke app access, broadcast & queue
        final saved = await MadrassaLocalStorage.deleteOrOffboardStudentLocalAndSync(
          branchId: branchId,
          studentId: studentId,
          status: newStatus,
          reason: finalReason,
          effectiveDate: selectedDate,
          fallback: Map<String, dynamic>.from(sData),
        );
        if (!saved) {
          if (context.mounted) {
            GmwfNotify.warn(context, context.isUrdu ? 'اس طالب علم کا ریکارڈ اس کمپیوٹر پر نہیں ملا۔ ریفریش کر کے دوبارہ کوشش کریں۔' : 'This student\'s record is not on this PC. Refresh and try again.');
          }
          return;
        }
      } else {
        // Active, Hifz completed, or Nazra completed: instant local Hive cache update & flush.
        // The real record, never a nameless stub stored under the screen's branch.
        final found = MadrassaLocalStorage.getStudentCached(branchId, studentId);
        final studentCache = MadrassaLocalStorage.isRealStudentRecord(found)
            ? found!
            : <String, dynamic>{...?found, ...Map<String, dynamic>.from(sData)};
        studentCache['status'] = newStatus;
        studentCache['batch'] = newStatus;
        if (newStatus == 'active') {
          // Reactivated: the leaving dates go (null, so the cloud copy is cleared too); the
          // history keeps them.
          for (final f in MadrassaLocalStorage.leavingDateFields) {
            studentCache[f] = null;
          }
          studentCache['reactivatedDate'] = (selectedDate ?? DateTime.now()).toIso8601String();
        }
        if (newStatus == 'hifz_completed' && hifzCertBase64 != null) {
          studentCache['hifzCertificateUrl'] = hifzCertBase64;
          studentCache['hifzCertificateBase64'] = hifzCertBase64;
        }
        if (newStatus == 'nazra_completed' && nazraCertBase64 != null) {
          studentCache['nazraCertificateUrl'] = nazraCertBase64;
          studentCache['nazraCertificateBase64'] = nazraCertBase64;
        }
        if (requiresDate && dateFieldName != null && selectedDate != null) {
          studentCache[dateFieldName] = selectedDate!.toIso8601String();
        }
        studentCache['lastUpdatedAt'] = DateTime.now().toIso8601String();
        studentCache['syncStatus'] = 'pending';
        MadrassaLocalStorage.stampStatusChange(studentCache);

        final auditList = List<Map<String, dynamic>>.from(
          (studentCache['auditLog'] as List? ?? []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
        );
        auditList.add({
          'status': newStatus,
          'type': 'status_change',
          'date': (selectedDate ?? DateTime.now()).toIso8601String(),
          'reason': finalReason,
        });
        studentCache['auditLog'] = auditList;

        await MadrassaLocalStorage.cacheStudent(branchId, studentId, studentCache);
        if (newStatus == 'active') {
          unawaited(MadrassaLocalStorage.relinkFamilyAccounts(studentId, studentCache));
        }

        // Broadcast LAN
        try {
          final payload = RealtimeEvents.payload(
            type: RealtimeEvents.saveMadrassaStudent,
            data: {
              ...studentCache,
              'studentId': studentId,
              'statusChange': true,
            },
            branchId: branchId,
          );
          RealtimeManager().sendMessage(payload);
        } catch (e) {
          debugPrint('[MadrassaStatusMenu] LAN broadcast error: $e');
        }

        // Always enqueue sync
        try {
          await LocalStorageService.enqueueSync({
            'type': 'save_madrassa_student',
            'branchId': branchId,
            'studentId': studentId,
            'data': studentCache,
            'statusChange': true,
          });
          unawaited(SyncService().triggerUpload());
        } catch (e) {
          debugPrint('[MadrassaStatusMenu] enqueueSync error: $e');
        }
      }

      // Calculate active tenure duration
      final joinDate = _parseDateTime(sData['joinDate']);
      final durationStr = _formatDuration(joinDate, selectedDate ?? DateTime.now());
      String statusDetail = '';
      if (newStatus == 'hifz_completed') {
        statusDetail = 'Hifz Completed in $durationStr';
      } else if (newStatus == 'archived') {
        statusDetail = 'Moved to Archive after $durationStr of active study';
      } else if (newStatus == 'left') {
        statusDetail = 'Marked as Left after $durationStr';
      } else if (newStatus == 'dropped') {
        statusDetail = 'Expelled / Dropped Out after $durationStr';
      } else if (newStatus == 'active') {
        statusDetail = 'Reactivated into Active classes';
      }

      final auditMsg = '${sData['name'] ?? 'Student'} status changed from ${currentStatus.toUpperCase()} to ${newStatus.toUpperCase()} ($statusDetail). Note: $finalReason';

      // Centralized Audit Log
      await MadrassaAuditService.logAction(
        branchId: branchId,
        editor: username,
        role: role,
        type: 'status_change',
        message: auditMsg,
        studentId: studentId,
        studentName: sData['name'],
      );
    }
  }

  String _formatDuration(DateTime start, DateTime end) {
    int years = end.year - start.year;
    int months = end.month - start.month;
    int days = end.day - start.day;

    if (days < 0) {
      months -= 1;
      final prevMonth = DateTime(end.year, end.month, 0);
      days += prevMonth.day;
    }
    if (months < 0) {
      years -= 1;
      months += 12;
    }

    final parts = <String>[];
    if (years > 0) parts.add('$years ${years == 1 ? "year" : "years"}');
    if (months > 0) parts.add('$months ${months == 1 ? "month" : "months"}');
    if (days > 0 || parts.isEmpty) parts.add('$days ${days == 1 ? "day" : "days"}');
    return parts.join(', ');
  }

  void _showHistoryDialog(BuildContext context) {
    final sData = _getStudentData();
    final name = sData['name'] ?? '';
    final joinDate = _parseDateTime(sData['joinDate']);

    final rawAudit = sData['auditLog'];
    final auditListRaw = rawAudit is List ? rawAudit : [];
    final auditList = List<Map<String, dynamic>>.from(
      auditListRaw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
    );

    // Sort audit list chronologically (oldest first for a sequential timeline)
    auditList.sort((a, b) {
      final aDate = _parseDateTime(a['date']);
      final bDate = _parseDateTime(b['date']);
      return aDate.compareTo(bDate);
    });

    final durationStr = _formatDuration(joinDate, DateTime.now());

    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return _urduSafe(GmwfDialog(
          icon: Icons.history_rounded,
          title: context.l.auditLog,
          maxWidth: 500,
          // The history list scrolls by itself.
          scrollBody: false,
          body: SizedBox(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Student: $name',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: c.textPrimary),
                ),
                const SizedBox(height: 2),
                Text(
                  'Total Duration: $durationStr',
                  style: TextStyle(color: c.textMuted, fontSize: 12),
                ),
                const SizedBox(height: 10),
                Divider(height: 1, color: c.border),
                const SizedBox(height: 10),
                if (auditList.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: Text('No history records found.', style: TextStyle(color: c.textMuted)),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: auditList.length,
                      itemBuilder: (context, idx) {
                        final log = auditList[idx];
                        // A transfer line carries no status (the fee rules would read it as one).
                        final logStatus = log['status'] ?? (log['type'] == 'branch_transfer' ? 'transfer' : 'unknown');
                        final logType = log['type'] ?? 'info';
                        final logDate = _parseDateTime(log['date']);
                        final logReason = log['reason'] ?? '';

                        Color dotColor = c.textMuted;
                        IconData icon = Icons.circle;
                        if (logStatus == 'active' || logType == 'enrollment' || logType == 'rejoin_approval') {
                          dotColor = c.success;
                          icon = Icons.check_circle_outline;
                        } else if (logStatus == 'left' || logType == 'rejoin_rejection') {
                          dotColor = c.danger;
                          icon = Icons.error_outline;
                        } else if (logStatus == 'archived') {
                          dotColor = c.warning;
                          icon = Icons.archive_outlined;
                        } else if (logStatus == 'hifz_completed') {
                          dotColor = c.brand;
                          icon = Icons.stars_outlined;
                        } else if (logStatus == 'dropped') {
                          dotColor = c.danger;
                          icon = Icons.remove_circle_outline;
                        }

                        return IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Column(
                                children: [
                                  Icon(icon, color: dotColor, size: 18),
                                  if (idx < auditList.length - 1)
                                    Expanded(
                                      child: Container(
                                        width: 2,
                                        color: c.border,
                                        margin: const EdgeInsets.symmetric(vertical: 3),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(bottom: 12.0),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${logStatus.toUpperCase()} (${logType.replaceAll('_', ' ')})',
                                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: dotColor),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        logReason,
                                        style: TextStyle(fontSize: 12, color: c.textSecondary),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        DateFormat('dd-MM-yyyy, hh:mm a').format(logDate),
                                        style: TextStyle(color: c.textMuted, fontSize: 10.5),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(ctx.isUrdu ? 'بند کریں' : 'Close'),
            ),
          ],
        ));
      },
    );
  }

  bool get _isHQManager {
    final r = role.toLowerCase().trim();
    return r.contains('hqmanager') ||
        r.contains('hq manager') ||
        r.contains('hq_manager') ||
        r == 'hq' ||
        r.contains('chairman');
  }

  Future<void> _confirmDeleteStudent(BuildContext context) async {
    final sData = _getStudentData();
    final studentName = sData['name'] ?? 'Student';
    final studentId = student is DocumentSnapshot ? (student as DocumentSnapshot).id : (student as Map)['id'].toString();
    final sBranch = (sData['branchId'] ?? sData['branch'] ?? '').toString().toLowerCase().trim();
    final targetBranch = (sBranch.isNotEmpty && sBranch != 'all' && sBranch != 'global')
        ? sBranch
        : branchId;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return _urduSafe(GmwfDialog(
          icon: Icons.delete_forever,
          tone: c.danger,
          title: ctx.isUrdu ? 'طالب علم ڈیلیٹ کریں؟' : 'Delete Student?',
          maxWidth: 460,
          onClose: () => Navigator.pop(ctx, false),
          body: SizedBox(
            child: Text(
              ctx.isUrdu
                  ? 'کیا آپ واقعی $studentName کو مستقل طور پر ڈیلیٹ کرنا چاہتے ہیں؟ یہ عمل واپس نہیں لیا جا سکتا۔'
                  : 'Are you sure you want to permanently delete $studentName? This action cannot be undone and will permanently remove all student records.',
              style: ctx.urduStyle(style: TextStyle(fontSize: 13, color: c.textSecondary)),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(ctx.isUrdu ? 'منسوخ کریں' : 'Cancel'),
            ),
            GmwfPrimaryButton(
              label: ctx.isUrdu ? 'ڈیلیٹ کریں' : 'Delete',
              danger: true,
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ));
      },
    );

    if (confirm == true) {
      await MadrassaLocalStorage.permanentlyDeleteStudent(
        branchId: targetBranch,
        studentId: studentId,
      );
      await MadrassaAuditService.logAction(
        branchId: MadrassaLocalStorage.normalizeBranch(targetBranch),
        editor: username,
        role: role,
        type: 'delete_student',
        message: 'Student $studentName permanently deleted by $username ($role).',
        studentId: studentId,
        studentName: studentName,
      );
      onStudentDeleted?.call();
      if (context.mounted) {
        AppToast.showSnackBar(context,
          SnackBar(
            content: Text('$studentName deleted successfully'),
            backgroundColor: context.comfort.danger,
          ),
        );
      }
    }
  }

  Future<void> _showRevertQaidaDialog(BuildContext context) async {
    final sData = _getStudentData();
    final studentId = student is DocumentSnapshot ? (student as DocumentSnapshot).id : (student as Map)['id'].toString();
    final studentName = sData['name'] ?? 'Student';
    String selectedLesson = '21';

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (dialogCtx, setDialogState) {
            final isUrdu = ctx.isUrdu;
            final c = dialogCtx.comfort;
            return _urduSafe(GmwfDialog(
              icon: Icons.undo_rounded,
              tone: c.warning,
              title: isUrdu ? 'قاعدہ تکمیل منسوخ کریں' : 'Revert Qaida Completion',
              maxWidth: 460,
              onClose: () => Navigator.pop(ctx, false),
              body: SizedBox(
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
                    GmwfSelect<String>(
                      label: isUrdu ? 'سبق' : 'Lesson',
                      showLabel: false,
                      value: selectedLesson,
                      items: [
                        for (int i = 21; i >= 1; i--)
                          GmwfSelectItem<String>('$i', isUrdu ? 'سبق $i (تختی $i)' : 'Lesson $i'),
                      ],
                      onChanged: (val) {
                        setDialogState(() {
                          selectedLesson = val;
                        });
                      },
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(isUrdu ? 'منسوخ' : 'Cancel'),
                ),
                GmwfPrimaryButton(
                  label: isUrdu ? 'منسوخ اور محفوظ کریں' : 'Revert & Save',
                  onPressed: () => Navigator.pop(ctx, true),
                ),
              ],
            ));
          },
        );
      },
    );

    if (confirm == true) {
      final studentCache = MadrassaLocalStorage.getStudentCached(branchId, studentId) ?? Map<String, dynamic>.from(sData);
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
      studentCache['lastUpdatedAt'] = DateTime.now().toIso8601String();
      studentCache['syncStatus'] = 'pending';

      await MadrassaLocalStorage.cacheStudent(branchId, studentId, studentCache);

      if (student is Map) {
        (student as Map)['qaidaCompleted'] = false;
        (student as Map)['qaidaSabak'] = selectedLesson;
      }

      // Broadcast LAN
      try {
        final payload = RealtimeEvents.payload(
          type: RealtimeEvents.saveMadrassaStudent,
          data: {
            ...studentCache,
            'studentId': studentId,
          },
          branchId: branchId,
        );
        RealtimeManager().sendMessage(payload);
      } catch (e) {
        debugPrint('[MadrassaStatusMenu] LAN broadcast error: $e');
      }

      // Enqueue sync & upload
      try {
        await LocalStorageService.enqueueSync({
          'type': 'save_madrassa_student',
          'branchId': branchId,
          'studentId': studentId,
          'data': studentCache,
        });
        unawaited(SyncService().triggerUpload());
      } catch (e) {
        debugPrint('[MadrassaStatusMenu] enqueueSync error: $e');
      }

      await MadrassaAuditService.logAction(
        branchId: branchId,
        editor: username,
        role: role,
        type: 'qaida_reverted',
        message: 'Reverted Qaida completion for $studentName to Lesson $selectedLesson by $username ($role).',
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

  bool _isNazraStudent(Map<String, dynamic> sData) {
    return (sData['isNazra'] == true) ||
        (sData['program']?.toString().toLowerCase() == 'nazra') ||
        (sData['class']?.toString().toLowerCase() == 'nazra') ||
        (sData['course']?.toString().toLowerCase() == 'nazra') ||
        (sData['category']?.toString().toLowerCase() == 'nazra') ||
        LocalStorageService.isMadrassaNazraOnly(branchId);
  }

  /// One compact menu row: tinted icon · label (tone colour when [strong]).
  PopupMenuItem<String> _item(BuildContext context, String value, IconData icon, String label, Color tone, {bool strong = false}) {
    final c = context.comfort;
    return PopupMenuItem<String>(
      value: value,
      height: 40,
      child: Row(
        children: [
          _toneIcon(icon, tone, size: 15),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              label,
              style: context.urduStyle(
                style: TextStyle(
                  fontWeight: strong ? FontWeight.bold : FontWeight.w600,
                  color: strong ? tone : c.textPrimary,
                  fontSize: 13,
                  fontFamilyFallback: const ['Noori'],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final sData = _getStudentData();
    final status = _statusOf(sData);
    final isNazra = _isNazraStudent(sData);
    final isQaidaCompleted = sData['qaidaCompleted'] == true || sData['qaidaSabak'] == 'completed';

    return PopupMenuButton<String>(
      icon: Icon(Icons.more_vert, size: 20, color: c.textMuted),
      tooltip: context.isUrdu ? 'مزید اختیارات' : 'More actions',
      color: c.surfaceRaised,
      surfaceTintColor: Colors.transparent,
      padding: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: c.border)),
      onSelected: (val) {
        if (val == 'edit') {
          showAddStudentDialog(
            context,
            branchId,
            student: student,
            username: username,
            role: role,
          );
        } else if (val == 'revert_qaida') {
          _showRevertQaidaDialog(context);
        } else if (val == 'history') {
          _showHistoryDialog(context);
        } else if (val == 'change_branch') {
          showChangeStudentBranchDialog(
            context,
            student: sData,
            currentBranch: branchId,
            username: username,
            role: role,
          );
        } else if (val == 'delete_student') {
          _confirmDeleteStudent(context);
        } else {
          _updateStatus(context, val);
        }
      },
      itemBuilder: (ctx) => [
        _item(ctx, 'edit', Icons.edit_rounded, context.isUrdu ? 'پروفائل میں ترمیم' : 'Edit Student Profile', c.brand, strong: true),
        const PopupMenuDivider(height: 8),
        if (status != 'active') _item(ctx, 'active', Icons.check_circle_rounded, context.l.statusActive, c.success),
        if (status == 'active') ...[
          if (!isNazra) _item(ctx, 'hifz_completed', Icons.workspace_premium_rounded, context.l.statusHifzCompleted, c.brand),
          if (isNazra) ...[
            _item(ctx, 'nazra_completed', Icons.menu_book_rounded, context.l.statusNazraCompleted, c.info),
            if (isQaidaCompleted)
              _item(ctx, 'revert_qaida', Icons.undo_rounded, context.isUrdu ? 'قاعدہ تکمیل منسوخ کریں' : 'Revert Qaida Completion', c.warning,
                  strong: true),
          ],
        ],
        // Every student who has not already gone can leave / drop out / be archived (user,
        // 2026-12-10: students with a "pending" or "completed" status had no Left / Drop option).
        if (!MadrassaLocalStorage.isGoneStatus(status)) ...[
          _item(ctx, 'left', Icons.exit_to_app_rounded, context.l.statusLeft, c.danger),
          _item(ctx, 'dropped', Icons.person_off_rounded, context.isUrdu ? 'خارج' : 'Dropped Out', c.danger),
          _item(ctx, 'archived', Icons.archive_rounded, context.l.statusArchived, c.warning),
        ],
        const PopupMenuDivider(height: 8),
        _item(ctx, 'history', Icons.history_rounded, context.isUrdu ? 'آڈٹ اور حیثیت کی تاریخ' : 'Audit & Status History', c.textMuted),
        if (_isHQManager) ...[
          const PopupMenuDivider(height: 8),
          _item(ctx, 'change_branch', Icons.swap_horiz_rounded, context.isUrdu ? 'برانچ تبدیل کریں (HQ)' : 'Change Branch (HQ)', c.info,
              strong: true),
          _item(ctx, 'delete_student', Icons.delete_forever_rounded, context.isUrdu ? 'طالب علم ڈیلیٹ کریں' : 'Delete Student', c.danger,
              strong: true),
        ],
      ],
    );
  }
}

Map<String, dynamic>? _asStringMap(dynamic raw) {
  if (raw == null) return null;
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return Map<String, dynamic>.from(raw);
  return null;
}

DateTime _parseDateTime(dynamic val) {
  if (val is Timestamp) return val.toDate();
  if (val is String) {
    return DateTime.tryParse(val) ?? DateTime.now();
  }
  if (val is DateTime) return val;
  return DateTime.now();
}
