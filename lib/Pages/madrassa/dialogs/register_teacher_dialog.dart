// lib/pages/madrassa/dialogs/register_teacher_dialog.dart
//
// A focused teacher-registration dialog for Madrassa Principals.
// Only collects the essential fields: profile photo, name/username,
// CNIC, phone, address, email, password, and an optional ID-document
// upload. Role is pre-fixed to "Madrassa Teacher".
//
// Look (2026-11-27): theme tokens only, radius 14, compact fields,
// title · content · actions. Urdu text falls back to Noori Nastaliq.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import 'package:hive/hive.dart';

import '../../../design/design_system.dart';
import '../../../services/auth_service.dart';
import '../../../services/image_upload_service.dart';
import '../madrassa_strings.dart';

/// Opens the Register-Teacher dialog and returns `true` if a teacher
/// was successfully registered, `false`/`null` otherwise.
Future<bool?> showRegisterTeacherDialog(
  BuildContext context, {
  required String branchId,
  required String branchName,
  required String principalUsername,
}) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => RegisterTeacherDialog(
      branchId: branchId,
      branchName: branchName,
      principalUsername: principalUsername,
    ),
  );
}

class RegisterTeacherDialog extends StatefulWidget {
  final String branchId;
  final String branchName;
  final String principalUsername;

  const RegisterTeacherDialog({
    super.key,
    required this.branchId,
    required this.branchName,
    required this.principalUsername,
  });

  @override
  State<RegisterTeacherDialog> createState() => _RegisterTeacherDialogState();
}

class _RegisterTeacherDialogState extends State<RegisterTeacherDialog> {
  final _formKey = GlobalKey<FormState>();
  final _authService = AuthService();

  // Controllers
  final _fullNameCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _emailCtrl    = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _phoneCtrl    = TextEditingController();
  final _cnicCtrl     = TextEditingController();
  final _addressCtrl  = TextEditingController();

  // Profile photo
  Uint8List? _profileBytes;
  String?    _profileBase64;

  // Optional CNIC / ID doc (base64)
  String? _idDocBase64;

  // Teaching shift
  String _session = 'morning';

  // Teaching specialization
  String _teachingType = 'hifz';

  bool _obscurePass  = true;
  bool _loading      = false;
  String? _usernameError;

  @override
  void dispose() {
    _fullNameCtrl.dispose();
    _usernameCtrl.dispose();
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _phoneCtrl.dispose();
    _cnicCtrl.dispose();
    _addressCtrl.dispose();
    super.dispose();
  }

  String _t(String en, String ur) => context.isUrdu ? ur : en;

  // ── Pickers ───────────────────────────────────────────────────────────────
  Future<void> _pickPhoto() async {
    try {
      final source = await ImageUploadService.showSourceDialog(context, title: 'Profile Photo');
      if (source == null) return;
      final b64 = await ImageUploadService.pickAndProcessImage(source: source, quality: 85);
      if (b64 == null || b64.isEmpty || !mounted) return;
      final bytes = ImageUploadService.decodeBase64ToBytes(b64);
      if (bytes == null) return;
      setState(() { _profileBytes = bytes; _profileBase64 = b64; });
    } catch (e) { _snack('Could not pick photo: $e', error: true); }
  }

  Future<void> _pickIdDoc() async {
    try {
      final source = await ImageUploadService.showSourceDialog(context, title: 'Upload CNIC / ID Document');
      if (source == null) return;
      final b64 = await ImageUploadService.pickAndProcessImage(source: source, quality: 90);
      if (b64 == null || b64.isEmpty || !mounted) return;
      setState(() => _idDocBase64 = b64);
      _snack('ID document attached ✓', success: true);
    } catch (e) { _snack('Could not pick document: $e', error: true); }
  }

  // ── Username check ────────────────────────────────────────────────────────
  Future<bool> _usernameExists(String username) async {
    final lower = username.trim().toLowerCase();
    try {
      if (Hive.isBoxOpen('local_users')) {
        for (final val in Hive.box('local_users').values) {
          if (val is Map) {
            final u  = (val['username']?.toString() ?? '').toLowerCase().trim();
            final ul = (val['usernameLower']?.toString() ?? '').toLowerCase().trim();
            final isDeleted = val['isDeleted'] == true || val['status'] == 'deleted' || val['accountStatus'] == 'deleted';
            if (!isDeleted && (u == lower || ul == lower)) return true;
          }
        }
      }
    } catch (_) {}
    try {
      final res = await FirebaseFirestore.instance
          .collection('users')
          .where('usernameLower', isEqualTo: lower)
          .limit(1)
          .get()
          .timeout(const Duration(seconds: 5));
      if (res.docs.isNotEmpty) {
        final docData = res.docs.first.data();
        final status = (docData['status'] ?? docData['accountStatus'] ?? '').toString().toLowerCase();
        if (docData['isDeleted'] != true && status != 'deleted') {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  // ── Submit ────────────────────────────────────────────────────────────────
  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() { _usernameError = null; _loading = true; });

    final username = _usernameCtrl.text.trim();
    final email    = _emailCtrl.text.trim().toLowerCase();

    try {
      if (await _usernameExists(username)) {
        setState(() => _usernameError = 'Username already taken');
        _snack('Username already exists', error: true);
        return;
      }

      final fullName = _fullNameCtrl.text.trim();
      final effectiveName = fullName.isNotEmpty ? fullName : username;

      await _authService.signUp(
        email:                email,
        password:             _passwordCtrl.text.trim(),
        username:             username,
        role:                 'Madrassa Teacher',
        branchId:             widget.branchId,
        branchName:           widget.branchName,
        phone:                _phoneCtrl.text.trim().isNotEmpty  ? _phoneCtrl.text.trim() : null,
        identification:       _cnicCtrl.text.trim().isNotEmpty   ? _cnicCtrl.text.trim()  : null,
        address:              _addressCtrl.text.trim().isNotEmpty ? _addressCtrl.text.trim() : null,
        profileImageBytes:    _profileBytes,
        profilePictureBase64: _profileBase64,
        identificationBase64: _idDocBase64,
        name:                 effectiveName,
        specialization:       _teachingType,
        teachingType:         _teachingType,
        session:              _session,
        sessions:             _session == 'all'
                                  ? ['morning', 'evening', 'night']
                                  : [_session],
      );

      // Cache specialization and name in local_users
      try {
        if (Hive.isBoxOpen('local_users')) {
          final box = Hive.box('local_users');
          final raw = box.get(username) ?? box.get(username.toLowerCase());
          if (raw is Map) {
            final updated = Map<String, dynamic>.from(raw);
            updated['name'] = effectiveName;
            updated['displayName'] = effectiveName;
            updated['specialization'] = _teachingType;
            updated['teachingType'] = _teachingType;
            await box.put(username, updated);
            await box.put(username.toLowerCase(), updated);
          }
        }
      } catch (_) {}

      if (!mounted) return;
      final typeLabel = _teachingType == 'hifz' ? 'Hifz' : _teachingType == 'nazra' ? 'Nazra' : 'Hifz & Nazra';
      _snack('$username registered as $typeLabel Teacher ✓', success: true);
      Navigator.of(context).pop(true);
    } on Exception catch (e) {
      _snack(e.toString().replaceAll('Exception: ', ''), error: true);
    } catch (e) {
      _snack('Unexpected error: $e', error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _snack(String msg, {bool error = false, bool success = false}) {
    if (!mounted) return;
    final c = context.comfort;
    AppToast.showSnackBar(context, SnackBar(
      content: Row(children: [
        Icon(
          error ? GIcons.error : success ? GIcons.checkCircle : GIcons.info,
          color: c.onBrand, size: 17,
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

  /// Urdu letters fall back to Noori Nastaliq everywhere in the dialog.
  static Widget _urduSafe(Widget child) => Builder(builder: (context) {
        final theme = Theme.of(context);
        return Theme(
          data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
          child: DefaultTextStyle.merge(style: const TextStyle(fontFamilyFallback: ['Noori']), child: child),
        );
      });

  // ── Build ─────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    return _urduSafe(Dialog(
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 760),
        child: Stack(
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(c),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(Gsp.sp5, Gsp.sp4, Gsp.sp5, Gsp.sp4),
                    child: Form(
                      key: _formKey,
                      child: LayoutBuilder(builder: (context, box) {
                        final wide = box.maxWidth >= 420;
                        Widget pair(Widget a, Widget b) => wide
                            ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Expanded(child: a),
                                const SizedBox(width: Gsp.sp3),
                                Expanded(child: b),
                              ])
                            : Column(children: [a, const SizedBox(height: Gsp.sp3), b]);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildPhotoSection(c),
                            const SizedBox(height: Gsp.sp4),
                            _sectionTitle(c, GIcons.lock, _t('Account', 'اکاؤنٹ')),
                            pair(
                              _field(
                                ctrl: _fullNameCtrl, label: _t('Full name *', 'پورا نام *'), icon: GIcons.profile,
                                validator: (v) => (v?.trim().isEmpty ?? true) ? 'Required' : null,
                              ),
                              _field(
                                ctrl: _usernameCtrl, label: _t('Username *', 'یوزرنیم *'), icon: GIcons.contact,
                                errorText: _usernameError,
                                validator: (v) => (v?.trim().isEmpty ?? true) ? 'Required' : null,
                                onChanged: (_) { if (_usernameError != null) setState(() => _usernameError = null); },
                              ),
                            ),
                            const SizedBox(height: Gsp.sp3),
                            pair(
                              _field(
                                ctrl: _emailCtrl, label: _t('Email *', 'ای میل *'), icon: GIcons.email,
                                keyboardType: TextInputType.emailAddress,
                                validator: (v) {
                                  if (v == null || v.trim().isEmpty) return 'Required';
                                  if (!v.contains('@')) return 'Invalid email';
                                  return null;
                                },
                              ),
                              _passwordField(c),
                            ),
                            const SizedBox(height: Gsp.sp4),
                            _sectionTitle(c, GIcons.profile, _t('Personal details', 'ذاتی تفصیلات')),
                            pair(
                              _field(
                                ctrl: _cnicCtrl, label: _t('CNIC / National ID', 'شناختی کارڈ'),
                                icon: GIcons.fingerprint, hint: '42101-1234567-8',
                                keyboardType: TextInputType.number,
                                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d-]'))],
                              ),
                              _field(
                                ctrl: _phoneCtrl, label: _t('Phone number', 'فون نمبر'),
                                icon: GIcons.phone, hint: '03001234567',
                                keyboardType: TextInputType.phone,
                                inputFormatters: [
                                  FilteringTextInputFormatter.digitsOnly,
                                  LengthLimitingTextInputFormatter(11),
                                ],
                              ),
                            ),
                            const SizedBox(height: Gsp.sp3),
                            _field(
                              ctrl: _addressCtrl, label: _t('Address', 'پتہ'),
                              icon: GIcons.location, maxLines: 2,
                            ),
                            const SizedBox(height: Gsp.sp4),
                            _sectionTitle(c, GIcons.quran, _t('Teaching specialization', 'تدریسی شعبہ')),
                            _teachingTypeSelector(c),
                            const SizedBox(height: Gsp.sp4),
                            _sectionTitle(c, GIcons.time, _t('Teaching shift', 'شفٹ')),
                            _sessionSelector(c),
                            const SizedBox(height: Gsp.sp4),
                            _sectionTitle(c, GIcons.upload, _t('Documents (optional)', 'دستاویزات (اختیاری)')),
                            _docTile(c),
                          ],
                        );
                      }),
                    ),
                  ),
                ),
                _buildActions(c),
              ],
            ),
            // Loading overlay
            if (_loading)
              Positioned.fill(
                child: Container(
                  color: c.background.withValues(alpha: 0.7),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.border),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(width: 32, height: 32, child: CircularProgressIndicator(color: c.brand, strokeWidth: 3)),
                          const SizedBox(height: Gsp.sp3),
                          Text(_t('Creating account…', 'اکاؤنٹ بن رہا ہے…'), style: GText.body2Bold(c.textPrimary)),
                          const SizedBox(height: 2),
                          Text(_t('Please wait', 'براہ کرم انتظار کریں'), style: GText.caption(c.textMuted)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ));
  }

  Widget _buildHeader(GComfortColors c) {
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp5, Gsp.sp3, Gsp.sp2, Gsp.sp3),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(8)),
            child: Icon(GIcons.memberAdd, color: c.brand, size: 18),
          ),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_t('Register teacher', 'نیا استاد درج کریں'), style: GText.body1Bold(c.textPrimary)),
                Text('${_t('Madrassa Teacher', 'مدرسہ استاد')} • ${widget.branchName}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
              ],
            ),
          ),
          IconButton(
            tooltip: _t('Close', 'بند کریں'),
            icon: Icon(GIcons.close, size: 20, color: c.textMuted),
            onPressed: _loading ? null : () => Navigator.of(context).pop(false),
          ),
        ],
      ),
    );
  }

  Widget _buildActions(GComfortColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp2 + 2, Gsp.sp4, Gsp.sp2 + 2),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(
            onPressed: _loading ? null : () => Navigator.of(context).pop(false),
            child: Text(_t('Cancel', 'منسوخ')),
          ),
          const SizedBox(width: Gsp.sp2),
          FilledButton.icon(
            icon: const Icon(GIcons.memberAdd, size: 16),
            label: Text(_t('Register teacher', 'استاد درج کریں')),
            onPressed: _loading ? null : _submit,
          ),
        ],
      ),
    );
  }

  Widget _buildPhotoSection(GComfortColors c) {
    final has = _profileBytes != null;
    return Center(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          InkWell(
            customBorder: const CircleBorder(),
            onTap: _pickPhoto,
            child: Container(
              width: 72, height: 72,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: c.brandSoft,
                border: Border.all(color: has ? c.brand : c.border, width: 1.5),
              ),
              child: ClipOval(
                child: has
                    ? Image.memory(_profileBytes!, fit: BoxFit.cover)
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.person_rounded, size: 26, color: c.brand),
                          Text(_t('Photo', 'تصویر'), style: GText.micro(c.brand)),
                        ],
                      ),
              ),
            ),
          ),
          PositionedDirectional(
            end: -2, bottom: -2,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: has
                  ? () => setState(() { _profileBytes = null; _profileBase64 = null; })
                  : _pickPhoto,
              child: Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: has ? c.danger : c.brand,
                  shape: BoxShape.circle,
                  border: Border.all(color: c.surface, width: 2),
                ),
                child: Icon(has ? GIcons.close : GIcons.image, color: c.onBrand, size: 12),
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
        Text(title, style: GText.label(c.textSecondary).copyWith(fontWeight: FontWeight.w700)),
      ]),
    );
  }

  // Shared text field builder (theme input style, dense)
  Widget _field({
    required TextEditingController ctrl, required String label, required IconData icon,
    String? hint, TextInputType keyboardType = TextInputType.text,
    List<TextInputFormatter>? inputFormatters,
    String? Function(String?)? validator, String? errorText,
    ValueChanged<String>? onChanged, int maxLines = 1,
  }) {
    final c = context.comfort;
    return TextFormField(
      controller: ctrl,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      maxLines: maxLines,
      onChanged: onChanged,
      validator: validator,
      style: GText.body2(c.textPrimary),
      decoration: InputDecoration(
        isDense: true,
        labelText: label, hintText: hint, errorText: errorText,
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
      validator: (v) => (v?.length ?? 0) < 6 ? 'Minimum 6 characters' : null,
      decoration: InputDecoration(
        isDense: true,
        labelText: _t('Password *', 'پاس ورڈ *'),
        prefixIcon: Icon(GIcons.lock, size: 18, color: c.textMuted),
        suffixIcon: IconButton(
          icon: Icon(_obscurePass ? GIcons.visibilityOff : GIcons.visibility, size: 18, color: c.textMuted),
          onPressed: () => setState(() => _obscurePass = !_obscurePass),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
    );
  }

  /// A selectable tile: soft brand tint when selected.
  Widget _choice(GComfortColors c, {required bool selected, required VoidCallback onTap, required Widget child}) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? c.brandSoft : c.surfaceSunken,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: selected ? c.brand.withValues(alpha: 0.6) : c.border),
        ),
        child: child,
      ),
    );
  }

  Widget _teachingTypeSelector(GComfortColors c) {
    final types = [
      ('hifz', 'Hifz', 'حفظ', _t('Memorization', 'حفظِ قرآن'), GIcons.quran),
      ('nazra', 'Nazra', 'ناظرہ', _t('Reading', 'ناظرہ قرآن'), GIcons.book),
      ('both', 'Both', 'حفظ + ناظرہ', _t('Hifz & Nazra', 'دونوں'), GIcons.library),
    ];
    return Row(
      children: [
        for (final (i, t) in types.indexed) ...[
          if (i > 0) const SizedBox(width: Gsp.sp2),
          Expanded(
            child: _choice(
              c,
              selected: _teachingType == t.$1,
              onTap: () => setState(() => _teachingType = t.$1),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(t.$5, size: 15, color: _teachingType == t.$1 ? c.brand : c.textMuted),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(context.isUrdu ? t.$3 : t.$2,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: GText.body2Bold(_teachingType == t.$1 ? c.brand : c.textPrimary)),
                  ),
                ]),
                const SizedBox(height: 2),
                Text(t.$4, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.micro(c.textMuted)),
              ]),
            ),
          ),
        ],
      ],
    );
  }

  Widget _sessionSelector(GComfortColors c) {
    final sessions = [
      ('morning', _t('Morning', 'صبح'), '8:00 AM – 2:00 PM'),
      ('evening', _t('Evening', 'شام'), '2:00 PM – 8:00 PM'),
      ('night', _t('Night', 'رات'), '8:00 PM – 8:00 AM'),
      ('all', _t('All shifts', 'تمام شفٹیں'), _t('Full-day coverage', 'پورا دن')),
    ];
    return Wrap(
      spacing: Gsp.sp2, runSpacing: Gsp.sp2,
      children: [
        for (final s in sessions)
          _choice(
            c,
            selected: _session == s.$1,
            onTap: () => setState(() => _session = s.$1),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(s.$2, style: GText.label(_session == s.$1 ? c.brand : c.textPrimary)),
              Text(s.$3, style: GText.micro(c.textMuted)),
            ]),
          ),
      ],
    );
  }

  Widget _docTile(GComfortColors c) {
    final attached = _idDocBase64 != null && _idDocBase64!.isNotEmpty;
    return _choice(
      c,
      selected: attached,
      onTap: attached ? () => setState(() => _idDocBase64 = null) : _pickIdDoc,
      child: Row(
        children: [
          Icon(attached ? GIcons.checkCircle : GIcons.upload, size: 18, color: attached ? c.success : c.textSecondary),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  attached
                      ? _t('ID document attached', 'شناختی دستاویز منسلک')
                      : _t('Upload CNIC / ID document', 'شناختی کارڈ / دستاویز لگائیں'),
                  style: GText.body2Bold(attached ? c.success : c.textPrimary),
                ),
                Text(
                  attached
                      ? _t('Tap to remove', 'ہٹانے کے لیے دبائیں')
                      : _t('Photo of CNIC or other ID (optional)', 'شناختی کارڈ کی تصویر (اختیاری)'),
                  style: GText.caption(c.textMuted),
                ),
              ],
            ),
          ),
          Icon(attached ? GIcons.close : GIcons.chevronRight, color: attached ? c.danger : c.textMuted, size: 18),
        ],
      ),
    );
  }
}
