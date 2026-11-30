// lib/pages/madrassa/dialogs/madrassa_profile_dialog.dart
//
// "Profile & Password" from the Madrassa hub menu: change the display name
// and, optionally, the password.
//
// Look (2026-11-27): theme tokens only, radius 14, compact fields,
// title · content · actions. Urdu text falls back to Noori Nastaliq.

import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import 'package:hive_flutter/hive_flutter.dart';
import '../../../design/design_system.dart';
import '../../../services/auth_service.dart';
import '../../../services/local_storage_service.dart';
import '../../../widgets/app_feedback.dart' as feedback;
import '../madrassa_strings.dart';
import '../widgets/madrassa_common_widgets.dart';

class MadrassaProfileDialog extends StatefulWidget {
  final String branchId;
  final String currentUsername;
  final String userRole;

  const MadrassaProfileDialog({
    super.key,
    required this.branchId,
    required this.currentUsername,
    required this.userRole,
  });

  static Future<String?> show(
    BuildContext context, {
    required String branchId,
    required String currentUsername,
    required String userRole,
  }) {
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => MadrassaProfileDialog(
        branchId: branchId,
        currentUsername: currentUsername,
        userRole: userRole,
      ),
    );
  }

  @override
  State<MadrassaProfileDialog> createState() => _MadrassaProfileDialogState();
}

class _MadrassaProfileDialogState extends State<MadrassaProfileDialog> {
  late TextEditingController _nameController;
  final TextEditingController _currentPasswordController = TextEditingController();
  final TextEditingController _newPasswordController = TextEditingController();
  final TextEditingController _confirmPasswordController = TextEditingController();

  bool _isSaving = false;
  String? _nameError;
  String? _currentPasswordError;
  String? _newPasswordError;
  String? _confirmPasswordError;
  String _userUid = '';
  String _userEmail = '';

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.currentUsername);
    _loadUserMetadata();
  }

  void _loadUserMetadata() {
    final curUser = FirebaseAuth.instance.currentUser;
    if (curUser != null) {
      _userUid = curUser.uid;
      _userEmail = curUser.email ?? '';
      if (curUser.displayName != null && curUser.displayName!.trim().isNotEmpty) {
        _nameController.text = curUser.displayName!.trim();
      }
    }

    if (Hive.isBoxOpen(LocalStorageService.usersBox)) {
      final box = Hive.box(LocalStorageService.usersBox);
      for (final k in box.keys) {
        final val = box.get(k);
        if (val is Map) {
          final uName = (val['username'] ?? '').toString().toLowerCase().trim();
          final uEmail = (val['email'] ?? '').toString().toLowerCase().trim();
          final uUid = (val['uid'] ?? val['id'] ?? '').toString().trim();
          if (uName == widget.currentUsername.toLowerCase().trim() || (_userEmail.isNotEmpty && uEmail == _userEmail.toLowerCase()) || (_userUid.isNotEmpty && uUid == _userUid)) {
            if (_userUid.isEmpty && uUid.isNotEmpty) _userUid = uUid;
            if (_userEmail.isEmpty && uEmail.isNotEmpty) _userEmail = uEmail;
            final fullName = (val['name'] ?? val['displayName'] ?? '').toString().trim();
            if (fullName.isNotEmpty) {
              _nameController.text = fullName;
            }
            break;
          }
        }
      }
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _currentPasswordController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _handleSave() async {
    setState(() {
      _nameError = null;
      _currentPasswordError = null;
      _newPasswordError = null;
      _confirmPasswordError = null;
    });

    final newName = _nameController.text.trim();
    final curPass = _currentPasswordController.text.trim();
    final newPass = _newPasswordController.text.trim();
    final confPass = _confirmPasswordController.text.trim();

    if (newName.isEmpty) {
      setState(() => _nameError = context.isUrdu ? 'براہ کرم اپنا نام درج کریں' : 'Please enter your name');
      return;
    }

    bool changingPassword = newPass.isNotEmpty || confPass.isNotEmpty;

    if (changingPassword) {
      if (curPass.isEmpty) {
        setState(() => _currentPasswordError = context.isUrdu ? 'موجودہ پاس ورڈ درج کرنا لازمی ہے' : 'Current password is required');
        return;
      }
      if (newPass.length < 6) {
        setState(() => _newPasswordError = context.isUrdu ? 'پاس ورڈ کم از کم 6 حروف پر مشتمل ہونا چاہیے' : 'Password must be at least 6 characters');
        return;
      }
      if (newPass != confPass) {
        setState(() => _confirmPasswordError = context.isUrdu ? 'پاس ورڈز آپس میں مماثل نہیں ہیں' : 'Passwords do not match');
        return;
      }
    }

    setState(() => _isSaving = true);

    try {
      final uidToUpdate = _userUid.isNotEmpty
          ? _userUid
          : (FirebaseAuth.instance.currentUser?.uid ?? widget.currentUsername);

      await AuthService().updateUserProfileAndCredentials(
        uid: uidToUpdate,
        newName: newName,
        currentPassword: changingPassword ? curPass : null,
        newPassword: changingPassword ? newPass : null,
        branchId: widget.branchId,
      );

      if (mounted) {
        feedback.AppFeedback.showSuccess(
          context,
          context.isUrdu ? 'پروفائل کامیابی سے اپ ڈیٹ ہو گیا!' : 'Profile updated successfully!',
          subtitle: changingPassword
              ? (context.isUrdu ? 'نام اور پاس ورڈ تبدیل کر دیے گئے ہیں۔' : 'Name and password have been updated.')
              : (context.isUrdu ? 'آپ کا نام اپ ڈیٹ ہو گیا ہے۔' : 'Your name has been updated.'),
        );
        Navigator.of(context).pop(newName);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      final errStr = e.toString();
      if (errStr.contains('Incorrect current password') || errStr.contains('wrong-password') || errStr.contains('invalid-credential')) {
        setState(() => _currentPasswordError = context.isUrdu ? 'موجودہ پاس ورڈ غلط ہے' : 'Incorrect current password');
      } else {
        feedback.AppFeedback.showWarning(
          context,
          context.isUrdu ? 'اپ ڈیٹ کرنے میں خرابی پیش آگئی' : 'Failed to update profile',
          subtitle: errStr.replaceAll('Exception: ', ''),
        );
      }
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
    final urdu = context.isUrdu;

    return _urduSafe(Dialog(
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
      backgroundColor: c.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Title
            Container(
              padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp5, Gsp.sp3, Gsp.sp2, Gsp.sp3),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(8)),
                    child: Icon(GIcons.profile, color: c.brand, size: 18),
                  ),
                  const SizedBox(width: Gsp.sp3),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          urdu ? 'پروفائل اور پاس ورڈ' : 'Profile & password',
                          style: GText.body1Bold(c.textPrimary),
                        ),
                        Text(
                          '${widget.branchId.toUpperCase()} • ${widget.userRole}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GText.caption(c.textMuted),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: urdu ? 'بند کریں' : 'Close',
                    onPressed: _isSaving ? null : () => Navigator.pop(context),
                    icon: Icon(GIcons.close, size: 20, color: c.textMuted),
                  ),
                ],
              ),
            ),

            // Content
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(Gsp.sp5, Gsp.sp4, Gsp.sp5, Gsp.sp4),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Name
                    Text(urdu ? 'آپ کا مکمل نام' : 'Your full / display name', style: GText.label(c.textSecondary)),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _nameController,
                      enabled: !_isSaving,
                      style: GText.body2(c.textPrimary),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: urdu ? 'اپنا نام درج کریں' : 'Enter your name',
                        errorText: _nameError,
                        prefixIcon: Icon(GIcons.profile, size: 18, color: c.textMuted),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      ),
                    ),
                    const SizedBox(height: Gsp.sp4),

                    // Password (optional)
                    Container(
                      padding: const EdgeInsets.all(Gsp.sp3),
                      decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Icon(GIcons.lock, size: 16, color: c.brand),
                              const SizedBox(width: Gsp.sp2),
                              Flexible(
                                child: Text(
                                  urdu ? 'پاس ورڈ تبدیل کریں (اختیاری)' : 'Change password (optional)',
                                  style: GText.body2Bold(c.textPrimary),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            urdu
                                ? 'اگر آپ پاس ورڈ تبدیل نہیں کرنا چاہتے تو ان خانوں کو خالی چھوڑ دیں۔'
                                : 'Leave these blank if you only wish to update your name.',
                            style: GText.caption(c.textMuted),
                          ),
                          const SizedBox(height: Gsp.sp3),
                          PasswordField(
                            controller: _currentPasswordController,
                            label: urdu ? 'موجودہ پاس ورڈ' : 'Current Password',
                            isRequired: false,
                            enabled: !_isSaving,
                            errorText: _currentPasswordError,
                            onChanged: (_) {
                              if (_currentPasswordError != null) setState(() => _currentPasswordError = null);
                            },
                          ),
                          const SizedBox(height: Gsp.sp2),
                          PasswordField(
                            controller: _newPasswordController,
                            label: urdu ? 'نیا پاس ورڈ (کم از کم 6 حروف)' : 'New Password (min 6 characters)',
                            isRequired: false,
                            enabled: !_isSaving,
                            errorText: _newPasswordError,
                            onChanged: (_) {
                              if (_newPasswordError != null) setState(() => _newPasswordError = null);
                            },
                          ),
                          const SizedBox(height: Gsp.sp2),
                          PasswordField(
                            controller: _confirmPasswordController,
                            label: urdu ? 'نئے پاس ورڈ کی تصدیق کریں' : 'Confirm New Password',
                            isRequired: false,
                            enabled: !_isSaving,
                            errorText: _confirmPasswordError,
                            onChanged: (_) {
                              if (_confirmPasswordError != null) setState(() => _confirmPasswordError = null);
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Actions
            Container(
              padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp2 + 2, Gsp.sp4, Gsp.sp2 + 2),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _isSaving ? null : () => Navigator.pop(context),
                    child: Text(urdu ? 'منسوخ کریں' : 'Cancel'),
                  ),
                  const SizedBox(width: Gsp.sp2),
                  FilledButton.icon(
                    onPressed: _isSaving ? null : _handleSave,
                    icon: _isSaving
                        ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
                        : const Icon(GIcons.save, size: 16),
                    label: Text(
                      _isSaving
                          ? (urdu ? 'محفوظ ہو رہا ہے...' : 'Saving...')
                          : (urdu ? 'محفوظ کریں' : 'Save changes'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ));
  }
}
