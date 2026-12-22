// lib/pages/office/branches_management.dart

import 'dart:async';

import 'package:collection/collection.dart';
import 'package:gmwf/utils/dispose_after_close.dart';

import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf/widgets/gmwf_menu_button.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_notify.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../admin/branch_facility_editor.dart';
import '../branches_register.dart';
import 'branch_panel_parts.dart';
import 'branch_incharge_dialogs.dart';
import 'branch_profile_dialog.dart';
import 'employee_detail_page.dart';
import '../user_detail_screen.dart';
import '../../services/branch_incharge.dart';
import '../../services/local_storage_service.dart';
import '../../services/branch_desk_settings.dart';
import '../../services/stock/proforma_branch_access.dart';
import '../../services/stock/stock_add_approval.dart';
import '../../services/stock/stock_pool.dart';
import '../dispensary/proforma_access/proforma_access_page.dart';
import '../dispensary/dispensar/inventory.dart';
import '../../services/branch_records.dart';
import '../../services/branch_create_permission.dart';
import '../../services/offline_auth_service.dart';
import '../../services/finance_local_storage.dart';
import '../../services/camp_session_service.dart';

class BranchesManagementPage extends StatefulWidget {
  final String? currentUserRole;
  final String? userBranchId;

  const BranchesManagementPage({
    super.key,
    this.currentUserRole,
    this.userBranchId,
  });

  @override
  State<BranchesManagementPage> createState() => _BranchesManagementPageState();
}

class _BranchesManagementPageState extends State<BranchesManagementPage> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  bool _showOffboarded = false;
  String? _selectedBranchId;

  /// Which topic of the open branch is shown (Overview, Departments, Camps, Desk rules,
  /// Medicines). Kept when another branch is picked, so two branches are easy to compare.
  int _branchTab = 0;

  void _setBranchTab(int i) {
    if (!mounted) return;
    setState(() => _branchTab = i);
    _rev.value++; // the phone sheet listens to this
  }

  /// Bumped after a policy toggle so an open bottom-sheet panel redraws.
  final ValueNotifier<int> _rev = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    if (!Hive.isBoxOpen(LocalStorageService.branchesBox)) {
      LocalStorageService.ensureBoxOpen(LocalStorageService.branchesBox).then((_) {
        if (mounted) setState(() {});
      });
    }
    _searchController.addListener(() {
      setState(() {
        _searchQuery = _searchController.text.trim().toLowerCase();
      });
    });
    // Silent live fetch from Firestore on load to ensure all branches (including Gujrat) appear immediately
    _refreshBranches(silent: true);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _rev.dispose();
    super.dispose();
  }

  bool get _isAdminOrExecutive {
    final activeData = LocalStorageService.getActiveUserData();
    final role = (widget.currentUserRole ?? activeData['role'] ?? '').toString().toLowerCase().trim();
    if (role.isEmpty) return true;
    return role.contains('admin') ||
        role == 'ceo' ||
        role == 'chairman' ||
        role.contains('manager') ||
        role.contains('director') ||
        role.contains('hq') ||
        role.contains('executive') ||
        role.contains('president') ||
        role.contains('coordinator') ||
        role.contains('supervisor') ||
        role == 'head office';
  }

  /// Creating a branch: Chairman, CEO and Admin only (user, 2026-11-19: hidden from the HQ
  /// Manager; managers, supervisors and coordinators never had a reason to see it either).
  // User rule 2026-12-04: Chairman only, or an HQ Manager the Chairman allowed.
  bool get _canRegisterBranch => BranchCreatePermission.canCreate();

  // ── Password check before facilities / offboarding / a new branch ─────────
  // Only the SIGNED-IN person's own password counts (2026-12-11): the old check also took the
  // fixed passwords "123456" / "admin123" and the password of ANY account saved on this PC.
  Future<bool> _isMyPassword(String pw) async {
    final user = FirebaseAuth.instance.currentUser;
    final me = LocalStorageService.getActiveUserData();
    final ids = <String>{
      if ((user?.email ?? '').isNotEmpty) user!.email!,
      if ((me['email'] ?? '').toString().isNotEmpty) me['email'].toString(),
      if ((me['username'] ?? '').toString().isNotEmpty) me['username'].toString(),
    };
    for (final id in ids) {
      try {
        if (await OfflineAuthService.verifyOfflineCredentials(usernameOrEmail: id, password: pw) != null) return true;
      } catch (e, st) {
        logQuiet(e, st, 'branches_management#1');
      }
    }
    if (user != null && (user.email ?? '').isNotEmpty) {
      try {
        await user
            .reauthenticateWithCredential(EmailAuthProvider.credential(email: user.email!, password: pw))
            .timeout(const Duration(seconds: 10));
        return true;
      } catch (e, st) {
        logQuiet(e, st, 'branches_management#2');
      }
    }
    return false;
  }

  Future<bool> _verifyAdminPassword(BuildContext context, String actionTitle) async {
    final passwordCtrl = TextEditingController();
    bool hidden = true;
    bool checking = false;
    String? errorText;

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          final c = context.comfort;
          Future<void> check() async {
            final pw = passwordCtrl.text;
            if (pw.trim().isEmpty) {
              setModalState(() => errorText = 'Type your password');
              return;
            }
            setModalState(() {
              checking = true;
              errorText = null;
            });
            final ok = await _isMyPassword(pw);
            if (!ctx.mounted) return;
            if (ok) {
              Navigator.pop(ctx, true);
            } else {
              setModalState(() {
                checking = false;
                errorText = 'That is not your password';
              });
            }
          }

          return GmwfDialog(
            icon: GIcons.lock,
            tone: c.warning,
            title: 'Confirm it is you',
            subtitle: actionTitle,
            maxWidth: 440,
            onClose: () => Navigator.pop(ctx, false),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Type the password you signed in with.', style: GText.body2(c.textSecondary)),
                const SizedBox(height: Gsp.sp3),
                TextField(
                  controller: passwordCtrl,
                  obscureText: hidden,
                  autofocus: true,
                  enabled: !checking,
                  style: GText.body2(c.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Your password',
                    errorText: errorText,
                    prefixIcon: Icon(GIcons.lock, color: c.textMuted, size: 18),
                    suffixIcon: TextButton(
                      onPressed: () => setModalState(() => hidden = !hidden),
                      child: Text(hidden ? 'Show' : 'Hide'),
                    ),
                  ),
                  onSubmitted: (_) => check(),
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: checking ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              GmwfPrimaryButton(
                icon: GIcons.check,
                label: 'Confirm',
                busy: checking,
                busyLabel: 'Checking…',
                onPressed: checking ? null : check,
              ),
            ],
          );
        },
      ),
    );
    disposeAfterClose([passwordCtrl]);
    return result == true;
  }

  // ── Open Facility Editor with Password Check ────────────────────────────────
  Future<void> _openFacilityEditor(BuildContext context, String branchId, String branchName, Map<String, dynamic> branchData) async {
    final authorized = await _verifyAdminPassword(context, 'Configure Facilities for "$branchName"');
    if (!authorized) return;

    if (!context.mounted) return;

    final defaults = LocalStorageService.getDefaultBranchFacilities(branchId);

    final rawDisp = branchData['dispensaries'] is List
        ? _mapList(branchData['dispensaries'])
        : (defaults['dispensaries'] ?? []);

    final rawDast = branchData['dasterkhwaans'] is List
        ? _mapList(branchData['dasterkhwaans'])
        : (defaults['dasterkhwaans'] ?? []);

    final rawMadr = branchData['madrassas'] is List
        ? _mapList(branchData['madrassas'])
        : (defaults['madrassas'] ?? []);

    final rawSch = branchData['schools'] is List
        ? _mapList(branchData['schools'])
        : (defaults['schools'] ?? []);

    final rawCamps = branchData['camps'] is List
        ? _mapList(branchData['camps'])
        : CampSessionService.getCampsForBranch(branchId, includeClosed: true);

    final rawSessions = branchData['sessionsConfig'] is Map
        ? Map<String, dynamic>.from(branchData['sessionsConfig'] as Map)
        : null;

    final result = await BranchFacilityEditorDialog.show(
      context,
      branchId: branchId,
      currentBranchName: branchName,
      initialDispensaries: rawDisp,
      initialDasterkhwaans: rawDast,
      initialMadrassas: rawMadr,
      initialSchools: rawSch,
      initialCamps: rawCamps,
      initialSessionsConfig: rawSessions,
    );

    if (result == true) {
      setState(() {});
    }
  }

  // ── Add / Edit Camp Dialog ─────────────────────────────────────────────────
  Future<void> _openAddOrEditCampDialog(
    BuildContext context,
    String branchId,
    String branchName, {
    Map<String, dynamic>? existingCamp,
  }) async {
    final isEditing = existingCamp != null;
    if (!isEditing && !BranchCreatePermission.canCreate()) {
      AppToast.show(message: BranchCreatePermission.deniedMessage, kind: GToastKind.error);
      return;
    }
    final nameCtrl = TextEditingController(text: existingCamp != null ? (existingCamp['name'] ?? '') : '');

    final rawDepts = existingCamp != null ? (existingCamp['departments'] as List? ?? ['dispensary']) : ['dispensary'];
    List<String> selectedDepts = rawDepts.map((e) => e.toString().toLowerCase().trim()).where((e) => e.isNotEmpty).toList();
    if (selectedDepts.isEmpty) selectedDepts = ['dispensary'];

    final rawSessions = existingCamp != null ? (existingCamp['sessions'] as List? ?? ['morning', 'evening']) : ['morning', 'evening'];
    List<String> selectedSessions = rawSessions.map((e) => e.toString().toLowerCase().trim()).where((e) => e.isNotEmpty).toList();
    if (selectedSessions.isEmpty) selectedSessions = ['morning', 'evening'];
    String? nameError;

    // Chip colours are theme tokens, picked inside the dialog builder.
    const deptDefinitions = [
      {'key': 'dispensary',   'label': 'Dispensary', 'tone': 'brand'},
      {'key': 'dasterkhwaan', 'label': 'Dasterkhwaan', 'tone': 'warning'},
      {'key': 'madrassa',     'label': 'Madrassa', 'tone': 'success'},
      {'key': 'school',       'label': 'School', 'tone': 'info'},
    ];

    const sessionOptions = [
      {'key': 'morning', 'label': 'Morning', 'tone': 'warning'},
      {'key': 'evening', 'label': 'Evening', 'tone': 'info'},
      {'key': 'night',   'label': 'Night', 'tone': 'brand'},
    ];

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final c = context.comfort;
            Color toneColor(Object? tone) {
              switch (tone) {
                case 'warning':
                  return c.warning;
                case 'success':
                  return c.success;
                case 'info':
                  return c.info;
                default:
                  return c.brand;
              }
            }

            return GmwfDialog(
              icon: GIcons.location,
              tone: c.info,
              title: isEditing ? 'Edit camp' : 'Add a camp',
              subtitle: 'Branch: $branchName',
              maxWidth: 500,
              scrollBody: false,
              body: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Camp name', style: GText.body2Bold(c.textPrimary)),
                      const SizedBox(height: 6),
                      TextField(
                        controller: nameCtrl,
                        autofocus: true,
                        style: GText.body2(c.textPrimary),
                        onChanged: (_) {
                          if (nameError != null) setDialogState(() => nameError = null);
                        },
                        decoration: InputDecoration(
                          hintText: 'e.g. Model Town Camp',
                          errorText: nameError,
                        ),
                      ),
                      const SizedBox(height: 16),

                      Text('What runs in this camp', style: GText.body2Bold(c.textPrimary)),
                      const SizedBox(height: 4),
                      Text('At least one.', style: GText.caption(c.textMuted)),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: deptDefinitions.map((d) {
                          final key = d['key'] as String;
                          final label = d['label'] as String;
                          final color = toneColor(d['tone']);
                          final isSelected = selectedDepts.contains(key);
                          return FilterChip(
                            label: Text(label),
                            selected: isSelected,
                            selectedColor: color.withValues(alpha: 0.2),
                            checkmarkColor: color,
                            labelStyle: TextStyle(
                              fontSize: 12,
                              fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                              color: isSelected ? color : c.textSecondary,
                            ),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                            side: BorderSide(color: isSelected ? color : c.border),
                            onSelected: (val) {
                              setDialogState(() {
                                if (val) {
                                  selectedDepts.add(key);
                                } else if (selectedDepts.length > 1) {
                                  selectedDepts.remove(key);
                                }
                              });
                            },
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 16),

                      Text('Shifts', style: GText.body2Bold(c.textPrimary)),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: sessionOptions.map((s) {
                          final key = s['key'] as String;
                          final label = s['label'] as String;
                          final color = toneColor(s['tone']);
                          final isSelected = selectedSessions.contains(key);
                          return FilterChip(
                            label: Text(label),
                            selected: isSelected,
                            selectedColor: color.withValues(alpha: 0.2),
                            checkmarkColor: color,
                            labelStyle: TextStyle(
                              fontSize: 12,
                              fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                              color: isSelected ? color : c.textSecondary,
                            ),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                            side: BorderSide(color: isSelected ? color : c.border),
                            onSelected: (val) {
                              setDialogState(() {
                                if (val) {
                                  selectedSessions.add(key);
                                } else if (selectedSessions.length > 1) {
                                  selectedSessions.remove(key);
                                }
                              });
                            },
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel'),
                ),
                GmwfPrimaryButton(
                  icon: Icons.check_circle_rounded,
                  label: isEditing ? 'Save camp' : 'Add camp',
                  onPressed: () {
                    final name = nameCtrl.text.trim();
                    if (name.isEmpty) {
                      setDialogState(() => nameError = 'Give the camp a name');
                      return;
                    }
                    Navigator.pop(ctx, true);
                  },
                ),
              ],
            );
          },
        );
      },
    );

    if (saved != true) return;

    final campName = nameCtrl.text.trim();
    final campId = isEditing
        ? (existingCamp['id'] ?? '').toString()
        : campName.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '_');

    final camps = CampSessionService.getCampsForBranch(branchId, includeClosed: true);

    if (isEditing) {
      for (int i = 0; i < camps.length; i++) {
        if ((camps[i]['id'] ?? '').toString().toLowerCase().trim() == campId.toLowerCase().trim()) {
          camps[i]['name'] = campName;
          camps[i]['departments'] = selectedDepts;
          camps[i]['sessions'] = selectedSessions;
          break;
        }
      }
    } else {
      var finalId = campId;
      int suffix = 1;
      while (camps.any((c) => (c['id'] ?? '').toString().toLowerCase().trim() == finalId)) {
        finalId = '${campId}_$suffix';
        suffix++;
      }

      camps.add({
        'id': finalId,
        'name': campName,
        'departments': selectedDepts,
        'sessions': selectedSessions,
        'status': 'active',
        'isClosed': false,
        'createdAt': DateTime.now().toIso8601String(),
      });
    }

    await CampSessionService.saveBranchCamps(branchId, camps);
    await FinanceLocalStorage.logAction(
      branchId: branchId,
      entityType: 'camp',
      entityId: campId,
      action: isEditing ? 'update_camp' : 'create_camp',
      performedBy: FirebaseAuth.instance.currentUser?.displayName ?? 'Admin',
      reason: isEditing ? 'Updated camp "$campName" departments/sessions' : 'Created camp "$campName" with departments $selectedDepts',
    );

    if (context.mounted) {
      unawaited(GmwfNotify.saved(context, isEditing ? 'Camp "$campName"' : 'New camp "$campName" in $branchName'));
      setState(() {});
    }
  }

  // ── Close / Reactivate Camp (Soft Delete with Historical Data Preservation) ─
  Future<void> _toggleCampClose(BuildContext context, String branchId, String branchName, Map<String, dynamic> camp) async {
    final isClosed = camp['isClosed'] == true || camp['status'] == 'closed';
    final actionLabel = isClosed ? 'Reopen' : 'Close';
    final campName = (camp['name'] ?? camp['id'] ?? 'Camp').toString();
    final campId = (camp['id'] ?? '').toString();

    final reasonCtrl = TextEditingController();

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => GmwfDialog(
        icon: isClosed ? Icons.published_with_changes_rounded : Icons.archive_rounded,
        tone: isClosed ? ctx.comfort.success : ctx.comfort.warning,
        title: '$actionLabel Camp',
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isClosed
                  ? 'Reactivating camp "$campName" will restore its active operational status across its assigned departments in branch "$branchName".'
                  : 'Closing camp "$campName" will mark it as non-operational and archive its activities.\n\nAll historical patient records, dispensary tokens, medicine logs, and donations will be PRESERVED completely.',
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: reasonCtrl,
              decoration: InputDecoration(
                labelText: isClosed ? 'Note (optional)' : 'Why is it closing? (optional)',
                hintText: isClosed ? 'e.g. Operations resumed' : 'e.g. Seasonal hiatus, location relocation',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          GmwfPrimaryButton(
            label: '$actionLabel Camp',
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    final reason = reasonCtrl.text.trim();
    final currentUser = FirebaseAuth.instance.currentUser?.displayName ?? 'Admin';

    await CampSessionService.setCampStatus(
      branchId,
      campId,
      isClosed: !isClosed,
      reason: reason,
      performedBy: currentUser,
    );

    await FinanceLocalStorage.logAction(
      branchId: branchId,
      entityType: 'camp',
      entityId: campId,
      action: isClosed ? 'reactivate_camp' : 'close_camp',
      performedBy: currentUser,
      reason: isClosed
          ? 'Reactivated camp "$campName"${reason.isNotEmpty ? ": $reason" : ""}'
          : 'Closed camp "$campName"${reason.isNotEmpty ? ": $reason" : ""}',
    );

    if (context.mounted) {
      unawaited(GmwfNotify.done(
        context,
        isClosed ? 'Camp "$campName" reopened' : 'Camp "$campName" closed',
        detail: isClosed ? null : 'Its records are kept. You can reopen it any time.',
      ));
      setState(() {});
    }
  }

  // ── Delete Camp ────────────────────────────────────────────────────────────
  Future<void> _deleteCamp(BuildContext context, String branchId, String branchName, Map<String, dynamic> camp) async {
    final campName = (camp['name'] ?? camp['id'] ?? 'Camp').toString();
    final campId = (camp['id'] ?? '').toString();

    final confirm = await confirmGmwf(
      context,
      icon: GIcons.delete,
      title: 'Remove camp "$campName"?',
      message: 'It leaves the camp list of $branchName. Its tokens, stock and records stay, but they will show the '
          'camp\'s ID ($campId) instead of its name.\n\n'
          'If the camp has only stopped for now, use "Close camp" instead: it can be reopened.',
      confirmLabel: 'Remove camp',
      danger: true,
    );

    if (!confirm) return;

    final camps = CampSessionService.getCampsForBranch(branchId, includeClosed: true);
    camps.removeWhere((c) => (c['id'] ?? '').toString().toLowerCase().trim() == campId.toLowerCase().trim());

    await CampSessionService.saveBranchCamps(branchId, camps);
    await FinanceLocalStorage.logAction(
      branchId: branchId,
      entityType: 'camp',
      entityId: campId,
      action: 'delete_camp',
      performedBy: FirebaseAuth.instance.currentUser?.displayName ?? 'Admin',
      reason: 'Removed camp "$campName" from branch "$branchName"',
    );

    if (context.mounted) {
      unawaited(GmwfNotify.done(context, 'Camp "$campName" removed from $branchName'));
      setState(() {});
    }
  }

  // ── Dasterkhwaan Session Timings Dialog ─────────────────────────────────────
  Future<void> _openDasterkhwaanTimingsDialog(
    BuildContext context,
    String branchId,
    String branchName,
    Map<String, dynamic> branch,
  ) async {
    final conf = CampSessionService.getDasterkhwaanSessionConfig(branchId);
    final bfConf = conf['breakfast'] as Map? ?? {};
    final lunchConf = conf['lunch'] as Map? ?? {};
    final dinConf = conf['dinner'] as Map? ?? {};

    bool bfEnabled = bfConf['enabled'] ?? true;
    String bfOpen = CampSessionService.formatTo12Hour(bfConf['openTime']?.toString() ?? '07:00 AM');
    String bfClose = CampSessionService.formatTo12Hour(bfConf['closeTime']?.toString() ?? '11:30 AM');

    bool lunchEnabled = lunchConf['enabled'] ?? true;
    String lunchOpen = CampSessionService.formatTo12Hour(lunchConf['openTime']?.toString() ?? '12:00 PM');
    String lunchClose = CampSessionService.formatTo12Hour(lunchConf['closeTime']?.toString() ?? '04:30 PM');

    bool dinEnabled = dinConf['enabled'] ?? true;
    String dinOpen = CampSessionService.formatTo12Hour(dinConf['openTime']?.toString() ?? '05:00 PM');
    String dinClose = CampSessionService.formatTo12Hour(dinConf['closeTime']?.toString() ?? '11:59 PM');

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final c = context.comfort;

            TimeOfDay parseTimeString(String s, int defaultHour, int defaultMin) {
              final cleaned = s.trim().toUpperCase();
              final isPm = cleaned.contains('PM');
              final isAm = cleaned.contains('AM');
              final timeOnly = cleaned.replaceAll(RegExp(r'[APM\s]'), '');
              final parts = timeOnly.split(':');
              int h = int.tryParse(parts[0]) ?? defaultHour;
              int m = parts.length > 1 ? (int.tryParse(parts[1]) ?? defaultMin) : defaultMin;
              if (isPm && h < 12) h += 12;
              if (isAm && h == 12) h = 0;
              return TimeOfDay(hour: h.clamp(0, 23), minute: m.clamp(0, 59));
            }

            Widget buildTimeTile({
              required String title,
              required String urduTitle,
              required bool enabled,
              required String open,
              required String close,
              required Color color,
              required IconData icon,
              required ValueChanged<bool> onToggle,
              required Function(String newOpen, String newClose) onPicked,
            }) {
              return Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.surfaceSunken,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: enabled ? color.withValues(alpha: 0.4) : c.border,
                    width: enabled ? 1.5 : 1,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: enabled ? color.withValues(alpha: 0.12) : c.textMuted.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(icon, color: enabled ? color : c.textMuted, size: 18),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Row(
                            children: [
                              Text(
                                title,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                  color: enabled ? c.textPrimary : c.textMuted,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '($urduTitle)',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: enabled ? color : c.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch.adaptive(
                          value: enabled,
                          activeColor: color,
                          onChanged: (val) {
                            onToggle(val);
                            setDialogState(() {});
                          },
                        ),
                      ],
                    ),
                    if (enabled) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () async {
                                final initial = parseTimeString(open, 7, 0);
                                final t = await showGmwfTimePicker(
                                  context: context,
                                  initialTime: initial,
                                );
                                if (t != null) {
                                  final formatted = CampSessionService.formatTo12Hour(
                                      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}');
                                  onPicked(formatted, close);
                                  setDialogState(() {});
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                decoration: BoxDecoration(
                                  color: c.surface,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: c.border),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('Opens', style: TextStyle(fontSize: 10, color: c.textMuted)),
                                    const SizedBox(height: 2),
                                    Text(
                                      open,
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13,
                                        color: c.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () async {
                                final initial = parseTimeString(close, 11, 30);
                                final t = await showGmwfTimePicker(
                                  context: context,
                                  initialTime: initial,
                                );
                                if (t != null) {
                                  final formatted = CampSessionService.formatTo12Hour(
                                      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}');
                                  onPicked(open, formatted);
                                  setDialogState(() {});
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                decoration: BoxDecoration(
                                  color: c.surface,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: c.border),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('Closes', style: TextStyle(fontSize: 10, color: c.textMuted)),
                                    const SizedBox(height: 2),
                                    Text(
                                      close,
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13,
                                        color: c.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              );
            }

            return GmwfDialog(
              icon: Icons.restaurant_rounded,
              tone: c.warning,
              title: 'Meal times',
              subtitle: 'Dasterkhwaan · $branchName',
              maxWidth: 500,
              scrollBody: false,
              body: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      buildTimeTile(
                        title: 'Breakfast',
                        urduTitle: 'ناشتہ',
                        enabled: bfEnabled,
                        open: bfOpen,
                        close: bfClose,
                        color: c.warning,
                        icon: Icons.free_breakfast_rounded,
                        onToggle: (v) => bfEnabled = v,
                        onPicked: (newO, newC) {
                          bfOpen = newO;
                          bfClose = newC;
                        },
                      ),
                      buildTimeTile(
                        title: 'Lunch',
                        urduTitle: 'دوپہر کا کھانا',
                        enabled: lunchEnabled,
                        open: lunchOpen,
                        close: lunchClose,
                        color: c.brand,
                        icon: Icons.lunch_dining_rounded,
                        onToggle: (v) => lunchEnabled = v,
                        onPicked: (newO, newC) {
                          lunchOpen = newO;
                          lunchClose = newC;
                        },
                      ),
                      buildTimeTile(
                        title: 'Dinner',
                        urduTitle: 'رات کا کھانا',
                        enabled: dinEnabled,
                        open: dinOpen,
                        close: dinClose,
                        color: c.info,
                        icon: Icons.dinner_dining_rounded,
                        onToggle: (v) => dinEnabled = v,
                        onPicked: (newO, newC) {
                          dinOpen = newO;
                          dinClose = newC;
                        },
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancel'),
                ),
                GmwfPrimaryButton(
                  label: 'Save meal times',
                  onPressed: () => Navigator.pop(ctx, true),
                ),
              ],
            );
          },
        );
      },
    );

    if (saved == true) {
      await CampSessionService.saveDasterkhwaanSessionConfig(
        branchId,
        breakfastEnabled: bfEnabled,
        breakfastOpen: bfOpen,
        breakfastClose: bfClose,
        lunchEnabled: lunchEnabled,
        lunchOpen: lunchOpen,
        lunchClose: lunchClose,
        dinnerEnabled: dinEnabled,
        dinnerOpen: dinOpen,
        dinnerClose: dinClose,
      );
      if (context.mounted) {
        unawaited(GmwfNotify.saved(context, 'Meal times of $branchName'));
      }
      setState(() {});
    }
  }

  // ── Branch details and contacts (one window, BranchProfileDialog) ──────────
  Future<void> _openProfile(String branchId, Map<String, dynamic> branch, BranchProfileTab tab) async {
    if (!_isAdminOrExecutive) {
      unawaited(GmwfNotify.warn(context, 'Only managers and HQ can change branch details'));
      return;
    }
    final saved = await BranchProfileDialog.show(context, branchId: branchId, branch: branch, initialTab: tab);
    if (saved && mounted) {
      setState(() {});
      _rev.value++;
    }
  }

  // ── Offboard / Reactivate Branch (Offline First Soft Delete) ────────────────
  Future<void> _offboardBranch(BuildContext context, String branchId, String branchName, bool isCurrentlyOffboarded) async {
    final actionLabel = isCurrentlyOffboarded ? 'Reactivate' : 'Offboard';
    final authorized = await _verifyAdminPassword(context, '$actionLabel branch "$branchName"');
    if (!authorized) return;

    if (!context.mounted) return;

    final reasonCtrl = TextEditingController();
    String? reasonError;

    final confirmText = isCurrentlyOffboarded
        ? '"$branchName" becomes an active branch again, with all its departments.'
        : '"$branchName" is marked as closed and moves to the Offboarded tab.\n\n'
            'Nothing is deleted: its patients, money, attendance and donations are all kept, and it can be reactivated.';

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => GmwfDialog(
          icon: isCurrentlyOffboarded ? GIcons.refresh : GIcons.lock,
          tone: isCurrentlyOffboarded ? ctx.comfort.success : ctx.comfort.warning,
          title: '$actionLabel branch',
          subtitle: branchName,
          body: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(confirmText, style: GText.body2(ctx.comfort.textSecondary)),
              const SizedBox(height: Gsp.sp3),
              TextField(
                controller: reasonCtrl,
                maxLines: 2,
                minLines: 1,
                onChanged: (_) {
                  if (reasonError != null) setDialogState(() => reasonError = null);
                },
                decoration: InputDecoration(
                  labelText: isCurrentlyOffboarded ? 'Note (optional)' : 'Why is it closing?',
                  hintText: isCurrentlyOffboarded ? 'e.g. Work started again' : 'e.g. Moved to a new building',
                  errorText: reasonError,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            GmwfPrimaryButton(
              label: '$actionLabel branch',
              danger: !isCurrentlyOffboarded,
              onPressed: () {
                if (!isCurrentlyOffboarded && reasonCtrl.text.trim().isEmpty) {
                  setDialogState(() => reasonError = 'Write the reason, so others know why');
                  return;
                }
                Navigator.pop(ctx, true);
              },
            ),
          ],
        ),
      ),
    );

    if (confirm != true) return;

    final reason = reasonCtrl.text.trim();
    final nowIso = DateTime.now().toIso8601String();
    final currentUser = FirebaseAuth.instance.currentUser?.displayName ??
        FirebaseAuth.instance.currentUser?.email ??
        'Admin';

    try {
      // 1. OFFLINE FIRST: Update local Hive box immediately
      if (Hive.isBoxOpen(LocalStorageService.branchesBox)) {
        // Merged into the one branch record (BranchRecords); nothing else in it changes.
        final map = BranchRecords.has(branchId) ? <String, dynamic>{} : <String, dynamic>{'id': branchId, 'name': branchName};
        map['isOffboarded'] = !isCurrentlyOffboarded;
        map['status'] = isCurrentlyOffboarded ? 'active' : 'offboarded';
        if (isCurrentlyOffboarded) {
          map['reactivatedAt'] = nowIso;
          map['reactivatedBy'] = currentUser;
          map['offboardedAt'] = null;
        } else {
          map['offboardedAt'] = nowIso;
          map['offboardedBy'] = currentUser;
          map['offboardingReason'] = reason;
        }
        await BranchRecords.update(branchId, map);
      }

      // 2. Log Audit Trail
      await FinanceLocalStorage.logAction(
        branchId: branchId,
        entityType: 'branch',
        entityId: branchId,
        action: isCurrentlyOffboarded ? 'reactivate' : 'offboard',
        performedBy: currentUser,
        reason: isCurrentlyOffboarded
            ? 'Reactivated branch "$branchName"${reason.isNotEmpty ? ": $reason" : ""}'
            : 'Offboarded branch "$branchName"${reason.isNotEmpty ? ": $reason" : ""}',
      );

      // 3. BACKGROUND SYNC: Update Firestore asynchronously
      try {
        final updateData = <String, dynamic>{
          'isOffboarded': !isCurrentlyOffboarded,
          'status': isCurrentlyOffboarded ? 'active' : 'offboarded',
          'offboardedAt': isCurrentlyOffboarded ? null : FieldValue.serverTimestamp(),
          'reactivatedAt': isCurrentlyOffboarded ? FieldValue.serverTimestamp() : null,
          'updatedAt': FieldValue.serverTimestamp(),
          if (reason.isNotEmpty)
            (isCurrentlyOffboarded ? 'reactivationRemarks' : 'offboardingReason'): reason,
        };
        await FirebaseFirestore.instance.collection('branches').doc(branchId).set(updateData, SetOptions(merge: true));
      } catch (cloudErr) {
        debugPrint('[BranchesManagement] Offline mode: Firestore sync deferred -> $cloudErr');
      }

      if (mounted) {
        unawaited(GmwfNotify.done(
          this.context,
          isCurrentlyOffboarded ? '"$branchName" is active again' : '"$branchName" offboarded',
          detail: isCurrentlyOffboarded ? null : 'All its records are kept.',
        ));
        setState(() {});
      }
    } catch (e) {
      if (mounted) {
        unawaited(GmwfNotify.failed(context, 'Could not change the branch status', why: '$e'));
      }
    }
  }

  Future<void> _refreshBranches({bool silent = false}) async {
    try {
      final snap = await FirebaseFirestore.instance.collection('branches').get();
      if (Hive.isBoxOpen('local_branches')) {
        // Merged, never replaced: a dated setting changed here and not uploaded yet stays,
        // fields only this PC holds stay, and every stored copy gets the same result.
        for (final doc in snap.docs) {
          await BranchDeskSettings.mergeCloudRecord(doc.id, doc.data());
        }
      }
      if (!silent && mounted) {
        unawaited(GmwfNotify.done(context, 'Branches refreshed from the cloud'));
      }
    } catch (e) {
      if (!silent && mounted) {
        unawaited(GmwfNotify.failed(context, 'Could not refresh branches', why: '$e', next: 'Check the internet and try again.'));
      }
    }
  }

  // ── Page body (Office ERP kit, 2026-12-02) ─────────────────────────────────
  // Header (no own title bar inside the executive shell) · Active / Offboarded
  // tabs with counts · slim stat strip · search toolbar · dense branch table ·
  // right-hand record panel with every action the old branch cards had.

  /// Branch records from Hive plus the known default branches (unchanged rules).
  Map<String, Map<String, dynamic>> _readBranchMap(Box box) {
    final Map<String, Map<String, dynamic>> branchMap = {};

    // Load from Hive baseline
    try {
      // One record per branch (BranchRecords): copies an older build left under other
      // keys are joined, never listed as a second row or laid over the full record.
      for (final e in BranchRecords.allById().entries) {
        final bId = (e.value['id'] ?? e.key).toString().toLowerCase().trim();
        branchMap[bId] = e.value;
      }
    } catch (e, st) { logQuiet(e, st, 'branches_management#8'); }

    // Known default baseline
    final knownDefaults = ['karachi', 'gujrat', 'sialkot', 'rawalpindi'];
    for (final bId in knownDefaults) {
      if (!branchMap.containsKey(bId)) {
        final name = bId[0].toUpperCase() + bId.substring(1);
        final defaults = LocalStorageService.getDefaultBranchFacilities(bId);
        branchMap[bId] = {
          'id': bId,
          'name': '$name Branch',
          'isOffboarded': false,
          'status': 'active',
          'dispensaries': defaults['dispensaries'],
          'dasterkhwaans': defaults['dasterkhwaans'],
          'madrassas': defaults['madrassas'],
          'schools': defaults['schools'],
        };
      }
    }
    return branchMap;
  }

  /// A stored list of maps as Map<String, dynamic> rows. Hive hands back
  /// Map<dynamic, dynamic>, which List<Map<String, dynamic>>.from rejects
  /// (it crashed this screen into Safe Mode).
  static List<Map<String, dynamic>> _mapList(Object? raw) => raw is List
      ? [for (final e in raw) if (e is Map) Map<String, dynamic>.from(e)]
      : <Map<String, dynamic>>[];

  /// Facility lists of one branch (same fallbacks as the old branch card).
  _BranchFacilities _facilitiesOf(Map<String, dynamic> branch) {
    final branchId = (branch['id'] ?? '').toString();
    final defaults = LocalStorageService.getDefaultBranchFacilities(branchId);
    final dispList = branch['dispensaries'] is List ? _mapList(branch['dispensaries']) : _mapList(defaults['dispensaries'] ?? []);
    final dastList = branch['dasterkhwaans'] is List ? _mapList(branch['dasterkhwaans']) : _mapList(defaults['dasterkhwaans'] ?? []);
    final madrList = branch['madrassas'] is List ? _mapList(branch['madrassas']) : _mapList(defaults['madrassas'] ?? []);
    final schList  = branch['schools'] is List ? _mapList(branch['schools']) : _mapList(defaults['schools'] ?? []);
    final rawCamps = branch['camps'];
    final campsList = rawCamps is List
        ? List<Map<String, dynamic>>.from(rawCamps.map((c) => c is Map ? Map<String, dynamic>.from(c) : <String, dynamic>{}))
        : CampSessionService.getCampsForBranch(branchId, includeClosed: true);
    return _BranchFacilities(dispList, dastList, madrList, schList, campsList);
  }

  String _helplineOf(Map<String, dynamic> branch) {
    final v = BranchProfile.helplineOf(branch);
    return v.isEmpty ? 'Not set' : v;
  }

  bool _vitalsTokenOn(Map<String, dynamic> branch, String branchId) {
    final current = branch['allowVitalsToken'] ?? (branch['sessionsConfig'] is Map ? branch['sessionsConfig']['allowVitalsToken'] : null) ?? LocalStorageService.isVitalsTokenAllowed(branchId);
    return current == true || current == 'true' || current == 1;
  }

  bool _donationBoxOn(Map<String, dynamic> branch, String branchId) {
    final current = branch['allowDonationBox'] ?? branch['donationBoxAllowed'] ?? (branch['sessionsConfig'] is Map ? branch['sessionsConfig']['allowDonationBox'] ?? branch['sessionsConfig']['donationBoxAllowed'] : null) ?? LocalStorageService.isDonationBoxAllowed(branchId);
    return current == true || current == 'true' || current == 1;
  }

  Future<void> _toggleVitalsToken(Map<String, dynamic> branch, String branchId) async {
    final current = branch['allowVitalsToken'] ?? (branch['sessionsConfig'] is Map ? branch['sessionsConfig']['allowVitalsToken'] : null) ?? LocalStorageService.isVitalsTokenAllowed(branchId);
    final next = !(current == true || current == 'true' || current == 1);
    await LocalStorageService.setVitalsTokenAllowed(branchId, next);
    setState(() {});
    _rev.value++;
  }

  Future<void> _toggleDonationBox(Map<String, dynamic> branch, String branchId) async {
    final current = branch['allowDonationBox'] ?? branch['donationBoxAllowed'] ?? (branch['sessionsConfig'] is Map ? branch['sessionsConfig']['allowDonationBox'] ?? branch['sessionsConfig']['donationBoxAllowed'] : null) ?? LocalStorageService.isDonationBoxAllowed(branchId);
    final next = !(current == true || current == 'true' || current == 1);
    await LocalStorageService.setDonationBoxAllowed(branchId, next);
    setState(() {});
    _rev.value++;
  }

  String get _myRole =>
      (widget.currentUserRole ?? LocalStorageService.getActiveUserData()['role'] ?? '').toString();

  /// Opens the linked person in charge: the user's page or the employee's page.
  Future<void> _openIncharge(InchargePerson p) async {
    if (p.kind == InchargeKind.employee) {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => EmployeeDetailPage(employeeId: p.id, userRole: _myRole)),
      );
    } else {
      final localBox = Hive.isBoxOpen('local') ? Hive.box('local') : await Hive.openBox('local');
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => UserDetailScreen(
            userId: p.id,
            branchId: p.branch.isEmpty ? 'all' : p.branch,
            localBox: localBox,
            currentUserRole: _myRole,
          ),
        ),
      );
    }
    if (mounted) setState(() {});
  }

  /// Removes the link to a user / employee. The name and phone shown now stay (typed).
  Future<void> _unlinkIncharge(String branchId, Map<String, dynamic> branch, InchargePerson p) async {
    final ok = await confirmGmwf(
      context,
      title: 'Unlink ${p.name.isEmpty ? 'this person' : p.name}?',
      message: 'The branch keeps the name and phone shown now, but they will no longer follow '
          'this ${p.kind == InchargeKind.user ? 'user account' : 'employee record'}. '
          'To hand over to someone else, use "Change person in charge" instead.',
      confirmLabel: 'Unlink',
    );
    if (!ok) return;
    final shown = BranchIncharge.shown(branch);
    final data = <String, dynamic>{
      ...BranchIncharge.linkFields(null),
      if (shown.name.isNotEmpty) BranchProfile.inchargeName: shown.name,
      if (shown.phone.isNotEmpty) BranchProfile.inchargePhone: shown.phone,
    };
    await _saveInchargeFields(
      branchId,
      branch,
      data,
      reason: 'Unlinked the person in charge',
      changes: [
        {'field': 'Linked person in charge', 'oldValue': '${p.label}: ${p.name}', 'newValue': ''},
      ],
      done: 'Person in charge unlinked',
    );
  }

  /// "Change person in charge" (handover, or a new one after the last one left).
  Future<void> _changeIncharge(String branchId, Map<String, dynamic> branch, String branchName) async {
    final saved = await InchargeHandoverDialog.show(context, branchId: branchId, branch: branch, branchName: branchName);
    if (saved && mounted) {
      setState(() {});
      _rev.value++;
    }
  }

  Future<void> _cancelPlannedIncharge(String branchId, Map<String, dynamic> branch, InchargeEntry planned) async {
    final ok = await confirmGmwf(
      context,
      title: 'Cancel the planned change?',
      message: '${planned.name} will not take over on ${GmwfDates.dmy(DateTime.parse(planned.from))}. '
          'The current person in charge stays.',
      confirmLabel: 'Cancel the change',
      danger: true,
    );
    if (!ok) return;
    await _saveInchargeFields(
      branchId,
      branch,
      BranchIncharge.cancelPlannedFields(),
      reason: 'Cancelled the planned change of person in charge',
      changes: [
        {
          'field': 'Planned person in charge',
          'oldValue': '${planned.name} (from ${GmwfDates.dmy(DateTime.parse(planned.from))})',
          'newValue': '',
        },
      ],
      done: 'Planned change cancelled',
    );
  }

  Future<void> _saveInchargeFields(
    String branchId,
    Map<String, dynamic> branch,
    Map<String, dynamic> data, {
    required String reason,
    required List<Map<String, dynamic>> changes,
    required String done,
  }) async {
    try {
      final uploaded =
          await saveBranchFields(branchId, data, reason: reason, changes: changes, action: 'change_branch_incharge');
      branch.addAll(data);
      if (!mounted) return;
      setState(() {});
      _rev.value++;
      unawaited(GmwfNotify.saved(context, done, uploaded: uploaded));
    } catch (e, st) {
      logQuiet(e, st, 'branches_management#incharge_save');
      if (mounted) unawaited(GmwfNotify.failed(context, 'Could not save the person in charge', why: '$e'));
    }
  }

  /// The medicine rules are HQ's check on a branch: HQ and the Chairman change them
  /// (user, 2026-12-09); everyone else sees what is set.
  bool get _canSetMedicineRules => StockAddApproval.canChangeSetting(_myRole);

  /// Sets one medicine rule for a branch, or for one camp of it. Dated and sent like dual
  /// tokens (this PC at once, the branch's desks through the LAN server and the cloud).
  Future<void> _setMedicineRule(String branchId, DeskSetting rule, bool value, {String? camp, required String place}) async {
    await BranchDeskSettings.setCampRule(branchId, rule, value, camp: camp);
    if (!mounted) return;
    setState(() {});
    _rev.value++;
    final String message;
    if (rule == DeskSetting.stockAddApproval) {
      message = value ? 'New stock in $place now needs approval.' : 'New stock in $place is added directly again.';
    } else if (rule == DeskSetting.dispenserDays) {
      message = value
          ? 'The dispenser in $place can now give 1, 2 or 3 days (with a reason).'
          : 'The dispenser in $place now gives the doctor\'s days only.';
    } else {
      message = value
          ? 'The dispenser in $place now sees medicine names.'
          : 'The dispenser in $place now sees barcodes only.';
    }
    AppToast.show(message: message, kind: GToastKind.success);
  }

  /// What a branch / camp desk follows now: approval, names, hidden medicines.
  ({bool approval, bool names, Set<String> hidden}) _medicineStateNow(String branchId, String? camp) => (
        approval: BranchDeskSettings.isStockAddApprovalNeeded(branchId, camp: camp),
        names: BranchDeskSettings.dispenserSeesMedicineNames(branchId, camp: camp),
        hidden: ProformaBranchAccess.hiddenBarcodes(branchId, camp: camp),
      );

  /// What a camp desk would follow in [mode]. Read from the stored values only: switching
  /// writes no rule value and no show / hide switch, so this is exactly what will happen.
  ({bool approval, bool names, Set<String> hidden}) _medicineStateIn(String branchId, String camp, String mode) {
    final rec = BranchDeskSettings.recordOf(branchId);
    final c = mode == BranchDeskSettings.campsSeparate ? camp : null;
    return (
      approval: BranchDeskSettings.campRuleValue(BranchDeskSettings.explicitStockAddApproval(rec), c,
          fallback: BranchDeskSettings.stockAddApprovalDefault(branchId)),
      names: BranchDeskSettings.campRuleValue(
        BranchDeskSettings.explicitMedicineNames(rec),
        c,
        fallback: BranchDeskSettings.medicineNamesDefault,
      ),
      hidden: c == null ? ProformaBranchAccess.hiddenBarcodes(branchId) : ProformaBranchAccess.hiddenBarcodesIfSeparate(branchId, camp),
    );
  }

  /// Switches how the camps of a branch are run, after showing what each camp's desks will
  /// do differently. Nothing stored is changed or removed: camp values set earlier are kept
  /// while camps are together and count again when they are separate.
  Future<void> _setCampMode(String branchId, String branchName, String mode, List<String> camps) async {
    final separate = mode == BranchDeskSettings.campsSeparate;
    final changes = <String>[];
    for (final camp in camps) {
      final now = _medicineStateNow(branchId, camp);
      final next = _medicineStateIn(branchId, camp, mode);
      final label = CampSessionService.getCampLabel(camp, branchId);
      final parts = <String>[
        if (now.approval != next.approval) next.approval ? 'new stock will need approval' : 'new stock will be added at once',
        if (now.names != next.names) next.names ? 'the dispenser will see names' : 'the dispenser will see barcodes only',
        if (!const SetEquality<String>().equals(now.hidden, next.hidden))
          '${next.hidden.length} medicine${next.hidden.length == 1 ? '' : 's'} hidden (now ${now.hidden.length})',
      ];
      if (parts.isNotEmpty) changes.add('$label: ${parts.join('; ')}.');
    }
    if (!mounted) return;
    final ok = await confirmGmwf(
      context,
      icon: GIcons.location,
      title: separate ? 'Run each camp separately?' : 'Run all camps together?',
      message: [
        separate
            ? 'Each camp of $branchName gets its own names setting and its own list of '
                'medicines shown. They start as the branch is set now, or as the camp was set before if it had its own settings.'
            : 'Every camp of $branchName will follow one names setting and one list of medicines '
                'shown: the branch\'s own.',
        'Nothing is deleted: each camp\'s own settings are kept and come back if you switch to "Each camp separately" again.',
        if (changes.isEmpty) 'The desks work exactly as now.' else 'What changes on the desks:\n• ${changes.join('\n• ')}',
      ].join('\n\n'),
      confirmLabel: separate ? 'Run separately' : 'Run together',
    );
    if (!ok) return;
    await BranchDeskSettings.setCampMode(branchId, mode);
    ProformaBranchAccess.revision.value++;
    if (!mounted) return;
    setState(() {});
    _rev.value++;
    unawaited(GmwfNotify.done(
      context,
      separate ? 'Camps of $branchName now run separately' : 'Camps of $branchName now run together',
      detail: 'The desks follow it at once (through the LAN server and the cloud).',
    ));
  }

  /// The medicine settings of a branch. A branch with camps first picks how they are run:
  /// all together (one block for the whole branch) or each camp separately (one block per
  /// camp, each with its own medicines list). A branch without camps has one block.
  Widget _medicineRulesBox(String branchId, String branchName) {
    final c = context.comfort;
    final pools = StockPool.allFor(branchId);
    final camps = [for (final p in pools) if (p.camp != null) p.camp!];
    final separate = camps.isNotEmpty && BranchDeskSettings.campsAreSeparate(branchId);
    final places = <(String?, String)>[
      if (!separate) (null, camps.isEmpty ? branchName : 'All camps of $branchName')
      else for (final camp in camps) (camp, CampSessionService.getCampLabel(camp, branchId)),
    ];
    final canChange = _canSetMedicineRules;

    Widget rule(IconData icon, String label, String state, String tip, bool on, ValueChanged<bool> onChanged) => Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp1, Gsp.sp1, Gsp.sp1),
          child: Row(children: [
            Icon(icon, size: 16, color: c.textSecondary),
            const SizedBox(width: Gsp.sp2),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: Text(label, style: GText.body2(c.textPrimary))),
                  const SizedBox(width: Gsp.sp1),
                  Tooltip(message: tip, child: Icon(GIcons.info, size: 14, color: c.textMuted)),
                ]),
                Text(state, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(on ? c.success : c.textMuted)),
              ]),
            ),
            Switch(value: on, onChanged: canChange ? onChanged : null),
          ]),
        );

    Widget placeCard(String? camp, String label) {
      final approval = BranchDeskSettings.isStockAddApprovalNeeded(branchId, camp: camp);
      final names = BranchDeskSettings.dispenserSeesMedicineNames(branchId, camp: camp);
      final days = BranchDeskSettings.dispenserPicksDays(branchId, camp: camp);
      final hidden = ProformaBranchAccess.hiddenBarcodes(branchId, camp: camp).length;
      final place = camp == null ? branchId : (ProformaBranchAccess.placeKey(branchId, camp: camp) ?? branchId);
      final rows = <Widget>[
        // A switch per branch again (user, 2026-12-16): on in Gujrat, off elsewhere.
        rule(
          GIcons.medicine,
          'New stock needs approval',
          approval ? 'On — waits for a second person' : 'Off — added to stock at once',
          'On: medicines added on Update Stock and Add Medicine are sent as a request. Nothing is added until someone else approves it.\n'
              'Off: they go onto the shelf at once.\n'
              'Delivery details are asked both ways. Take-offs, shelf counts, edits and deletes always need approval.',
          approval,
          (v) => _setMedicineRule(branchId, DeskSetting.stockAddApproval, v, camp: camp, place: label),
        ),
        rule(
          GIcons.visibility,
          'Dispenser sees medicine names',
          names ? 'On — names and barcodes' : 'Off — barcodes only (TAB-001)',
          'Off: the dispensing desk shows each medicine by its barcode (TAB-001) with its form and strength, not its name.\n'
              'On: the dispenser also sees the names.\n'
              'Doctors, supervisors, managers and HQ always see names. A medicine with no barcode keeps its name.',
          names,
          (v) => _setMedicineRule(branchId, DeskSetting.medicineNames, v, camp: camp, place: label),
        ),
        rule(
          GIcons.calendar,
          'Dispenser can change days given',
          days ? 'On — 1, 2 or 3 days, reason asked' : 'Off — always the doctor\'s days',
          'On: the dispense screen shows "Days given" (1 / 2 / 3 days). Picking another number than the doctor wrote asks for a reason; stock is taken for the days given and the reason shows in the reports.\n'
              'Off: the medicine always goes out for the doctor\'s days.\n'
              'Money at reception never changes.',
          days,
          (v) => _setMedicineRule(branchId, DeskSetting.dispenserDays, v, camp: camp, place: label),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp1, Gsp.sp2, Gsp.sp2),
          child: Row(children: [
            Icon(GIcons.catalogue, size: 16, color: c.textSecondary),
            const SizedBox(width: Gsp.sp2),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Medicines listed', style: GText.body2(c.textPrimary)),
                Text(
                  hidden == 0 ? 'All proforma medicines shown' : '$hidden hidden${camp == null ? '' : ' in this camp'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GText.caption(hidden == 0 ? c.textMuted : c.warning),
                ),
              ]),
            ),
            OutlinedButton.icon(
              onPressed: () => _openBranchMedicines(place),
              icon: const Icon(GIcons.visibility, size: 16),
              label: const Text('Show / hide'),
            ),
          ]),
        ),
      ];
      return Container(
        margin: const EdgeInsets.only(top: Gsp.sp2),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            color: c.surfaceSunken,
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
            child: Row(children: [
              Icon(camp == null && camps.isNotEmpty ? GIcons.layers : (camp == null ? GIcons.branch : GIcons.location),
                  size: 14, color: c.textSecondary),
              const SizedBox(width: Gsp.sp1),
              Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary))),
            ]),
          ),
          for (final (i, r) in rows.indexed)
            DecoratedBox(
              decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
              child: r,
            ),
        ]),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (camps.isNotEmpty) ...[
        Text('How are the ${camps.length} camps run?', style: GText.caption(c.textSecondary)),
        const SizedBox(height: Gsp.sp1),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: BranchDeskSettings.campsTogether, icon: Icon(GIcons.layers, size: 16), label: Text('All camps together')),
            ButtonSegment(value: BranchDeskSettings.campsSeparate, icon: Icon(GIcons.location, size: 16), label: Text('Each camp separately')),
          ],
          selected: {separate ? BranchDeskSettings.campsSeparate : BranchDeskSettings.campsTogether},
          onSelectionChanged: canChange
              ? (s) {
                  final mode = s.first;
                  if ((mode == BranchDeskSettings.campsSeparate) != separate) _setCampMode(branchId, branchName, mode, camps);
                }
              : null,
        ),
        const SizedBox(height: Gsp.sp1),
        Text(
          separate
              ? 'Each camp has its own names setting and medicines list.'
              : 'One names setting and one medicines list for every camp.',
          style: GText.caption(c.textMuted),
        ),
      ],
      for (final (camp, label) in places) placeCard(camp, label),
      if (!canChange)
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp2),
          child: Row(children: [
            Icon(GIcons.lock, size: 14, color: c.textMuted),
            const SizedBox(width: Gsp.sp2),
            Expanded(child: Text('Only HQ and the Chairman can change these.', style: GText.caption(c.textMuted))),
          ]),
        ),
    ]);
  }

  /// Sessions a camp (or the branch) of [branchId] runs, for the care-details grid.
  List<String> _dispensarySessions(String branchId, String? camp) {
    final s = CampSessionService.getAllowedSessions(branchId, department: 'dispensary', facilityId: camp);
    return s.isEmpty ? const ['morning', 'evening'] : s;
  }

  static String _sessionLabel(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

  /// Switches care details for one camp + session and says what the desks will do.
  Future<void> _setCareDetails(String branchId, bool on, {String? camp, required String session, required String place}) async {
    await BranchDeskSettings.setCareDetails(branchId, on, camp: camp, session: session);
    if (!mounted) return;
    setState(() {});
    _rev.value++;
    AppToast.show(
      message: on
          ? '$place · ${_sessionLabel(session)}: sugar test type and injection details are now asked.'
          : '$place · ${_sessionLabel(session)}: sugar test type and injection details are off.',
      kind: GToastKind.success,
    );
  }

  /// One switch per camp and session (user, 2026-12-12): sugar test type at reception and
  /// how-to-give details of injections / drips (doctor fills, dispenser sees). Default on
  /// only at Karachi › Haji Camp › evening.
  Widget _careDetailsBox(String branchId, String branchName) {
    final c = context.comfort;
    final camps = [for (final p in StockPool.allFor(branchId)) if (p.camp != null) p.camp!];
    final places = <(String?, String)>[
      if (camps.isEmpty) (null, branchName) else for (final camp in camps) (camp, CampSessionService.getCampLabel(camp, branchId)),
    ];
    final canChange = _canSetMedicineRules;
    final rule = BranchDeskSettings.explicitCareDetails(BranchDeskSettings.recordOf(branchId));

    Widget placeRow(String? camp, String label) {
      final sessions = _dispensarySessions(branchId, camp);
      return Container(
        margin: const EdgeInsets.only(top: Gsp.sp2),
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
        decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(camp == null ? GIcons.branch : GIcons.location, size: 14, color: c.textSecondary),
            const SizedBox(width: Gsp.sp1),
            Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary))),
          ]),
          const SizedBox(height: Gsp.sp1),
          Wrap(spacing: Gsp.sp4, runSpacing: Gsp.sp1, children: [
            for (final s in sessions)
              Builder(builder: (_) {
                final on = BranchDeskSettings.careDetailsValue(rule, branchId, camp, s);
                final isDefault = rule == null ||
                    ![BranchDeskSettings.placeKey(camp, s), BranchDeskSettings.campKey(camp), '@$s', BranchDeskSettings.allCamps]
                        .any(rule.containsKey);
                return Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(GIcons.time, size: 14, color: c.textMuted),
                  const SizedBox(width: Gsp.sp1),
                  Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(_sessionLabel(s), style: GText.body2(c.textPrimary)),
                    Text(
                      '${on ? 'On' : 'Off'}${isDefault ? ' (default)' : ''}',
                      style: GText.caption(on ? c.success : c.textMuted),
                    ),
                  ]),
                  const SizedBox(width: Gsp.sp1),
                  Switch(
                    value: on,
                    onChanged: canChange ? (v) => _setCareDetails(branchId, v, camp: camp, session: s, place: label) : null,
                  ),
                ]);
              }),
          ]),
        ]),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(
        'On: reception picks the sugar test (Fasting / Random / 2 hours after a meal), the doctor sets how each '
        'injection or drip is given (IM / IV, site, mixed with), and the dispenser sees it. '
        'Off: the desks work as today.',
        style: GText.caption(c.textSecondary),
      ),
      for (final (camp, label) in places) placeRow(camp, label),
      if (!canChange)
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp2),
          child: Row(children: [
            Icon(GIcons.lock, size: 14, color: c.textMuted),
            const SizedBox(width: Gsp.sp2),
            Expanded(child: Text('Only HQ and the Chairman can change these.', style: GText.caption(c.textMuted))),
          ]),
        ),
    ]);
  }

  /// Second visits today and injection-only visits, each on its own (user, 2026-12-16).
  Widget _exceptionRulesBox(String branchId) {
    final c = context.comfort;
    Widget row(DeskSetting setting, String title, String detail) => Padding(
          padding: const EdgeInsets.only(top: Gsp.sp2),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, style: GText.body2Bold(c.textPrimary)),
            Text(detail, style: GText.caption(c.textSecondary)),
            const SizedBox(height: Gsp.sp1),
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: BranchDeskSettings.exceptionAsk, label: Text('Doctor approves')),
                ButtonSegment(value: BranchDeskSettings.exceptionAuto, label: Text('No approval')),
                ButtonSegment(value: BranchDeskSettings.exceptionOff, label: Text('Not allowed')),
              ],
              selected: {BranchDeskSettings.exceptionRule(branchId, setting)},
              onSelectionChanged: !_canSetMedicineRules
                  ? null
                  : (s) async {
                      await BranchDeskSettings.setExceptionRule(branchId, setting, s.first);
                      if (!mounted) return;
                      setState(() {});
                      _rev.value++;
                      unawaited(GmwfNotify.done(context, '$title: saved', detail: 'The desks of this branch follow it at once.'));
                    },
            ),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      row(DeskSetting.newVisitRule, 'Another visit on the same day',
          'Emergency, or a patient skipped twice. Reception always writes what happened.'),
      const SizedBox(height: Gsp.sp2),
      row(DeskSetting.injectionVisitRule, 'Injection-only visit',
          'A patient who still has medicine at home comes back for an injection.'),
      if (!_canSetMedicineRules)
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp2),
          child: Text('Only HQ and the Chairman can change these.', style: GText.caption(c.textMuted)),
        ),
    ]);
  }

  /// Opens "Proforma per branch" for every branch (by type, by medicine, requests…).
  void _openAllBranchMedicines() => _openBranchMedicines(null);

  /// Whether this user gets Med Inventory's HQ tools (Register medicine, Sync from cloud,
  /// Select to delete, Clean up): the same rule Med Inventory uses.
  bool get _hasHqStockTools =>
      InventoryPage.isHigherAuthorityRole(LocalStorageService.getActiveUserData());

  /// Opens Med Inventory of one branch, where the HQ tools bar sits.
  void _openBranchInventory(String branchId) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (routeCtx) => Scaffold(
        backgroundColor: routeCtx.comfort.background,
        appBar: AppBar(
          title: Text('Med Inventory · ${LocalStorageService.getBranchName(branchId)}'),
          backgroundColor: routeCtx.comfort.surface,
          foregroundColor: routeCtx.comfort.textPrimary,
          elevation: 0,
        ),
        body: SafeArea(child: InventoryPage(branchId: branchId)),
      ),
    )).then((_) {
      if (mounted) {
        setState(() {});
        _rev.value++;
      }
    });
  }

  /// Opens "Proforma per branch" for one branch (which medicines it sees), or for every
  /// branch when [branchId] is null.
  void _openBranchMedicines(String? branchId) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (routeCtx) => Scaffold(
        backgroundColor: routeCtx.comfort.background,
        body: SafeArea(
          child: ProformaAccessPage(
            branchId: branchId,
            role: _myRole,
            focusBranch: branchId != null,
            onBack: () => Navigator.of(routeCtx).pop(),
          ),
        ),
      ),
    )).then((_) {
      if (mounted) {
        setState(() {});
        _rev.value++;
      }
    });
  }

  /// Branches this user may see (branch managers: their own branch only).
  List<Map<String, dynamic>> _scopedBranches(Box box) {
    List<Map<String, dynamic>> allBranches = _readBranchMap(box).values.toList();

    // Restrict branch manager to their own branch (skip for admin/global/all)
    if (!_isAdminOrExecutive && widget.userBranchId != null && widget.userBranchId!.isNotEmpty) {
      final uBId = widget.userBranchId!.toLowerCase().trim();
      if (uBId != 'all' && uBId != 'global' && uBId != 'headquarters' && uBId != 'hq') {
        allBranches = allBranches.where((b) => (b['id'] ?? '').toString().toLowerCase().trim() == uBId).toList();
      }
    }
    return allBranches;
  }

  Future<void> _registerNewBranch() async {
    final authorized = await _verifyAdminPassword(context, 'Register New Branch');
    if (!authorized) return;
    if (mounted) {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const BranchesRegister()),
      );
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    if (!Hive.isBoxOpen(LocalStorageService.branchesBox)) {
      return Scaffold(
        backgroundColor: c.background,
        body: GmwfLoading(message: 'Loading branches…'),
      );
    }

    return Scaffold(
      backgroundColor: c.background,
      body: ValueListenableBuilder<Box>(
        valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.branchesBox)),
        builder: (context, box, _) {
          final allBranches = _scopedBranches(box);

          // Filter by active vs offboarded view toggle
          final activeBranches = allBranches.where((b) => b['isOffboarded'] != true).toList();
          final offboardedBranches = allBranches.where((b) => b['isOffboarded'] == true).toList();

          var displayBranches = _showOffboarded ? offboardedBranches : activeBranches;

          // Filter search query
          if (_searchQuery.isNotEmpty) {
            displayBranches = displayBranches.where((b) {
              final name = (b['name'] ?? '').toString().toLowerCase();
              final id = (b['id'] ?? '').toString().toLowerCase();
              final city = BranchProfile.text(b, BranchProfile.city).toLowerCase();
              final boss = BranchIncharge.shown(b).name.toLowerCase();
              return name.contains(_searchQuery) || id.contains(_searchQuery) || city.contains(_searchQuery) || boss.contains(_searchQuery);
            }).toList();
          }

          // Sort alphabetically
          displayBranches.sort((a, b) => (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString()));

          // Calculate KPI metrics
          int totalActive = activeBranches.length;
          int totalOffboarded = offboardedBranches.length;
          int totalDispensaries = 0;
          int totalDasterkhwaans = 0;
          int totalActiveCamps = 0;
          int totalClosedCamps = 0;

          for (final b in allBranches) {
            final bId = (b['id'] ?? '').toString();
            final defaults = LocalStorageService.getDefaultBranchFacilities(bId);
            final dList = b['dispensaries'] is List ? (b['dispensaries'] as List) : (defaults['dispensaries'] ?? []);
            final kList = b['dasterkhwaans'] is List ? (b['dasterkhwaans'] as List) : (defaults['dasterkhwaans'] ?? []);

            if (b['isOffboarded'] != true) {
              totalDispensaries += dList.length;
              totalDasterkhwaans += kList.length;
            }

            final campsList = b['camps'] is List
                ? _mapList(b['camps'])
                : CampSessionService.getCampsForBranch(bId, includeClosed: true);
            for (final c in campsList) {
              final isCClosed = c['isClosed'] == true || c['status'] == 'closed' || c['status'] == 'offboarded';
              if (isCClosed) {
                totalClosedCamps++;
              } else {
                totalActiveCamps++;
              }
            }
          }

          final wide = OfficeErp.wide(context);
          final facilities = {for (final b in displayBranches) (b['id'] ?? '').toString(): _facilitiesOf(b)};
          Map<String, dynamic>? selected;
          for (final b in displayBranches) {
            if ((b['id'] ?? '').toString() == _selectedBranchId) selected = b;
          }
          // Wide screens always show one branch: the list is on the left, the branch on the right.
          if (wide && selected == null && displayBranches.isNotEmpty) selected = displayBranches.first;
          final shown = selected;
          final shownId = (shown?['id'] ?? '').toString();

          // One row of the branch list (wide screens): name, place, what it runs, what needs a look.
          Widget branchRow(Map<String, dynamic> b) {
            final id = (b['id'] ?? '').toString();
            final fac = facilities[id]!;
            final isSel = id == shownId;
            final off = b['isOffboarded'] == true;
            final city = BranchProfile.text(b, BranchProfile.city);
            final boss = BranchIncharge.shown(b);
            final toAdd = BranchProfile.missing(b).length;
            final activeCamps = fac.camps.where((x) => x['status'] != 'closed' && x['isClosed'] != true).length;
            Widget dept(IconData icon, String tip, bool on, Color tone) => Tooltip(
                  message: on ? tip : '$tip: not here',
                  child: Container(
                    width: 24,
                    height: 24,
                    margin: const EdgeInsetsDirectional.only(end: 4),
                    decoration: BoxDecoration(
                      color: on ? tone.withValues(alpha: 0.12) : c.surfaceSunken,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Icon(icon, size: 14, color: on ? tone : c.textMuted.withValues(alpha: 0.45)),
                  ),
                );
            return Material(
              color: isSel ? c.brandSoft : Colors.transparent,
              child: InkWell(
                onTap: () => setState(() => _selectedBranchId = id),
                child: Container(
                  decoration: BoxDecoration(
                    border: BorderDirectional(
                      start: BorderSide(color: isSel ? c.brand : Colors.transparent, width: 3),
                      bottom: BorderSide(color: c.border),
                    ),
                  ),
                  padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp3, Gsp.sp3, Gsp.sp3),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(
                        child: Text((b['name'] ?? 'Branch').toString(),
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(isSel ? c.brand : c.textPrimary)),
                      ),
                      if (off) OfficeErpChip('Offboarded', color: c.warning),
                    ]),
                    Text(
                      [
                        city.isEmpty ? 'ID: $id' : city,
                        if (boss.name.isNotEmpty) boss.name,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GText.caption(c.textSecondary),
                    ),
                    const SizedBox(height: Gsp.sp2),
                    Row(children: [
                      dept(GIcons.dispensary, 'Dispensary', fac.disp.isNotEmpty, c.danger),
                      dept(GIcons.food, 'Dasterkhwaan', fac.dast.isNotEmpty, c.warning),
                      dept(GIcons.quran, 'Madrassa', fac.madr.isNotEmpty, c.success),
                      dept(GIcons.student, 'School', fac.sch.isNotEmpty, c.info),
                      const SizedBox(width: Gsp.sp1),
                      Expanded(
                        child: Text(
                          activeCamps == 0 ? 'No camps' : '$activeCamps camp${activeCamps == 1 ? '' : 's'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GText.caption(c.textMuted),
                        ),
                      ),
                    ]),
                    if (toAdd > 0 || boss.hasLeft) ...[
                      const SizedBox(height: Gsp.sp1),
                      Row(children: [
                        Icon(GIcons.warning, size: 13, color: c.warning),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            boss.hasLeft ? 'In charge has left' : 'Details to add: $toAdd',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GText.caption(c.warning),
                          ),
                        ),
                      ]),
                    ],
                  ]),
                ),
              ),
            );
          }

          Widget count(int n) => OfficeErpCell.mono(context, '$n', color: n == 0 ? c.textMuted : null);

          final table = OfficeErpTable<Map<String, dynamic>>(
            rows: displayBranches,
            rowKey: (b) => (b['id'] ?? '').toString(),
            selectedKey: shown == null ? null : shownId,
            minWidth: 820,
            onRowTap: (b) {
              final id = (b['id'] ?? '').toString();
              if (wide) {
                setState(() => _selectedBranchId = id);
              } else {
                _openBranchSheet(id);
              }
            },
            empty: AppEmptyState(
              icon: _showOffboarded ? GIcons.inbox : GIcons.branch,
              title: _showOffboarded ? 'No offboarded branches' : 'No active branches found',
              subtitle: _showOffboarded
                  ? 'Offboarded branches will appear here with all historical records preserved.'
                  : 'Try adjusting your search or register a new branch.',
              compact: true,
            ),
            columns: [
              OfficeErpColumn(
                label: 'Branch',
                flex: 4,
                sortValue: (b) => (b['name'] ?? '').toString().toLowerCase(),
                cell: (b) {
                  final city = BranchProfile.text(b, BranchProfile.city);
                  return OfficeErpCell.primary(
                    context,
                    (b['name'] ?? 'Branch').toString(),
                    sub: city.isEmpty ? 'ID: ${b['id'] ?? ''}' : '$city · ID: ${b['id'] ?? ''}',
                  );
                },
              ),
              OfficeErpColumn(
                label: 'In charge',
                flex: 3,
                hideBelow: 1100,
                sortValue: (b) => BranchIncharge.shown(b).name.toLowerCase(),
                cell: (b) {
                  final s = BranchIncharge.shown(b);
                  if (s.name.isEmpty) return OfficeErpCell.text(context, 'Not set', muted: true);
                  if (!s.hasLeft) return OfficeErpCell.text(context, s.name);
                  final c = context.comfort;
                  return Row(children: [
                    Icon(GIcons.warning, size: 14, color: c.warning),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Tooltip(
                        message: BranchIncharge.leftText(s, GmwfDates.dmy),
                        child: Text('${s.name} · has left',
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.warning)),
                      ),
                    ),
                  ]);
                },
              ),
              OfficeErpColumn(
                label: 'Helpline',
                flex: 3,
                hideBelow: 1000,
                cell: (b) => BranchProfile.helplineOf(b).isEmpty
                    ? OfficeErpCell.text(context, 'Not set', muted: true)
                    : OfficeErpCell.mono(context, _helplineOf(b)),
              ),
              OfficeErpColumn(
                label: 'Dispensary',
                width: 90,
                numeric: true,
                sortValue: (b) => facilities[(b['id'] ?? '').toString()]!.disp.length,
                cell: (b) => count(facilities[(b['id'] ?? '').toString()]!.disp.length),
              ),
              OfficeErpColumn(
                label: 'Dasterkhwaan',
                width: 104,
                numeric: true,
                sortValue: (b) => facilities[(b['id'] ?? '').toString()]!.dast.length,
                cell: (b) => count(facilities[(b['id'] ?? '').toString()]!.dast.length),
              ),
              OfficeErpColumn(
                label: 'Madrassa',
                width: 90,
                numeric: true,
                hideBelow: 760,
                sortValue: (b) => facilities[(b['id'] ?? '').toString()]!.madr.length,
                cell: (b) => count(facilities[(b['id'] ?? '').toString()]!.madr.length),
              ),
              OfficeErpColumn(
                label: 'School',
                width: 80,
                numeric: true,
                hideBelow: 760,
                sortValue: (b) => facilities[(b['id'] ?? '').toString()]!.sch.length,
                cell: (b) => count(facilities[(b['id'] ?? '').toString()]!.sch.length),
              ),
              OfficeErpColumn(
                label: 'Camps',
                flex: 2,
                sortValue: (b) => facilities[(b['id'] ?? '').toString()]!.camps.length,
                cell: (b) {
                  final camps = facilities[(b['id'] ?? '').toString()]!.camps;
                  if (camps.isEmpty) return OfficeErpCell.text(context, '', muted: true);
                  final active = camps.where((c) => c['status'] != 'closed' && c['isClosed'] != true).length;
                  final closed = camps.where((c) => c['status'] == 'closed' || c['isClosed'] == true).length;
                  return OfficeErpCell.text(context, '$active active${closed > 0 ? ' · $closed closed' : ''}');
                },
              ),
              OfficeErpColumn(
                label: 'Status',
                width: 110,
                sortValue: (b) => b['isOffboarded'] == true ? 1 : 0,
                cell: (b) => b['isOffboarded'] == true
                    ? OfficeErpChip('Offboarded', color: c.warning)
                    : OfficeErpChip('Active', color: c.success),
              ),
            ],
          );

          return OfficeErpPage(
            title: 'Branches Management',
            subtitle: 'Pick a branch. Each tab holds one topic: Overview, Departments, Camps, Desk rules, Medicines.',
            icon: GIcons.branch,
            breadcrumbs: const ['Administration'],
            actions: [
              OutlinedButton.icon(
                icon: const Icon(GIcons.refresh, size: 18),
                label: const Text('Refresh'),
                onPressed: _refreshBranches,
              ),
              OutlinedButton.icon(
                icon: const Icon(GIcons.catalogue, size: 18),
                label: const Text('Medicines in all branches'),
                onPressed: _openAllBranchMedicines,
              ),
              if (_canRegisterBranch)
                FilledButton.icon(
                  icon: const Icon(GIcons.add, size: 18),
                  label: const Text('Register New Branch'),
                  onPressed: _registerNewBranch,
                ),
            ],
            tabs: OfficeErpTabs(
              labels: const ['Active Branches', 'Offboarded Branches'],
              icons: const [GIcons.branch, GIcons.history],
              counts: [totalActive, totalOffboarded],
              selected: _showOffboarded ? 1 : 0,
              onChanged: (i) => setState(() {
                _showOffboarded = i == 1;
                _selectedBranchId = null;
              }),
            ),
            stats: OfficeErpStatStrip([
              OfficeErpStat(label: 'Active Branches', value: '$totalActive', icon: GIcons.branch, color: c.success),
              OfficeErpStat(label: 'Active Camps', value: '$totalActiveCamps', icon: GIcons.location),
              OfficeErpStat(label: 'Active Dispensaries', value: '$totalDispensaries', icon: GIcons.dispensary),
              OfficeErpStat(label: 'Active Dasterkhwaans', value: '$totalDasterkhwaans', icon: GIcons.food),
              OfficeErpStat(
                label: 'Offboarded / Closed',
                value: '$totalOffboarded',
                caption: '$totalClosedCamps camps',
                icon: GIcons.history,
                color: c.warning,
                onTap: () => setState(() {
                  _showOffboarded = true;
                  _selectedBranchId = null;
                }),
              ),
            ]),
            // Wide: a slim list of branches on the left, the chosen branch in the wide space on
            // the right (there are only a handful of branches; the table took the room the
            // branch itself needs). Narrow: the list, and a branch opens as a sheet.
            child: !wide
                ? OfficeErpCard(
                    toolbar: OfficeErpToolbar(
                      search: _searchController,
                      searchHint: 'Search by name, city, person in charge or ID…',
                    ),
                    child: RefreshIndicator(onRefresh: _refreshBranches, child: table),
                  )
                : Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    SizedBox(
                      width: 320,
                      child: OfficeErpCard(
                        toolbar: OfficeErpToolbar(search: _searchController, searchHint: 'Search branches…'),
                        child: displayBranches.isEmpty
                            ? AppEmptyState(
                                icon: _showOffboarded ? GIcons.inbox : GIcons.branch,
                                title: _showOffboarded ? 'No offboarded branches' : 'No branches found',
                                subtitle: _showOffboarded
                                    ? 'A branch you offboard is listed here, with all its records.'
                                    : 'Try another search, or register a new branch.',
                                compact: true,
                              )
                            : RefreshIndicator(
                                onRefresh: _refreshBranches,
                                child: ListView.builder(
                                  itemCount: displayBranches.length,
                                  itemBuilder: (_, i) => branchRow(displayBranches[i]),
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: Gsp.sp4),
                    Expanded(
                      child: shown == null
                          ? OfficeErpCard(
                              child: AppEmptyState(
                                icon: GIcons.branch,
                                title: 'No branch to show',
                                subtitle: 'Pick a branch from the list.',
                                compact: true,
                              ),
                            )
                          : _branchPanel(shown),
                    ),
                  ]),
          );
        },
      ),
    );
  }

  /// Narrow screens: the record panel as a bottom sheet that follows changes.
  void _openBranchSheet(String branchId) {
    OfficeErp.showDetail(
      context,
      (sheetCtx) => ValueListenableBuilder<int>(
        valueListenable: _rev,
        builder: (_, _, _) => ValueListenableBuilder<Box>(
          valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.branchesBox)),
          builder: (_, box, _) {
            Map<String, dynamic>? branch;
            for (final b in _scopedBranches(box)) {
              if ((b['id'] ?? '').toString() == branchId) branch = b;
            }
            if (branch == null) return const SizedBox.shrink();
            return _branchPanel(branch, onClose: () => Navigator.pop(sheetCtx));
          },
        ),
      ),
    );
  }

  Widget _branchPanel(Map<String, dynamic> branch, {VoidCallback? onClose}) {
    final c = context.comfort;
    final branchId = (branch['id'] ?? '').toString();
    final branchName = (branch['name'] ?? 'Branch').toString();
    final isOffboarded = branch['isOffboarded'] == true;
    final f = _facilitiesOf(branch);
    final vitalsOn = _vitalsTokenOn(branch, branchId);
    final donationOn = _donationBoxOn(branch, branchId);
    Widget box(List<Widget> rows) => Container(
          decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
          child: Column(children: [
            for (final (i, r) in rows.indexed)
              DecoratedBox(
                decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
                child: r,
              ),
          ]),
        );

    // One rule: name, one short line saying what is saved now, details in the (i).
    Widget policyRow(IconData icon, String label, String state, String tip, bool on, Future<void> Function() toggle) => Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp1, Gsp.sp1, Gsp.sp1),
          child: Row(children: [
            Icon(icon, size: 16, color: c.textSecondary),
            const SizedBox(width: Gsp.sp2),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: Text(label, style: GText.body2(c.textPrimary))),
                  const SizedBox(width: Gsp.sp1),
                  Tooltip(message: tip, child: Icon(GIcons.info, size: 14, color: c.textMuted)),
                ]),
                Text(state, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(on ? c.success : c.textMuted)),
              ]),
            ),
            Switch(value: on, onChanged: (_) => toggle()),
          ]),
        );

    Widget unitRow(IconData icon, Map item) {
      final name = (item['name'] ?? item['id'] ?? '').toString();
      final rawSessions = item['sessions'];
      final sessions = rawSessions is List ? rawSessions.map((e) => e.toString().toLowerCase()).toList() : <String>[];
      const order = ['morning', 'evening', 'night', 'lunch', 'dinner', 'iftar', 'afternoon'];
      final shown = [
        for (final s in order)
          if (sessions.contains(s)) s[0].toUpperCase() + s.substring(1),
      ];
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
        child: Row(children: [
          Icon(icon, size: 15, color: c.textMuted),
          const SizedBox(width: Gsp.sp2),
          Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textPrimary))),
          if (shown.isNotEmpty) Text(shown.join(' · '), style: GText.caption(c.textMuted)),
        ]),
      );
    }

    String sessionLabel(String s) => s == 'morning' ? 'Morning' : (s == 'evening' ? 'Evening' : 'Night');

    // Madrassa programme facts (same rules as the old badges).
    final madrassaFacts = <(String, String)>[];
    if (f.madr.isNotEmpty) {
      final mode = branch['madrassaProgramMode'] ??
          branch['madrassaMode'] ??
          (branch['sessionsConfig'] is Map ? (branch['sessionsConfig']['madrassaProgramMode'] ?? branch['sessionsConfig']['madrassaMode']) : null) ??
          LocalStorageService.getMadrassaProgramMode(branchId);

      final isNazra = mode == 'nazra_only' ||
          branch['isNazraOnly'] == true ||
          branch['madrassaNazraOnly'] == true ||
          (branch['sessionsConfig'] is Map &&
              (branch['sessionsConfig']['isNazraOnly'] == true ||
                  (branch['sessionsConfig']['madrassa'] is Map &&
                      branch['sessionsConfig']['madrassa']['isNazraOnly'] == true)));

      final isHifz = mode == 'hifz_only';
      madrassaFacts.add((
        'Programme',
        isNazra
            ? 'Nazra only'
            : (isHifz ? 'Hifz only' : 'Hifz and Nazra'),
      ));
      if (!(branch['isNazraOnly'] == true || branch['madrassaNazraOnly'] == true || LocalStorageService.isMadrassaNazraOnly(branchId))) {
        final feeEnabled = branch['madrassaFeeEnabled'] ?? (branch['sessionsConfig'] is Map ? branch['sessionsConfig']['madrassaFeeEnabled'] : null) ?? LocalStorageService.isMadrassaFeeEnabled(branchId);
        madrassaFacts.add(('Fees', feeEnabled ? 'Fees on' : 'Free'));
      }
      final sessions = CampSessionService.getMadrassaSessions(branchId);
      final labels = sessions.map(sessionLabel).join(' · ');
      madrassaFacts.add(('Shifts', labels.isNotEmpty ? labels : 'Morning'));
    }

    final units = <Widget>[
      ...f.disp.map((d) => unitRow(GIcons.dispensary, d)),
      ...f.dast.map((d) => unitRow(GIcons.food, d)),
      ...f.madr.map((d) => unitRow(GIcons.quran, d)),
      ...f.sch.map((d) => unitRow(GIcons.student, d)),
    ];

    final canEdit = _isAdminOrExecutive;
    void openDetails() => _openProfile(branchId, branch, BranchProfileTab.details);
    void openContacts() => _openProfile(branchId, branch, BranchProfileTab.contacts);
    Widget editButton(VoidCallback onTap, {String label = 'Edit'}) => TextButton.icon(
          onPressed: onTap,
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          icon: const Icon(GIcons.edit, size: 14),
          label: Text(label),
        );
    final opened = DateTime.tryParse(BranchProfile.text(branch, BranchProfile.openedOn));
    final city = BranchProfile.text(branch, BranchProfile.city);
    final address = BranchProfile.text(branch, BranchProfile.address);
    final mapLink = BranchProfile.text(branch, BranchProfile.mapLink);
    final incharge = BranchIncharge.shown(branch);
    final inchargeName = incharge.name;
    final inchargePhone = incharge.phone;
    final inPerson = incharge.person;
    final missing = BranchProfile.missing(branch);
    final urduName = BranchProfile.text(branch, BranchProfile.nameUrdu);
    final notes = BranchProfile.text(branch, BranchProfile.notes);
    final others = BranchProfile.otherNumbersOf(branch);
    final helpline = BranchProfile.helplineOf(branch);
    final landline = BranchProfile.text(branch, BranchProfile.landline);
    final waReports = BranchProfile.text(branch, BranchProfile.whatsappReports);
    final deptCount = [f.disp, f.dast, f.madr, f.sch].where((l) => l.isNotEmpty).length;
    final filled = 4 - missing.length;

    final keyFigures = BranchKeyFigures(figures: [
          BranchKeyFigure(GIcons.layers, '$deptCount of 4', 'Departments running', tone: c.brand),
          BranchKeyFigure(GIcons.location, '${f.camps.length}', f.camps.length == 1 ? 'Camp' : 'Camps', tone: c.info),
          BranchKeyFigure(
            GIcons.phone,
            helpline.isEmpty ? 'Not set' : helpline,
            'Helpline',
            tone: helpline.isEmpty ? c.warning : c.success,
            onTap: canEdit ? openContacts : null,
          ),
          BranchKeyFigure(
            missing.isEmpty ? GIcons.checkCircle : GIcons.edit,
            '$filled of 4',
            missing.isEmpty ? 'Details complete' : 'Details filled in',
            tone: missing.isEmpty ? c.success : c.warning,
            progress: filled / 4,
            onTap: canEdit && missing.isNotEmpty ? openDetails : null,
          ),
    ]);

    // ── Details ───────────────────────────────────────────────────────────
    final detailsCard = BranchSectionCard(
          icon: GIcons.info,
          title: 'Details',
          subtitle: [
            if (incharge.hasLeft) 'In charge has left: choose a new one',
            missing.isEmpty ? (incharge.hasLeft ? '' : 'Where it is and who runs it') : 'Still to add: ${missing.join(', ')}',
          ].where((s) => s.isNotEmpty).join(' · '),
          action: canEdit ? editButton(openDetails) : null,
          child: BranchFactGrid(
            wide: {1, if (notes.isNotEmpty) 4},
            tiles: [
              BranchFactTile(icon: GIcons.location, label: 'City', value: city, onAdd: canEdit ? openDetails : null),
              BranchFactTile(
                icon: GIcons.home,
                label: 'Address',
                value: address,
                detail: mapLink.isEmpty ? null : 'Map link saved',
                onAdd: canEdit ? openDetails : null,
              ),
              BranchFactTile(
                icon: GIcons.profile,
                label: 'Person in charge',
                value: inchargeName,
                badge: inPerson?.tag,
                tone: incharge.hasLeft ? c.warning : c.brand,
                detail: [
                  if (inPerson != null && incharge.live && inPerson.what.isNotEmpty) inPerson.what,
                  if (inchargePhone.isNotEmpty) inchargePhone,
                ].join(' · '),
                notes: [
                  if (inPerson != null && !incharge.live)
                    Text('(details from last save; record not on this PC)', style: GText.caption(c.textMuted)),
                  if (incharge.since.isNotEmpty)
                    Text('In charge since ${GmwfDates.dmy(DateTime.parse(incharge.since))}',
                        style: GText.caption(c.textSecondary)),
                  if (incharge.hasLeft)
                    Container(
                      margin: const EdgeInsets.only(top: 4),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                      decoration: BoxDecoration(
                        color: c.warning.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(GIcons.warning, size: 14, color: c.warning),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(BranchIncharge.leftText(incharge, GmwfDates.dmy),
                              style: GText.caption(c.warning)),
                        ),
                      ]),
                    ),
                  if (incharge.upcoming != null)
                    Text(
                      'From ${GmwfDates.dmy(DateTime.parse(incharge.upcoming!.from))}: ${incharge.upcoming!.name}',
                      style: GText.caption(c.info),
                    ),
                ],
                actions: [
                  if (canEdit && incharge.isSet)
                    TextButton(
                      onPressed: () => _changeIncharge(branchId, branch, branchName),
                      child: Text(incharge.hasLeft ? 'Choose new in-charge' : 'Change person in charge'),
                    ),
                  if (inPerson != null && incharge.live)
                    TextButton(onPressed: () => _openIncharge(inPerson), child: const Text('Open')),
                  if (incharge.history.isNotEmpty)
                    TextButton(
                      onPressed: () => showInchargeHistory(context, branchName: branchName, state: incharge),
                      child: Text('Past in-charges (${incharge.history.length})'),
                    ),
                  if (canEdit && incharge.upcoming != null)
                    TextButton(
                      onPressed: () => _cancelPlannedIncharge(branchId, branch, incharge.upcoming!),
                      child: const Text('Cancel planned change'),
                    ),
                  if (inPerson != null && canEdit)
                    TextButton(
                      onPressed: () => _unlinkIncharge(branchId, branch, inPerson),
                      child: Text('Unlink', style: TextStyle(color: c.danger)),
                    ),
                ],
                addLabel: 'Add person in charge',
                onAdd: canEdit ? () => _changeIncharge(branchId, branch, branchName) : null,
              ),
              BranchFactTile(
                icon: GIcons.calendar,
                label: 'Opened on',
                value: opened == null ? '' : GmwfDates.dmy(opened),
                addLabel: 'Add opening date',
                onAdd: canEdit ? openDetails : null,
              ),
              if (notes.isNotEmpty) BranchFactTile(icon: GIcons.checklist, label: 'Notes', value: notes),
            ],
          ),
        );

    // ── Contacts ──────────────────────────────────────────────────────────
    final contactsCard = BranchSectionCard(
          icon: GIcons.contact,
          title: 'Contacts',
          subtitle: 'Printed on receipts and prescriptions',
          tone: c.info,
          action: canEdit ? editButton(openContacts) : null,
          child: BranchFactGrid(
            wide: {if (others.isNotEmpty) 3},
            tiles: [
              BranchFactTile(
                icon: GIcons.phone,
                label: 'Helpline',
                value: helpline,
                badge: 'On receipts',
                addLabel: 'Add helpline',
                tone: c.success,
                onAdd: canEdit ? openContacts : null,
              ),
              BranchFactTile(icon: GIcons.phoneDevice, label: 'Landline', value: landline, onAdd: canEdit ? openContacts : null),
              BranchFactTile(
                icon: GIcons.whatsapp,
                label: 'WhatsApp for reports',
                value: waReports,
                addLabel: 'Add WhatsApp number',
                tone: c.success,
                onAdd: canEdit ? openContacts : null,
              ),
              if (others.isNotEmpty) BranchFactTile(icon: GIcons.contact, label: 'Other numbers', value: others.join('  ·  ')),
            ],
          ),
        );

    // ── Departments ───────────────────────────────────────────────────────
    final departmentsCard = BranchSectionCard(
          icon: GIcons.layers,
          title: 'Departments',
          subtitle: deptCount == 0 ? 'No department listed yet' : 'What this branch runs, and in which shifts',
          action: editButton(() => _openFacilityEditor(context, branchId, branchName, branch), label: 'Edit departments'),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
              BranchDeptPill(icon: GIcons.dispensary, label: 'Dispensary', count: f.disp.length, tone: c.danger),
              BranchDeptPill(icon: GIcons.food, label: 'Dasterkhwaan', count: f.dast.length, tone: c.warning),
              BranchDeptPill(icon: GIcons.quran, label: 'Madrassa', count: f.madr.length, tone: c.success),
              BranchDeptPill(icon: GIcons.student, label: 'School', count: f.sch.length, tone: c.info),
            ]),
            if (units.isNotEmpty) ...[
              const SizedBox(height: Gsp.sp2),
              box(units),
            ],
            if (madrassaFacts.isNotEmpty) ...[
              const SizedBox(height: Gsp.sp2),
              BranchFactGrid(tiles: [
                for (final (label, value) in madrassaFacts)
                  BranchFactTile(
                    icon: label == 'Fees' ? GIcons.fees : (label == 'Shifts' ? GIcons.time : GIcons.quran),
                    label: 'Madrassa ${label.toLowerCase()}',
                    value: value,
                    tone: c.success,
                  ),
              ]),
            ],
          ]),
        );

    // ── Rules ─────────────────────────────────────────────────────────────
    final rulesCard = BranchSectionCard(
          icon: GIcons.checklist,
          title: 'Rules',
          subtitle: 'Reception and donations',
          tone: c.warning,
          child: box([
            policyRow(
              GIcons.token,
              'Dual tokens',
              vitalsOn ? 'On — vitals token and doctor token' : 'Off — one token per patient per day',
              'On: reception can issue a vitals-only token and a regular token for the same patient in one day.\n'
                  'Off: one token per patient per day, and the vitals token button is hidden on the reception and hybrid desks.',
              vitalsOn,
              () => _toggleVitalsToken(branch, branchId),
            ),
            policyRow(
              GIcons.donationBox,
              'Donation box',
              donationOn ? 'On' : 'Off',
              'On: this branch can use donation boxes.',
              donationOn,
              () => _toggleDonationBox(branch, branchId),
            ),
          ]),
        );

    // ── Medicines ─────────────────────────────────────────────────────────
        // How new stock gets in, what the dispenser sees, and which medicines are listed:
        // for the whole branch, or per camp when the branch runs its camps separately.
    final medicinesCard = BranchSectionCard(
          icon: GIcons.medicine,
          title: 'Medicines',
          subtitle: 'Stock approval, names on the dispensing desk, medicines listed',
          tone: c.danger,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (f.disp.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: Gsp.sp2),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(GIcons.info, size: 14, color: c.info),
                  const SizedBox(width: Gsp.sp1),
                  Expanded(
                    child: Text(
                      'Facilities lists no dispensary for this branch yet. These settings still apply to any '
                      'dispensary desk that works under $branchName.',
                      style: GText.caption(c.textSecondary),
                    ),
                  ),
                ]),
              ),
            _medicineRulesBox(branchId, branchName),
            if (_hasHqStockTools) ...[
              const SizedBox(height: Gsp.sp2),
              box([
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp2, Gsp.sp2),
                  child: Row(children: [
                    Icon(GIcons.shield, size: 16, color: c.textSecondary),
                    const SizedBox(width: Gsp.sp2),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Stock and HQ tools', style: GText.body2(c.textPrimary)),
                        Text(
                          'Register medicine · Sync from cloud · Select to delete · Clean up',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: GText.caption(c.textMuted),
                        ),
                      ]),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _openBranchInventory(branchId),
                      icon: const Icon(GIcons.medicine, size: 16),
                      label: const Text('Open stock'),
                    ),
                  ]),
                ),
              ]),
            ],
          ]),
        );

    final exceptionsCard = BranchSectionCard(
          icon: GIcons.token,
          title: 'Token exceptions',
          subtitle: 'Who may get a token that the normal rules refuse',
          tone: c.warning,
          child: _exceptionRulesBox(branchId),
        );

    // ── Patient care details (per camp and session) ───────────────────────
    final careCard = BranchSectionCard(
          icon: GIcons.sugar,
          title: 'Sugar test and injection details',
          subtitle: 'Per camp and session: what reception, the doctor and the dispenser fill in',
          tone: c.info,
          child: _careDetailsBox(branchId, branchName),
        );

    // ── Camps ─────────────────────────────────────────────────────────────
    final campsCard = BranchSectionCard(
          icon: GIcons.location,
          title: 'Camps',
          subtitle: f.camps.isEmpty ? 'All work is in the branch itself' : '${f.camps.length} camp${f.camps.length == 1 ? '' : 's'} under this branch',
          tone: c.info,
          action: BranchCreatePermission.canCreate()
              ? TextButton.icon(
                  onPressed: () => _openAddOrEditCampDialog(context, branchId, branchName),
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  icon: const Icon(GIcons.add, size: 14),
                  label: const Text('Add camp'),
                )
              : null,
          child: f.camps.isEmpty
              ? Text(
                  'A camp is a second place of work under this branch with its own desks and stock.',
                  style: GText.caption(c.textMuted),
                )
              : box([for (final camp in f.camps) _campRow(branchId, branchName, camp)]),
        );

    // ── Meal times and branch status: were hidden in a "More" menu ────────────
    Widget actionLine(IconData icon, String title, String text, Widget button) => Row(children: [
          Icon(icon, size: 16, color: c.textSecondary),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: GText.body2(c.textPrimary)),
              Text(text, style: GText.caption(c.textMuted)),
            ]),
          ),
          const SizedBox(width: Gsp.sp2),
          button,
        ]);
    final mealTimesCard = BranchSectionCard(
      icon: GIcons.time,
      title: 'Meal times',
      subtitle: 'When the Dasterkhwaan serves each meal',
      tone: c.warning,
      child: actionLine(
        GIcons.food,
        'Dasterkhwaan meal times',
        f.dast.isEmpty ? 'This branch lists no Dasterkhwaan yet.' : 'Breakfast, lunch and dinner hours.',
        OutlinedButton.icon(
          onPressed: () => _openDasterkhwaanTimingsDialog(context, branchId, branchName, branch),
          icon: const Icon(GIcons.edit, size: 16),
          label: const Text('Set meal times'),
        ),
      ),
    );
    final statusCard = BranchSectionCard(
      icon: isOffboarded ? GIcons.lock : GIcons.checkCircle,
      title: 'Branch status',
      subtitle: isOffboarded ? 'Offboarded: closed, all records kept' : 'Active: open and working',
      tone: isOffboarded ? c.warning : c.success,
      child: actionLine(
        isOffboarded ? GIcons.refresh : GIcons.lock,
        isOffboarded ? 'Open this branch again' : 'Close this branch',
        isOffboarded
            ? 'Staff can sign in and work here again.'
            : 'Nothing is deleted. The branch moves to "Offboarded" and can be reopened.',
        OutlinedButton.icon(
          onPressed: canEdit ? () => _offboardBranch(context, branchId, branchName, isOffboarded) : null,
          style: OutlinedButton.styleFrom(foregroundColor: isOffboarded ? c.success : c.warning),
          icon: Icon(isOffboarded ? GIcons.refresh : GIcons.lock, size: 16),
          label: Text(isOffboarded ? 'Reactivate branch' : 'Offboard branch'),
        ),
      ),
    );

    // One topic per tab (user, 2026-12-22: "like a spider's nest, nothing is clear"). Before,
    // all nine sections were one long strip, with more settings behind a "More" menu.
    final tabs = <_BranchTab>[
      _BranchTab('Overview', GIcons.info, null, 'Where it is, who runs it, how to reach it',
          [detailsCard, contactsCard, statusCard], lead: keyFigures),
      _BranchTab('Departments', GIcons.layers, deptCount, 'What this branch runs and when',
          [departmentsCard, mealTimesCard]),
      _BranchTab('Camps', GIcons.location, f.camps.length, 'Other places of work under this branch', [campsCard]),
      _BranchTab('Desk rules', GIcons.checklist, null, 'What reception, the doctor and the dispenser may do',
          [rulesCard, exceptionsCard, careCard]),
      _BranchTab('Medicines', GIcons.medicine, null, 'Stock approval, names on the desk, medicines listed',
          [medicinesCard]),
    ];
    final tabIndex = _branchTab.clamp(0, tabs.length - 1);
    final tab = tabs[tabIndex];

    return OfficeErpDetailPanel(
      title: branchName,
      leading: GmwfIconTile(icon: GIcons.branch, tone: isOffboarded ? c.warning : c.brand, size: 44),
      subtitle: [
        if (urduName.isNotEmpty) urduName,
        if (city.isNotEmpty) city,
        'ID: $branchId',
      ].join(' · '),
      onClose: onClose,
      chips: [
        isOffboarded ? OfficeErpChip('Offboarded', color: c.warning) : OfficeErpChip('Active', color: c.success),
        if (f.camps.isNotEmpty) OfficeErpChip('${f.camps.length} camp${f.camps.length == 1 ? '' : 's'}', color: c.info),
        if (missing.isNotEmpty) OfficeErpChip('Details to add: ${missing.length}', color: c.warning, icon: GIcons.edit),
        if (incharge.hasLeft) OfficeErpChip('In charge has left', color: c.warning, icon: GIcons.warning),
      ],
      belowHeader: OfficeErpTabs(
        labels: [for (final t in tabs) t.label],
        icons: [for (final t in tabs) t.icon],
        counts: [for (final t in tabs) t.count],
        selected: tabIndex,
        onChanged: (i) => _setBranchTab(i),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp2),
          child: Text(tab.about, style: GText.caption(c.textMuted)),
        ),
        if (tab.lead != null) ...[const SizedBox(height: Gsp.sp3), tab.lead!],
        // Two columns of cards when the panel is wide; one below the other when narrow.
        LayoutBuilder(builder: (context, box) {
          if (box.maxWidth < 860 || tab.cards.length < 2) {
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: tab.cards);
          }
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final (i, w) in tab.cards.indexed)
                  if (i.isEven) w,
              ]),
            ),
            const SizedBox(width: Gsp.sp3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final (i, w) in tab.cards.indexed)
                  if (i.isOdd) w,
              ]),
            ),
          ]);
        }),
        const SizedBox(height: Gsp.sp3),
      ],
    );
  }

  Widget _campRow(String branchId, String branchName, Map<String, dynamic> camp) {
    final c = context.comfort;
    final campName = (camp['name'] ?? camp['id'] ?? 'Camp').toString();
    final isCampClosed = camp['isClosed'] == true || camp['status'] == 'closed';
    final rawDepts = camp['departments'];
    final depts = rawDepts is List ? rawDepts.map((d) => d.toString().toLowerCase()).toList() : ['dispensary'];
    final rawSessions = camp['sessions'];
    final sessions = rawSessions is List ? rawSessions.map((s) => s.toString().toLowerCase()).toList() : ['morning'];

    final deptLabels = [
      if (depts.contains('dispensary')) 'Dispensary',
      if (depts.contains('dasterkhwaan')) 'Dasterkhwaan',
      if (depts.contains('madrassa')) 'Madrassa',
      if (depts.contains('school')) 'School',
    ];
    final shiftLabels = sessions.map((s) => s == 'morning' ? 'Morning' : (s == 'evening' ? 'Evening' : 'Night'));

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp1, Gsp.sp2),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(isCampClosed ? GIcons.lock : GIcons.location, size: 16, color: isCampClosed ? c.textMuted : c.textSecondary),
        ),
        const SizedBox(width: Gsp.sp2),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: Gsp.sp2, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text(
                campName,
                style: GText.body2Bold(isCampClosed ? c.textMuted : c.textPrimary)
                    .copyWith(decoration: isCampClosed ? TextDecoration.lineThrough : null),
              ),
              isCampClosed ? OfficeErpChip('Closed', color: c.danger) : OfficeErpChip('Active', color: c.success),
            ]),
            Text(
              [...deptLabels, ...shiftLabels].join(' · '),
              style: GText.caption(c.textMuted),
            ),
            if (isCampClosed && (camp['closureReason'] ?? '').toString().isNotEmpty)
              Text(
                'Closure note: ${camp['closureReason']}',
                style: GText.caption(c.textMuted).copyWith(fontStyle: FontStyle.italic),
              ),
          ]),
        ),
        if (_isAdminOrExecutive)
          GmwfMenuButton<String>(
            tooltip: 'Camp options',
            onSelected: (v) {
              switch (v) {
                case 'edit':
                  _openAddOrEditCampDialog(context, branchId, branchName, existingCamp: camp);
                case 'close':
                  _toggleCampClose(context, branchId, branchName, camp);
                case 'remove':
                  _deleteCamp(context, branchId, branchName, camp);
              }
            },
            items: [
              const GmwfMenuItem('edit', 'Edit camp', icon: GIcons.edit),
              GmwfMenuItem(
                'close',
                isCampClosed ? 'Reopen camp' : 'Close camp',
                icon: isCampClosed ? GIcons.refresh : GIcons.lock,
                tone: isCampClosed ? c.success : c.warning,
              ),
              GmwfMenuItem('remove', 'Remove camp', icon: GIcons.delete, tone: c.danger),
            ],
          ),
      ]),
    );
  }
}

/// Facility lists of one branch, read once per build.
/// One topic of a branch: its tab and the cards under it.
class _BranchTab {
  const _BranchTab(this.label, this.icon, this.count, this.about, this.cards, {this.lead});
  final String label;
  final IconData icon;
  final int? count;
  final String about;
  final List<Widget> cards;
  final Widget? lead;
}

class _BranchFacilities {
  const _BranchFacilities(this.disp, this.dast, this.madr, this.sch, this.camps);
  final List<Map<String, dynamic>> disp;
  final List<Map<String, dynamic>> dast;
  final List<Map<String, dynamic>> madr;
  final List<Map<String, dynamic>> sch;
  final List<Map<String, dynamic>> camps;
}
