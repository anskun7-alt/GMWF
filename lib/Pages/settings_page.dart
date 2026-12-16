import 'package:gmwf/services/queue_family_view.dart';
import 'package:gmwf/pages/office/duty/my_tasks_panel.dart';
import 'package:gmwf/widgets/gmwf_logout.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/photo_viewer.dart';
import 'package:gmwf/services/photo_thumb_cache.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:gmwf/pages/dispensary/widgets/medicine_icon_badge.dart' show MedicineTypeIcon;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../theme/app_theme.dart';
import '../theme/role_theme_provider.dart';
import '../widgets/erp/office_erp.dart';
import '../utils/localization_helper.dart';
import '../services/local_storage_service.dart';
import '../utils/formatters.dart';
import '../services/offline_auth_service.dart' as offline_auth;
import '../services/auth_service.dart';
import '../services/auto_update_service.dart';
import '../services/image_upload_service.dart';
import '../services/user_theme_service.dart';
import '../services/user_language_service.dart';
import '../widgets/update_dialog_widget.dart';
import '../realtime/realtime_events.dart';
import '../realtime/realtime_manager.dart';
import 'school/views/school_about_view.dart';
import 'support_page.dart';
import '../services/quota_service.dart';
import '../services/hidden_force_uploader.dart';
import '../widgets/queue_doctor_dialog.dart';
import 'settings/biometric_device_manager_page.dart';
import 'settings/python_terminal_screen.dart';


class SettingsPage extends StatefulWidget {
  final Map<String, dynamic> userData;
  final bool embedded;

  const SettingsPage({
    super.key,
    required this.userData,
    this.embedded = false,
  });

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late Box _settingsBox;
  late TextEditingController _terminalIdController;
  /// Section shown on the right (wide) or opened from the list (phones).
  String _section = 'account';
  bool _narrowOpen = false;

  @override
  void initState() {
    super.initState();
    _settingsBox = Hive.box('app_settings');
    
    final currentTid = _settingsBox.get('terminal_id', defaultValue: '') as String;
    _terminalIdController = TextEditingController(text: currentTid);
    
    _terminalIdController.addListener(_onTerminalIdChanged);
  }

  @override
  void dispose() {
    _terminalIdController.removeListener(_onTerminalIdChanged);
    _terminalIdController.dispose();
    super.dispose();
  }

  void _onTerminalIdChanged() {
    final text = _terminalIdController.text.trim().toUpperCase();
    _settingsBox.put('terminal_id', text);
  }

  ImageProvider? _getProfileImageProvider(String? photoStr) {
    if (photoStr == null || photoStr.trim().isEmpty) return null;
    final s = photoStr.trim();
    if (s.startsWith('data:image') || s.length > 200) {
      try {
        final base64Str = s.contains(',') ? s.split(',').last : s;
        final bytes = base64Decode(base64Str.replaceAll(RegExp(r'\s+'), ''));
        return MemoryImage(bytes);
      } catch (_) {}
    }
    if (s.startsWith('http://') || s.startsWith('https://')) {
      return NetworkImage(s);
    }
    try {
      if (File(s).existsSync()) {
        return FileImage(File(s));
      }
    } catch (_) {}
    return null;
  }

  Future<void> _pickProfilePicture(BuildContext context) async {
    final source = await ImageUploadService.showSourceDialog(context, title: 'Choose Profile Photo');
    if (source == null) return;

    final base64Img = await ImageUploadService.pickAndProcessImage(source: source, maxWidth: 512, maxHeight: 512);
    if (base64Img == null || base64Img.isEmpty) return;

    setState(() {
      widget.userData['profileImage'] = base64Img;
      widget.userData['photoUrl'] = base64Img;
      widget.userData['profilePictureUrl'] = base64Img;
    });

    await LocalStorageService.saveLocalUser(widget.userData);
    await offline_auth.OfflineAuthService.updateCachedUserData(widget.userData);

    // Sync over LAN Server if connected
    try {
      final bId = widget.userData['branchId']?.toString() ?? 'all';
      RealtimeManager().sendMessage(
        RealtimeEvents.payload(
          type: RealtimeEvents.saveUser,
          branchId: bId,
          data: Map<String, dynamic>.from(widget.userData),
        ),
      );
    } catch (e) {
      debugPrint('[SettingsPage] Realtime sync error: $e');
    }

    try {
      final uid = (FirebaseAuth.instance.currentUser?.uid ?? widget.userData['uid'] ?? widget.userData['id'])?.toString();
      if (uid != null && uid.isNotEmpty) {
        final updateData = {
          'profileImage': base64Img,
          'photoUrl': base64Img,
          'profilePictureUrl': base64Img,
          'updatedAt': FieldValue.serverTimestamp(),
        };

        await FirebaseFirestore.instance.collection('users').doc(uid).set(updateData, SetOptions(merge: true));

        final branchId = widget.userData['branchId']?.toString();
        if (branchId != null && branchId.isNotEmpty && branchId != 'all' && branchId != 'unknown') {
          await FirebaseFirestore.instance
              .collection('branches')
              .doc(branchId)
              .collection('users')
              .doc(uid)
              .set(updateData, SetOptions(merge: true));
        }

        try {
          final cgSnap = await FirebaseFirestore.instance
              .collectionGroup('users')
              .where('uid', isEqualTo: uid)
              .get()
              .timeout(const Duration(seconds: 4));
          for (final doc in cgSnap.docs) {
            await doc.reference.set(updateData, SetOptions(merge: true));
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[SettingsPage] Error uploading profile photo to cloud: $e');
    }

    if (context.mounted) {
      AppToast.showSnackBar(context, 
        SnackBar(
          content: const Text('✅ Profile picture updated successfully!'),
          backgroundColor: context.comfort.success,
        ),
      );
    }
  }

  // ── Dense settings layout (user, 2026-12-02: "remove the white spaces by changing
  // the layout"): a section list on the left, the chosen section's groups on the right,
  // each setting one bordered row (label + short help on the left, control on the right).

  /// Plain field decoration for the dialogs (theme input style).
  InputDecoration _fieldDecoration(BuildContext context, String label, IconData icon) => InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, size: 18, color: context.comfort.textMuted),
      );

  /// One titled group of rows (overline title + bordered box).
  Widget _group(String title, List<Widget> rows, {Widget? trailing}) {
    final c = context.comfort;
    final visible = rows.whereType<Widget>().toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: Gsp.sp2),
          child: Row(children: [
            Expanded(child: Text(title.toUpperCase(), style: GText.overline(c.textMuted))),
            ?trailing,
          ]),
        ),
        Container(
          decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, r) in visible.indexed)
                DecoratedBox(
                  decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
                  child: r,
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// One setting: label (+ short help under it) and the control on the same line.
  /// On a narrow group the control drops under the label.
  Widget _row({required String label, String? help, Widget? control, IconData? icon, Color? tone}) {
    final c = context.comfort;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: GText.body2Bold(tone ?? c.textPrimary)),
        if (help != null && help.isNotEmpty)
          Text(help, style: GText.caption(c.textMuted), maxLines: 3, overflow: TextOverflow.ellipsis),
      ],
    );
    final lead = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (icon != null) ...[
        Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 18, color: tone ?? c.textSecondary)),
        const SizedBox(width: Gsp.sp3),
      ],
      Expanded(child: text),
    ]);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2 + 2),
      child: LayoutBuilder(builder: (context, box) {
        if (control == null) return lead;
        if (box.maxWidth < 420) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            lead,
            const SizedBox(height: Gsp.sp2),
            Align(alignment: AlignmentDirectional.centerStart, child: control),
          ]);
        }
        return Row(children: [
          Expanded(child: lead),
          const SizedBox(width: Gsp.sp3),
          Flexible(child: Align(alignment: AlignmentDirectional.centerEnd, child: control)),
        ]);
      }),
    );
  }

  /// Small segmented choice (theme colours only). Labels go through [context.tr].
  Widget _segmented<T>(T activeValue, Map<T, String> options, Function(T) onSelected) {
    final c = context.comfort;
    return Wrap(
      spacing: 0,
      runSpacing: Gsp.sp1,
      children: [
        for (final (i, entry) in options.entries.indexed)
          InkWell(
            onTap: () => onSelected(entry.key),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 6),
              decoration: BoxDecoration(
                color: activeValue == entry.key ? c.brandSoft : c.surface,
                border: Border.all(color: activeValue == entry.key ? c.brand : c.border),
                borderRadius: BorderRadiusDirectional.horizontal(
                  start: i == 0 ? const Radius.circular(6) : Radius.zero,
                  end: i == options.length - 1 ? const Radius.circular(6) : Radius.zero,
                ),
              ),
              child: Text(
                context.tr(entry.value),
                style: GText.caption(activeValue == entry.key ? c.brandStrong : c.textPrimary)
                    .copyWith(fontWeight: activeValue == entry.key ? FontWeight.w700 : FontWeight.w500),
              ),
            ),
          ),
      ],
    );
  }

  static const Map<GThemeChoice, String> _themeBlurbs = {
    GThemeChoice.gmwf: 'Emerald and gold on warm ivory. The default.',
    GThemeChoice.nexus: 'Graphite and cobalt blue, from the Server Control Center.',
    GThemeChoice.twilight: 'Plum and violet on soft lilac.',
  };

  /// The three themes (GMWF / Nexus / Twilight). One saved setting decides colours on
  /// every screen, School and the title bar. Dark mode is its own row.
  Widget _buildThemeChoiceSelector(String? userPrefKey) {
    final active = UserThemeService.getThemeChoice(userPrefKey);
    final dark = UserThemeService.isDarkMode(userPrefKey);
    final brightness = dark ? Brightness.dark : Brightness.light;

    return Padding(
      padding: const EdgeInsets.all(Gsp.sp3),
      child: LayoutBuilder(builder: (context, constraints) {
        final cols = constraints.maxWidth >= 480 ? 3 : 1;
        const spacing = Gsp.sp2;
        final cardWidth = ((constraints.maxWidth - (cols - 1) * spacing) / cols).floorToDouble();
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final choice in GThemeChoice.values)
              SizedBox(
                width: cardWidth,
                child: _themeChoiceCard(choice, GTheme.colors(brightness, family: choice.family), choice == active, () async {
                  await UserThemeService.setThemeChoice(choice, explicitUserKey: userPrefKey);
                  if (mounted) setState(() {});
                }),
              ),
          ],
        );
      }),
    );
  }

  Widget _themeChoiceCard(GThemeChoice choice, GComfortColors p, bool selected, VoidCallback onTap) {
    final c = context.comfort;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: OfficeErp.radius,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(Gsp.sp2),
          decoration: BoxDecoration(
            color: selected ? c.brandSoft : c.surface,
            borderRadius: OfficeErp.radius,
            border: Border.all(color: selected ? c.brand : c.border, width: selected ? 1.5 : 1),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            // Mini preview in the theme's own colours: sidebar, canvas, a card and a brand button.
            Container(
              height: 40,
              decoration: BoxDecoration(
                color: p.background,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: p.border),
              ),
              clipBehavior: Clip.antiAlias,
              child: Row(children: [
                Container(width: 22, color: p.sidebarBg),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Container(
                      decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: p.border),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: Row(children: [
                        Expanded(
                          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Container(height: 4, width: 40, color: p.textPrimary.withValues(alpha: 0.7)),
                            const SizedBox(height: 3),
                            Container(height: 3, width: 26, color: p.textMuted.withValues(alpha: 0.6)),
                          ]),
                        ),
                        Container(
                          width: 22,
                          height: 10,
                          decoration: BoxDecoration(color: p.brand, borderRadius: BorderRadius.circular(3)),
                        ),
                        const SizedBox(width: 3),
                        Container(width: 7, height: 7, decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle)),
                      ]),
                    ),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(child: Text(choice.label, style: GText.body2Bold(c.textPrimary))),
              if (selected) Icon(Icons.check_circle_rounded, color: c.brand, size: 16),
            ]),
            Text(
              _themeBlurbs[choice] ?? '',
              style: GText.caption(c.textMuted),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _checkForUpdates(BuildContext context, {bool announce = true}) async {
    final c = context.comfort;
    if (announce) {
      AppToast.showSnackBar(
        context,
        SnackBar(
          content: const Text('Checking for application updates...'),
          duration: const Duration(seconds: 2),
          backgroundColor: c.brand,
        ),
      );
    }
    // One check; the updater answers ("up to date", or it starts the download).
    await UpdateDialogWidget.showUpdateDialogIfNeeded(context, manualCheck: true);
  }

  // ── Profile fields right in the Account card (user, 2026-12-03: "instead of an
  //    Edit Profile button, the fields in the cards"). Same save as the old dialog.
  TextEditingController? _pfName;
  TextEditingController? _pfEmail;
  final TextEditingController _pfReason = TextEditingController();
  bool _pfSaving = false;

  void _pfInit(String userName, String email) {
    _pfName ??= TextEditingController(text: userName)..addListener(() => setState(() {}));
    _pfEmail ??= TextEditingController(text: email)..addListener(() => setState(() {}));
  }

  Future<void> _saveProfile(Map<String, dynamic> userData, String userName, String newName, String newEmail, String newReason) async {        final oldName = userName;
        final nameChanged = newName != oldName;

        if (nameChanged) {
          final history = List<Map<String, dynamic>>.from(userData['nameHistory'] ?? []);
          history.add({
            'oldName': oldName,
            'newName': newName,
            'changedBy': userData['username'] ?? userData['email'] ?? 'User',
            'changedAt': DateTime.now().toIso8601String(),
            'how': 'Settings Page',
            if (newReason.isNotEmpty) 'reason': newReason,
          });
          userData['nameHistory'] = history;
        }

        // Update in-memory state
        userData['name'] = newName;
        userData['username'] = newName;
        userData['email'] = newEmail;

        // Show success snackbar using the outer (parent) context
        if (context.mounted) {
          setState(() {});  // Trigger rebuild with updated userData
          AppToast.showSnackBar(context, 
            SnackBar(
              content: const Text('✅ Profile updated and saved locally!'),
              backgroundColor: context.comfort.success,
            ),
          );
        }

        // Save to Hive users database & secure storage credentials cache
        await LocalStorageService.saveLocalUser(userData);
        await offline_auth.OfflineAuthService.updateCachedUserData(userData);
        await offline_auth.OfflineAuthService.updateCachedUserData(userData, usernameOrEmail: newEmail);
        await offline_auth.OfflineAuthService.updateCachedUserData(userData, usernameOrEmail: newName);
        final currentPw = userData['password'] as String? ?? '112233';
        await offline_auth.OfflineAuthService.saveCredentials(
          usernameOrEmail: newEmail,
          password: currentPw,
          userData: userData,
        );
        await offline_auth.OfflineAuthService.saveCredentials(
          usernameOrEmail: newName,
          password: currentPw,
          userData: userData,
        );

        // Sync over LAN Server if connected (fire-and-forget)
        try {
          final bId = userData['branchId']?.toString() ?? 'all';
          RealtimeManager().sendMessage(
            RealtimeEvents.payload(
              type: RealtimeEvents.saveUser,
              branchId: bId,
              data: Map<String, dynamic>.from(userData),
            ),
          );
        } catch (e) {
          debugPrint('[SettingsPage] Realtime sync error: $e');
        }

        // Update online in Firebase Firestore (background, non-blocking)
        try {
          final uid = (FirebaseAuth.instance.currentUser?.uid ?? userData['uid'] ?? userData['id'])?.toString();
          if (uid != null && uid.isNotEmpty) {
            final updateData = {
              'name': newName,
              'username': newName,
              'email': newEmail,
              'updatedAt': FieldValue.serverTimestamp(),
              if (nameChanged) 'nameHistory': userData['nameHistory'],
            };

            unawaited(FirebaseFirestore.instance.collection('users').doc(uid).set(updateData, SetOptions(merge: true)).catchError((_) {}));

            final branchId = userData['branchId']?.toString();
            if (branchId != null && branchId.isNotEmpty && branchId != 'all' && branchId != 'unknown') {
              unawaited(FirebaseFirestore.instance
                  .collection('branches')
                  .doc(branchId)
                  .collection('users')
                  .doc(uid)
                  .set(updateData, SetOptions(merge: true)).catchError((_) {}));
            }

            // CollectionGroup update in background (can be slow, do not block UI)
            unawaited(Future(() async {
              try {
                final cgSnap = await FirebaseFirestore.instance
                    .collectionGroup('users')
                    .where('uid', isEqualTo: uid)
                    .get()
                    .timeout(const Duration(seconds: 4));
                for (final doc in cgSnap.docs) {
                  await doc.reference.set(updateData, SetOptions(merge: true));
                }
              } catch (_) {}
            }));
          }
        } catch (e) {
          debugPrint('[SettingsPage] Error syncing profile to Firebase: $e');
        }
  }

  Widget _profileFields(BuildContext context, String userName, String email) {
    final c = context.comfort;
    _pfInit(userName, email);
    final name = _pfName!.text.trim();
    final mail = _pfEmail!.text.trim();
    final dirty = name != userName || mail != email;
    final nameChanged = name != userName;
    final valid = name.isNotEmpty && mail.contains('@');
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gsp.sp3, 0, Gsp.sp3, Gsp.sp3),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LayoutBuilder(builder: (context, box) {
          final nameF = TextField(controller: _pfName, decoration: _fieldDecoration(context, 'Display name', Icons.person_outline_rounded));
          final mailF = TextField(controller: _pfEmail, keyboardType: TextInputType.emailAddress, decoration: _fieldDecoration(context, 'Email address', Icons.alternate_email_rounded));
          return box.maxWidth >= 480
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: nameF), const SizedBox(width: Gsp.sp3), Expanded(child: mailF)])
              : Column(children: [nameF, const SizedBox(height: Gsp.sp3), mailF]);
        }),
        if (nameChanged) ...[
          const SizedBox(height: Gsp.sp3),
          TextField(controller: _pfReason, decoration: _fieldDecoration(context, 'Reason for name change (optional)', Icons.help_outline_rounded)),
        ],
        if (dirty) ...[
          const SizedBox(height: Gsp.sp3),
          Row(children: [
            Expanded(child: Text(valid ? 'Changes not saved yet' : 'Name and a valid email are needed', style: GText.caption(valid ? c.warning : c.danger))),
            TextButton(
              onPressed: _pfSaving
                  ? null
                  : () => setState(() {
                        _pfName!.text = userName;
                        _pfEmail!.text = email;
                        _pfReason.clear();
                      }),
              child: const Text('Undo'),
            ),
            const SizedBox(width: Gsp.sp2),
            FilledButton.icon(
              onPressed: (!valid || _pfSaving)
                  ? null
                  : () async {
                      setState(() => _pfSaving = true);
                      try {
                        await _saveProfile(widget.userData, userName, name, mail, _pfReason.text.trim());
                        _pfReason.clear();
                      } finally {
                        if (mounted) setState(() => _pfSaving = false);
                      }
                    },
              icon: _pfSaving
                  ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
                  : const Icon(GIcons.save, size: 16),
              label: const Text('Save'),
            ),
          ]),
        ],
      ]),
    );
  }

  void _showChangePasswordDialog(BuildContext context, RoleThemeData t) {
    final oldPwCtrl = TextEditingController();
    final newPwCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();
    bool showOldPw = false;
    bool showNewPw = false;
    bool isSubmitting = false;

    showDialog(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final c = context.comfort;
          return _erpDialog(
            context,
            icon: Icons.lock_outline_rounded,
            tone: c.brand,
            title: context.tr('change_password'),
            maxWidth: 440,
            onClose: isSubmitting ? null : () => Navigator.pop(context),
            closeEnabled: !isSubmitting,
            body: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: oldPwCtrl,
                    obscureText: !showOldPw,
                    style: GText.body2(c.textPrimary),
                    decoration: _fieldDecoration(context, "Old Password", Icons.lock_open_rounded).copyWith(
                      suffixIcon: IconButton(
                        icon: Icon(
                          showOldPw ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                          color: c.textSecondary,
                          size: 20,
                        ),
                        onPressed: () => setDialogState(() => showOldPw = !showOldPw),
                      ),
                    ),
                    validator: (v) => (v == null || v.trim().isEmpty) ? "Old password is required" : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: newPwCtrl,
                    obscureText: !showNewPw,
                    style: GText.body2(c.textPrimary),
                    decoration: _fieldDecoration(context, "New Password", Icons.lock_outline_rounded).copyWith(
                      suffixIcon: IconButton(
                        icon: Icon(
                          showNewPw ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                          color: c.textSecondary,
                          size: 20,
                        ),
                        onPressed: () => setDialogState(() => showNewPw = !showNewPw),
                      ),
                    ),
                    validator: (v) => (v == null || v.trim().length < 6) ? "Minimum 6 characters required" : null,
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: isSubmitting ? null : () => Navigator.pop(context),
                child: Text(context.tr('cancel')),
              ),
              FilledButton(
                onPressed: isSubmitting ? null : () async {
                  if (!formKey.currentState!.validate()) return;
                  
                  final email = (widget.userData['email'] as String? ?? widget.userData['username'] as String? ?? '').trim();
                  if (email.isEmpty) {
                    AppToast.showSnackBar(context, 
                      SnackBar(
                        content: const Text("❌ Email/Username not found on this profile!"),
                        backgroundColor: c.danger,
                      ),
                    );
                    return;
                  }

                  final oldPw = oldPwCtrl.text.trim();
                  final newPw = newPwCtrl.text.trim();

                  if (oldPw == newPw) {
                    AppToast.showSnackBar(context, 
                      SnackBar(
                        content: const Text("⚠️ New password must be different from old password!"),
                        backgroundColor: c.warning,
                      ),
                    );
                    return;
                  }

                  setDialogState(() => isSubmitting = true);

                  try {
                    // Check online authentication if current user is logged into Firebase
                    final currentUser = FirebaseAuth.instance.currentUser;
                    bool firebaseAuthUpdated = false;
                    // True when the sign-in service could not be reached in time: the old
                    // password is then checked against this PC's copy (below) instead.
                    bool authUnreachable = false;
                    // True when part of the change is still waiting to reach the cloud.
                    bool cloudPending = false;

                    if (currentUser != null && currentUser.email != null) {
                      try {
                        final cred = EmailAuthProvider.credential(
                          email: currentUser.email!,
                          password: oldPw,
                        );
                        // Time limits: without them a slow or blocked connection left this
                        // dialog spinning for ever.
                        await currentUser.reauthenticateWithCredential(cred).timeout(const Duration(seconds: 12));
                        await currentUser.updatePassword(newPw).timeout(const Duration(seconds: 12));
                        await offline_auth.OfflineAuthService.updateCachedPassword(newPw, usernameOrEmail: currentUser.email!);
                        firebaseAuthUpdated = true;
                      } on TimeoutException {
                        authUnreachable = true;
                      } on FirebaseAuthException catch (e) {
                        if (e.code == 'network-request-failed' || e.code == 'too-many-requests' || e.code == 'internal-error') {
                          authUnreachable = true;
                        } else {
                        setDialogState(() => isSubmitting = false);
                        if (context.mounted) {
                          final errMsg = e.code == 'wrong-password' || e.code == 'invalid-credential'
                              ? "❌ Incorrect old password! Please re-type your current password."
                              : (e.message ?? "Failed to update Firebase Auth password.");
                          AppToast.showSnackBar(context,
                            SnackBar(content: Text(errMsg), backgroundColor: c.danger),
                          );
                        }
                        return;
                        }
                      }
                    }
                    if (!firebaseAuthUpdated) {
                      // Validate against stored local credentials if Firebase currentUser is null or offline
                      final cachedPw = await offline_auth.OfflineAuthService.getStoredPassword(email);
                      final profilePw = widget.userData['password'] as String?;
                      
                      final expectedPw = (cachedPw != null && cachedPw.isNotEmpty) ? cachedPw : profilePw;
                      if (expectedPw != null && expectedPw.isNotEmpty && expectedPw != oldPw) {
                        setDialogState(() => isSubmitting = false);
                        if (context.mounted) {
                          AppToast.showSnackBar(context, 
                            SnackBar(
                              content: const Text("❌ Incorrect old password! Please check your credentials."),
                              backgroundColor: c.danger,
                            ),
                          );
                        }
                        return;
                      }
                    }

                    // Sync to Firestore documents if online user ID exists
                    if (currentUser != null) {
                      final userId = currentUser.uid;
                      final branchId = widget.userData['branchId'] as String? ?? '';
                      final updateMap = {
                        'password': newPw,
                        'updatedAt': FieldValue.serverTimestamp(),
                      };
                      // A cloud write only answers once the server has it. With no internet, or
                      // with the daily cloud limit used up ("Cloud Sync: Paused"), it never
                      // answered and this dialog stayed stuck. Now: a short wait, and if the
                      // cloud does not answer the change is put in the upload queue, which
                      // sends it when the cloud is back.
                      var cloudSaved = true;
                      try {
                        await FirebaseFirestore.instance
                            .collection('users')
                            .doc(userId)
                            .update(updateMap)
                            .timeout(const Duration(seconds: 6));
                        if (branchId.isNotEmpty && branchId != 'all') {
                          await FirebaseFirestore.instance
                              .collection('branches')
                              .doc(branchId)
                              .collection('users')
                              .doc(userId)
                              .update(updateMap)
                              .timeout(const Duration(seconds: 6));
                        }
                      } catch (_) {
                        cloudSaved = false;
                      }
                      if (!cloudSaved) {
                        await LocalStorageService.enqueueSync({
                          'type': 'save_user',
                          'uid': userId,
                          if (branchId.isNotEmpty && branchId != 'all') 'branchId': branchId,
                          'data': {
                            'password': newPw,
                            'passwordHash': LocalStorageService.hashPassword(newPw),
                            'updatedAtLocal': DateTime.now().toIso8601String(),
                          },
                        });
                        cloudPending = true;
                      }
                    }
                    if (authUnreachable) cloudPending = true;

                    // Update local storage in Hive and FlutterSecureStorage
                    widget.userData['password'] = newPw;
                    widget.userData['passwordHash'] = LocalStorageService.hashPassword(newPw);
                    await LocalStorageService.saveLocalUser(widget.userData);
                    await offline_auth.OfflineAuthService.updateCachedPassword(newPw, usernameOrEmail: email);
                    await offline_auth.OfflineAuthService.saveCredentials(
                      usernameOrEmail: email, 
                      password: newPw, 
                      userData: widget.userData
                    );
                    final uname = (widget.userData['username'] ?? widget.userData['usernameLower'] ?? widget.userData['name'])?.toString().trim().toLowerCase();
                    if (uname != null && uname.isNotEmpty && uname != email.toLowerCase()) {
                      await offline_auth.OfflineAuthService.updateCachedPassword(newPw, usernameOrEmail: uname);
                      await offline_auth.OfflineAuthService.saveCredentials(
                        usernameOrEmail: uname, 
                        password: newPw, 
                        userData: widget.userData
                      );
                    }

                    // Sync over LAN Server if connected
                    try {
                      final bId = widget.userData['branchId']?.toString() ?? 'all';
                      RealtimeManager().sendMessage(
                        RealtimeEvents.payload(
                          type: RealtimeEvents.saveUser,
                          branchId: bId,
                          data: Map<String, dynamic>.from(widget.userData),
                        ),
                      );
                    } catch (e) {
                      debugPrint('[SettingsPage] Realtime sync error: $e');
                    }

                    if (context.mounted) {
                      Navigator.pop(context);
                      AppToast.showSnackBar(context, 
                        SnackBar(
                          content: Text(
                            authUnreachable
                                ? "✅ Password changed on this PC. The sign-in service did not answer, so other devices still use the old password. Change it again here when the internet is working."
                                : cloudPending
                                    ? "✅ Password changed. The cloud is busy or paused; the rest uploads by itself and other devices follow after that."
                                    : firebaseAuthUpdated
                                        ? "✅ Password changed successfully in Cloud & Local storage!"
                                        : "✅ Password changed successfully in local database!"
                          ),
                          backgroundColor: authUnreachable ? c.warning : c.success,
                          duration: Duration(seconds: (authUnreachable || cloudPending) ? 8 : 4),
                        ),
                      );
                    }
                  } catch (e) {
                    setDialogState(() => isSubmitting = false);
                    if (context.mounted) {
                      AppToast.showSnackBar(context, 
                        SnackBar(content: Text("❌ Failed to change password: $e"), backgroundColor: c.danger),
                      );
                    }
                  }
                },
                child: isSubmitting
                    ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: c.textMuted))
                    : Text(context.tr('confirm')),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final roleStr = (widget.userData['role'] as String? ?? 'admin').toLowerCase().trim();
    final isChairmanOrHq = ['chairman', 'hq manager', 'hq_manager', 'hq', 'headquarters manager', 'admin', 'global admin', 'super admin', 'ceo'].contains(roleStr);
    final roleTheme = RoleThemeData.fromString(roleStr);
    final userPrefKey = (widget.userData['uid'] ?? widget.userData['username'])?.toString();

    return RoleThemeScope(
      role: roleTheme,
      child: ValueListenableBuilder(
        valueListenable: Hive.box('app_settings').listenable(keys: [
          'custom_accent_color',
          'card_radius',
          'is_dark_mode',
          'visual_theme',
          'theme_choice',
          UserThemeService.getStorageKey(userPrefKey),
          UserThemeService.getVisualThemeKey(userPrefKey),
          UserThemeService.getThemeChoiceKey(userPrefKey),
          'language',
          'font_scale',
          'dialog_blur_enabled',
        ]),
        builder: (context, Box box, child) {
          final t = RoleThemeScope.dataOf(context, null, userPrefKey);
          final userName = resolveUserDisplayName(widget.userData);
          final email = widget.userData['email'] ?? 'No email set';
          final rawRole = widget.userData['role'] as String? ?? 'staff';
          final role = rawRole.toLowerCase() == 'madrassa parent' ? 'GUARDIAN' : rawRole.toUpperCase();
          final branch = widget.userData['branchName'] ?? 'All Branches';

          final initials = userName.isNotEmpty
              ? userName.split(' ').map((e) => e[0]).take(2).join().toUpperCase()
              : 'U';

          final profileImgStr = (widget.userData['profileImage'] ?? widget.userData['profilePictureUrl'] ?? widget.userData['photoUrl'])?.toString();
          final profileProvider = _getProfileImageProvider(profileImgStr);

          final activeRadius = box.get('card_radius', defaultValue: 16.0) as double;
          final activeFontScale = box.get('font_scale', defaultValue: 1.0) as double;
          final isDarkMode = UserThemeService.isDarkMode(userPrefKey);
          final activeLanguage = UserLanguageService.getLanguage(userPrefKey);
          final isDialogBlur = box.get('dialog_blur_enabled', defaultValue: false) as bool;

          final c = context.comfort;

          final isSchoolRole = roleStr.contains('school') ||
              roleStr.contains('teacher') ||
              roleStr.contains('principal') ||
              roleStr.contains('headmaster') ||
              roleStr.contains('headmistress') ||
              roleStr.contains('educator');

          Widget avatar(double radius) => CircleAvatar(
                radius: radius,
                backgroundColor: c.brandSoft,
                backgroundImage: profileProvider,
                child: profileProvider == null ? Text(initials, style: GText.body1Bold(c.brand)) : null,
              );

          // ── ACCOUNT ─────────────────────────────────────────────────────────
          List<Widget> accountGroups() => [
                _group(
                  context.tr('account_profile'),
                  [
                    Padding(
                      padding: const EdgeInsets.all(Gsp.sp3),
                      child: Row(
                        children: [
                          Tooltip(
                            message: profileProvider == null ? 'Choose Profile Photo' : 'View photo',
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              // Tap: the photo full size with "Change photo" (2026-12-03).
                              onTap: () {
                                final raw = (widget.userData['profileImage'] ?? widget.userData['photoUrl'] ?? widget.userData['profilePictureUrl'] ?? '').toString().trim();
                                if (PhotoThumbCache.isPhoto(raw)) {
                                  GmwfPhotoViewer.show(context, source: raw, title: userName, subtitle: email?.toString(), onChange: () => _pickProfilePicture(context));
                                } else {
                                  _pickProfilePicture(context);
                                }
                              },
                              child: Stack(
                                children: [
                                  avatar(26),
                                  PositionedDirectional(
                                    bottom: 0,
                                    end: 0,
                                    child: Container(
                                      padding: const EdgeInsets.all(3),
                                      decoration: BoxDecoration(
                                        color: c.brand,
                                        shape: BoxShape.circle,
                                        border: Border.all(color: c.surface, width: 2),
                                      ),
                                      child: Icon(Icons.camera_alt_rounded, color: c.onBrand, size: 10),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: Gsp.sp3),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(userName, style: GText.body1Bold(c.textPrimary), maxLines: 1, overflow: TextOverflow.ellipsis),
                                Text('$email', style: GText.caption(c.textSecondary), maxLines: 1, overflow: TextOverflow.ellipsis),
                                const SizedBox(height: Gsp.sp1),
                                Wrap(spacing: Gsp.sp1, runSpacing: Gsp.sp1, children: [
                                  OfficeErpChip(role, color: c.info, icon: Icons.badge_outlined),
                                  OfficeErpChip('$branch', icon: GIcons.branch),
                                ]),
                              ],
                            ),
                          ),
                          TextButton(
                            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                            onPressed: () => _pickProfilePicture(context),
                            child: const Text('Change photo'),
                          ),
                        ],
                      ),
                    ),
                    _profileFields(context, userName, '$email'),
                  ],
                ),
                _group('Security & session', [
                  _row(
                    label: context.tr('change_password'),
                    help: 'Needs your current password.',
                    icon: Icons.lock_outline_rounded,
                    control: OutlinedButton.icon(
                      onPressed: () => _showChangePasswordDialog(context, t),
                      icon: const Icon(Icons.lock_outline_rounded, size: 16),
                      label: Text(context.tr('change_password'), overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  _row(
                    label: 'My tasks',
                    help: 'Tick your tasks for today. Approved tasks decide your yearly increment.',
                    icon: GIcons.checklist,
                    control: OutlinedButton.icon(
                      onPressed: () => MyTasks.show(context, userData: widget.userData),
                      icon: const Icon(GIcons.checklist, size: 16),
                      label: const Text('Open my tasks'),
                    ),
                  ),
                  _row(
                    label: 'Log out',
                    help: 'Log out of your current session',
                    icon: GIcons.logout,
                    tone: c.danger,
                    control: GmwfLogoutButton(
                      compact: true,
                      onPressed: () async {
                        final confirmed = await confirmLogout(context);
                        if (confirmed != true || !context.mounted) return;
                        await AuthService().signOut();
                        if (context.mounted) {
                          Navigator.pushNamedAndRemoveUntil(context, '/login', (_) => false);
                        }
                      },
                    ),
                  ),
                ]),
                if (widget.userData['nameHistory'] != null && (widget.userData['nameHistory'] as List).isNotEmpty)
                  _group(
                    'Profile Name History',
                    (widget.userData['nameHistory'] as List).map<Widget>((entry) {
                      final item = Map<String, dynamic>.from(entry as Map);
                      final oldName = item['oldName'] ?? '';
                      final newName = item['newName'] ?? '';
                      final changedBy = item['changedBy'] ?? '';
                      final how = item['how'] ?? '';
                      final whenStr = item['changedAt'] ?? '';
                      String timeFormatted = whenStr;
                      try {
                        final dt = DateTime.parse(whenStr);
                        timeFormatted = DateFormat('dd-MM-yyyy').format(dt.toLocal());
                      } catch (_) {}
                      return _row(
                        label: '$oldName ➔ $newName',
                        help: 'By $changedBy via $how',
                        control: Text(timeFormatted, style: GText.caption(c.textMuted)),
                      );
                    }).toList().reversed.toList(),
                  ),
              ];

          // ── APPEARANCE ──────────────────────────────────────────────────────
          List<Widget> appearanceGroups() => [
                _group(context.tr('visual_theme'), [
                  _row(
                    label: '${UserThemeService.getThemeChoice(userPrefKey).label} · ${isDarkMode ? 'Dark' : 'Light'}',
                    help: 'One theme for every screen. Dark mode is a separate switch below.',
                    icon: GIcons.palette,
                  ),
                  _buildThemeChoiceSelector(userPrefKey),
                  _row(
                    label: 'Dark mode',
                    icon: isDarkMode ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
                    control: Switch(
                      value: isDarkMode,
                      onChanged: (v) async {
                        await UserThemeService.setDarkMode(v, explicitUserKey: userPrefKey);
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
                  if (QueueFamilyView.offered)
                    _row(
                      label: 'Families together in the queue',
                      help: 'The tokens of one family are one block that opens and closes.',
                      icon: GIcons.guardian,
                      control: Switch(
                        value: QueueFamilyView.isOn,
                        onChanged: (v) async {
                          await QueueFamilyView.set(v);
                          if (mounted) setState(() {});
                        },
                      ),
                    ),
                  // Same per-PC choice as the desks' Appearance window.
                  _row(
                    label: 'Medicine icons',
                    help: 'New = drawn icons. Classic = the older icons.',
                    icon: GIcons.medicine,
                    control: _segmented<String>(
                      (box.get(MedicineTypeIcon.styleKey, defaultValue: 'new') ?? 'new').toString(),
                      const {'new': 'New', 'classic': 'Classic'},
                      (style) async {
                        await box.put(MedicineTypeIcon.styleKey, style);
                        UserThemeService.notifyThemeChanged();
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
                ]),
                _group('Language & Interface', [
                  // Language (available for all roles)
                  _row(
                    label: context.tr('language'),
                    icon: Icons.translate_rounded,
                    control: _segmented<String>(
                      activeLanguage,
                      {
                        'en': 'English',
                        'ur': 'اردو (Urdu)',
                      },
                      (lang) async {
                        await UserLanguageService.setLanguage(lang, explicitUserKey: userPrefKey);
                        UserThemeService.notifyThemeChanged();
                        setState(() {});
                      },
                    ),
                  ),
                  // Card radius & font scaling: Chairman & HQ Manager only.
                  if (isChairmanOrHq) ...[
                    _row(
                      label: context.tr('card_radius'),
                      icon: Icons.rounded_corner_rounded,
                      control: _segmented<double>(
                        activeRadius,
                        {
                          8.0: 'sharp',
                          16.0: 'medium',
                          24.0: 'round',
                        },
                        (radius) async {
                          await box.put('card_radius', radius);
                          UserThemeService.notifyThemeChanged();
                          setState(() {});
                        },
                      ),
                    ),
                    _row(
                      label: context.tr('font_scale'),
                      icon: Icons.format_size_rounded,
                      control: _segmented<double>(
                        activeFontScale,
                        {
                          0.85: 'small',
                          1.0: 'medium',
                          1.15: 'large',
                          1.30: 'extra_large',
                        },
                        (scale) async {
                          await box.put('font_scale', scale);
                          UserThemeService.notifyThemeChanged();
                          setState(() {});
                        },
                      ),
                    ),
                  ],
                  // Frosted glass dialog blur
                  _row(
                    label: 'Frosted Dialog Backdrop Blur',
                    help: isDialogBlur
                        ? 'Active: Softly blurs the app background when any dialog opens'
                        : 'Disabled: Uses standard dimmed overlay backdrop',
                    icon: Icons.blur_on_rounded,
                    control: Switch(
                      value: isDialogBlur,
                      onChanged: (val) async {
                        await box.put('dialog_blur_enabled', val);
                        setState(() {});
                      },
                    ),
                  ),
                ]),
              ];

          // ── SYNC & DATA ─────────────────────────────────────────────────────
          int boxCount(String name) => Hive.isBoxOpen(name) ? Hive.box(name).length : 0;
          List<Widget> syncGroups() {
            final cacheTiles = [
              ('Patients', boxCount(LocalStorageService.patientsBox), GIcons.patient),
              ('Donations', boxCount(LocalStorageService.donationsBox), GIcons.donation),
              ('Employees', boxCount(LocalStorageService.employeesBox), GIcons.attendance),
              ('School', boxCount(LocalStorageService.schoolStudentsBox), GIcons.student),
              ('Madrassa', boxCount(LocalStorageService.madrassaStudentsBox), GIcons.madrassa),
              ('Sync Queue', boxCount(LocalStorageService.syncBox), GIcons.sync),
            ];
            return [
              ValueListenableBuilder<bool>(
                valueListenable: QuotaService.isQuotaExhaustedNotifier,
                builder: (context, _, _) => ValueListenableBuilder(
                  valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.syncBox)),
                  builder: (context, box, _) {
                    final pending = box.length;
                    final isPaused = QuotaService.isPausedForDailyReset;
                    final pausedUntil = QuotaService.dailyResetPauseUntil;
                    final isClean = pending == 0;
                    final statusColor = isPaused ? c.danger : (isClean ? c.success : c.warning);
                    return _group('Cloud Sync & Storage', [
                      _row(
                        label: isPaused
                            ? 'Daily quota paused until ${DateFormat('h:mm a').format(pausedUntil!.toLocal())}'
                            : (isClean ? 'All records synchronized' : '$pending offline records waiting'),
                        help: isPaused
                            ? 'Uploads pause until daily reset. All local records remain 100% safe offline.'
                            : (isClean
                                ? 'Local offline queue is clean and backed up to Cloud Firestore.'
                                : 'Unsynced records are stored safely on this device. Force an upload or inspect the queue.'),
                        icon: isPaused
                            ? Icons.cloud_off_rounded
                            : (isClean ? Icons.cloud_done_rounded : Icons.cloud_sync_rounded),
                        tone: statusColor,
                        control: OfficeErpChip(
                          isPaused ? 'Paused' : (isClean ? 'Synced' : '$pending queued'),
                          color: statusColor,
                        ),
                      ),
                      _row(
                        label: 'Force Upload',
                        icon: Icons.rocket_launch_rounded,
                        control: FilledButton.icon(
                          icon: const Icon(Icons.rocket_launch_rounded, size: 16),
                          label: const Text('Force Upload'),
                          onPressed: () async {
                            await HiddenForceUploader.instance.runSilentForceUpload();
                          },
                        ),
                      ),
                      _row(
                        label: 'Queue Doctor',
                        icon: Icons.medical_services_outlined,
                        control: OutlinedButton.icon(
                          icon: const Icon(Icons.medical_services_outlined, size: 16),
                          label: const Text('Queue Doctor'),
                          onPressed: () => QueueDoctorDialog.show(context),
                        ),
                      ),
                    ]);
                  },
                ),
              ),
              _group('Local Cache & Storage', [
                _row(label: 'Offline Hive records on this device', icon: GIcons.inventory),
                for (final (label, count, icon) in cacheTiles)
                  _row(
                    label: label,
                    icon: icon,
                    control: Text(
                      GFormat.count(count),
                      style: GText.body2Bold(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ),
              ]),
            ];
          }

          // ── DEVICES & TOOLS ─────────────────────────────────────────────────
          List<Widget> deviceGroups() => [
                _group('Devices & Diagnostics', [
                  _row(
                    label: 'Biometric Devices',
                    help: 'Biometric terminals & system tools',
                    icon: Icons.fingerprint_rounded,
                    control: OutlinedButton.icon(
                      icon: const Icon(Icons.fingerprint_rounded, size: 16),
                      label: const Text('Biometric Devices'),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => BiometricDeviceManagerPage(
                              branchId: (widget.userData['branchId'] ?? 'main').toString(),
                              currentUserRole: roleStr,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  if (isChairmanOrHq)
                    _row(
                      label: 'Python Terminal',
                      icon: Icons.terminal_rounded,
                      control: OutlinedButton.icon(
                        icon: const Icon(Icons.terminal_rounded, size: 16),
                        label: const Text('Python Terminal'),
                        onPressed: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const PythonTerminalScreen()),
                          );
                        },
                      ),
                    ),
                ]),
              ];

          // ── SCHOOL PROFILE / SUPPORT ────────────────────────────────────────
          List<Widget> helpGroups() => [
                if (isSchoolRole)
                  _group('School & Institution', [
                    _row(
                      label: 'Taleem-wa-Tarbiyat School System',
                      help: 'A Project of Gulzar Madina Welfare Foundation (GMWF)',
                      icon: GIcons.student,
                      control: OutlinedButton.icon(
                        icon: const Icon(Icons.info_outline_rounded, size: 16),
                        label: const Text('About Taleem-wa-Tarbiyat School'),
                        onPressed: () {
                          final bId = widget.userData['branchId']?.toString() ?? 'all';
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => Scaffold(
                                appBar: AppBar(
                                  title: const Text('About Taleem-wa-Tarbiyat School', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                                  leading: const BackButton(),
                                ),
                                body: SchoolAboutView(branchId: bId),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ])
                else
                  _group('Support & Help Center', [
                    _row(
                      label: 'FAQs, diagnostics & technical helpdesk',
                      help: 'Need assistance or want to report an issue? Open the helpdesk.',
                      icon: Icons.support_agent_rounded,
                      control: OutlinedButton.icon(
                        icon: const Icon(Icons.help_outline_rounded, size: 16),
                        label: const Text('Open Support & Help Center'),
                        onPressed: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const SupportPage(),
                            ),
                          );
                        },
                      ),
                    ),
                  ]),
                _group('About', [
                  _row(
                    label: 'App Version',
                    help: 'v${AutoUpdateService.currentVersion}',
                    icon: Icons.system_update_rounded,
                    control: OutlinedButton.icon(
                      onPressed: () => _checkForUpdates(context),
                      icon: const Icon(Icons.system_update_rounded, size: 16),
                      label: Text('v${AutoUpdateService.currentVersion}', overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  _row(
                    label: 'GMWF System Hub v${AutoUpdateService.currentVersion}',
                    help: 'Design & Theming by Antigravity Studio',
                  ),
                ]),
              ];

          final sections = <(String, String, IconData, String, List<Widget> Function())>[
            ('account', 'Account', GIcons.users, '$role · $branch', accountGroups),
            ('appearance', 'Appearance', GIcons.palette,
                '${UserThemeService.getThemeChoice(userPrefKey).label} · ${isDarkMode ? 'Dark' : 'Light'} · ${activeLanguage == 'ur' ? 'Urdu' : 'English'}', appearanceGroups),
            ('sync', 'Sync & data', GIcons.sync, 'Cloud sync, offline queue, local cache', syncGroups),
            ('devices', 'Devices & tools', Icons.fingerprint_rounded, 'Biometric terminals & system tools', deviceGroups),
            ('help', isSchoolRole ? 'School & about' : 'Help & about', isSchoolRole ? GIcons.student : Icons.support_agent_rounded,
                'v${AutoUpdateService.currentVersion}', helpGroups),
          ];
          final current = sections.firstWhere((s) => s.$1 == _section, orElse: () => sections.first);

          // Overview strip (the old KPI tiles, same taps).
          final statStrip = ValueListenableBuilder(
            valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.syncBox)),
            builder: (context, syncBox, _) {
              final pending = syncBox.length;
              final isClean = pending == 0;
              final isPaused = QuotaService.isPausedForDailyReset;
              return OfficeErpStatStrip([
                OfficeErpStat(label: 'Account Role', value: role, icon: Icons.badge_outlined, color: c.brand, caption: '$branch'),
                OfficeErpStat(
                  label: 'Cloud Sync',
                  value: isPaused ? 'Paused' : (isClean ? 'Synced' : '$pending queued'),
                  icon: isPaused ? Icons.cloud_off_rounded : (isClean ? Icons.cloud_done_rounded : Icons.cloud_sync_rounded),
                  color: isPaused ? c.danger : (isClean ? c.success : c.warning),
                  caption: isClean ? 'Queue clean' : 'Offline records pending',
                  onTap: () => QueueDoctorDialog.show(context),
                ),
                OfficeErpStat(
                  label: 'Appearance',
                  value: isDarkMode ? 'Dark' : 'Light',
                  icon: isDarkMode ? GIcons.darkMode : GIcons.lightMode,
                  color: c.accent,
                  caption: '${activeLanguage == 'ur' ? 'Urdu' : 'English'} · ${activeRadius.toInt()}px radius',
                  onTap: () => UserThemeService.toggleDarkMode(),
                ),
                OfficeErpStat(
                  label: 'App Version',
                  value: 'v${AutoUpdateService.currentVersion}',
                  icon: Icons.system_update_rounded,
                  color: c.info,
                  caption: 'Scale ${(activeFontScale * 100).round()}% · Tap to check',
                  onTap: () => _checkForUpdates(context, announce: false),
                ),
              ]);
            },
          );

          // Groups of one section: two columns where there is room, else one.
          Widget groupsOf(List<Widget> groups) => LayoutBuilder(builder: (context, box) {
                if (box.maxWidth >= 980 && groups.length > 1) {
                  final left = <Widget>[];
                  final right = <Widget>[];
                  for (final (i, g) in groups.indexed) {
                    (i.isEven ? left : right).add(g);
                  }
                  Widget col(List<Widget> gs) => Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (i, g) in gs.indexed) ...[
                            if (i > 0) const SizedBox(height: Gsp.sp4),
                            g,
                          ],
                        ],
                      );
                  return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(child: col(left)),
                    const SizedBox(width: Gsp.sp4),
                    Expanded(child: col(right)),
                  ]);
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, g) in groups.indexed) ...[
                      if (i > 0) const SizedBox(height: Gsp.sp4),
                      g,
                    ],
                  ],
                );
              });

          Widget sectionHeader((String, String, IconData, String, List<Widget> Function()) s) => Row(children: [
                Icon(s.$3, size: 20, color: c.brand),
                const SizedBox(width: Gsp.sp2),
                Text(s.$2, style: GText.h3(c.textPrimary)),
                const SizedBox(width: Gsp.sp3),
                Expanded(child: Text(s.$4, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted))),
              ]);

          final body = LayoutBuilder(builder: (context, box) {
            final wide = box.maxWidth >= 900;
            if (wide) {
              // Section list on the left, the chosen section on the right.
              final nav = Container(
                width: 232,
                decoration: BoxDecoration(color: c.surface, border: BorderDirectional(end: BorderSide(color: c.border))),
                child: ListView(
                  padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
                  children: [
                    // No photo / name header here (user, 2026-12-03: the same photo
                    // showed four times on this screen); the Account card has it.
                    const SizedBox(height: Gsp.sp1),
                    for (final s in sections)
                      InkWell(
                        onTap: () => setState(() => _section = s.$1),
                        child: Container(
                          height: 40,
                          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
                          decoration: BoxDecoration(
                            color: s.$1 == current.$1 ? c.brandSoft : null,
                            border: BorderDirectional(
                              start: BorderSide(color: s.$1 == current.$1 ? c.brand : Colors.transparent, width: 3),
                            ),
                          ),
                          child: Row(children: [
                            Icon(s.$3, size: 18, color: s.$1 == current.$1 ? c.brand : c.textSecondary),
                            const SizedBox(width: Gsp.sp3),
                            Expanded(
                              child: Text(
                                s.$2,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: s.$1 == current.$1 ? GText.body2Bold(c.brandStrong) : GText.body2(c.textPrimary),
                              ),
                            ),
                          ]),
                        ),
                      ),
                  ],
                ),
              );
              return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                nav,
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(Gsp.sp4),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      statStrip,
                      const SizedBox(height: Gsp.sp4),
                      sectionHeader(current),
                      const SizedBox(height: Gsp.sp3),
                      groupsOf(current.$5()),
                    ]),
                  ),
                ),
              ]);
            }

            // Phones: one list of sections; a section opens on its own.
            if (!_narrowOpen) {
              return ListView(
                padding: const EdgeInsets.all(Gsp.sp4),
                children: [
                  statStrip,
                  const SizedBox(height: Gsp.sp4),
                  _group(activeLanguage == 'ur' ? 'اکاؤنٹ' : 'Account', [
                    for (final s in sections)
                      InkWell(
                        onTap: () => setState(() {
                          _section = s.$1;
                          _narrowOpen = true;
                        }),
                        child: _row(
                          label: s.$2,
                          help: s.$4,
                          icon: s.$3,
                          control: Icon(GIcons.forward, size: 18, color: c.textMuted),
                        ),
                      ),
                  ]),
                ],
              );
            }
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(
                decoration: BoxDecoration(color: c.surface, border: Border(bottom: BorderSide(color: c.border))),
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: Gsp.sp1),
                child: Row(children: [
                  TextButton.icon(
                    onPressed: () => setState(() => _narrowOpen = false),
                    icon: const Icon(GIcons.back, size: 16),
                    label: Text(activeLanguage == 'ur' ? 'اکاؤنٹ' : 'Account'),
                  ),
                  const SizedBox(width: Gsp.sp2),
                  Expanded(child: Text(current.$2, style: GText.body1Bold(c.textPrimary), overflow: TextOverflow.ellipsis)),
                ]),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(Gsp.sp4),
                  child: groupsOf(current.$5()),
                ),
              ),
            ]);
          });

          final showBack = !widget.embedded && roleStr != 'supervisor' && Navigator.canPop(context);
          // "Account" (user, 2026-12-09): the shell's sidebar item has this name, not "Settings".
          final page = OfficeErpPage(
            title: activeLanguage == 'ur' ? 'اکاؤنٹ' : 'Account',
            icon: GIcons.profile,
            flush: true,
            onBack: showBack ? () => Navigator.maybePop(context) : null,
            child: body,
          );

          return Directionality(
            textDirection: activeLanguage == 'ur' ? TextDirection.rtl : TextDirection.ltr,
            child: Scaffold(
              backgroundColor: c.background,
              // Embedded: the outer screen already shows the title (one header).
              body: widget.embedded ? OfficeErpOuterHeader(child: page) : page,
            ),
          );
        },
      ),
    );
  }
}

/// Dialog shell of office/offboard_dialog.dart: header (tone icon, title, close),
/// scrolling body, footer actions.
Widget _erpDialog(
  BuildContext ctx, {
  required IconData icon,
  required Color tone,
  required String title,
  String? subtitle,
  required Widget body,
  required List<Widget> actions,
  double maxWidth = 520,
  VoidCallback? onClose,
  bool closeEnabled = true,
}) {
  final c = ctx.comfort;
  return Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
    clipBehavior: Clip.antiAlias,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: 860),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                  child: Icon(icon, color: tone, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: GText.h3(c.textPrimary)),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(subtitle, style: GText.caption(c.textSecondary)),
                      ],
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: closeEnabled ? (onClose ?? () => Navigator.pop(ctx)) : null,
                  icon: Icon(Icons.close_rounded, color: c.textSecondary),
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: body,
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: actions,
            ),
          ),
        ],
      ),
    ),
  );
}
