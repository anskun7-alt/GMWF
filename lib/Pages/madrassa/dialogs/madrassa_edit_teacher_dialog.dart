// lib/pages/madrassa/dialogs/madrassa_edit_teacher_dialog.dart
//
// Allows Madrassa Principals to edit any teacher's details:
// full name, email, phone, CNIC, address, teaching specialization,
// shift/sessions, active status, profile picture, ID doc, and optional password reset.
//
// Look (2026-11-27): theme tokens only, radius 14, compact fields,
// title · content · actions. Urdu text falls back to Noori Nastaliq.

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;

import '../../../design/design_system.dart';
import '../../../services/image_upload_service.dart';
import '../../../widgets/photo_viewer.dart';
import '../../../services/offline_auth_service.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/branch_directory.dart';
import '../../../services/branch_scope.dart';
import '../../../services/finance_local_storage.dart';
import '../../../services/teacher_employee_link.dart';
import '../../../services/sync_service.dart';
import '../../../widgets/gmwf_dialog.dart';
import '../../../widgets/gmwf_select.dart';
import '../madrassa_strings.dart';
import '../utils/madrassa_local_storage.dart';

/// Shows the Edit Teacher dialog. Returns `true` if changes were saved.
Future<bool?> showMadrassaEditTeacherDialog(
  BuildContext context, {
  required String branchId,
  required Map<String, dynamic> teacher,
  required String principalUsername,
}) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => MadrassaEditTeacherDialog(
      branchId: branchId,
      teacher: teacher,
      principalUsername: principalUsername,
    ),
  );
}

class MadrassaEditTeacherDialog extends StatefulWidget {
  final String branchId;
  final Map<String, dynamic> teacher;
  final String principalUsername;

  const MadrassaEditTeacherDialog({
    super.key,
    required this.branchId,
    required this.teacher,
    required this.principalUsername,
  });

  @override
  State<MadrassaEditTeacherDialog> createState() => _MadrassaEditTeacherDialogState();
}

class _MadrassaEditTeacherDialogState extends State<MadrassaEditTeacherDialog> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _nameCtrl;
  late final TextEditingController _usernameCtrl;
  late final TextEditingController _emailCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _cnicCtrl;
  late final TextEditingController _addressCtrl;
  late final TextEditingController _passwordCtrl;

  late String _session;
  late String _teachingType;
  late bool _isActive;

  Uint8List? _profileBytes;
  String? _profileBase64;
  String? _idDocBase64;

  bool _obscurePass = true;
  bool _saving = false;

  /// The teacher's own branch (moved only by HQ roles).
  late String _branchId;
  late final String _branchAtOpen;

  /// The HR employee record this login is linked to (by hand), or null.
  String? _linkedEmpId;
  late final String? _linkedEmpAtOpen;

  /// Chairman / HQ Manager / CEO: may move a teacher to another branch and delete for good.
  bool get _isHq => BranchScope.canAccessOtherBranches();

  @override
  void initState() {
    super.initState();

    final t = widget.teacher;
    _branchId = BranchDirectory.canonical(t['branchId']?.toString()) ??
        BranchDirectory.canonical(widget.branchId) ??
        widget.branchId.toLowerCase().trim();
    _branchAtOpen = _branchId;
    _linkedEmpId = TeacherEmployeeLink.employeeIdOf(t);
    _linkedEmpAtOpen = _linkedEmpId;
    var initialName = (t['displayName'] ?? t['name'] ?? t['username'] ?? '').toString();
    final lowerInitial = initialName.toLowerCase().trim();
    if (lowerInitial == 'hifz' || lowerInitial == 'nazra' || lowerInitial == 'both' || lowerInitial == 'hifz & nazra') {
      final fallback = (t['displayName'] ?? t['username'] ?? '').toString();
      initialName = (fallback.toLowerCase().trim() == lowerInitial) ? '' : fallback;
    }
    _nameCtrl = TextEditingController(text: initialName);
    _usernameCtrl = TextEditingController(text: (t['username'] ?? '').toString());
    _emailCtrl = TextEditingController(text: (t['email'] ?? '').toString());
    _phoneCtrl = TextEditingController(text: (t['phone'] ?? '').toString());
    _cnicCtrl = TextEditingController(text: (t['identification'] ?? t['cnic'] ?? '').toString());
    _addressCtrl = TextEditingController(text: (t['address'] ?? '').toString());
    _passwordCtrl = TextEditingController();

    // Session shift
    final s = (t['session'] ?? 'morning').toString().toLowerCase();
    _session = ['morning', 'evening', 'night', 'all'].contains(s) ? s : 'morning';

    // Teaching specialization
    final rawSpec = (t['specialization'] ?? t['teachingType'] ?? t['name'] ?? 'hifz').toString().toLowerCase();
    if (rawSpec.contains('both') || rawSpec.contains('all')) {
      _teachingType = 'both';
    } else if (rawSpec.contains('nazra')) {
      _teachingType = 'nazra';
    } else {
      _teachingType = 'hifz';
    }

    _isActive = t['status']?.toString().toLowerCase() != 'inactive' &&
        t['isActive'] != false &&
        t['status']?.toString().toLowerCase() != 'offboarded';

    _profileBase64 = (t['profilePictureBase64'] ?? t['profilePictureUrl'] ?? t['avatarUrl'])?.toString();
    _idDocBase64 = (t['identificationBase64'] ?? t['idDocBase64'])?.toString();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _usernameCtrl.dispose();
    _emailCtrl.dispose();
    _phoneCtrl.dispose();
    _cnicCtrl.dispose();
    _addressCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  String _t(String en, String ur) => context.isUrdu ? ur : en;

  Future<void> _pickPhoto() async {
    try {
      final source = await ImageUploadService.showSourceDialog(context, title: 'Profile Photo');
      if (source == null) return;
      final b64 = await ImageUploadService.pickAndProcessImage(source: source, quality: 85);
      if (b64 == null || b64.isEmpty || !mounted) return;
      final bytes = ImageUploadService.decodeBase64ToBytes(b64);
      if (bytes == null) return;
      setState(() {
        _profileBytes = bytes;
        _profileBase64 = b64;
      });
      _snack('Profile photo updated ✓', success: true);
    } catch (e) {
      _snack('Could not load image: $e', error: true);
    }
  }

  Future<void> _pickIdDoc() async {
    try {
      final source = await ImageUploadService.showSourceDialog(context, title: 'Upload CNIC / ID Document');
      if (source == null) return;
      final b64 = await ImageUploadService.pickAndProcessImage(source: source, quality: 90);
      if (b64 == null || b64.isEmpty || !mounted) return;
      setState(() => _idDocBase64 = b64);
      _snack('ID document updated ✓', success: true);
    } catch (e) {
      _snack('Could not pick document: $e', error: true);
    }
  }

  void _snack(String msg, {bool error = false, bool success = false}) {
    if (!mounted) return;
    final c = context.comfort;
    AppToast.showSnackBar(context, SnackBar(
      content: Row(children: [
        Icon(
          error ? GIcons.error : success ? GIcons.checkCircle : GIcons.info,
          color: c.onBrand,
          size: 17,
        ),
        const SizedBox(width: 9),
        Expanded(child: Text(msg, style: GText.body2(c.onBrand))),
      ]),
      backgroundColor: error ? c.danger : success ? c.success : c.info,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      margin: const EdgeInsets.all(16),
      duration: const Duration(seconds: 3),
    ));
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);

    final teacherId = widget.teacher['id'] ?? widget.teacher['uid'] ?? _usernameCtrl.text.trim();
    final updatedData = Map<String, dynamic>.from(widget.teacher);

    final newPass = _passwordCtrl.text.trim();

    final cleanUsername = _usernameCtrl.text.trim();
    final cleanUsernameLower = cleanUsername.toLowerCase();
    final cleanEmail = _emailCtrl.text.trim().toLowerCase();

    updatedData['displayName'] = _nameCtrl.text.trim();
    updatedData['name'] = _nameCtrl.text.trim();
    updatedData['username'] = cleanUsername;
    updatedData['usernameLower'] = cleanUsernameLower;
    updatedData['email'] = cleanEmail;
    updatedData['phone'] = _phoneCtrl.text.trim();
    updatedData['identification'] = _cnicCtrl.text.trim();
    updatedData['cnic'] = _cnicCtrl.text.trim();
    updatedData['address'] = _addressCtrl.text.trim();
    updatedData['specialization'] = _teachingType;
    updatedData['teachingType'] = _teachingType;
    updatedData['session'] = _session;
    updatedData['sessions'] = _session == 'all' ? ['morning', 'evening', 'night'] : [_session];
    updatedData['isActive'] = _isActive;
    updatedData['status'] = _isActive ? 'active' : 'inactive';
    updatedData['accountStatus'] = _isActive ? 'active' : 'inactive';
    updatedData['lastUpdatedBy'] = widget.principalUsername;
    updatedData['lastUpdatedAt'] = DateTime.now().toIso8601String();

    // Branch: id and name always together (Neelam had id "gujrat" with name "Karachi",
    // so she kept showing in Gujrat). Only HQ roles can pick another branch.
    updatedData['branchId'] = _branchId;
    updatedData['branch'] = _branchId;
    updatedData['branchName'] = BranchDirectory.nameOf(_branchId);

    // Employee link (by hand only).
    if (_linkedEmpId != null) {
      final emp = FinanceLocalStorage.getEmployee(_linkedEmpId!);
      updatedData['linkedEmployeeId'] = _linkedEmpId;
      updatedData['employeeId'] = _linkedEmpId;
      if (emp != null) updatedData['linkedEmployeeName'] = (emp['name'] ?? '').toString();
    } else {
      // Emptied, not removed: the save merges over the stored copy, which still has them.
      updatedData['linkedEmployeeId'] = '';
      updatedData['employeeId'] = '';
      updatedData['linkedEmployeeName'] = '';
    }

    if (_profileBase64 != null) {
      updatedData['profilePictureBase64'] = _profileBase64;
      updatedData['profilePictureUrl'] = _profileBase64;
      updatedData['avatarUrl'] = _profileBase64;
    }
    if (_idDocBase64 != null) {
      updatedData['identificationBase64'] = _idDocBase64;
      updatedData['idDocBase64'] = _idDocBase64;
    }

    try {
      // 1. Password change if requested
      if (newPass.isNotEmpty) {
        updatedData['password'] = newPass;
        updatedData['passwordHash'] = LocalStorageService.hashPassword(newPass);
        if (cleanEmail.isNotEmpty) {
          await OfflineAuthService.saveCredentials(
            usernameOrEmail: cleanEmail,
            password: newPass,
            userData: updatedData,
            setAsLastLoggedIn: false,
          );
        }
        if (cleanUsernameLower.isNotEmpty && cleanUsernameLower != cleanEmail) {
          await OfflineAuthService.saveCredentials(
            usernameOrEmail: cleanUsernameLower,
            password: newPass,
            userData: updatedData,
            setAsLastLoggedIn: false,
          );
        }
        try {
          await FirebaseFirestore.instance.collection('users').doc(teacherId.toString()).set({
            'password': newPass,
            'passwordHash': LocalStorageService.hashPassword(newPass),
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
        } catch (e, st) { logQuiet(e, st, 'madrassa_edit_teacher_dialog#1'); }
      }

      // 2. Save profile: dated, written under every key of the account, queued, and the
      //    old branch's cloud copy removed (staleBranchIds). The saveLocalUser call that
      //    ran first is gone: it wrote the new branch before this save could see the old
      //    one, kept the old date and put a removed employee link back.
      await MadrassaLocalStorage.saveTeacherProfileLocalAndSync(
        branchId: widget.branchId,
        teacherId: teacherId.toString(),
        teacherData: updatedData,
      );

      // 3. The employee side of the link (writes the employee record; cloud behind).
      if (_linkedEmpId != _linkedEmpAtOpen) {
        if (_linkedEmpId != null) {
          unawaited(FinanceLocalStorage.linkUserToEmployee(userId: teacherId.toString(), employeeId: _linkedEmpId!));
        } else {
          unawaited(FinanceLocalStorage.unlinkUserAndEmployee(userId: teacherId.toString(), employeeId: _linkedEmpAtOpen));
        }
      }

      if (!mounted) return;
      _snack('Teacher details updated successfully ✓', success: true);
      Navigator.of(context).pop(true);
    } catch (e) {
      _snack('Failed to update teacher: $e', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Urdu letters fall back to Noori Nastaliq everywhere in the dialog.
  static Widget _urduSafe(Widget child) => Builder(builder: (context) {
        final theme = Theme.of(context);
        return Theme(
          data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
          child: DefaultTextStyle.merge(style: const TextStyle(fontFamilyFallback: ['Noori']), child: child),
        );
      });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    return _urduSafe(Dialog(
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820, maxHeight: 820),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(c),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(Gsp.sp4),
                child: Form(
                  key: _formKey,
                  child: LayoutBuilder(builder: (context, box) {
                    final wide = box.maxWidth >= 640;
                    final pairWide = box.maxWidth >= 420;
                    Widget pair(Widget a, Widget b) => pairWide && !wide
                        ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Expanded(child: a),
                            const SizedBox(width: Gsp.sp3),
                            Expanded(child: b),
                          ])
                        : Column(children: [a, const SizedBox(height: Gsp.sp3), b]);
                    const gap = SizedBox(height: Gsp.sp3);
                    final account = _group(c, GIcons.lock, _t('Sign-in', 'لاگ اِن'), [
                      _field(
                        ctrl: _nameCtrl,
                        label: _t('Full name *', 'پورا نام *'),
                        icon: GIcons.profile,
                        validator: (v) => (v?.trim().isEmpty ?? true) ? 'Required' : null,
                      ),
                      gap,
                      pair(
                        _field(
                          ctrl: _usernameCtrl,
                          label: _t('Username *', 'یوزرنیم *'),
                          icon: GIcons.contact,
                          validator: (v) => (v?.trim().isEmpty ?? true) ? 'Required' : null,
                        ),
                        _field(
                          ctrl: _emailCtrl,
                          label: _t('Email *', 'ای میل *'),
                          icon: GIcons.email,
                          keyboardType: TextInputType.emailAddress,
                          validator: (v) {
                            if (v == null || v.trim().isEmpty) return 'Required';
                            if (!v.contains('@')) return 'Invalid email';
                            return null;
                          },
                        ),
                      ),
                      gap,
                      _passwordField(c),
                    ]);
                    final contact = _group(c, GIcons.phone, _t('Contact & ID', 'رابطہ اور شناخت'), [
                      pair(
                        _field(
                          ctrl: _cnicCtrl,
                          label: _t('CNIC / National ID', 'شناختی کارڈ'),
                          icon: GIcons.fingerprint,
                          hint: '42101-1234567-8',
                          keyboardType: TextInputType.number,
                          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d-]'))],
                        ),
                        _field(
                          ctrl: _phoneCtrl,
                          label: _t('Phone number', 'فون نمبر'),
                          icon: GIcons.phone,
                          hint: '03001234567',
                          keyboardType: TextInputType.phone,
                        ),
                      ),
                      gap,
                      _field(
                        ctrl: _addressCtrl,
                        label: _t('Residential address', 'رہائشی پتہ'),
                        icon: GIcons.location,
                        maxLines: 2,
                      ),
                      gap,
                      _docTile(c),
                    ]);
                    final teaching = _group(c, GIcons.quran, _t('Teaching', 'تدریس'), [
                      _miniLabel(c, _t('Specialization', 'تدریسی شعبہ')),
                      _teachingTypeSelector(c),
                      const SizedBox(height: Gsp.sp3),
                      _miniLabel(c, _t('Shift', 'شفٹ')),
                      _sessionSelector(c),
                    ]);
                    final status = _group(c, GIcons.shield, _t('Account status', 'اکاؤنٹ کی حالت'), [_statusTile(c)]);
                    final links = _group(c, GIcons.branch, _t('Branch and employee record', 'برانچ اور ملازم ریکارڈ'), [
                      _branchPicker(c),
                      const SizedBox(height: Gsp.sp3),
                      _employeeLinkTile(c),
                    ]);
                    if (!wide) {
                      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        account, gap, contact, gap, links, gap, teaching, gap, status,
                      ]);
                    }
                    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(flex: 11, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [account, gap, contact])),
                      const SizedBox(width: Gsp.sp3),
                      Expanded(flex: 9, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [links, gap, teaching, gap, status])),
                    ]);
                  }),
                ),
              ),
            ),
            _buildActions(c),
          ],
        ),
      ),
    ));
  }

  Widget _buildHeader(GComfortColors c) {
    final name = _nameCtrl.text.trim();
    final branchLabel = _branchId.isEmpty ? '' : BranchDirectory.nameOf(_branchId);
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, Gsp.sp4, Gsp.sp2, Gsp.sp4),
      decoration: BoxDecoration(color: c.surfaceSunken, border: Border(bottom: BorderSide(color: c.border))),
      child: Row(
        children: [
          _buildPhotoSection(c),
          const SizedBox(width: Gsp.sp4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_t('Edit teacher', 'استاد میں ترمیم'), style: GText.caption(c.textMuted)),
                Text(
                  name.isEmpty ? _t('Teacher', 'استاد') : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GText.h3(c.textPrimary).copyWith(fontFamilyFallback: const ['Noori']),
                ),
                const SizedBox(height: Gsp.sp1),
                Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp1, children: [
                  if (branchLabel.isNotEmpty) _pill(c, GIcons.branch, branchLabel, c.brand),
                  _pill(c, _isActive ? GIcons.checkCircle : GIcons.block, _isActive ? _t('Active', 'فعال') : _t('Suspended', 'معطل'),
                      _isActive ? c.success : c.danger),
                ]),
              ],
            ),
          ),
          IconButton(
            tooltip: _t('Close', 'بند کریں'),
            icon: Icon(GIcons.close, size: 20, color: c.textMuted),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  /// The saved branch name says another branch than the branch id (Neelam: id Gujrat,
  /// name Karachi). Shown so HQ can put it right.
  String? get _mismatchName {
    final named = BranchDirectory.canonical(widget.teacher['branchName']?.toString());
    final own = BranchDirectory.canonical(widget.teacher['branchId']?.toString());
    if (named == null || own == null || named == own) return null;
    return BranchDirectory.nameOf(named);
  }

  Widget _branchPicker(GComfortColors c) {
    final branches = BranchDirectory.list();
    final mismatch = _mismatchName;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _miniLabel(c, _t('Branch', 'برانچ')),
      if (_isHq)
        GmwfSelect<String>(
          label: _t('Branch', 'برانچ'),
          showLabel: false,
          expand: true,
          height: 40,
          value: _branchId,
          hint: _t('Choose a branch', 'برانچ منتخب کریں'),
          items: [for (final b in branches) GmwfSelectItem<String>(b['id']!, b['name']!)],
          onChanged: (v) => setState(() => _branchId = v),
        )
      else
        Row(children: [
          Icon(GIcons.branch, size: 16, color: c.textMuted),
          const SizedBox(width: 6),
          Expanded(child: Text(BranchDirectory.nameOf(_branchId), style: GText.body2Bold(c.textPrimary))),
        ]),
      if (!_isHq)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(_t('Only HQ can move a teacher to another branch.', 'استاد کی برانچ صرف ہیڈ آفس بدل سکتا ہے۔'),
              style: GText.caption(c.textMuted)),
        ),
      if (_branchId != _branchAtOpen)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            _t('On Save: moves from ${BranchDirectory.nameOf(_branchAtOpen)} to ${BranchDirectory.nameOf(_branchId)} on every PC. '
                'Her past attendance stays with the old branch.',
                'محفوظ کرنے پر ${BranchDirectory.nameOf(_branchAtOpen)} سے ${BranchDirectory.nameOf(_branchId)} منتقل۔ پرانی حاضری پرانی برانچ میں رہے گی۔'),
            style: GText.caption(c.brand),
          ),
        )
      else if (mismatch != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            _t('Saved branch name says $mismatch but she is listed in ${BranchDirectory.nameOf(_branchId)}. '
                '${_isHq ? 'Pick the right branch and Save.' : 'Ask HQ to set the right branch.'}',
                'محفوظ نام $mismatch کہتا ہے مگر فہرست ${BranchDirectory.nameOf(_branchId)} میں ہے۔'),
            style: GText.caption(c.warning),
          ),
        ),
    ]);
  }

  Widget _employeeLinkTile(GComfortColors c) {
    final emp = _linkedEmpId == null ? null : FinanceLocalStorage.getEmployee(_linkedEmpId!);
    final name = emp == null ? '' : (emp['name'] ?? '').toString();
    final dept = emp == null ? '' : (emp['department'] ?? emp['designation'] ?? '').toString();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _miniLabel(c, _t('Employee record (Office)', 'ملازم ریکارڈ (آفس)')),
      Container(
        padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp1, Gsp.sp2),
        decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10)),
        child: Row(children: [
          Icon(_linkedEmpId == null ? GIcons.info : GIcons.checkCircle, size: 16,
              color: _linkedEmpId == null ? c.warning : c.success),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                _linkedEmpId == null
                    ? _t('Not linked to an employee', 'کسی ملازم سے منسلک نہیں')
                    : (name.isEmpty ? _t('Linked (employee not on this PC)', 'منسلک (ملازم اس پی سی پر نہیں)') : name),
                style: GText.body2Bold(c.textPrimary),
              ),
              Text(
                _linkedEmpId == null
                    ? _t('Link her to share attendance with Office.', 'منسلک کریں تاکہ حاضری آفس کے ساتھ ایک رہے۔')
                    : _t('Attendance marked here also goes to Office${dept.isEmpty ? '' : ' · $dept'}.',
                        'یہاں لگی حاضری آفس میں بھی جائے گی۔'),
                style: GText.caption(c.textMuted),
              ),
            ]),
          ),
          if (_linkedEmpId != null)
            TextButton(
              onPressed: () => setState(() => _linkedEmpId = null),
              child: Text(_t('Unlink', 'الگ کریں')),
            ),
          TextButton(
            onPressed: _pickEmployee,
            child: Text(_linkedEmpId == null ? _t('Link', 'منسلک کریں') : _t('Change', 'بدلیں')),
          ),
        ]),
      ),
    ]);
  }

  Future<void> _pickEmployee() async {
    final teacher = {
      ...widget.teacher,
      'name': _nameCtrl.text.trim(),
      'cnic': _cnicCtrl.text.trim(),
      'phone': _phoneCtrl.text.trim(),
    };
    final all = FinanceLocalStorage.getEmployees(_isHq ? 'all' : _branchId);
    final list = TeacherEmployeeLink.candidates(teacher, all);
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        var query = '';
        return StatefulBuilder(builder: (ctx, setS) {
          final q = query.toLowerCase();
          final shown = q.isEmpty
              ? list
              : list.where((e) => '${e['name']} ${e['cnic']} ${e['phone']}'.toLowerCase().contains(q)).toList();
          return GmwfDialog(
            icon: GIcons.profile,
            title: _t('Link to an employee', 'ملازم سے منسلک کریں'),
            subtitle: _t('Same CNIC or phone are listed first.', 'ایک جیسا شناختی کارڈ یا فون پہلے۔'),
            body: SizedBox(
              width: 460,
              height: 380,
              child: Column(children: [
                TextField(
                  autofocus: true,
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(GIcons.search, size: 18, color: c.textMuted),
                    hintText: _t('Search name, CNIC or phone', 'نام، شناختی کارڈ یا فون'),
                  ),
                  onChanged: (v) => setS(() => query = v.trim()),
                ),
                const SizedBox(height: Gsp.sp2),
                Expanded(
                  child: shown.isEmpty
                      ? Center(child: Text(_t('No employee found', 'کوئی ملازم نہیں ملا'), style: GText.body2(c.textMuted)))
                      : ListView.builder(
                          itemCount: shown.length,
                          itemBuilder: (_, i) {
                            final e = shown[i];
                            final id = (e['id'] ?? e['localId'] ?? '').toString();
                            final strong = TeacherEmployeeLink.isStrongMatch(teacher, e);
                            return ListTile(
                              dense: true,
                              leading: Icon(strong ? GIcons.checkCircle : GIcons.profile,
                                  size: 18, color: strong ? c.success : c.textMuted),
                              title: Text((e['name'] ?? '').toString(), style: GText.body2Bold(c.textPrimary)),
                              subtitle: Text(
                                [
                                  BranchDirectory.nameOf((e['branchId'] ?? '').toString()),
                                  (e['department'] ?? e['designation'] ?? '').toString(),
                                  (e['cnic'] ?? '').toString(),
                                  if (strong) _t('Same CNIC / phone', 'ایک جیسا'),
                                ].where((s) => s.trim().isNotEmpty).join(' · '),
                                style: GText.caption(c.textMuted),
                              ),
                              onTap: id.isEmpty ? null : () => Navigator.pop(ctx, id),
                            );
                          },
                        ),
                ),
              ]),
            ),
          );
        });
      },
    );
    if (picked != null && mounted) setState(() => _linkedEmpId = picked);
  }

  /// HQ only. Removes the login on every PC (the shared deleted list stops any copy coming
  /// back). Her madrassa attendance history and the linked employee record are kept.
  Future<void> _deletePermanently() async {
    final name = _nameCtrl.text.trim().isEmpty ? _t('this teacher', 'اس استاد') : _nameCtrl.text.trim();
    final ok = await confirmGmwf(
      context,
      title: _t('Delete $name permanently?', '$name کو مستقل حذف کریں؟'),
      message: _t(
          'The login is removed on every PC and cannot sign in again. Past attendance stays. '
              'The employee record in Office is not touched. To stop her for a while, switch the account off instead.',
          'لاگ اِن ہر پی سی سے ہٹ جائے گا۔ پرانی حاضری رہے گی۔ آفس کا ملازم ریکارڈ نہیں بدلے گا۔'),
      confirmLabel: _t('Delete permanently', 'مستقل حذف کریں'),
      danger: true,
      icon: GIcons.delete,
    );
    if (!ok || !mounted) return;
    setState(() => _saving = true);
    try {
      final t = widget.teacher;
      await LocalStorageService.deleteUserOffline(
        uid: (t['uid'] ?? t['id'] ?? '').toString(),
        branchId: _branchAtOpen,
        email: (t['email'] ?? '').toString(),
        username: (t['usernameLower'] ?? t['username'] ?? '').toString(),
      );
      unawaited(SyncService().triggerUpload(urgent: true));
      if (!mounted) return;
      _snack(_t('$name was deleted.', '$name حذف ہو گیا۔'), success: true);
      Navigator.of(context).pop(true);
    } catch (e) {
      _snack(_t('Could not delete: $e', 'حذف نہیں ہو سکا: $e'), error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _pill(GComfortColors c, IconData icon, String text, Color tone) => Container(
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: 2),
        decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 12, color: tone),
          const SizedBox(width: 4),
          Text(text, style: GText.caption(tone).copyWith(fontWeight: FontWeight.w600)),
        ]),
      );

  /// One titled group of fields on a soft card.
  Widget _group(GComfortColors c, IconData icon, String title, List<Widget> children) => Container(
        padding: const EdgeInsets.all(Gsp.sp3),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _sectionTitle(c, icon, title),
          ...children,
        ]),
      );

  Widget _miniLabel(GComfortColors c, String text) => Padding(
        padding: const EdgeInsets.only(bottom: Gsp.sp1),
        child: Text(text, style: GText.caption(c.textMuted)),
      );

  Widget _buildActions(GComfortColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp2 + 2, Gsp.sp4, Gsp.sp2 + 2),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (_isHq)
            TextButton.icon(
              onPressed: _saving ? null : _deletePermanently,
              icon: Icon(GIcons.delete, size: 16, color: c.danger),
              label: Text(_t('Delete permanently', 'مستقل حذف کریں'), style: GText.label(c.danger)),
            ),
          const Spacer(),
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: Text(_t('Cancel', 'منسوخ')),
          ),
          const SizedBox(width: Gsp.sp2),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: _saving
                ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(color: c.onBrand, strokeWidth: 2))
                : const Icon(GIcons.save, size: 16),
            label: Text(_saving ? _t('Saving changes...', 'محفوظ ہو رہا ہے...') : _t('Save changes', 'تبدیلیاں محفوظ کریں')),
          ),
        ],
      ),
    );
  }

  /// The current photo: freshly picked bytes, a stored base64 string, or a URL.
  ImageProvider? _photoProvider() {
    if (_profileBytes != null) return MemoryImage(_profileBytes!);
    final raw = _profileBase64?.trim();
    if (raw == null || raw.isEmpty) return null;
    if (raw.startsWith('http')) return NetworkImage(raw);
    final bytes = ImageUploadService.decodeBase64ToBytes(raw);
    return bytes == null ? null : MemoryImage(bytes);
  }

  Widget _buildPhotoSection(GComfortColors c) {
    final image = _photoProvider();
    return Center(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          InkWell(
            customBorder: const CircleBorder(),
            onTap: () {
              final raw = _profileBase64?.trim();
              if (_profileBytes == null && raw != null && raw.isNotEmpty) {
                GmwfPhotoViewer.show(context, source: raw, title: _nameCtrl.text.trim(), urdu: context.isUrdu, onChange: _pickPhoto);
              } else {
                _pickPhoto();
              }
            },
            child: CircleAvatar(
              radius: 32,
              backgroundColor: c.brandSoft,
              backgroundImage: image,
              child: image == null ? Icon(Icons.person_rounded, size: 34, color: c.brand) : null,
            ),
          ),
          PositionedDirectional(
            bottom: -2,
            end: -2,
            child: InkWell(
              onTap: _pickPhoto,
              customBorder: const CircleBorder(),
              child: Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: c.brand,
                  shape: BoxShape.circle,
                  border: Border.all(color: c.surface, width: 2),
                ),
                child: Icon(GIcons.edit, size: 13, color: c.onBrand),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(GComfortColors c, IconData icon, String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: Gsp.sp2),
      child: Row(children: [
        Icon(icon, size: 15, color: c.brand),
        const SizedBox(width: 6),
        Flexible(child: Text(title, style: GText.label(c.textSecondary).copyWith(fontWeight: FontWeight.w700))),
      ]),
    );
  }

  Widget _field({
    required TextEditingController ctrl,
    required String label,
    required IconData icon,
    String? hint,
    int maxLines = 1,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    String? Function(String?)? validator,
  }) {
    final c = context.comfort;
    return TextFormField(
      controller: ctrl,
      maxLines: maxLines,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      validator: validator,
      style: GText.body2(c.textPrimary),
      decoration: InputDecoration(
        isDense: true,
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon, size: 18, color: c.textMuted),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
    );
  }

  Widget _passwordField(GComfortColors c) {
    return TextFormField(
      controller: _passwordCtrl,
      obscureText: _obscurePass,
      style: GText.body2(c.textPrimary),
      decoration: InputDecoration(
        isDense: true,
        labelText: _t('Change password (leave empty to keep unchanged)', 'نیا پاس ورڈ (نہ بدلنا ہو تو خالی چھوڑیں)'),
        hintText: _t('Min 6 characters', 'کم از کم 6 حروف'),
        prefixIcon: Icon(GIcons.lock, size: 18, color: c.textMuted),
        suffixIcon: IconButton(
          icon: Icon(_obscurePass ? GIcons.visibilityOff : GIcons.visibility, size: 18, color: c.textMuted),
          onPressed: () => setState(() => _obscurePass = !_obscurePass),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
    );
  }

  /// A compact choice chip: soft brand tint when selected.
  Widget _chip(String label, bool selected, VoidCallback onTap) {
    final c = context.comfort;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? c.brandSoft : c.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: selected ? c.brand.withValues(alpha: 0.6) : c.border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (selected) ...[Icon(GIcons.check, size: 14, color: c.brand), const SizedBox(width: 4)],
          Text(label, style: GText.label(selected ? c.brand : c.textSecondary)),
        ]),
      ),
    );
  }

  Widget _teachingTypeSelector(GComfortColors c) {
    return Wrap(
      spacing: Gsp.sp2,
      runSpacing: Gsp.sp2,
      children: [
        _chip(_t('Hifz', 'حفظ'), _teachingType == 'hifz', () => setState(() => _teachingType = 'hifz')),
        _chip(_t('Nazra', 'ناظرہ'), _teachingType == 'nazra', () => setState(() => _teachingType = 'nazra')),
        _chip(_t('Both', 'دونوں'), _teachingType == 'both', () => setState(() => _teachingType = 'both')),
      ],
    );
  }

  Widget _sessionSelector(GComfortColors c) {
    return Wrap(
      spacing: Gsp.sp2,
      runSpacing: Gsp.sp2,
      children: [
        _chip(_t('Morning', 'صبح'), _session == 'morning', () => setState(() => _session = 'morning')),
        _chip(_t('Evening', 'شام'), _session == 'evening', () => setState(() => _session = 'evening')),
        _chip(_t('Night', 'رات'), _session == 'night', () => setState(() => _session = 'night')),
        _chip(_t('Full day', 'پورا دن'), _session == 'all', () => setState(() => _session = 'all')),
      ],
    );
  }

  Widget _statusTile(GComfortColors c) {
    final tone = _isActive ? c.success : c.danger;
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp1, Gsp.sp2),
      decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              _isActive
                  ? _t('Teacher active & teaching', 'استاد فعال ہے')
                  : _t('Teacher inactive (suspended)', 'استاد غیر فعال (معطل)'),
              style: GText.body2Bold(tone),
            ),
            const SizedBox(height: 2),
            Text(
              _isActive
                  ? _t('Teacher can login, take attendance, and manage student logs.',
                      'استاد لاگ اِن، حاضری اور طلباء کا روزنامچہ چلا سکتا ہے۔')
                  : _t('Teacher account is paused and cannot submit daily entries.',
                      'اکاؤنٹ رکا ہوا ہے، روزانہ اندراج نہیں ہو سکتا۔'),
              style: GText.caption(c.textMuted),
            ),
          ]),
        ),
        Switch(
          value: _isActive,
          onChanged: (val) => setState(() => _isActive = val),
        ),
      ]),
    );
  }

  Widget _docTile(GComfortColors c) {
    final hasDoc = _idDocBase64 != null && _idDocBase64!.isNotEmpty;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: _pickIdDoc,
      child: Container(
        padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp1, Gsp.sp2),
        decoration: BoxDecoration(
          color: hasDoc ? c.brandSoft : c.surfaceSunken,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: hasDoc ? c.brand.withValues(alpha: 0.6) : c.border),
        ),
        child: Row(
          children: [
            Icon(hasDoc ? GIcons.checkCircle : GIcons.upload, color: hasDoc ? c.success : c.textSecondary, size: 18),
            const SizedBox(width: Gsp.sp3),
            Expanded(
              child: Text(
                hasDoc
                    ? _t('ID document attached (tap to replace)', 'شناختی دستاویز منسلک (بدلنے کے لیے دبائیں)')
                    : _t('Attach CNIC / ID document', 'شناختی کارڈ / دستاویز لگائیں'),
                style: hasDoc ? GText.body2Bold(c.textPrimary) : GText.body2(c.textSecondary),
              ),
            ),
            if (hasDoc)
              IconButton(
                tooltip: _t('Remove', 'ہٹائیں'),
                visualDensity: VisualDensity.compact,
                icon: Icon(GIcons.close, size: 16, color: c.danger),
                onPressed: () => setState(() => _idDocBase64 = null),
              )
            else
              const SizedBox(height: 36),
          ],
        ),
      ),
    );
  }
}
