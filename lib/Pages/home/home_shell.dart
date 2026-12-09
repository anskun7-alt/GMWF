// lib/pages/home/home_shell.dart
//
// The redesigned home frame, built on gmwf_ui's AppSidebar:
//
//   ≥ 1280px  full sidebar (collapsible to a rail)
//   600–1280  icon rail (expandable)
//   < 600     top bar with a menu button; the sidebar opens as a drawer
//
// One sidebar for every desk role: Dashboard, the module categories (each a
// group that opens on its overview, then lists its modules), then the
// workspace items. The top bar carries search, sync, theme, notifications and
// the profile menu. Modules still open as their own pages, exactly as before.


import 'package:flutter/material.dart';
import 'package:gmwf/services/branch_scope.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../models/module_registry.dart';
import '../../services/auto_update_service.dart';
import '../../services/user_theme_service.dart';
import '../../widgets/dashboard_widgets.dart' show dashboardController;
import '../../widgets/notification_bell_popover.dart';
import '../notification_screen.dart';
import '../request.dart';
import '../settings_page.dart';
import 'home_dashboard.dart';
import 'home_module_host.dart';
import 'home_modules_page.dart';
import 'home_sections.dart';
import 'home_motion.dart';
import 'home_nav.dart';
import 'shell_chrome.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.userData,
    required this.userName,
    required this.role,
    required this.branchLabel,
    required this.version,
    required this.modules,
    required this.moduleBuilder,
    required this.onLogout,
    required this.onSupport,
    required this.legacyTheme,
    this.photoUrl = '',
    this.showNotifications = true,
    this.onForceSync,
    this.onRoleSimulator,
    this.onDataIntegrity,
    this.onSettingsChanged,
    this.onEditPhoto,
    this.availableBranches,
    this.selectedBranchId,
    this.onBranchChanged,
  });

  /// Opens the profile-photo dialog (view / change photo).
  final VoidCallback? onEditPhoto;
  final List<Map<String, String>>? availableBranches;
  final String? selectedBranchId;
  final ValueChanged<String>? onBranchChanged;

  final Map<String, dynamic> userData;
  final String userName;
  final String photoUrl;
  final String role;

  /// e.g. "All branches" or "Gujrat".
  final String branchLabel;
  final String version;
  final List<AppModule> modules;

  /// Builds a module's page (with or without the branch wrapper), shown
  /// inside the shell's content area. Sectioned modules arrive already
  /// configured for the selected section (see home_sections.dart).
  final Widget Function(AppModule module) moduleBuilder;
  final VoidCallback onLogout;
  final VoidCallback onSupport;
  final bool showNotifications;

  /// Null hides the action (role has no access).
  final VoidCallback? onForceSync;
  final VoidCallback? onRoleSimulator;
  final VoidCallback? onDataIntegrity;
  final VoidCallback? onSettingsChanged;

  /// The app's own theme, for legacy screens shown inside the shell
  /// (notifications, settings) until they move to gmwf_ui.
  final ThemeData legacyTheme;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  String _selected = HomeDest.home;
  bool? _collapsedOverride;
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _bellKey = GlobalKey();
  final _searchCtrl = TextEditingController();
  String _query = '';

  /// The module shown in the content area, and where to return when it closes.
  AppModule? _hosted;
  String? _section;
  String _back = HomeDest.home;

  String get _effectiveBranchId {
    final sel = (widget.selectedBranchId ?? '').trim();
    if (sel.isNotEmpty) return sel;
    final ub = (widget.userData['branchId'] ?? widget.userData['branch'] ?? '').toString().trim();
    return ub.isNotEmpty ? ub : 'all';
  }

  String get _effectiveUserId =>
      (widget.userData['uid'] ?? widget.userData['id'] ?? 'user').toString();

  @override
  void initState() {
    super.initState();
    NotificationBellHelper.ensureInitialized(branchId: _effectiveBranchId);
    _syncDashboardBranch();
  }

  /// The top-bar branch picker is the ONE branch choice (user, 2026-12-02): the dashboard
  /// had its own second picker, and the two could disagree ("Jalal Pur Jattan" on top,
  /// "All branches" below). The dashboard filter now simply follows the top bar.
  void _syncDashboardBranch() {
    if (widget.availableBranches == null || widget.availableBranches!.isEmpty) return;
    final sel = (widget.selectedBranchId ?? 'all').trim().toLowerCase();
    final want = sel.isEmpty ? 'all' : sel;
    if (dashboardController.value.branchId != want) {
      // After this frame: the dashboard listens to the controller and must not be told to
      // rebuild while the shell itself is building.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (dashboardController.value.branchId != want) dashboardController.setBranch(want);
      });
    }
  }

  @override
  void didUpdateWidget(covariant HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedBranchId != widget.selectedBranchId ||
        oldWidget.userData['branchId'] != widget.userData['branchId']) {
      NotificationBellHelper.ensureInitialized(branchId: _effectiveBranchId);
    }
    if (oldWidget.selectedBranchId != widget.selectedBranchId) _syncDashboardBranch();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _openRequestsModule({String? focusRequestId, String? requestBranchId}) {
    RequestPage.focusRequest(focusRequestId);
    if (requestBranchId != null &&
        requestBranchId.trim().isNotEmpty &&
        requestBranchId.toLowerCase() != 'all' &&
        widget.onBranchChanged != null &&
        widget.selectedBranchId != null &&
        widget.selectedBranchId!.toLowerCase() != 'all' &&
        !NotificationBellHelper.matchesBranch(widget.selectedBranchId!, requestBranchId)) {
      widget.onBranchChanged!(requestBranchId.trim().toLowerCase());
    }
    final pendingMod = widget.modules.where((m) => m.id == 'pending_requests').firstOrNull ??
        ModuleRegistry.allModules.where((m) => m.id == 'pending_requests').firstOrNull;
    if (pendingMod != null) {
      _openModule(pendingMod);
    } else {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => RequestPage(
            branchId: requestBranchId?.isNotEmpty == true ? requestBranchId! : _effectiveBranchId,
            isSupervisor: true,
            initialRequestId: focusRequestId,
          ),
        ),
      );
    }
  }

  // Sidebar tree, rebuilt only when the shell widget (modules / role / badge) changes.
  List<GNavItem>? _navCache;
  HomeShell? _navFor;
  int _navBadgeFor = -1;
  List<GNavItem> _buildNavWithBadge(int badgeCount) {
    if (_navCache == null || !identical(_navFor, widget) || _navBadgeFor != badgeCount) {
      _navFor = widget;
      _navBadgeFor = badgeCount;
      _navCache = buildHomeNav(
        modules: widget.modules,
        showNotifications: widget.showNotifications,
        notificationCount: badgeCount,
      );
    }
    return _navCache!;
  }

  /// Shows [m] inside the shell. Used by the sidebar, the dashboard tiles and
  /// the category pages (they may pass a customised copy, e.g. a tab preset).
  void _openModule(AppModule m, {String? section}) {
    // Payroll, Student attendance… open as a section of their parent screen.
    final (id, folded) = homeResolve(m.id, widget.modules.map((x) => x.id));
    if (id != m.id) {
      final parent = widget.modules.where((x) => x.id == id).firstOrNull;
      if (parent != null) {
        m = parent;
        section = folded;
      }
    }
    if (_hosted?.id == m.id && homeSections.containsKey(m.id)) {
      // Already open: just switch section.
      final s = section ?? _section;
      setState(() {
        _section = s;
        _selected = HomeDest.module(m.id, s);
      });
      return;
    }
    setState(() {
      if (HomeDest.moduleIdOf(_selected) == null) _back = _selected;
      _hosted = m;
      _section = section ?? defaultSection(m.id);
      _selected = HomeDest.module(m.id, _section);
      _searchCtrl.clear();
      _query = '';
    });
  }

  /// The hosted screen changed section itself (e.g. an Overview shortcut).
  void _followSection(String section) {
    final m = _hosted;
    if (!mounted || m == null || section == _section) return;
    setState(() {
      _section = section;
      _selected = HomeDest.module(m.id, section);
    });
  }

  void _closeModule() {
    if (!mounted) return;
    setState(() {
      _hosted = null;
      _section = null;
      _selected = _back;
    });
  }

  void _select(String id) {
    final moduleId = HomeDest.moduleIdOf(id);
    if (moduleId != null) {
      final section = HomeDest.sectionOf(id);
      // Same module, another section: keep the page, switch its section.
      if (_hosted?.id == moduleId) {
        if (section != _section) setState(() {
          _section = section;
          _selected = id;
        });
        return;
      }
      final m = widget.modules.where((m) => m.id == moduleId).firstOrNull;
      if (m != null) _openModule(m, section: section);
      return;
    }
    if (id == _selected) return;
    setState(() {
      _hosted = null;
      _section = null;
      _selected = id;
      if (id != HomeDest.search) {
        _searchCtrl.clear();
        _query = '';
      }
    });
  }

  void _onSearch(String q) {
    setState(() {
      _query = q.trim();
      if (_query.isNotEmpty) {
        _selected = HomeDest.search;
      } else if (_selected == HomeDest.search) {
        _selected = HomeDest.home;
      }
    });
  }

  // ── Titles ────────────────────────────────────────────────────────────────

  (String, String) get _titles {
    final m = _hosted;
    if (m != null) {
      final s = homeSectionOf(m.id, _section);
      final title = s?.title ?? (s == null ? m.title : '${m.title} · ${s.label}');
      return (title, s?.tagline ?? '${m.category.label} · ${m.description}');
    }
    final cat = HomeDest.categoryOf(_selected);
    if (cat != null) {
      final n = widget.modules.where((m) => m.category == cat).length;
      return (cat.label, '$n module${n == 1 ? '' : 's'} · ${cat.blurb}');
    }
    return switch (_selected) {
      HomeDest.notifications => ('Notifications', 'Alerts and requests for ${widget.branchLabel}'),
      HomeDest.settings => ('Account', 'Profile, appearance, sync and devices'),
      HomeDest.search => ('Search', 'Modules matching “$_query”'),
      _ => ('Dashboard', widget.branchLabel),
    };
  }

  // ── Body ──────────────────────────────────────────────────────────────────

  // The hosted module page is built once per (module, section, shell widget).
  // Returning the same widget instance lets Flutter skip rebuilding the whole
  // module when the shell rebuilds for something else (search typing, sidebar
  // collapse, notification badge), which made typing in the top bar lag.
  Widget? _hostedBody;
  Object? _hostedBodyKey;

  Widget _body() {
    final hosted = _hosted;
    if (hosted != null) {
      final key = (identityHashCode(hosted), _section, identityHashCode(widget));
      if (_hostedBody == null || _hostedBodyKey != key) {
        _hostedBodyKey = key;
        _hostedBody = HomeModuleHost(
          // One host per module: switching its sections rebuilds, not remounts.
          key: ValueKey('host:${hosted.id}:${identityHashCode(hosted)}'),
          theme: widget.legacyTheme,
          onClosed: _closeModule,
          child: widget.moduleBuilder(withSection(hosted, _section, onSectionChanged: _followSection)),
        );
      }
      return _hostedBody!;
    }
    _hostedBody = null;
    _hostedBodyKey = null;
    final cat = HomeDest.categoryOf(_selected);
    if (cat != null) {
      return HomeModulesPage(
        key: ValueKey(_selected),
        category: cat,
        userData: widget.userData,
        modules: widget.modules.where((m) => m.category == cat).toList(),
        onOpenModule: _openModule,
        emptyMessage: 'No ${cat.label} modules for your role',
      );
    }
    switch (_selected) {
      case HomeDest.search:
        final q = _query.toLowerCase();
        return HomeModulesPage(
          key: const ValueKey(HomeDest.search),
          userData: widget.userData,
          modules: widget.modules
              .where((m) => m.title.toLowerCase().contains(q) || m.description.toLowerCase().contains(q))
              .toList(),
          onOpenModule: _openModule,
          grouped: true,
          emptyMessage: 'No module matches “$_query”',
        );
      case HomeDest.notifications:
        return Theme(
          data: widget.legacyTheme,
          child: NotificationScreen(
            branchId: _effectiveBranchId,
            userId: _effectiveUserId,
            role: (widget.userData['role'] ?? widget.role).toString(),
            embedded: true,
            onOpenRequest: (req) => _openRequestsModule(
              focusRequestId: (req['requestId'] ?? req['id'])?.toString(),
              requestBranchId: req['branchId']?.toString(),
            ),
            onViewAllRequests: () => _openRequestsModule(),
          ),
        );
      case HomeDest.settings:
        return Theme(
          data: widget.legacyTheme,
          child: SettingsPage(userData: widget.userData, embedded: true),
        );
      default:
        return HomeDashboard(
          userData: widget.userData,
          userName: widget.userName,
          modules: widget.modules,
          onOpenModule: _openModule,
        );
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final w = GBreakpoint.widthOf(context);
    final drawerMode = w < GBreakpoint.mobile;
    final collapsed = _collapsedOverride ?? w < GBreakpoint.desktop;

    Widget sidebar({required bool inDrawer}) => ListenableBuilder(
          listenable: NotificationBellHelper.buildCombinedListenable(),
          builder: (context, _) {
            final badgeCount = widget.showNotifications
                ? NotificationBellHelper.getPendingRequests(
                      branchId: _effectiveBranchId,
                      role: widget.role,
                    ).length +
                    NotificationBellHelper.getUnreadNotifications(
                      branchId: _effectiveBranchId,
                      userId: _effectiveUserId,
                      role: widget.role,
                    ).length
                : 0;
            return AppSidebar(
              items: _buildNavWithBadge(badgeCount),
              selectedId: _selected == HomeDest.search ? null : _selected,
              expandedWidth: 268,
              header: AppSidebarHeader(brand: GBrand.gmwf, title: 'GMWF', subtitle: 'Gulzar Madina Welfare Foundation', version: 'v${AutoUpdateService.currentVersion}'),
              footer: ShellUserCard(
                name: widget.userName,
                role: widget.role,
                branch: widget.branchLabel,
                photoUrl: widget.photoUrl,
                selected: _selected == HomeDest.settings,
                collapsed: inDrawer ? false : collapsed,
                onToggleCollapse: inDrawer ? null : () => setState(() => _collapsedOverride = !collapsed),
                onOpen: () {
                  // Close the drawer itself: a "pop" here was taken by the open module as "close me".
                if (inDrawer) _scaffoldKey.currentState?.closeDrawer();
                  _select(HomeDest.settings);
                },
              ),
              collapsed: inDrawer ? false : collapsed,
              // Collapse lives in the top bar (leading button), not the sidebar foot.
              onSelect: (id) {
                // Close the drawer itself: a "pop" here was taken by the open module as "close me".
                if (inDrawer) _scaffoldKey.currentState?.closeDrawer();
                _select(id);
              },
            );
          },
        );

    final page = Column(children: [
      ShellTopBar(
        title: _titles.$1,
        subtitle: _titles.$2,
        menuTooltip: 'Menu',
        onMenu: drawerMode
            ? () => _scaffoldKey.currentState?.openDrawer()
            : null,
        searchCtrl: _searchCtrl,
        onSearch: _onSearch,
        compactSearch: w < 900,
        // Phones: the branch picker sits beside the search box, so the top row never
        // overflows (menu · title · sync · dark · bell · photo).
        actions: _actions(context, withBranch: w >= 600),
        belowActions: w < 600 ? _branchPill() : null,
      ),
      Expanded(
        child: HomePageSwitcher(
          // A hosted module keeps one key across its sections, so switching a
          // section never cross-fades or reloads the module.
          child: KeyedSubtree(
            key: ValueKey(_hosted != null ? 'host:${_hosted!.id}:${identityHashCode(_hosted)}' : _selected),
            child: _body(),
          ),
        ),
      ),
    ]);

    if (drawerMode) {
      return Scaffold(
        key: _scaffoldKey,
        backgroundColor: c.background,
        drawer: Drawer(width: 288, backgroundColor: c.sidebarBg, child: sidebar(inDrawer: true)),
        body: SafeArea(child: page),
      );
    }
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: c.background,
      body: Row(children: [
        sidebar(inDrawer: false),
        Expanded(child: page),
      ]),
    );
  }

  // Branch scope (user, 2026-12-04): only HQ Manager / Chairman / CEO may switch branch.
  Widget? _branchPill() {
    if (!BranchScope.canAccessOtherBranches() ||
        widget.availableBranches == null ||
        widget.availableBranches!.isEmpty) {
      return null;
    }
    return _BranchSelectorPill(
      selectedBranchId: widget.selectedBranchId ?? 'all',
      availableBranches: widget.availableBranches!,
      onChanged: widget.onBranchChanged,
    );
  }

  List<Widget> _actions(BuildContext context, {bool withBranch = true}) {
    final c = context.comfort;
    final dark = UserThemeService.isDarkMode();
    final pill = withBranch ? _branchPill() : null;
    return [
      if (pill != null) ...[
        pill,
        const SizedBox(width: Gsp.sp2),
      ],
      if (widget.onForceSync != null)
        IconButton(
          tooltip: 'Force global sync',
          onPressed: widget.onForceSync,
          icon: Icon(GIcons.sync, color: c.textSecondary),
        ),
      IconButton(
        tooltip: dark ? 'Light mode' : 'Dark mode',
        onPressed: () => UserThemeService.toggleDarkMode(),
        icon: Icon(dark ? GIcons.lightMode : GIcons.darkMode, color: c.textSecondary),
      ),
      if (widget.showNotifications)
        ListenableBuilder(
          listenable: NotificationBellHelper.buildCombinedListenable(),
          builder: (context, _) {
            final pendingReqs = NotificationBellHelper.getPendingRequests(
              branchId: _effectiveBranchId,
              role: widget.role,
            );
            final unreadMsgs = NotificationBellHelper.getUnreadNotifications(
              branchId: _effectiveBranchId,
              userId: _effectiveUserId,
              role: widget.role,
            );
            final totalBadge = pendingReqs.length + unreadMsgs.length;
            return IconButton(
              key: _bellKey,
              tooltip: totalBadge > 0
                  ? 'Notifications & Requests ($totalBadge pending)'
                  : 'Notifications & Requests',
              onPressed: () => NotificationBellHelper.showBellPopover(
                context: context,
                bellKey: _bellKey,
                branchId: _effectiveBranchId,
                userId: _effectiveUserId,
                role: widget.role,
                onSelectRequest: (req) => _openRequestsModule(
                  focusRequestId: (req['requestId'] ?? req['id'])?.toString(),
                  requestBranchId: req['branchId']?.toString(),
                ),
                onViewAllRequests: () => _openRequestsModule(),
                onViewAllNotifications: () => _select(HomeDest.notifications),
              ),
              icon: Badge(
                isLabelVisible: totalBadge > 0,
                backgroundColor: const Color(0xFFEA580C),
                textColor: Colors.white,
                label: Text(
                  totalBadge > 99 ? '99+' : '$totalBadge',
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
                child: Icon(
                  totalBadge > 0 ? Icons.notifications_active_rounded : GIcons.notifications,
                  color: (_selected == HomeDest.notifications || totalBadge > 0)
                      ? c.brand
                      : c.textSecondary,
                ),
              ),
            );
          },
        ),
      const SizedBox(width: Gsp.sp1),
      ShellProfileMenu(
        name: widget.userName,
        role: widget.role,
        version: widget.version,
        photoUrl: widget.photoUrl,
        onEditPhoto: widget.onEditPhoto,
        onSettings: () => _select(HomeDest.settings),
        onSupport: widget.onSupport,
        onRoleSimulator: widget.onRoleSimulator,
        onDataIntegrity: widget.onDataIntegrity,
        onLogout: widget.onLogout,
      ),
    ];
  }
}


// ── Executive Branch Selector Pill ───────────────────────────────────────────

class _BranchSelectorPill extends StatelessWidget {
  final String selectedBranchId;
  final List<Map<String, String>> availableBranches;
  final ValueChanged<String>? onChanged;

  const _BranchSelectorPill({
    required this.selectedBranchId,
    required this.availableBranches,
    this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final current = availableBranches.firstWhere(
      (b) => b['id']?.toLowerCase() == selectedBranchId.toLowerCase(),
      orElse: () => {'id': selectedBranchId, 'name': selectedBranchId == 'all' ? 'All Branches' : selectedBranchId},
    );
    final displayName = current['name'] ?? current['id'] ?? 'All Branches';

    return PopupMenuButton<String>(
      tooltip: 'Switch Branch View',
      position: PopupMenuPosition.under,
      offset: const Offset(0, Gsp.sp2),
      onSelected: (id) => onChanged?.call(id),
      itemBuilder: (context) => availableBranches.map((b) {
        final c = context.comfort; // the menu's own context
        final bId = b['id'] ?? '';
        final bName = b['name'] ?? bId;
        final isSel = bId.toLowerCase() == selectedBranchId.toLowerCase();
        return PopupMenuItem<String>(
          value: bId,
          child: Row(
            children: [
              Icon(
                bId == 'all' ? GIcons.globe : GIcons.branch,
                size: 16,
                color: isSel ? c.brand : c.textSecondary,
              ),
              const SizedBox(width: Gsp.sp3),
              Expanded(
                child: Text(
                  bName,
                  style: GText.body2(isSel ? c.brand : c.textPrimary).copyWith(
                    fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
              if (isSel)
                Icon(GIcons.check, size: 16, color: c.brand),
            ],
          ),
        );
      }).toList(),
      child: Material(
        color: c.surfaceSunken,
        shape: RoundedRectangleBorder(
          borderRadius: Gr.button,
          side: BorderSide(color: c.border),
        ),
        child: InkWell(
          borderRadius: Gr.button,
          onTap: null, // PopupMenuButton handles tap
          child: Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  selectedBranchId == 'all' ? GIcons.globe : GIcons.branch,
                  size: 16,
                  color: c.brand,
                ),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 140),
                  child: Text(
                    displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GText.body2Bold(c.textPrimary),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(GIcons.chevronDown, size: 16, color: c.textSecondary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

