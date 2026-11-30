import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:image_picker/image_picker.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:excel/excel.dart' hide Border, BorderStyle, TextSpan;

import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/sync_service.dart';
import '../../../realtime/realtime_manager.dart';
import '../../../realtime/realtime_events.dart';
import '../../../services/user_theme_service.dart';
import '../../../services/image_upload_service.dart';
import '../utils/madrassa_local_storage.dart';
import '../widgets/student_progress_dialog.dart';
import '../utils/photo_upload_helper.dart';

import '../widgets/madrassa_status_menu.dart';
import '../../../theme/role_theme_provider.dart';
import '../dialogs/enrollment_dialog.dart';
import '../dialogs/change_student_branch_dialog.dart';
import '../madrassa_strings.dart';
import '../widgets/madrassa_erp.dart';
import 'student_detail_page.dart';
import '../../../design/design_system.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/madrassa_providers.dart';

class StudentManagementView extends ConsumerStatefulWidget {
  final String branchId;
  final bool isAdmin;
  final String username;
  final String role;
  const StudentManagementView({
    super.key,
    required this.branchId,
    required this.isAdmin,
    required this.username,
    this.role = 'Madrassa Teacher',
  });

  @override
  ConsumerState<StudentManagementView> createState() => _StudentManagementViewState();
}

class _StudentManagementViewState extends ConsumerState<StudentManagementView> {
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
        r.contains('chairman');
  }

  bool get _canAddStudent {
    if (_effectiveIsAdmin) return true;
    final r = widget.role.toLowerCase();
    return r.contains('admin') || r.contains('teacher') || r.contains('nazim') || r.contains('staff') || r.contains('madrassa') || r.contains('chairman') || r.contains('hq');
  }

  String _searchQuery = '';
  String _statusFilter = 'all';
  String _sortBy = 'rollNumber';
  String _sessionFilter = 'all';
  String _genderFilter = 'all';
  String _programFilter = 'all'; // 'all', 'hifz', 'nazra'
  String _branchFilter = 'all'; // 'all', 'karachi', 'gujrat', etc.
  final Map<String, PhotoUploadStatus> _uploadStates = {};
  final Set<String> _expandedStudentIds = {};
  bool _showFilters = false;
  final TextEditingController _searchCtrl = TextEditingController();
  Widget? _publishedSlot;
  String get _effectiveBranch => MadrassaLocalStorage.normalizeBranch(widget.branchId);

  @override
  void initState() {
    super.initState();
    MadrassaLocalStorage.downloadStudents(_effectiveBranch);
  }

  @override
  void didUpdateWidget(covariant StudentManagementView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId) {
      MadrassaLocalStorage.downloadStudents(_effectiveBranch);
    }
  }

  @override
  void dispose() {
    // Take our controls out of the hub bar (only if they are still ours).
    if (_publishedSlot != null && identical(MadrassaHubSlot.toolbar.value, _publishedSlot)) {
      MadrassaHubSlot.toolbar.value = null;
    }
    _searchCtrl.dispose();
    super.dispose();
  }

  /// The UI font has no Urdu letters: Urdu under [child] falls back to Noori
  /// Nastaliq. Dialogs are new routes, so their parts are wrapped too.
  static Widget _urduSafe(Widget child) => Builder(builder: (context) {
        final theme = Theme.of(context);
        return Theme(
          data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
          child: DefaultTextStyle.merge(style: const TextStyle(fontFamilyFallback: ['Noori']), child: child),
        );
      });

  ShapeBorder _dialogShape(BuildContext context) =>
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: context.comfort.border));

  static final ButtonStyle _compactOutlined =
      OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 36));

  ButtonStyle _compactFilled(BuildContext context, [Color? tone]) => FilledButton.styleFrom(
        visualDensity: VisualDensity.compact,
        minimumSize: const Size(0, 36),
        backgroundColor: tone,
        foregroundColor: tone == null ? null : context.comfort.onBrand,
      );

  Future<void> _importStudentsFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json', 'csv', 'xlsx', 'xls'],
        withData: true,
      );

      if (result == null || result.files.isEmpty) return;

      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null) return;

      final extension = file.extension?.toLowerCase();

      List<Map<String, dynamic>> studentsToImport = [];

      if (extension == 'json') {
        final fileContent = utf8.decode(bytes);
        final decoded = jsonDecode(fileContent);
        if (decoded is List) {
          for (var item in decoded) {
            if (item is Map<String, dynamic>) {
              studentsToImport.add(item);
            }
          }
        } else if (decoded is Map<String, dynamic>) {
          studentsToImport.add(decoded);
        }
      } else if (extension == 'csv') {
        final fileContent = utf8.decode(bytes);
        studentsToImport = _parseCsvToMap(fileContent);
      } else if (extension == 'xlsx' || extension == 'xls') {
        studentsToImport = _parseExcelToStudents(bytes);
      }

      if (studentsToImport.isEmpty) {
        if (mounted) {
          AppToast.showSnackBar(context,
            SnackBar(
              content: const Text('No valid student records found in file. Format should be JSON list or CSV.'),
              backgroundColor: context.comfort.danger,
            ),
          );
        }
        return;
      }

      if (!mounted) return;
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) {
          final c = ctx.comfort;
          return _urduSafe(AlertDialog(
            backgroundColor: c.surface,
            surfaceTintColor: Colors.transparent,
            shape: _dialogShape(ctx),
            title: Text(
              context.isUrdu ? 'طلباء درآمد کریں' : 'Import Students',
              style: context.urduStyle(style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: c.textPrimary)),
            ),
            content: Text(
              'Found ${studentsToImport.length} student records in the file. Would you like to import them to local cache and sync with Firestore?',
              style: TextStyle(fontSize: 13, color: c.textSecondary),
            ),
            actions: [
              OutlinedButton(
                style: _compactOutlined,
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(context.l.cancel, style: context.urduStyle()),
              ),
              FilledButton(
                style: _compactFilled(ctx),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(context.isUrdu ? 'درآمد کریں' : 'Import', style: context.urduStyle()),
              ),
            ],
          ));
        },
      );

      if (confirm != true) return;

      int successCount = 0;
      int skippedCount = 0;
      final now = DateTime.now();

      final cachedStudents = MadrassaLocalStorage.getAllStudentsCached(_effectiveBranch);
      final existingRollNumbers = cachedStudents
          .map((d) => d['rollNumber']?.toString().trim())
          .whereType<String>()
          .toSet();
      final existingIds = cachedStudents
          .map((d) => d['id']?.toString().trim())
          .whereType<String>()
          .toSet();

      for (var s in studentsToImport) {
        final name = s['name']?.toString().trim() ?? '';
        final rollNumber = s['rollNumber']?.toString().trim() ?? '';
        if (name.isEmpty || rollNumber.isEmpty) {
          skippedCount++;
          continue;
        }

        final docId = s['id']?.toString().trim();
        if (docId != null && docId.isNotEmpty && existingIds.contains(docId)) {
          skippedCount++;
          continue;
        }
        if (existingRollNumbers.contains(rollNumber)) {
          skippedCount++;
          continue;
        }

        final guardianName = s['guardianName']?.toString().trim() ?? '';
        final guardianCnic = s['guardianCnic']?.toString().trim() ?? '';
        final contactPhone = s['contactPhone']?.toString().trim() ?? s['phone']?.toString().trim() ?? '';
        final studentCnic = s['studentCnic']?.toString().trim() ?? '';
        final className = s['class']?.toString().trim() ?? 'Hifz';
        final lines = int.tryParse(s['currentLines']?.toString() ?? '') ?? 0;
        final rawHasPrev = s['hasPrevMadrassa'] ?? s['has_prev_madrassa'];
        final hasPrevMadrassa = rawHasPrev != null ? (rawHasPrev.toString().toLowerCase() == 'true' || rawHasPrev.toString() == '1') : false;
        final prevMadrassaName = s['prevMadrassaName']?.toString().trim() ?? s['prev_madrassa_name']?.toString().trim() ?? s['previousMadrassa']?.toString().trim() ?? '';
        final prevHifzLines = int.tryParse(s['prevHifzLines']?.toString() ?? s['prev_hifz_lines']?.toString() ?? s['priorHifzLines']?.toString() ?? '') ?? 0;

        final rawJoinDate = s['joindate'] ?? s['join_date'] ?? s['created_date'] ?? s['createddate'] ?? s['joinDate'] ?? s['createdDate'];
        DateTime parsedJoinDate = now;
        if (rawJoinDate != null) {
          try {
            parsedJoinDate = DateTime.parse(rawJoinDate.toString());
          } catch (_) {
            try {
              parsedJoinDate = DateFormat('yyyy-MM-dd').parse(rawJoinDate.toString());
            } catch (_) {}
          }
        }

        final finalData = {
          'name': name,
          'rollNumber': rollNumber,
          'studentCnic': studentCnic,
          'class': className,
          'guardianName': guardianName,
          'guardianCnic': guardianCnic,
          'contactPhone': contactPhone,
          'joinDate': parsedJoinDate.toIso8601String(),
          'hasPrevMadrassa': hasPrevMadrassa || prevMadrassaName.isNotEmpty,
          'prevMadrassaName': prevMadrassaName,
          'prevHifzLines': prevHifzLines,
          'branchId': _effectiveBranch,
          'status': 'active',
          'batch': 'active',
          'auditLog': [
            {
              'status': 'active',
              'type': 'enrollment',
              'date': parsedJoinDate.toIso8601String(),
              'reason': 'Bulk Import'
            }
          ],
          'currentLines': lines,
          'enrolledMonth': DateFormat('yyyy-MM').format(parsedJoinDate),
          'createdAt': now.toIso8601String(),
          'lastUpdatedAt': now.toIso8601String(),
          'photoUrl': '',
        };

        final savedId = await MadrassaLocalStorage.saveStudentLocalAndSync(
          branchId: _effectiveBranch,
          studentId: (docId != null && docId.isNotEmpty) ? docId : '',
          data: finalData,
          isNew: true,
        );

        existingIds.add(savedId);
        existingRollNumbers.add(rollNumber);
        successCount++;
      }

      if (mounted) {
        String msg = 'Successfully imported $successCount students.';
        if (skippedCount > 0) {
          msg += ' Skipped $skippedCount existing students.';
        }
        AppToast.showSnackBar(context,
          SnackBar(
            content: Text(msg),
            backgroundColor: successCount > 0 ? context.comfort.success : context.comfort.warning,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context,
          SnackBar(
            content: Text('Import failed: $e'),
            backgroundColor: context.comfort.danger,
          ),
        );
      }
    }
  }

  List<Map<String, dynamic>> _parseExcelToStudents(Uint8List bytes) {
    final List<Map<String, dynamic>> result = [];
    try {
      final excel = Excel.decodeBytes(bytes);
      if (excel.tables.isEmpty) return result;
      final sheet = excel.tables.values.first;

      List<String> headers = [];
      int headerRowIdx = -1;

      // Find headers
      for (int i = 0; i < sheet.rows.length; i++) {
        final row = sheet.rows[i];
        if (row.any((cell) => cell != null && cell.value != null)) {
          headers = row.map((cell) => cell?.value?.toString().replaceAll('"', '').trim().toLowerCase() ?? '').toList();
          headerRowIdx = i;
          break;
        }
      }

      if (headerRowIdx == -1 || headers.isEmpty) return result;

      for (int i = headerRowIdx + 1; i < sheet.rows.length; i++) {
        final row = sheet.rows[i];
        if (!row.any((cell) => cell != null && cell.value != null && cell.value.toString().trim().isNotEmpty)) {
          continue;
        }

        final Map<String, dynamic> studentRow = {};
        for (int j = 0; j < headers.length; j++) {
          if (j < row.length) {
            final cellVal = row[j]?.value;
            if (cellVal == null) continue;
            final valStr = cellVal.toString().trim();
            final header = headers[j];

            if (header == 'rollnumber' || header == 'roll' || header == 'roll_number') {
              studentRow['rollNumber'] = valStr;
            } else if (header == 'name' || header == 'fullname' || header == 'student_name') {
              studentRow['name'] = valStr;
            } else if (header == 'guardianname' || header == 'guardian_name') {
              studentRow['guardianName'] = valStr;
            } else if (header == 'guardiancnic' || header == 'guardian_cnic') {
              studentRow['guardianCnic'] = valStr;
            } else if (header == 'contactphone' || header == 'phone' || header == 'contact_phone') {
              studentRow['contactPhone'] = valStr;
            } else if (header == 'studentcnic' || header == 'student_cnic') {
              studentRow['studentCnic'] = valStr;
            } else if (header == 'class' || header == 'classname') {
              studentRow['class'] = valStr;
            } else if (header == 'currentlines' || header == 'lines' || header == 'progress') {
              studentRow['currentLines'] = valStr;
            } else if (header.isNotEmpty) {
              studentRow[header] = valStr;
            }
          }
        }
        result.add(studentRow);
      }
    } catch (e) {
      debugPrint("Excel Student Import Error: $e");
    }
    return result;
  }

  List<Map<String, dynamic>> _parseCsvToMap(String csvText) {
    final List<Map<String, dynamic>> result = [];
    final lines = csvText.split('\n');
    if (lines.isEmpty) return result;

    final headerLine = lines.first.trim();
    final headers = headerLine.split(',').map((h) => h.replaceAll('"', '').trim().toLowerCase()).toList();

    for (int i = 1; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;

      final values = _splitCsvLine(line);
      final Map<String, dynamic> row = {};

      for (int j = 0; j < headers.length; j++) {
        if (j < values.length) {
          final header = headers[j];
          final val = values[j];
          if (header == 'rollnumber' || header == 'roll' || header == 'roll_number') {
            row['rollNumber'] = val;
          } else if (header == 'name' || header == 'fullname' || header == 'student_name') {
            row['name'] = val;
          } else if (header == 'guardianname' || header == 'guardian_name') {
            row['guardianName'] = val;
          } else if (header == 'guardiancnic' || header == 'guardian_cnic') {
            row['guardianCnic'] = val;
          } else if (header == 'contactphone' || header == 'phone' || header == 'contact_phone') {
            row['contactPhone'] = val;
          } else if (header == 'studentcnic' || header == 'student_cnic') {
            row['studentCnic'] = val;
          } else if (header == 'class' || header == 'classname') {
            row['class'] = val;
          } else if (header == 'currentlines' || header == 'lines' || header == 'progress') {
            row['currentLines'] = val;
          } else {
            row[header] = val;
          }
        }
      }
      result.add(row);
    }
    return result;
  }

  List<String> _splitCsvLine(String line) {
    final result = <String>[];
    StringBuffer sb = StringBuffer();
    bool inQuotes = false;
    for (int i = 0; i < line.length; i++) {
      final char = line[i];
      if (char == '"') {
        inQuotes = !inQuotes;
      } else if (char == ',' && !inQuotes) {
        result.add(sb.toString().trim());
        sb.clear();
      } else {
        sb.write(char);
      }
    }
    result.add(sb.toString().trim());
    return result;
  }

  double _calculateRecentPace(String studentId, String branchId, double overallAvg) {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.madrassaLogsBox)) return overallAvg;
      final box = Hive.box(LocalStorageService.madrassaLogsBox);
      final prefix = '${branchId.toLowerCase().trim()}__log__';

      final logsList = <MapEntry<DateTime, int>>[];
      for (final key in box.keys) {
        if (key.toString().startsWith(prefix)) {
          final datePart = key.toString().substring(prefix.length);
          final date = DateTime.tryParse(datePart);
          if (date == null) continue;

          final logVal = box.get(key);
          if (logVal is Map && logVal.containsKey(studentId)) {
            final studentLog = Map<String, dynamic>.from(logVal[studentId] as Map);
            final currentLines = (studentLog['currentLines'] as num?)?.toInt() ?? int.tryParse(studentLog['currentLines']?.toString() ?? '');
            if (currentLines != null && currentLines > 0) {
              logsList.add(MapEntry(date, currentLines));
            }
          }
        }
      }

      if (logsList.length < 2) {
        return overallAvg;
      }

      // Sort chronologically
      logsList.sort((a, b) => a.key.compareTo(b.key));

      final latest = logsList.last;

      // Find reference log from 7 to 30 days ago
      MapEntry<DateTime, int>? bestRef;
      for (int i = logsList.length - 2; i >= 0; i--) {
        final ref = logsList[i];
        final daysDiff = latest.key.difference(ref.key).inDays;
        if (daysDiff >= 7 && daysDiff <= 30) {
          bestRef = ref;
          if (daysDiff >= 14) break;
        }
      }

      // Fallback: take oldest different log if no 7-30 days log exists
      if (bestRef == null) {
        for (final ref in logsList) {
          if (ref.key != latest.key) {
            bestRef = ref;
            break;
          }
        }
      }

      if (bestRef != null) {
        final daysDiff = latest.key.difference(bestRef.key).inDays;
        final linesDiff = latest.value - bestRef.value;
        if (daysDiff > 0 && linesDiff >= 0) {
          final pace = linesDiff / daysDiff;
          return pace >= 0.8 ? pace : overallAvg;
        }
      }
    } catch (e) {
      debugPrint('Error calculating recent pace: $e');
    }
    return overallAvg;
  }

  void _openStudentDetailPage(Map<String, dynamic> studentData) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => StudentDetailPage(
          studentData: studentData,
          branchId: _effectiveBranch,
          isAdmin: _effectiveIsAdmin,
          username: widget.username,
          role: widget.role,
        ),
      ),
    );
  }

  void _showStudentProgressDialog(BuildContext context, Map<String, dynamic> studentData) {
    final studentId = studentData['id']?.toString() ?? '';
    final branchId = _effectiveBranch;

    final totalLines = 8640;
    final currentLines = (studentData['currentLines'] as num?)?.toInt() ?? 0;
    final prevLines = int.tryParse(studentData['prevHifzLines']?.toString() ?? '0') ?? 0;
    // joinDate may be stored as Timestamp or ISO string
    final dynamic joinField = studentData['joinDate'];
    Timestamp? joinTimestamp;
    if (joinField is Timestamp) {
      joinTimestamp = joinField;
    } else if (joinField is String) {
      try {
        final parsed = DateTime.parse(joinField);
        joinTimestamp = Timestamp.fromDate(parsed);
      } catch (_) {}
    }
    final joinDate = joinTimestamp?.toDate();
    final daysSinceJoin = (joinDate != null) ? DateTime.now().difference(joinDate).inDays : 0;
    // totalMemorized = lines at this madrassa + prior hifz
    final totalMemorized = currentLines + prevLines;
    // Use totalMemorized for rate so prior hifz is reflected in the student's real pace
    final avgPerDay = daysSinceJoin > 0 ? totalMemorized / daysSinceJoin : 0.0;

    // Calculate recent pace (moving average) using the cached logs
    final recentDailyRate = _calculateRecentPace(studentId, branchId, avgPerDay);

    final remainingLines = (totalLines - totalMemorized).clamp(0, totalLines);

    // Estimate completion using the recent pace instead of overall average
    final estimatedDays = recentDailyRate > 0.3 ? (remainingLines / recentDailyRate).ceil() : null;
    final pct = ((totalMemorized / totalLines) * 100).clamp(0.0, 100.0).toStringAsFixed(1);

    final isNazra = (studentData['isNazra'] == true) ||
        (studentData['program']?.toString().toLowerCase() == 'nazra') ||
        (studentData['class']?.toString().toLowerCase() == 'nazra') ||
        LocalStorageService.isMadrassaNazraOnly(branchId);
    final isQaidaComp = studentData['qaidaCompleted'] == true || studentData['qaidaSabak'] == 'completed';

    // Retrieve today's or latest log for this student to get ruku / rukuPara
    final todayKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
    Map<String, dynamic>? todayLog;
    if (Hive.isBoxOpen(LocalStorageService.madrassaLogsBox)) {
      final logBox = Hive.box(LocalStorageService.madrassaLogsBox);
      final logKey = '${branchId.toLowerCase().trim()}__log__$todayKey';
      final rawLog = logBox.get(logKey);
      if (rawLog is Map && rawLog[studentId] is Map) {
        todayLog = Map<String, dynamic>.from(rawLog[studentId] as Map);
      }
    }
    final dynamic rukuVal = todayLog?['ruku'] ?? studentData['ruku'];
    final dynamic rukuParaVal = todayLog?['rukuPara'] ?? studentData['rukuPara'];

    showDialog(
      context: context,
      builder: (_) => StudentProgressDialog(
        studentName: studentData['name'] ?? 'Student',
        photoUrl: studentData['photoUrl'] ??
            studentData['photo_url'] ??
            studentData['photoBase64'] ??
            studentData['studentPhotoBase64'] ??
            studentData['avatarUrl'] ??
            studentData['imageUrl'] ??
            studentData['profileImage'],
        className: isNazra ? 'Nazra' : (studentData['class']?.toString() ?? 'Hifz'),
        rollNumber: studentData['rollNumber']?.toString() ?? '?',
        joinDate: joinDate,
        totalLines: totalLines,
        currentLines: currentLines,
        prevHifzLines: prevLines,
        percentage: pct,
        estimatedDays: estimatedDays,
        recentDailyRate: recentDailyRate,
        isNazra: isNazra,
        qaidaCompleted: isQaidaComp,
        qaidaSabak: studentData['qaidaSabak']?.toString(),
        rukuPara: rukuParaVal is int ? rukuParaVal : int.tryParse(rukuParaVal?.toString() ?? ''),
        ruku: rukuVal,
      ),
    );
  }

  Future<void> _confirmDeleteStudent(BuildContext context, Map<String, dynamic> studentData) async {
    final studentName = studentData['name'] ?? 'Student';
    final studentId = (studentData['id'] ?? studentData['docId'] ?? studentData['studentId'])?.toString() ?? '';
    final studentBranch = (studentData['branchId'] ?? studentData['branch'] ?? '').toString().toLowerCase().trim();
    final branchId = (studentBranch.isNotEmpty && studentBranch != 'all' && studentBranch != 'global')
        ? studentBranch
        : _effectiveBranch;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return _urduSafe(AlertDialog(
          backgroundColor: c.surface,
          surfaceTintColor: Colors.transparent,
          shape: _dialogShape(ctx),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(color: c.danger.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                child: Icon(Icons.delete_forever, color: c.danger, size: 18),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  ctx.isUrdu ? 'طالب علم ڈیلیٹ کریں؟' : 'Delete Student?',
                  style: ctx.urduStyle(style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: c.textPrimary)),
                ),
              ),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Text(
              ctx.isUrdu
                  ? 'کیا آپ واقعی $studentName کو مستقل طور پر ڈیلیٹ کرنا چاہتے ہیں؟ یہ عمل واپس نہیں لیا جا سکتا۔'
                  : 'Are you sure you want to permanently delete $studentName? This action cannot be undone and will permanently remove all student records.',
              style: ctx.urduStyle(style: TextStyle(fontSize: 13, color: c.textSecondary)),
            ),
          ),
          actions: [
            OutlinedButton(
              style: _compactOutlined,
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(ctx.isUrdu ? 'منسوخ کریں' : 'Cancel'),
            ),
            FilledButton(
              style: _compactFilled(ctx, c.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(ctx.isUrdu ? 'ڈیلیٹ کریں' : 'Delete'),
            ),
          ],
        ));
      },
    );

    if (confirm == true) {
      await MadrassaLocalStorage.permanentlyDeleteStudent(
        branchId: branchId,
        studentId: studentId,
      );
      await MadrassaAuditService.logAction(
        branchId: MadrassaLocalStorage.normalizeBranch(branchId),
        editor: widget.username,
        role: widget.role,
        type: 'delete_student',
        message: 'Student $studentName permanently deleted by ${widget.username} (${widget.role}).',
        studentId: studentId,
        studentName: studentName,
      );
      if (mounted) {
        ref.invalidate(madrassaStudentsProvider(_effectiveBranch));
        setState(() {});
        AppToast.showSnackBar(this.context,
          SnackBar(
            content: Text('$studentName deleted successfully'),
            backgroundColor: this.context.comfort.danger,
          ),
        );
      }
    }
  }

  void _openBranchChange(BuildContext context, Map<String, dynamic> d) {
    showChangeStudentBranchDialog(
      context,
      student: d,
      currentBranch: _effectiveBranch,
      username: widget.username,
      role: widget.role,
      onTransferred: () {
        ref.invalidate(madrassaStudentsProvider(_effectiveBranch));
      },
    );
  }

  // ── Small helpers ──────────────────────────────────────────────────────────

  bool _isNazra(Map<String, dynamic> d) =>
      (d['isNazra'] == true) ||
      (d['program']?.toString().toLowerCase() == 'nazra') ||
      (d['class']?.toString().toLowerCase() == 'nazra') ||
      LocalStorageService.isMadrassaNazraOnly(widget.branchId);

  String _sessionLabel(String session) {
    final s = session.toLowerCase();
    if (s.isEmpty) return '—';
    final urdu = context.isUrdu;
    if (s == 'morning') return urdu ? 'صبح' : 'Morning';
    if (s == 'evening') return urdu ? 'شام' : 'Evening';
    return urdu ? 'رات' : 'Night';
  }

  String _programLabel(Map<String, dynamic> d) {
    final urdu = context.isUrdu;
    if (_isNazra(d)) {
      final qComp = d['qaidaCompleted'] == true || d['qaidaSabak'] == 'completed';
      return urdu ? (qComp ? 'ناظرہ' : 'ناظرہ · قاعدہ') : (qComp ? 'Nazra' : 'Nazra · Qaida');
    }
    final cls = (d['class'] ?? 'Hifz').toString();
    if (cls.isEmpty || cls.toLowerCase() == 'hifz') return urdu ? 'حفظ' : 'Hifz';
    return cls;
  }

  /// Status label and tone colour (same mapping as before).
  (String, Color) _statusInfo(BuildContext context, String status) {
    final c = context.comfort;
    switch (status) {
      case 'active':
        return (context.l.statusActive, c.success);
      case 'archived':
        return (context.l.statusArchived, c.warning);
      case 'hifz_completed':
        return (context.l.statusHifzCompleted, c.brand);
      case 'nazra_completed':
        return (context.l.statusNazraCompleted, c.info);
      case 'left':
        return (context.l.statusLeft, c.danger);
      case 'dropped':
      case 'dropped_out':
        return (context.isUrdu ? 'خارج' : 'Dropped Out', c.danger);
      case 'inactive':
        return (context.isUrdu ? 'غیر فعال' : 'Inactive', c.textMuted);
      default:
        return (status.toUpperCase(), c.textMuted);
    }
  }

  Widget _buildStatusChip(BuildContext context, Map<String, dynamic> d) {
    final status = (d['status'] ?? 'active').toString();
    final (statusLabel, color) = _statusInfo(context, status);

    // Extract the latest reason for this status from auditLog
    String reason = '';
    final rawAuditLog = d['auditLog'];
    final auditListRaw = rawAuditLog is List ? rawAuditLog : [];
    if (auditListRaw.isNotEmpty) {
      final auditList = List<Map<String, dynamic>>.from(
        auditListRaw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
      );
      // Sort in descending order to get the latest first
      auditList.sort((a, b) {
        final dynamic aRaw = a['date'];
        final dynamic bRaw = b['date'];

        DateTime aDate;
        if (aRaw is Timestamp) {
          aDate = aRaw.toDate();
        } else if (aRaw is String) {
          aDate = DateTime.tryParse(aRaw) ?? DateTime.fromMillisecondsSinceEpoch(0);
        } else {
          aDate = DateTime.fromMillisecondsSinceEpoch(0);
        }

        DateTime bDate;
        if (bRaw is Timestamp) {
          bDate = bRaw.toDate();
        } else if (bRaw is String) {
          bDate = DateTime.tryParse(bRaw) ?? DateTime.fromMillisecondsSinceEpoch(0);
        } else {
          bDate = DateTime.fromMillisecondsSinceEpoch(0);
        }

        return bDate.compareTo(aDate);
      });
      final matchingEntry = auditList.firstWhere(
        (entry) => entry['status'] == status,
        orElse: () => <String, dynamic>{},
      );
      if (matchingEntry.isNotEmpty) {
        reason = matchingEntry['reason'] ?? '';
      }
    }

    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        statusLabel,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w700, fontFamilyFallback: const ['Noori']),
      ),
    );

    if (reason.isNotEmpty && reason != statusLabel && reason != '$statusLabel:') {
      return Tooltip(message: reason, child: chip);
    }
    return chip;
  }

  /// Student photo (base64 or URL) as a circle; tap to pick / change it.
  Widget _studentAvatar(Map<String, dynamic> d, String studentId, {double size = 34}) {
    final c = context.comfort;
    final name = (d['name'] ?? '').toString().trim();
    final raw = (d['photoUrl'] ??
            d['photo_url'] ??
            d['photoBase64'] ??
            d['studentPhotoBase64'] ??
            d['avatarUrl'] ??
            d['imageUrl'] ??
            d['profileImage'])
        ?.toString()
        .trim();
    final letter = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: c.brandSoft, shape: BoxShape.circle),
      child: (name.isEmpty || MadrassaErp.isUrduText(name))
          ? Icon(Icons.person_rounded, size: size * 0.55, color: c.brand)
          : Text(name.characters.first.toUpperCase(), style: GText.label(c.brand)),
    );
    Widget img;
    if (_uploadStates[studentId] == PhotoUploadStatus.uploading) {
      img = SizedBox(
        width: size,
        height: size,
        child: Padding(padding: const EdgeInsets.all(8), child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
      );
    } else {
      final bytes = ImageUploadService.decodeBase64ToBytes(raw);
      if (bytes != null) {
        img = ClipOval(
          child: Image.memory(bytes, width: size, height: size, fit: BoxFit.cover, cacheWidth: 96, gaplessPlayback: true,
              errorBuilder: (_, _, _) => letter),
        );
      } else if (raw != null && (raw.startsWith('http://') || raw.startsWith('https://'))) {
        img = ClipOval(
          child: Image.network(raw, width: size, height: size, fit: BoxFit.cover, cacheWidth: 96, errorBuilder: (_, _, _) => letter),
        );
      } else {
        img = letter;
      }
    }
    return Tooltip(
      message: context.isUrdu ? 'تصویر تبدیل کریں' : 'Update photo',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () => _pickAndUploadPhoto(studentId),
        child: img,
      ),
    );
  }

  /// Compact progress text for the register (Hifz lines % or Qaida lesson).
  Widget _progressCell(BuildContext context, Map<String, dynamic> d) {
    final c = context.comfort;
    final lines = (d['currentLines'] as num?)?.toInt() ?? int.tryParse(d['currentLines']?.toString() ?? '') ?? 0;
    final prevL = int.tryParse(d['prevHifzLines']?.toString() ?? '0') ?? 0;
    final totalL = lines + prevL;
    double value;
    String label;
    Color tone;
    if (_isNazra(d)) {
      final isQComp = d['qaidaCompleted'] == true || d['qaidaSabak'] == 'completed';
      final lesson = int.tryParse(d['qaidaSabak']?.toString() ?? '1') ?? 1;
      value = isQComp ? 1.0 : (lesson / 21).clamp(0.0, 1.0);
      label = isQComp ? 'قاعدہ مکمل' : 'قاعدہ ${d['qaidaSabak'] ?? '1'} / 21';
      tone = isQComp ? c.success : c.info;
    } else {
      value = (totalL / 8640).clamp(0.0, 1.0);
      label = '$totalL (${(value * 100).toStringAsFixed(1)}%)';
      tone = c.brand;
    }
    return Row(children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tone, fontFamilyFallback: const ['Noori'])),
          const SizedBox(height: 3),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: value,
              minHeight: 4,
              backgroundColor: c.surfaceSunken,
              valueColor: AlwaysStoppedAnimation<Color>(tone),
            ),
          ),
        ]),
      ),
      IconButton(
        icon: Icon(Icons.info_outline, size: 16, color: c.textMuted),
        tooltip: context.l.moreInfo,
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.all(4),
        constraints: const BoxConstraints(),
        onPressed: () => _showStudentProgressDialog(context, d),
      ),
    ]);
  }

  Widget _buildProgressBar(BuildContext context, Map<String, dynamic> d, int currentLines) {
    final c = context.comfort;
    if (_isNazra(d)) {
      final isQComp = d['qaidaCompleted'] == true || d['qaidaSabak'] == 'completed';
      final currentLesson = int.tryParse(d['qaidaSabak']?.toString() ?? '1') ?? 1;
      final double qPct = isQComp ? 1.0 : (currentLesson / 21).clamp(0.0, 1.0);
      final tone = isQComp ? c.success : c.warning;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  isQComp
                      ? (context.isUrdu ? 'قاعدہ مکمل' : 'Qaida Completed')
                      : (context.isUrdu ? 'قاعدہ پیشرفت (سبق $currentLesson / ۲۱)' : 'Qaida Progress (Lesson $currentLesson / 21)'),
                  style: context.urduStyle(style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: tone)),
                ),
              ),
              Text(
                isQComp ? '100%' : '${(qPct * 100).toStringAsFixed(0)}%',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: tone),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: qPct,
              backgroundColor: c.surfaceSunken,
              valueColor: AlwaysStoppedAnimation<Color>(tone),
              minHeight: 6,
            ),
          ),
        ],
      );
    }

    const int totalLines = 8640;
    final double pct = (currentLines / totalLines).clamp(0.0, 1.0);
    final pctText = (pct * 100).toStringAsFixed(1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${context.l.memorizationProgress} ($currentLines ${context.l.lines})',
                style: context.urduStyle(style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: c.textMuted)),
              ),
            ),
            Text('$pctText%', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: c.brand)),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: pct,
            backgroundColor: c.surfaceSunken,
            valueColor: AlwaysStoppedAnimation<Color>(c.brand),
            minHeight: 6,
          ),
        ),
      ],
    );
  }

  // ── Filtering ──────────────────────────────────────────────────────────────

  /// Students of this branch (branch isolation + optional branch filter).
  bool _inBranch(Map<String, dynamic> d) {
    // Strict branch isolation: students must only appear in their enrolled branch
    final sBranch = (d['branchId'] ?? '').toString().toLowerCase().trim();
    if (_effectiveBranch != 'all' && _effectiveBranch != 'global' && sBranch.isNotEmpty) {
      final isKarachiFam = (sBranch.contains('karachi') || sBranch.contains('saddar') || sBranch.contains('haji')) &&
          (_effectiveBranch.contains('karachi') || _effectiveBranch.contains('saddar') || _effectiveBranch.contains('haji'));
      if (!isKarachiFam && sBranch != _effectiveBranch) {
        return false;
      }
    }

    // Optional branch filter for admin / HQ viewing consolidated roster
    if (_branchFilter != 'all') {
      final normStd = MadrassaLocalStorage.normalizeBranch(sBranch);
      final normTarget = MadrassaLocalStorage.normalizeBranch(_branchFilter);
      final isKarachiFam = (normStd.contains('karachi') || normStd.contains('saddar') || normStd.contains('haji')) &&
          (normTarget.contains('karachi') || normTarget.contains('saddar') || normTarget.contains('haji'));
      if (!isKarachiFam && normStd != normTarget) {
        return false;
      }
    }
    return true;
  }

  List<Map<String, dynamic>> _filterAndSort(List<Map<String, dynamic>> studentsList) {
    return studentsList.where((d) {
      final name = (d['name'] ?? '').toString().toLowerCase();
      final roll = (d['rollNumber'] ?? '').toString().toLowerCase();
      final query = _searchQuery.toLowerCase();

      final matchesSearch = name.contains(query) || roll.contains(query);
      if (!matchesSearch) return false;

      if (!_inBranch(d)) return false;

      if (_statusFilter != 'all') {
        final status = d['status'] ?? 'active';
        if (status != _statusFilter) return false;
      }

      if (_sessionFilter != 'all') {
        final sVal = (d['session'] ?? 'morning').toString().toLowerCase().trim();
        if (sVal != _sessionFilter) return false;
      }

      if (_genderFilter != 'all') {
        final gVal = (d['gender'] ?? 'male').toString().toLowerCase().trim();
        if (_genderFilter == 'male' && gVal != 'male' && gVal != 'boy') return false;
        if (_genderFilter == 'female' && gVal != 'female' && gVal != 'girl') return false;
      }

      if (_programFilter != 'all') {
        final isNazra = _isNazra(d);
        if (_programFilter == 'hifz' && isNazra) return false;
        if (_programFilter == 'nazra' && !isNazra) return false;
      }

      return true;
    }).toList()
      ..sort((a, b) {
        if (_sortBy == 'rollNumber') {
          final aVal = int.tryParse(a['rollNumber']?.toString() ?? '') ?? 999999;
          final bVal = int.tryParse(b['rollNumber']?.toString() ?? '') ?? 999999;
          return aVal.compareTo(bVal);
        } else if (_sortBy == 'progress') {
          final aLines = (a['currentLines'] as num?)?.toInt() ?? 0;
          final aPrev = int.tryParse(a['prevHifzLines']?.toString() ?? '0') ?? 0;
          final aTotal = aLines + aPrev;

          final bLines = (b['currentLines'] as num?)?.toInt() ?? 0;
          final bPrev = int.tryParse(b['prevHifzLines']?.toString() ?? '0') ?? 0;
          final bTotal = bLines + bPrev;

          return bTotal.compareTo(aTotal);
        } else if (_sortBy == 'joinDate') {
          final dynamic aJoinRaw = a['joinDate'];
          final dynamic bJoinRaw = b['joinDate'];

          DateTime aJoin;
          if (aJoinRaw is Timestamp) {
            aJoin = aJoinRaw.toDate();
          } else if (aJoinRaw is String) {
            aJoin = DateTime.tryParse(aJoinRaw) ?? DateTime.fromMillisecondsSinceEpoch(0);
          } else {
            aJoin = DateTime.fromMillisecondsSinceEpoch(0);
          }

          DateTime bJoin;
          if (bJoinRaw is Timestamp) {
            bJoin = bJoinRaw.toDate();
          } else if (bJoinRaw is String) {
            bJoin = DateTime.tryParse(bJoinRaw) ?? DateTime.fromMillisecondsSinceEpoch(0);
          } else {
            bJoin = DateTime.fromMillisecondsSinceEpoch(0);
          }

          return bJoin.compareTo(aJoin);
        }
        return 0;
      });
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: UserThemeService.listenable(widget.username),
      builder: (context, _, _) {
        final c = context.comfort;
        final narrow = MadrassaErp.narrow(context);
        final pad = narrow ? Gsp.sp2 : Gsp.sp4;
        final studentsAsync = ref.watch(madrassaStudentsProvider(_effectiveBranch));
        final all = studentsAsync.valueOrNull ?? const <Map<String, dynamic>>[];
        final scoped = all.where(_inBranch).toList();

        return Scaffold(
          backgroundColor: c.background,
          body: _urduSafe(Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(context, scoped.length),
              _buildPendingRejoinRequests(all),
              if (scoped.isNotEmpty)
                Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(pad, Gsp.sp2, pad, 0),
                  child: _buildStats(context, scoped),
                ),
              Expanded(
                child: Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(pad, Gsp.sp2, pad, narrow ? 0 : Gsp.sp3),
                  child: studentsAsync.when(
                    loading: () => const Center(child: CircularProgressIndicator()),
                    error: (e, st) => Center(child: Text('Error loading students: $e', style: TextStyle(color: c.danger))),
                    data: (studentsList) {
                      final filteredStudents = _filterAndSort(studentsList);
                      if (filteredStudents.isEmpty) return _buildEmpty(context);

                      // Group students by batch
                      final Map<String, List<Map<String, dynamic>>> studentsByBatch = {};
                      for (final student in filteredStudents) {
                        final batch = (student['batch'] ?? student['status'] ?? 'active').toString();
                        studentsByBatch.putIfAbsent(batch, () => []).add(student);
                      }

                      // Define batch order - include pending and ensure ALL batches render
                      const batchOrder = ['active', 'pending', 'left', 'dropped', 'dropped_out', 'hifz_completed', 'hifz_complete', 'nazra_completed', 'nazra_complete', 'archived', 'inactive'];
                      final orderedBatches = [
                        ...batchOrder.where((b) => studentsByBatch.containsKey(b)),
                        ...studentsByBatch.keys.where((b) => !batchOrder.contains(b)),
                      ];

                      Future<void> refresh() async {
                        await MadrassaLocalStorage.downloadStudents(_effectiveBranch, force: false);
                        if (mounted) setState(() {});
                      }

                      if (narrow) {
                        return _buildPhoneList(context, orderedBatches, studentsByBatch, refresh);
                      }
                      return _buildRegister(context, orderedBatches, studentsByBatch, filteredStudents.length, refresh);
                    },
                  ),
                ),
              ),
            ],
          )),
        );
      },
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final c = context.comfort;
    return Container(
      decoration: BoxDecoration(color: c.surface, borderRadius: MadrassaErp.radius, border: Border.all(color: c.border)),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(GIcons.student, size: 44, color: c.textMuted.withValues(alpha: 0.6)),
              const SizedBox(height: 12),
              Text(
                context.isUrdu
                    ? 'اس برانچ (${widget.branchId.toUpperCase()}) میں کوئی طالب علم نہیں ملا'
                    : 'No students found in branch: ${widget.branchId.toUpperCase()}',
                textAlign: TextAlign.center,
                style: context.urduStyle(style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: c.textSecondary)),
              ),
              const SizedBox(height: 6),
              Text(
                context.isUrdu
                    ? 'اگر طلبہ دوسری برانچ (مثلاً گجرات) میں ہیں تو اوپر برانچ ڈراپ ڈاؤن تبدیل کریں، یا نیا طالب علم داخل کریں۔'
                    : 'If students are enrolled in another branch (e.g. Gujrat), switch the branch selector in the top bar, or click "+ Add Student".',
                textAlign: TextAlign.center,
                style: context.urduStyle(style: TextStyle(fontSize: 12.5, color: c.textMuted)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Slim figures for the branch roster; tapping one filters by that status / program.
  Widget _buildStats(BuildContext context, List<Map<String, dynamic>> scoped) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    int active = 0, hifz = 0, nazra = 0, boys = 0, girls = 0, left = 0, completed = 0;
    for (final d in scoped) {
      final st = (d['status'] ?? 'active').toString();
      if (st == 'active') {
        active++;
        if (_isNazra(d)) {
          nazra++;
        } else {
          hifz++;
        }
        final g = (d['gender'] ?? '').toString().toLowerCase();
        if (g == 'female' || g == 'girl') {
          girls++;
        } else {
          boys++;
        }
      } else if (st == 'hifz_completed' || st == 'nazra_completed') {
        completed++;
      } else if (st == 'left' || st == 'dropped' || st == 'dropped_out') {
        left++;
      }
    }
    void toggleStatus(String s) => setState(() => _statusFilter = _statusFilter == s ? 'all' : s);
    void toggleProgram(String p) => setState(() => _programFilter = _programFilter == p ? 'all' : p);
    return MadrassaErpStatStrip([
      MadrassaErpStat(
        label: urdu ? 'کل طلبہ' : 'Students',
        value: '${scoped.length}',
        icon: GIcons.users,
        color: c.brand,
        onTap: () => setState(() {
          _statusFilter = 'all';
          _programFilter = 'all';
        }),
      ),
      MadrassaErpStat(
        label: context.l.statusActive,
        value: '$active',
        caption: urdu ? '$boys لڑکے · $girls لڑکیاں' : '$boys boys · $girls girls',
        icon: GIcons.checkCircle,
        color: c.success,
        onTap: () => toggleStatus('active'),
      ),
      if (!LocalStorageService.isMadrassaNazraOnly(widget.branchId))
        MadrassaErpStat(label: urdu ? 'حفظ' : 'Hifz', value: '$hifz', icon: GIcons.quran, color: c.brand, onTap: () => toggleProgram('hifz')),
      MadrassaErpStat(label: urdu ? 'ناظرہ' : 'Nazra', value: '$nazra', icon: GIcons.book, color: c.info, onTap: () => toggleProgram('nazra')),
      MadrassaErpStat(
        label: urdu ? 'مکمل' : 'Completed',
        value: '$completed',
        icon: GIcons.star,
        color: c.info,
        onTap: () => toggleStatus('hifz_completed'),
      ),
      MadrassaErpStat(label: context.l.statusLeft, value: '$left', icon: GIcons.logout, color: c.danger, onTap: () => toggleStatus('left')),
    ]);
  }

  // ── Desktop register ───────────────────────────────────────────────────────

  Widget _headCell(String text, {int flex = 0, double? width, TextAlign align = TextAlign.start}) {
    final c = context.comfort;
    final t = Text(text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: align,
        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: c.textMuted, fontFamilyFallback: const ['Noori']));
    if (width != null) return SizedBox(width: width, child: t);
    return Expanded(flex: flex, child: t);
  }

  Widget _buildRegister(
    BuildContext context,
    List<String> orderedBatches,
    Map<String, List<Map<String, dynamic>>> studentsByBatch,
    int shownCount,
    Future<void> Function() refresh,
  ) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final wide = MediaQuery.sizeOf(context).width >= 1100;
    final showBranch = _effectiveBranch == 'all' || _effectiveIsAdmin;
    final actionsWidth = _isHQManager ? 150.0 : 82.0;

    final header = Container(
      height: MadrassaErp.headerHeight,
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
      color: c.surfaceSunken,
      child: Row(children: [
        _headCell('#', width: 34),
        _headCell(context.l.students, flex: 26),
        _headCell(context.l.rollNumber, flex: 8),
        _headCell(urdu ? 'پروگرام' : 'Program', flex: 10),
        if (wide) _headCell(urdu ? 'سیشن' : 'Session', flex: 8),
        if (wide) _headCell(context.l.contactPhone, flex: 11),
        _headCell(context.l.overallProgress, flex: 15),
        _headCell(urdu ? 'حیثیت' : 'Status', flex: 11),
        _headCell(context.l.todayActions, width: actionsWidth, align: TextAlign.end),
      ]),
    );

    final rows = <Widget>[];
    for (final batch in orderedBatches) {
      final list = studentsByBatch[batch];
      if (list == null) continue;
      rows.add(_buildBatchHeader(context, batch, list.length));
      for (int i = 0; i < list.length; i++) {
        rows.add(_buildRegisterRow(context, list[i], i, wide: wide, showBranch: showBranch, actionsWidth: actionsWidth));
      }
    }

    return MadrassaErpCard(
      title: context.l.studentRoster,
      subtitle: urdu ? '$shownCount طلبہ دکھائے گئے' : '$shownCount shown',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        Divider(height: 1, color: c.border),
        Expanded(
          child: RefreshIndicator(
            onRefresh: refresh,
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: rows.length,
              itemBuilder: (_, i) => rows[i],
            ),
          ),
        ),
      ]),
    );
  }

  Widget _buildRegisterRow(BuildContext context, Map<String, dynamic> d, int i,
      {required bool wide, required bool showBranch, required double actionsWidth}) {
    final c = context.comfort;
    final studentId = d['id'].toString();
    final name = (d['name'] ?? '').toString().trim();
    final branch = (d['branchId'] ?? d['branch'] ?? '').toString().toUpperCase().trim();
    final guardian = (d['guardianName'] ?? '').toString().trim();
    final caption = [
      if (guardian.isNotEmpty) guardian,
      if (showBranch && branch.isNotEmpty) branch,
    ].join('  ·  ');
    final cellStyle = TextStyle(fontSize: 12.5, color: c.textPrimary, fontFamilyFallback: const ['Noori']);

    return Material(
      color: i.isOdd ? c.surfaceSunken.withValues(alpha: 0.45) : c.surface,
      child: InkWell(
        onTap: () => _openStudentDetailPage(d),
        child: Container(
          height: MadrassaErp.rowHeight,
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border.withValues(alpha: 0.6)))),
          child: Row(children: [
            SizedBox(width: 34, child: Text('${i + 1}', style: TextStyle(fontSize: 12, color: c.textMuted))),
            Expanded(
              flex: 26,
              child: Row(children: [
                _studentAvatar(d, studentId),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    MadrassaUrduAwareText(name, color: c.textPrimary, size: 14),
                    if (caption.isNotEmpty)
                      Text(caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: c.textMuted, fontFamilyFallback: const ['Noori'])),
                  ]),
                ),
              ]),
            ),
            Expanded(
              flex: 8,
              child: Text(d['rollNumber']?.toString() ?? '?',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: cellStyle.copyWith(fontWeight: FontWeight.w600)),
            ),
            Expanded(flex: 10, child: Text(_programLabel(d), maxLines: 1, overflow: TextOverflow.ellipsis, style: cellStyle)),
            if (wide)
              Expanded(
                flex: 8,
                child: Text(_sessionLabel((d['session'] ?? '').toString()),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: cellStyle.copyWith(color: c.textSecondary)),
              ),
            if (wide)
              Expanded(
                flex: 11,
                child: Text(d['contactPhone']?.toString() ?? d['phone']?.toString() ?? '—',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: cellStyle.copyWith(color: c.textSecondary)),
              ),
            Expanded(flex: 15, child: Padding(padding: const EdgeInsetsDirectional.only(end: 12), child: _progressCell(context, d))),
            Expanded(
              flex: 11,
              child: Align(alignment: AlignmentDirectional.centerStart, child: _buildStatusChip(context, d)),
            ),
            SizedBox(
              width: actionsWidth,
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                IconButton(
                  icon: Icon(Icons.badge_outlined, size: 18, color: c.textSecondary),
                  tooltip: 'View Student Profile',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _openStudentDetailPage(d),
                ),
                if (_isHQManager) ...[
                  IconButton(
                    icon: Icon(Icons.swap_horiz_rounded, size: 18, color: c.info),
                    tooltip: context.isUrdu ? 'طالب علم کی برانچ تبدیل کریں' : 'Change Branch (HQ Only)',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _openBranchChange(context, d),
                  ),
                  IconButton(
                    icon: Icon(Icons.delete_outline, size: 18, color: c.danger),
                    tooltip: context.isUrdu ? 'طالب علم ڈیلیٹ کریں (صرف HQ)' : 'Delete Student (HQ Only)',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _confirmDeleteStudent(context, d),
                  ),
                ],
                StatusActionMenu(
                  student: d,
                  branchId: widget.branchId,
                  isAdmin: _effectiveIsAdmin,
                  t: RoleThemeScope.dataOf(context),
                  username: widget.username,
                  role: widget.role,
                  onStudentDeleted: () {
                    ref.invalidate(madrassaStudentsProvider(_effectiveBranch));
                  },
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  /// A slim group row ("Active · 42") between batches in the register / list.
  Widget _buildBatchHeader(BuildContext context, String batch, int count) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    String displayName;
    Color batchColor;
    IconData batchIcon;

    switch (batch) {
      case 'active':
        displayName = urdu ? 'فعال طلبہ' : 'Active Students';
        batchColor = c.success;
        batchIcon = Icons.check_circle;
        break;
      case 'pending':
        displayName = urdu ? 'زیر التواء' : 'Pending Students';
        batchColor = c.info;
        batchIcon = Icons.hourglass_top_rounded;
        break;
      case 'left':
        displayName = urdu ? 'چھوڑ گئے' : 'Students Left';
        batchColor = c.warning;
        batchIcon = Icons.exit_to_app;
        break;
      case 'dropped':
        displayName = urdu ? 'خارج' : 'Dropped Students';
        batchColor = c.danger;
        batchIcon = Icons.cancel;
        break;
      case 'hifz_complete':
      case 'hifz_completed':
        displayName = urdu ? 'حفظ مکمل' : 'Hifz Complete';
        batchColor = c.brand;
        batchIcon = Icons.auto_stories;
        break;
      case 'nazra_complete':
      case 'nazra_completed':
        displayName = urdu ? 'ناظرہ مکمل' : 'Nazra Complete';
        batchColor = c.info;
        batchIcon = Icons.menu_book_rounded;
        break;
      case 'archived':
        displayName = urdu ? 'آرکائیو شدہ' : 'Archived Students';
        batchColor = c.warning;
        batchIcon = Icons.archive_rounded;
        break;
      default:
        displayName = batch;
        batchColor = c.textMuted;
        batchIcon = Icons.people;
    }

    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
      decoration: BoxDecoration(
        color: Color.alphaBlend(batchColor.withValues(alpha: 0.06), c.surface),
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(children: [
        Icon(batchIcon, color: batchColor, size: 15),
        const SizedBox(width: 8),
        Flexible(
          child: Text(displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: batchColor, fontFamilyFallback: const ['Noori'])),
        ),
        const SizedBox(width: 6),
        Text('$count', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c.textMuted)),
      ]),
    );
  }

  // ── Phone list ─────────────────────────────────────────────────────────────

  Widget _buildPhoneList(
    BuildContext context,
    List<String> orderedBatches,
    Map<String, List<Map<String, dynamic>>> studentsByBatch,
    Future<void> Function() refresh,
  ) {
    final c = context.comfort;
    final items = <Widget>[];
    for (final batch in orderedBatches) {
      final list = studentsByBatch[batch];
      if (list == null) continue;
      items.add(_buildBatchHeader(context, batch, list.length));
      for (final d in list) {
        items.add(_buildPhoneRow(context, d));
      }
    }
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
        border: Border.all(color: c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: RefreshIndicator(
        onRefresh: refresh,
        child: ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 24),
          itemCount: items.length,
          itemBuilder: (_, i) => items[i],
        ),
      ),
    );
  }

  /// One compact student row: photo · name (Nastaliq) · roll/program/session ·
  /// status · menu. Tap to open the details (guardian, phone, progress, actions).
  Widget _buildPhoneRow(BuildContext context, Map<String, dynamic> d) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final studentId = d['id'].toString();
    final isExpanded = _expandedStudentIds.contains(studentId);
    final name = (d['name'] ?? '').toString().trim();
    final rollVal = (d['rollNumber'] ?? d['rollNo'] ?? '?').toString();
    final gender = (d['gender'] ?? '').toString().toLowerCase();
    final branch = (d['branchId'] ?? d['branch'] ?? '').toString().toUpperCase().trim();
    final caption = [
      '${urdu ? 'رول' : 'Roll'} $rollVal',
      _programLabel(d),
      if ((d['session'] ?? '').toString().isNotEmpty) _sessionLabel(d['session'].toString()),
      if (gender == 'female' || gender == 'girl') urdu ? 'لڑکی' : 'Girl',
      if ((_effectiveBranch == 'all' || _effectiveIsAdmin) && branch.isNotEmpty) branch,
    ].join(' · ');

    void toggle() => setState(() {
          if (isExpanded) {
            _expandedStudentIds.remove(studentId);
          } else {
            _expandedStudentIds.add(studentId);
          }
        });

    final row = InkWell(
      onTap: toggle,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(10, 6, 2, 6),
        child: Row(children: [
          _studentAvatar(d, studentId, size: 36),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              MadrassaUrduAwareText(name, color: c.textPrimary, size: 14),
              Text(caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: c.textMuted, fontFamilyFallback: const ['Noori'])),
            ]),
          ),
          const SizedBox(width: 6),
          ConstrainedBox(constraints: const BoxConstraints(maxWidth: 96), child: _buildStatusChip(context, d)),
          StatusActionMenu(
            student: d,
            branchId: _effectiveBranch,
            isAdmin: _effectiveIsAdmin,
            t: RoleThemeScope.dataOf(context),
            username: widget.username,
            role: widget.role,
            onStudentDeleted: () {
              ref.invalidate(madrassaStudentsProvider(_effectiveBranch));
            },
          ),
        ]),
      ),
    );

    return Container(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border.withValues(alpha: 0.7)))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        row,
        if (isExpanded) _buildPhoneDetails(context, d),
      ]),
    );
  }

  Widget _buildPhoneDetails(BuildContext context, Map<String, dynamic> d) {
    final c = context.comfort;
    String? reasonStr;
    final rawAudit = d['auditLog'];
    if (rawAudit is List && rawAudit.isNotEmpty) {
      final latest = rawAudit.last;
      if (latest is Map && latest['reason'] != null && latest['reason'].toString().trim().isNotEmpty) {
        final r = latest['reason'].toString().trim();
        final isStatusMatch = latest['status'] == d['status'];
        if (isStatusMatch && r != d['status'] && r != '${d['status']}:') reasonStr = r;
      }
    }
    Widget kv(String k, String v, CrossAxisAlignment align) => Column(crossAxisAlignment: align, children: [
          Text(k, style: context.urduStyle(style: TextStyle(fontSize: 10.5, color: c.textMuted))),
          const SizedBox(height: 1),
          Text(v,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5, color: c.textPrimary, fontFamilyFallback: const ['Noori'])),
        ]);
    final lines = (d['currentLines'] as num?)?.toInt() ?? int.tryParse(d['currentLines']?.toString() ?? '') ?? 0;
    return Container(
      margin: const EdgeInsetsDirectional.fromSTEB(10, 0, 10, 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: kv(context.l.guardianFullName, (d['guardianName'] ?? '—').toString(), CrossAxisAlignment.start)),
          const SizedBox(width: 8),
          Expanded(child: kv(context.l.contactPhone, (d['contactPhone'] ?? d['phone'] ?? '—').toString(), CrossAxisAlignment.end)),
        ]),
        if (reasonStr != null) ...[
          const SizedBox(height: 8),
          Row(children: [
            Icon(Icons.info_outline_rounded, size: 14, color: c.textMuted),
            const SizedBox(width: 6),
            Expanded(child: Text(reasonStr, style: TextStyle(fontSize: 11, color: c.textMuted, fontFamilyFallback: const ['Noori']))),
          ]),
        ],
        const SizedBox(height: 10),
        _buildProgressBar(context, d, lines),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 6, children: [
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 32)),
            onPressed: () => _openStudentDetailPage(d),
            icon: const Icon(Icons.badge_outlined, size: 16),
            label: Text(context.isUrdu ? 'پروفائل' : 'Profile'),
          ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 32)),
            onPressed: () => _showStudentProgressDialog(context, d),
            icon: const Icon(Icons.insights_rounded, size: 16),
            label: Text(context.l.moreInfo),
          ),
        ]),
      ]),
    );
  }

  // ── Controls (one slim row; desktop actions go into the hub bar) ───────────

  Widget _programChip(BuildContext context, String value, String label) {
    final c = context.comfort;
    final selected = _programFilter == value;
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => setState(() => _programFilter = value),
        child: Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? c.brandSoft : c.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: selected ? c.brand.withValues(alpha: 0.5) : c.border),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? c.brand : c.textSecondary,
                  fontFamilyFallback: const ['Noori'])),
        ),
      ),
    );
  }

  int get _activeFilterCount => [
        _statusFilter != 'all',
        _sessionFilter != 'all',
        _genderFilter != 'all',
        _branchFilter != 'all',
        _sortBy != 'rollNumber',
      ].where((x) => x).length;

  Widget _buildHeader(BuildContext context, int total) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final narrow = MadrassaErp.narrow(context);

    final search = SizedBox(
      height: 36,
      child: TextField(
        controller: _searchCtrl,
        style: TextStyle(fontSize: 13, color: c.textPrimary, fontFamilyFallback: const ['Noori']),
        decoration: InputDecoration(
          isDense: true,
          hintText: '${context.l.search}...',
          hintStyle: TextStyle(fontSize: 13, color: c.textMuted),
          prefixIcon: Icon(GIcons.search, size: 18, color: c.textMuted),
          suffixIcon: _searchQuery.isEmpty
              ? null
              : IconButton(
                  icon: Icon(GIcons.close, size: 16, color: c.textMuted),
                  onPressed: () => setState(() {
                    _searchCtrl.clear();
                    _searchQuery = '';
                  }),
                ),
          filled: true,
          fillColor: c.surfaceSunken,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          border: OutlineInputBorder(borderRadius: MadrassaErp.radius, borderSide: BorderSide(color: c.border)),
          enabledBorder: OutlineInputBorder(borderRadius: MadrassaErp.radius, borderSide: BorderSide(color: c.border)),
          focusedBorder: OutlineInputBorder(borderRadius: MadrassaErp.radius, borderSide: BorderSide(color: c.brand, width: 1.5)),
        ),
        onChanged: (val) => setState(() => _searchQuery = val),
      ),
    );

    final filterCount = _activeFilterCount;
    final filterBtn = Badge(
      isLabelVisible: filterCount > 0,
      label: Text('$filterCount'),
      backgroundColor: c.brand,
      textColor: c.onBrand,
      child: IconButton(
        tooltip: urdu ? 'فلٹر' : 'Filters',
        visualDensity: VisualDensity.compact,
        style: IconButton.styleFrom(
          backgroundColor: _showFilters ? c.brandSoft : c.surface,
          side: BorderSide(color: _showFilters ? c.brand.withValues(alpha: 0.5) : c.border),
          shape: const RoundedRectangleBorder(borderRadius: MadrassaErp.radius),
        ),
        icon: Icon(GIcons.filter, size: 18, color: _showFilters ? c.brand : c.textSecondary),
        onPressed: () => setState(() => _showFilters = !_showFilters),
      ),
    );

    final chips = Row(mainAxisSize: MainAxisSize.min, children: [
      _programChip(context, 'all', urdu ? 'سب' : 'All'),
      _programChip(context, 'hifz', urdu ? 'حفظ' : 'Hifz'),
      _programChip(context, 'nazra', urdu ? 'ناظرہ' : 'Nazra'),
    ]);

    final importBtn = (_canAddStudent && _effectiveIsAdmin)
        ? (narrow
            ? IconButton(
                tooltip: urdu ? 'درآمد کریں' : 'Import File',
                visualDensity: VisualDensity.compact,
                onPressed: _importStudentsFile,
                icon: Icon(GIcons.upload, size: 18, color: c.textSecondary),
              )
            : OutlinedButton.icon(
                style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 34)),
                onPressed: _importStudentsFile,
                icon: const Icon(GIcons.upload, size: 16),
                label: Text(urdu ? 'درآمد کریں' : 'Import File'),
              ))
        : null;
    final addBtn = _canAddStudent
        ? FilledButton.icon(
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            onPressed: () => showAddStudentDialog(
              context,
              widget.branchId,
              username: widget.username,
              role: widget.role,
            ),
            icon: const Icon(Icons.person_add_rounded, size: 16),
            label: Text(narrow ? (urdu ? 'نیا' : 'Add') : (urdu ? 'نیا طالب علم' : 'Add Student')),
          )
        : null;

    // Desktop inside the hub: the actions go into the hub's own top bar.
    final useHubSlot = MadrassaHubSlot.available(context) && !narrow;
    if (useHubSlot) {
      final slot = _urduSafe(Row(children: [
        Text(urdu ? '$total طلبہ' : '$total students', style: GText.caption(c.textMuted)),
        const Spacer(),
        ?importBtn,
        if (importBtn != null) const SizedBox(width: 6),
        ?addBtn,
      ]));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _publishedSlot = slot;
          MadrassaHubSlot.toolbar.value = slot;
        }
      });
    } else if (_publishedSlot != null) {
      // Went narrow: our actions are back in the row, so take them out of the hub bar.
      final old = _publishedSlot;
      _publishedSlot = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (identical(MadrassaHubSlot.toolbar.value, old)) MadrassaHubSlot.toolbar.value = null;
      });
    }

    final Widget mainRow;
    if (narrow) {
      mainRow = Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Expanded(child: search),
          const SizedBox(width: 6),
          filterBtn,
          if (importBtn != null) importBtn,
          if (addBtn != null) ...[const SizedBox(width: 4), addBtn],
        ]),
        const SizedBox(height: 6),
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: chips),
      ]);
    } else {
      mainRow = Row(children: [
        SizedBox(width: 320, child: search),
        const SizedBox(width: 8),
        filterBtn,
        const SizedBox(width: 12),
        chips,
        const Spacer(),
        if (!useHubSlot) ...[
          ?importBtn,
          if (importBtn != null) const SizedBox(width: 6),
          ?addBtn,
        ],
      ]);
    }

    return Container(
      decoration: BoxDecoration(color: c.surface, border: Border(bottom: BorderSide(color: c.border))),
      padding: EdgeInsetsDirectional.fromSTEB(narrow ? Gsp.sp2 : Gsp.sp4, 6, narrow ? Gsp.sp2 : Gsp.sp4, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        mainRow,
        if (_showFilters) ...[
          const SizedBox(height: 8),
          _buildFilterRow(context),
        ],
      ]),
    );
  }

  Widget _buildFilterRow(BuildContext context) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final narrow = MadrassaErp.narrow(context);
    final w = narrow ? (MediaQuery.sizeOf(context).width - Gsp.sp2 * 2 - 8) / 2 : 170.0;
    final showBranchDropdown = _effectiveIsAdmin || _effectiveBranch == 'all';

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (showBranchDropdown)
          MadrassaErpFilter<String>(
            label: urdu ? 'برانچ' : 'Branch',
            value: _branchFilter,
            width: w,
            options: {
              'all': urdu ? 'تمام برانچیں' : 'All Branches',
              for (final b in MadrassaLocalStorage.getAvailableBranchesForSelection()) b['id']!: b['name']!,
            },
            onChanged: (val) {
              setState(() {
                _branchFilter = val;
              });
              if (val != 'all') {
                MadrassaLocalStorage.downloadStudents(val);
              }
            },
          ),
        MadrassaErpFilter<String>(
          label: urdu ? 'حیثیت' : 'Status',
          value: _statusFilter,
          width: w,
          options: {
            'all': urdu ? 'تمام' : 'All Statuses',
            'active': context.l.statusActive,
            'inactive': urdu ? 'غیر فعال' : 'Inactive',
            'archived': context.l.statusArchived,
            'hifz_completed': context.l.statusHifzCompleted,
            'nazra_completed': context.l.statusNazraCompleted,
            'left': context.l.statusLeft,
          },
          onChanged: (val) => setState(() => _statusFilter = val),
        ),
        MadrassaErpFilter<String>(
          label: urdu ? 'ترتیب' : 'Sort By',
          value: _sortBy,
          width: w,
          options: {
            'rollNumber': urdu ? 'رول نمبر' : 'Roll Number',
            'progress': urdu ? 'پیش رفت' : 'Progress',
            'joinDate': urdu ? 'شمولیت کی تاریخ' : 'Join Date',
          },
          onChanged: (val) => setState(() => _sortBy = val),
        ),
        MadrassaErpFilter<String>(
          label: urdu ? 'سیشن' : 'Session',
          value: _sessionFilter,
          width: w,
          options: {
            'all': urdu ? 'تمام سیشنز' : 'All Sessions',
            'morning': urdu ? 'صبح' : 'Morning',
            'evening': urdu ? 'شام' : 'Evening',
            'night': urdu ? 'رات' : 'Night',
          },
          onChanged: (val) => setState(() => _sessionFilter = val),
        ),
        MadrassaErpFilter<String>(
          label: urdu ? 'جنس' : 'Gender',
          value: _genderFilter,
          width: w,
          options: {
            'all': urdu ? 'سب طلباء' : 'All Genders',
            'male': urdu ? 'صرف لڑکے' : 'Boys Only',
            'female': urdu ? 'صرف لڑکیاں' : 'Girls Only',
          },
          onChanged: (val) => setState(() => _genderFilter = val),
        ),
        if (_activeFilterCount > 0)
          TextButton.icon(
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact, foregroundColor: c.textSecondary),
            onPressed: () => setState(() {
              _statusFilter = 'all';
              _sessionFilter = 'all';
              _genderFilter = 'all';
              _branchFilter = 'all';
              _sortBy = 'rollNumber';
            }),
            icon: const Icon(GIcons.close, size: 14),
            label: Text(urdu ? 'صاف کریں' : 'Clear'),
          ),
      ],
    );
  }

  Future<void> _pickAndUploadPhoto(String studentId) async {
    final ImageSource? source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: context.comfort.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(14))),
      builder: (ctx) {
        final c = ctx.comfort;
        return _urduSafe(SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Text(
                  context.isUrdu ? 'طالب علم کی تصویر منتخب کریں' : 'Update Student Photo',
                  style: context.urduStyle(style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: c.textPrimary)),
                ),
              ),
              ListTile(
                dense: true,
                leading: Icon(Icons.camera_alt_outlined, color: c.brand),
                title: Text(
                  context.isUrdu ? 'کیمرہ سے تصویر لیں' : 'Take Photo with Camera',
                  style: context.urduStyle(style: TextStyle(color: c.textPrimary)),
                ),
                onTap: () => Navigator.pop(ctx, ImageSource.camera),
              ),
              ListTile(
                dense: true,
                leading: Icon(Icons.photo_library_outlined, color: c.brand),
                title: Text(
                  context.isUrdu ? 'گیلری سے منتخب کریں' : 'Choose from Gallery',
                  style: context.urduStyle(style: TextStyle(color: c.textPrimary)),
                ),
                onTap: () => Navigator.pop(ctx, ImageSource.gallery),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ));
      },
    );

    if (source == null) return;

    try {
      if (!mounted) return;
      setState(() => _uploadStates[studentId] = PhotoUploadStatus.uploading);

      final b64 = await ImageUploadService.pickAndProcessImage(source: source);
      if (b64 == null || b64.isEmpty) {
        if (mounted) setState(() => _uploadStates[studentId] = PhotoUploadStatus.idle);
        return;
      }

      final studentCache = MadrassaLocalStorage.getStudentCached(_effectiveBranch, studentId) ?? {'id': studentId, 'branchId': _effectiveBranch};
      studentCache['photoUrl'] = b64;
      studentCache['photoBase64'] = b64;
      studentCache['studentPhotoBase64'] = b64;
      studentCache['lastUpdatedAt'] = DateTime.now().toIso8601String();
      studentCache['syncStatus'] = 'pending';
      await MadrassaLocalStorage.cacheStudent(_effectiveBranch, studentId, studentCache);

      // Broadcast to LAN WebSocket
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
        debugPrint('[StudentManagementView] LAN broadcast error: $e');
      }

      // Always enqueue sync
      await LocalStorageService.enqueueSync({
        'type': 'save_madrassa_student',
        'branchId': _effectiveBranch,
        'studentId': studentId,
        'data': studentCache,
      });
      unawaited(SyncService().triggerUpload());

      if (mounted) {
        setState(() {
          _uploadStates[studentId] = PhotoUploadStatus.success;
        });
        AppToast.showSnackBar(context,
          SnackBar(
            content: Text(
              context.isUrdu ? 'تصویر کامیابی کے ساتھ اپ ڈیٹ ہو گئی' : 'Student photo updated successfully!',
              style: context.urduStyle(),
            ),
            backgroundColor: context.comfort.success,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _uploadStates[studentId] = PhotoUploadStatus.error);
      AppToast.showSnackBar(context,
        SnackBar(content: Text('Failed to update photo: $e'), backgroundColor: context.comfort.danger),
      );
    }
  }

  Widget _buildPendingRejoinRequests(List<Map<String, dynamic>> allStudents) {
    final docs = allStudents.where((d) => d['rejoinRequestStatus'] == 'pending').toList();
    if (docs.isEmpty) return const SizedBox.shrink();
    final c = context.comfort;
    final narrow = MadrassaErp.narrow(context);

    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(narrow ? Gsp.sp2 : Gsp.sp4, Gsp.sp2, narrow ? Gsp.sp2 : Gsp.sp4, 0),
      child: MadrassaCard(
        tone: c.warning,
        icon: Icons.hail_rounded,
        title: context.isUrdu ? 'دوبارہ داخلے کی درخواستیں (${docs.length})' : 'Pending Rejoining Requests (${docs.length})',
        padding: const EdgeInsets.all(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 220),
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: docs.length,
            separatorBuilder: (_, _) => Divider(height: 1, color: c.border),
            itemBuilder: (context, i) {
              final d = docs[i];
              final dynamic dateRaw = d['rejoinRequestDate'];
              DateTime? date;
              if (dateRaw is Timestamp) {
                date = dateRaw.toDate();
              } else if (dateRaw is String) {
                date = DateTime.tryParse(dateRaw);
              }
              final dateStr = date != null ? DateFormat('yyyy-MM-dd HH:mm').format(date) : '';

              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6.0),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${d['name'] ?? ''} (Roll: ${d['rollNumber'] ?? '?'})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: c.textPrimary, fontFamilyFallback: const ['Noori']),
                          ),
                          Text(
                            'Reason: "${d['rejoinRequestReason'] ?? 'No reason specified'}"${dateStr.isNotEmpty ? '  ·  $dateStr' : ''}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11.5, color: c.textMuted, fontFamilyFallback: const ['Noori']),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: () => _approveRejoin(d),
                      icon: const Icon(Icons.check, size: 14),
                      label: const Text('Approve', style: TextStyle(fontSize: 12)),
                      style: FilledButton.styleFrom(
                        backgroundColor: c.success,
                        foregroundColor: c.onBrand,
                        visualDensity: VisualDensity.compact,
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton.icon(
                      onPressed: () => _rejectRejoin(d),
                      icon: const Icon(Icons.close, size: 14),
                      label: const Text('Reject', style: TextStyle(fontSize: 12)),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: c.danger,
                        side: BorderSide(color: c.danger.withValues(alpha: 0.5)),
                        visualDensity: VisualDensity.compact,
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _approveRejoin(Map<String, dynamic> sData) async {
    final now = DateTime.now();
    final studentId = sData['id']?.toString() ?? '';
    if (studentId.isEmpty) return;

    final auditReason = 'Rejoin request approved. Notes: ${sData['rejoinRequestReason'] ?? ''}';
    final studentCache = MadrassaLocalStorage.getStudentCached(widget.branchId, studentId) ?? Map<String, dynamic>.from(sData);
    studentCache['status'] = 'active';
    studentCache['batch'] = 'active';
    studentCache['rejoinRequestStatus'] = null;
    studentCache['rejoinRequestReason'] = null;
    studentCache['rejoinRequestDate'] = null;
    studentCache['lastUpdatedAt'] = now.toIso8601String();

    final auditList = List<Map<String, dynamic>>.from(
      (studentCache['auditLog'] as List? ?? []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
    );
    auditList.add({
      'status': 'active',
      'type': 'rejoin_approval',
      'date': now.toIso8601String(),
      'reason': auditReason,
    });
    studentCache['auditLog'] = auditList;
    studentCache['lastUpdatedAt'] = now.toIso8601String();
    studentCache['syncStatus'] = 'pending';

    await MadrassaLocalStorage.cacheStudent(widget.branchId, studentId, studentCache);

    // Broadcast LAN
    try {
      final payload = RealtimeEvents.payload(
        type: RealtimeEvents.saveMadrassaStudent,
        data: {
          ...studentCache,
          'studentId': studentId,
        },
        branchId: widget.branchId,
      );
      RealtimeManager().sendMessage(payload);
    } catch (e) {
      debugPrint('[StudentManagementView] LAN broadcast error: $e');
    }

    // Always enqueue sync
    await LocalStorageService.enqueueSync({
      'type': 'save_madrassa_student',
      'branchId': widget.branchId,
      'studentId': studentId,
      'data': studentCache,
    });
    unawaited(SyncService().triggerUpload());

    // Central Audit Log in background
    unawaited(MadrassaAuditService.logAction(
      branchId: widget.branchId,
      editor: widget.username,
      role: widget.role,
      type: 'status_change',
      message: 'Approved rejoining request for student ${sData['name'] ?? ''} (Roll: ${sData['rollNumber'] ?? ''})',
      studentId: studentId,
      studentName: sData['name'],
    ));

    if (mounted) {
      AppToast.showSnackBar(context,
        SnackBar(content: Text('Rejoin approved for ${sData['name'] ?? ''}')),
      );
    }
  }

  Future<void> _rejectRejoin(Map<String, dynamic> sData) async {
    final reasonCtrl = TextEditingController();
    String? reasonError;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDs) {
          final c = context.comfort;
          return _urduSafe(AlertDialog(
            backgroundColor: c.surface,
            surfaceTintColor: Colors.transparent,
            shape: _dialogShape(context),
            title: Text('Reject Rejoin Request', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: c.textPrimary)),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Are you sure you want to reject the rejoin request for ${sData['name'] ?? ''}?',
                    style: TextStyle(fontSize: 13, color: c.textSecondary),
                  ),
                  const SizedBox(height: 14),
                  Text.rich(
                    TextSpan(children: [
                      const TextSpan(text: 'Rejection Reason'),
                      TextSpan(text: ' *', style: TextStyle(color: c.danger)),
                    ]),
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.textPrimary),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: reasonCtrl,
                    style: TextStyle(fontSize: 13, color: c.textPrimary),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'e.g. Class capacity reached.',
                      errorText: reasonError,
                      filled: true,
                      fillColor: c.surfaceSunken,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: reasonError != null ? c.danger : c.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: c.danger, width: 1.5),
                      ),
                    ),
                    onChanged: (v) {
                      if (reasonError != null) setDs(() => reasonError = null);
                    },
                  ),
                ],
              ),
            ),
            actions: [
              OutlinedButton(style: _compactOutlined, onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(
                onPressed: () {
                  if (reasonCtrl.text.trim().isEmpty) {
                    setDs(() {
                      reasonError = 'Rejection reason is required';
                    });
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                style: _compactFilled(context, c.danger),
                child: const Text('Reject'),
              ),
            ],
          ));
        },
      ),
    );

    if (confirm == true) {
      final now = DateTime.now();
      final studentId = sData['id']?.toString() ?? '';
      if (studentId.isEmpty) return;

      final customReason = reasonCtrl.text.trim();
      final finalReason = customReason.isEmpty ? 'Rejoin request rejected by teacher.' : 'Rejoin request rejected by teacher. Reason: $customReason';

      final studentCache = MadrassaLocalStorage.getStudentCached(widget.branchId, studentId) ?? Map<String, dynamic>.from(sData);
      studentCache['rejoinRequestStatus'] = 'rejected';
      studentCache['lastUpdatedAt'] = now.toIso8601String();

      final auditList = List<Map<String, dynamic>>.from(
        (studentCache['auditLog'] as List? ?? []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
      );
      auditList.add({
        'status': sData['status'] ?? 'left',
        'type': 'rejoin_rejection',
        'date': now.toIso8601String(),
        'reason': finalReason,
      });
      studentCache['auditLog'] = auditList;
      studentCache['lastUpdatedAt'] = now.toIso8601String();
      studentCache['syncStatus'] = 'pending';

      await MadrassaLocalStorage.cacheStudent(widget.branchId, studentId, studentCache);

      try {
        final payload = RealtimeEvents.payload(
          type: RealtimeEvents.saveMadrassaStudent,
          data: {
            ...studentCache,
            'studentId': studentId,
          },
          branchId: widget.branchId,
        );
        RealtimeManager().sendMessage(payload);
      } catch (e) {
        debugPrint('[StudentManagementView] LAN broadcast error: $e');
      }

      await LocalStorageService.enqueueSync({
        'type': 'save_madrassa_student',
        'branchId': widget.branchId,
        'studentId': studentId,
        'data': studentCache,
      });
      unawaited(SyncService().triggerUpload());

      unawaited(MadrassaAuditService.logAction(
        branchId: widget.branchId,
        editor: widget.username,
        role: widget.role,
        type: 'status_change',
        message: 'Rejected rejoining request for student ${sData['name'] ?? ''} (Roll: ${sData['rollNumber'] ?? ''}). Reason: $customReason',
        studentId: studentId,
        studentName: sData['name'],
      ));

      if (mounted) {
        AppToast.showSnackBar(context,
          SnackBar(content: Text('Rejoin rejected for ${sData['name'] ?? ''}')),
        );
      }
    }
  }
}
