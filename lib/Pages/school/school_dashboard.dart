// lib/pages/school/school_dashboard.dart

import 'package:gmwf/pages/office/duty/my_tasks_panel.dart';
import 'package:gmwf/widgets/gmwf_logout.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/services/auto_update_service.dart';
import 'views/school_people_views.dart';
import 'views/school_student_management_view.dart';
import 'views/school_teacher_management_view.dart';
import 'views/school_library_view.dart';
import 'views/school_audit_log_view.dart';
import 'views/school_grading_view.dart';
import 'views/school_fee_management_view.dart';
import 'views/school_erp_dashboard_view.dart';
import 'core/school_roles.dart';
import 'utils/school_local_storage.dart';
import 'utils/school_sync_service.dart';
import '../../widgets/global_module_wrapper.dart';
import '../../widgets/app_back_button.dart';
import '../../services/local_storage_service.dart';
import '../../services/auth_service.dart';
import '../settings_page.dart';
import '../home/shell_chrome.dart';
import '../notification_screen.dart';
import '../request.dart';
import '../support_page.dart';
import '../../widgets/notification_bell_popover.dart';
import '../../utils/formatters.dart' show resolveUserDisplayName;
import 'package:gmwf_ui/gmwf_ui.dart';
import 'theme/school_theme_scope.dart';
import 'widgets/urdu_phonetic_scope.dart';
import 'core/school_branch_id.dart';
import 'core/school_branches.dart';
import 'package:gmwf/widgets/gmwf_empty_state.dart';

/// Sidebar groups, in the order they appear (ERP layout, 2026-11-17).
const _groups = ['Overview', 'Academics', 'Finance', 'Library', 'Administration'];

class _NavItem {
  final String label;
  final IconData icon;
  final String group;

  const _NavItem({
    required this.label,
    required this.icon,
    required this.group,
  });
}

class SchoolDashboard extends StatefulWidget {
  final String branchId;
  final String username;
  final String role;
  final int initialTabIndex;
  final bool? hideNavigation;

  const SchoolDashboard({
    super.key,
    this.branchId = 'all',
    this.username = 'User',
    this.role = 'School Admin',
    this.initialTabIndex = 0,
    this.hideNavigation,
  });

  @override
  State<SchoolDashboard> createState() => _SchoolDashboardState();
}

class _SchoolDashboardState extends State<SchoolDashboard> {
  int _selectedIndex = 0;
  List<_NavItem> _navItems = [];
  List<Widget> _views = [];

  /// The one School role rule (core/school_roles.dart).
  SchoolRole get _role => SchoolRoles.resolve(widget.role);
  bool get _isTeacher => _role == SchoolRole.teacher;
  bool get _isManager => SchoolRoles.isManager(_role);

  /// The pages this role may open, in sidebar order.
  List<SchoolPage> _pages = const [];

  /// Which half (Students 0 / Teachers 1) Attendance opens on.
  bool _staffFirst = false;

  /// The sidebar's "Account" item is open (profile, appearance, sync, devices).
  bool _accountOpen = false;

  /// The app's old section number (see [schoolPageForSection]) → this role's page index.
  int _indexForSection(int section) {
    final (want, staff) = schoolPageForSection(section);
    _staffFirst = staff && SchoolRoles.seesStaff(_role);
    final i = _pages.indexOf(want);
    return i < 0 ? 0 : i;
  }
  /// HQ / executive login (branch "all"): they pick which school branch to work in.
  bool get _isHq => SchoolBranchId.isAll(widget.branchId);
  String? _hqBranch;

  String get _effectiveBranchId {
    if (_isHq) return _hqBranch ??= SchoolBranches.hqChoice();
    final b = widget.branchId.trim().toLowerCase();
    if (!LocalStorageService.hasSchoolFacility(b) && !_isManager && !_isTeacher) {
      return SchoolBranches.fallback;
    }
    return b;
  }

  Future<void> _switchBranch(String branch) async {
    if (branch == _hqBranch) return;
    await SchoolBranches.setHqChoice(branch);
    if (!mounted) return;
    setState(() {
      _hqBranch = branch;
      _initNavItemsAndViews();
    });
    SchoolSyncService().syncNow(branchId: branch);
  }

  Widget _branchPicker(BuildContext context) {
    final options = SchoolBranches.withSchool();
    final current = _effectiveBranchId;
    return PopupMenuButton<String>(
      tooltip: 'Choose school branch',
      initialValue: current,
      onSelected: _switchBranch,
      itemBuilder: (_) => [
        for (final b in options)
          PopupMenuItem(value: b, child: Text(LocalStorageService.getBranchName(b))),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp1, vertical: Gsp.sp2),
        child: AppChip(
          label: 'Branch: ${LocalStorageService.getBranchName(current)}',
          icon: GIcons.branch,
          state: AppChipState.info,
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    SchoolLocalStorage.ensureBoxesOpen();
    SchoolSyncService().init();
    SchoolSyncService().syncNow(branchId: _effectiveBranchId);
    _staffFirst = schoolPageForSection(widget.initialTabIndex).$2 && SchoolRoles.seesStaff(_role);
    _initNavItemsAndViews();
    _selectedIndex = _indexForSection(widget.initialTabIndex);
  }

  @override
  void didUpdateWidget(covariant SchoolDashboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.role != widget.role ||
        oldWidget.branchId != widget.branchId ||
        oldWidget.username != widget.username ||
        oldWidget.initialTabIndex != widget.initialTabIndex) {
      if (oldWidget.branchId != widget.branchId) _hqBranch = null;
      _staffFirst = schoolPageForSection(widget.initialTabIndex).$2 && SchoolRoles.seesStaff(_role);
      _initNavItemsAndViews();
      _selectedIndex = _indexForSection(widget.initialTabIndex);
    }
  }

  /// Builds the sidebar and screens for this role from one table: every role
  /// sees the same pages in the same order, minus what it may not open.
  void _initNavItemsAndViews() {
    final b = _effectiveBranchId;
    final u = widget.username;
    final r = widget.role;
    _pages = SchoolRoles.pagesFor(_role);
    final table = <SchoolPage, (_NavItem, Widget Function())>{
      SchoolPage.dashboard: (
        const _NavItem(label: 'Dashboard', icon: GIcons.dashboard, group: 'Overview'),
        () => SchoolErpDashboardView(branchId: b, userName: u, userRole: r),
      ),
      SchoolPage.students: (
        _NavItem(label: _isTeacher ? 'My class' : 'Students', icon: GIcons.student, group: 'Academics'),
        () => SchoolStudentManagementView(branchId: b, userRole: r, userName: u),
      ),
      SchoolPage.faculty: (
        const _NavItem(label: 'Faculty', icon: GIcons.teacher, group: 'Academics'),
        () => SchoolTeacherManagementView(branchId: b, userRole: r, userName: u),
      ),
      SchoolPage.attendance: (
        const _NavItem(label: 'Attendance', icon: GIcons.attendance, group: 'Academics'),
        () => SchoolAttendanceView(branchId: b, userRole: r, userName: u, showStaff: SchoolRoles.seesStaff(_role), staffFirst: _staffFirst),
      ),
      SchoolPage.grades: (
        const _NavItem(label: 'Grades & reports', icon: GIcons.exam, group: 'Academics'),
        () => SchoolGradingView(branchId: b, userRole: r, userName: u),
      ),
      SchoolPage.fees: (
        const _NavItem(label: 'Fees', icon: GIcons.fees, group: 'Finance'),
        () => SchoolFeeManagementView(branchId: b, userName: u, userRole: r),
      ),
      SchoolPage.library: (
        const _NavItem(label: 'Library', icon: GIcons.library, group: 'Library'),
        () => SchoolLibraryView(branchId: b, userName: u, userRole: r),
      ),
      SchoolPage.audit: (
        const _NavItem(label: 'Audit log', icon: GIcons.audit, group: 'Administration'),
        () => SchoolAuditLogView(branchId: b, userRole: r),
      ),
    };
    _navItems = [for (final p in _pages) table[p]!.$1];
    _views = [for (final p in _pages) table[p]!.$2()];
  }

  /// Name and photo for the profile card (same fields the dashboard reads).
  ({String name, String photo}) get _user {
    final d = Map<String, dynamic>.from(LocalStorageService.getActiveUserData());
    final photo = (d['profileImage'] ?? d['profilePictureUrl'] ?? d['photoUrl'] ?? '').toString();
    final name = resolveUserDisplayName(d, fallback: widget.username);
    return (name: name, photo: photo);
  }

  /// Top-bar search: Enter opens the first School page whose name matches.
  void _openPageMatching(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return;
    final i = _navItems.indexWhere((n) => n.label.toLowerCase().contains(q));
    if (i >= 0) {
      setState(() {
        _accountOpen = false;
        _selectedIndex = i;
      });
    } else if ('account'.contains(q) || 'settings'.contains(q)) {
      setState(() => _accountOpen = true);
    }
  }

  Future<void> _logout() async {
    final confirm = await confirmLogout(context);

    if (confirm == true) {
      try {
        await AuthService().signOut();
      } catch (e) {
        debugPrint('[SchoolDashboard] Sign out error: $e');
      }
      if (mounted) {
        Navigator.pushNamedAndRemoveUntil(context, '/login', (_) => false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_role == SchoolRole.none) {
      return SchoolThemeScope(
        role: widget.role,
        child: Scaffold(
          appBar: AppBar(leading: const AppBackButton(), title: const Text('School')),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: GmwfEmptyState(illustration: GEmptyIllustrationKind.education, title: "You don't have access to School", message: 'Your role ("${widget.role}") is not a School role. School is open to the Principal, '
                    'School admin, Accountant, Librarian, Teachers and head office. Ask system administration to set your role.'),
            ),
          ),
        ),
      );
    }

    final hasSchool = LocalStorageService.hasSchoolFacility(_effectiveBranchId);
    if (!hasSchool && !_isManager && !_isTeacher) {
      final bName = LocalStorageService.getBranchName(_effectiveBranchId);
      return SchoolThemeScope(
        role: widget.role,
        child: Scaffold(
          appBar: AppBar(leading: const AppBackButton(), title: const Text('School')),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: GmwfEmptyState(illustration: GEmptyIllustrationKind.education, title: 'School is not available in $bName yet', message: 'The school facility is not registered for the $bName branch. '
                    'Ask system administration to turn it on in Branches Management.', action: FilledButton.icon(
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(GIcons.back),
                  label: const Text('Back to dashboard'),
                )),
            ),
          ),
        ),
      );
    }

    if (_navItems.isEmpty) {
      _initNavItemsAndViews();
    }

    // ── DASHBOARD NAVIGATION RULE ──────────────────────────────────────────
    // Inside the modular dashboard only the selected screen shows (no School nav).
    // Standalone (direct login), every role gets the shared gmwf_ui AppShell:
    // full sidebar on desktop, rail on tablet, drawer on phone. The role decides
    // which items appear, never the layout (gmwf_ui MODULE_DESIGN_PLAN §2).
    final isWrapped = GlobalModuleWrapper.isWrapped(context) || widget.hideNavigation == true;
    final safeIndex = _selectedIndex.clamp(0, _views.isNotEmpty ? _views.length - 1 : 0);

    // Views are keyed by branch so switching branch (HQ) starts them fresh.
    final branchKey = ValueKey('school-branch-$_effectiveBranchId');

    if (isWrapped) {
      return SchoolThemeScope(
        role: widget.role,
        child: UrduPhoneticScope(child: Builder(
          builder: (context) => Scaffold(
            backgroundColor: context.comfort.background,
            body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (_isHq)
                Container(
                  color: context.comfort.surface,
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4),
                  child: Row(children: [
                    Text('Head office view', style: GText.caption(context.comfort.textMuted)),
                    const Spacer(),
                    _branchPicker(context),
                  ]),
                ),
              Expanded(
                child: KeyedSubtree(
                  key: branchKey,
                  child: _views.isNotEmpty ? _views[safeIndex] : const SizedBox.shrink(),
                ),
              ),
            ]),
          ),
        )),
      );
    }

    return SchoolThemeScope(
      role: widget.role,
      // Same frame as the executive dashboard (user, 2026-12-09: "follow the dashboard
      // exactly"): profile card + collapse tile at the sidebar foot, profile menu on top.
      child: UrduPhoneticScope(child: DashboardFrame(
        header: AppSidebarHeader(
          brand: GBrand.gmwf,
          title: 'Taleem o Tarbiyat',
          subtitle: 'School · ${LocalStorageService.getBranchName(_effectiveBranchId)}',
          version: 'v${AutoUpdateService.currentVersion}',
        ),
        title: _accountOpen ? 'Account' : (_navItems.isNotEmpty ? _navItems[safeIndex].label : 'School'),
        subtitle: 'School · ${LocalStorageService.getBranchName(_effectiveBranchId)}',
        userName: _user.name,
        role: widget.role,
        branchLabel: LocalStorageService.getBranchName(_effectiveBranchId),
        photoUrl: _user.photo,
        version: AutoUpdateService.currentVersion,
        accountSelected: _accountOpen,
        onAccount: () => setState(() => _accountOpen = true),
        onLogout: _logout,
        onSupport: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SupportPage())),
        searchHint: 'Search School pages',
        onSearchSubmitted: _openPageMatching,
        notifications: _SchoolBell(branchId: _effectiveBranchId, role: widget.role),
        items: [
          // Grouped like an ERP menu; ids keep the tab index so deep links still work.
          for (final g in _groups)
            if (_navItems.any((n) => n.group == g)) ...[
              GNavItem.section(g),
              for (var i = 0; i < _navItems.length; i++)
                if (_navItems[i].group == g) GNavItem(id: 'school/$i', label: _navItems[i].label, icon: _navItems[i].icon),
            ],
          // Account (user, 2026-12-09): a sidebar item opening inside the school frame, not a
          // full-screen Settings page.
          const GNavItem.section('Workspace'),
          const GNavItem(id: 'school/tasks', label: 'My tasks', icon: GIcons.checklist),
          const GNavItem(id: 'school/account', label: 'Account', icon: GIcons.profile),
        ],
        selectedId: _accountOpen ? 'school/account' : 'school/$safeIndex',
        onSelect: (id) {
          if (id == 'school/account') {
            setState(() => _accountOpen = true);
            return;
          }
          if (id == 'school/tasks') {
            MyTasks.showForActiveUser(context);
            return;
          }
          final i = int.tryParse(id.split('/').last);
          if (i != null) {
            setState(() {
              _accountOpen = false;
              _selectedIndex = i;
            });
          }
        },
        actions: [
          if (_isHq) _branchPicker(context),
          _SchoolSyncBadge(branchId: _effectiveBranchId),
        ],
        body: _accountOpen
            ? SettingsPage(userData: Map<String, dynamic>.from(LocalStorageService.getActiveUserData()), embedded: true)
            : KeyedSubtree(key: branchKey, child: IndexedStack(index: safeIndex, children: _views)),
      )),
    );
  }
}

class _SchoolSyncBadge extends StatelessWidget {
  final String branchId;

  const _SchoolSyncBadge({required this.branchId});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<SchoolSyncStatus>(
      stream: SchoolSyncService().statusStream,
      builder: (context, snapshot) {
        final status = snapshot.data;
        if (status == null) return const SizedBox.shrink();
        final c = context.comfort;

        final (Color color, String text, IconData icon) = switch (status.state) {
          SchoolSyncState.synced => (c.success, 'Synced', GIcons.checkCircle),
          SchoolSyncState.syncing => (c.warning, 'Syncing…', GIcons.sync),
          SchoolSyncState.failed => (c.danger, 'Sync failed (${status.failedCount})', GIcons.syncProblem),
          SchoolSyncState.offlinePending => (
              status.isOnline ? c.warning : c.textMuted,
              status.pendingCount > 0 ? '${status.pendingCount} waiting to upload' : 'Offline',
              GIcons.cloudOff,
            ),
        };

        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp1, vertical: Gsp.sp2),
          child: Tooltip(
            message: 'Sync School data now',
            child: AppChip(
              label: text,
              icon: icon,
              state: AppChipState.custom,
              color: color,
              onTap: () => SchoolSyncService().syncNow(branchId: branchId),
            ),
          ),
        );
      },
    );
  }
}

/// The dashboard's notifications bell, for School logins.
class _SchoolBell extends StatefulWidget {
  const _SchoolBell({required this.branchId, required this.role});
  final String branchId;
  final String role;

  @override
  State<_SchoolBell> createState() => _SchoolBellState();
}

class _SchoolBellState extends State<_SchoolBell> {
  final _key = GlobalKey();

  String get _userId {
    final d = LocalStorageService.getActiveUserData();
    return (d['uid'] ?? d['id'] ?? 'user').toString();
  }

  @override
  void initState() {
    super.initState();
    NotificationBellHelper.ensureInitialized(branchId: widget.branchId);
  }

  void _openRequests([String? id]) {
    RequestPage.focusRequest(id);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => RequestPage(branchId: widget.branchId, isSupervisor: true, initialRequestId: id),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return ListenableBuilder(
      listenable: NotificationBellHelper.buildCombinedListenable(),
      builder: (context, _) {
        final n = NotificationBellHelper.getPendingRequests(branchId: widget.branchId, role: widget.role).length +
            NotificationBellHelper.getUnreadNotifications(branchId: widget.branchId, userId: _userId, role: widget.role).length;
        return IconButton(
          key: _key,
          tooltip: n > 0 ? 'Notifications & Requests ($n pending)' : 'Notifications & Requests',
          onPressed: () => NotificationBellHelper.showBellPopover(
            context: context,
            bellKey: _key,
            branchId: widget.branchId,
            userId: _userId,
            role: widget.role,
            onSelectRequest: (req) => _openRequests((req['requestId'] ?? req['id'])?.toString()),
            onViewAllRequests: () => _openRequests(),
            onViewAllNotifications: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => NotificationScreen(branchId: widget.branchId, userId: _userId, role: widget.role),
            )),
          ),
          icon: Badge(
            isLabelVisible: n > 0,
            label: Text(n > 99 ? '99+' : '$n'),
            child: Icon(GIcons.notifications, color: n > 0 ? c.brand : c.textSecondary),
          ),
        );
      },
    );
  }
}