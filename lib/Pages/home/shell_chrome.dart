// lib/pages/home/shell_chrome.dart
//
// The executive dashboard's frame pieces, shared by every role's shell (user,
// 2026-12-09: "follow the dashboard exactly" for principals, supervisors and branch
// managers): the top bar, the sidebar profile card with the ONE outlined collapse /
// expand button, the avatar and the profile menu. HomeShell and the School shell use
// these; never build a second copy.

import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_logout.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../services/image_upload_service.dart';
import '../../services/local_storage_service.dart';
import '../../services/user_theme_service.dart';
import '../../utils/formatters.dart' show resolveUserDisplayName;
// ── Top bar ─────────────────────────────────────────────────────────────────

class ShellTopBar extends StatelessWidget {
  const ShellTopBar({
    super.key,
    required this.title,
    required this.subtitle,
    required this.menuTooltip,
    required this.onMenu,
    required this.searchCtrl,
    required this.onSearch,
    required this.compactSearch,
    required this.actions,
    this.belowActions,
    this.searchHint = 'Search modules',
    this.onSearchSubmitted,
  });

  final String searchHint;
  final ValueChanged<String>? onSearchSubmitted;

  /// Phones: shown beside the search box on the second row (the branch picker).
  final Widget? belowActions;

  final String title;
  final String subtitle;

  /// Leading button: opens the drawer on phones, collapses/expands the sidebar elsewhere.
  final String menuTooltip;
  final VoidCallback? onMenu;
  final TextEditingController searchCtrl;
  final ValueChanged<String> onSearch;
  final bool compactSearch;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final search = SizedBox(
      height: 38,
      child: TextField(
        controller: searchCtrl,
        onChanged: onSearch,
        onSubmitted: onSearchSubmitted,
        style: GText.body2(c.textPrimary),
        decoration: InputDecoration(
          isDense: true,
          hintText: searchHint,
          hintStyle: GText.body2(c.textMuted),
          prefixIcon: Icon(GIcons.search, size: GIconSize.md, color: c.textMuted),
          suffixIcon: ListenableBuilder(
            listenable: searchCtrl,
            builder: (context, _) => searchCtrl.text.isEmpty
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: 'Clear',
                    icon: Icon(GIcons.close, size: GIconSize.sm, color: c.textMuted),
                    onPressed: () {
                      searchCtrl.clear();
                      onSearch('');
                    },
                  ),
          ),
          filled: true,
          fillColor: c.surfaceSunken,
          contentPadding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
          border: OutlineInputBorder(borderRadius: Gr.input, borderSide: BorderSide(color: c.border)),
          enabledBorder: OutlineInputBorder(borderRadius: Gr.input, borderSide: BorderSide(color: c.border)),
          focusedBorder: OutlineInputBorder(borderRadius: Gr.input, borderSide: BorderSide(color: c.brand, width: 1.5)),
        ),
      ),
    );

    final head = Row(children: [
      if (onMenu != null) ...[
        Tooltip(
          message: menuTooltip,
          child: Material(
            color: c.surfaceSunken,
            shape: RoundedRectangleBorder(borderRadius: Gr.button, side: BorderSide(color: c.border)),
            child: InkWell(
              borderRadius: Gr.button,
              onTap: onMenu,
              child: SizedBox(width: 38, height: 38, child: Icon(GIcons.menu, size: GIconSize.md, color: c.textSecondary)),
            ),
          ),
        ),
        const SizedBox(width: Gsp.sp3),
      ],
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(title, style: GText.h3(c.textPrimary), maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(subtitle, style: GText.caption(c.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
      ),
      if (!compactSearch) ...[const SizedBox(width: Gsp.sp4), SizedBox(width: 300, child: search)],
      const SizedBox(width: Gsp.sp2),
      ...actions,
    ]);

    return Container(
      padding: compactSearch
          ? const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2, Gsp.sp3, Gsp.sp2)
          : const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp4, Gsp.sp3),
      decoration: BoxDecoration(color: c.surface, border: Border(bottom: BorderSide(color: c.border))),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        head,
        if (compactSearch) ...[
          const SizedBox(height: Gsp.sp2),
          belowActions == null
              ? search
              : Row(children: [
                  Expanded(child: search),
                  const SizedBox(width: Gsp.sp2),
                  Flexible(child: belowActions!),
                ]),
        ],
      ]),
    );
  }
}

// ── Avatar ──────────────────────────────────────────────────────────────────

// Profile photos are stored as base64, a local file path or a URL. Memoised:
// decoding base64 on every build re-created the MemoryImage and re-decoded it.
String? _photoSrc;
ImageProvider? _photoProvider;

ImageProvider? _resolvePhoto(String raw) {
  final s = raw.trim();
  if (s == _photoSrc) return _photoProvider;
  _photoSrc = s;
  ImageProvider? p;
  if (s.isNotEmpty) {
    final bytes = ImageUploadService.decodeBase64ToBytes(s);
    if (bytes != null) {
      p = MemoryImage(bytes);
    } else if (s.startsWith('http://') || s.startsWith('https://')) {
      p = NetworkImage(s);
    } else if (!kIsWeb && File(s).existsSync()) {
      p = FileImage(File(s));
    }
  }
  _photoProvider = p == null ? null : ResizeImage(p, width: 160, policy: ResizeImagePolicy.fit);
  return _photoProvider;
}

class ShellAvatar extends StatelessWidget {
  const ShellAvatar({
    super.key,required this.name, required this.photoUrl, this.size = 36, this.onSidebar = false});

  final String name;
  final String photoUrl;
  final double size;
  final bool onSidebar;

  String get _initials {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1)).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final bg = onSidebar ? c.sidebarActiveLine : c.brand;
    final fg = onSidebar ? c.sidebarBg : c.onBrand;
    final photo = _resolvePhoto(photoUrl);
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: bg,
      foregroundImage: photo,
      onForegroundImageError: photo == null ? null : (_, _) {},
      child: Text(_initials, style: GText.label(fg)),
    );
  }
}

// ── Sidebar footer: who is signed in ────────────────────────────────────────

class ShellUserCard extends StatelessWidget {
  const ShellUserCard({
    super.key,
    required this.name,
    required this.role,
    required this.branch,
    required this.photoUrl,
    required this.collapsed,
    required this.onToggleCollapse,
    required this.onOpen,
    this.selected = false,
  });

  final String name;
  final String role;
  final String branch;
  final String photoUrl;
  final bool collapsed;
  final VoidCallback? onToggleCollapse;

  /// Opens Account.
  final VoidCallback onOpen;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return LayoutBuilder(builder: (context, box) {
      final avatar = ShellAvatar(name: name, photoUrl: photoUrl, onSidebar: true);
      final border = selected ? c.sidebarActiveLine : c.sidebarBorder;
      final fill = selected ? c.sidebarActiveBg : c.sidebarTextActive.withValues(alpha: 0.06);

      if (box.maxWidth < 150) {
        // Rail: avatar opens account settings, expand icon sits right under it.
        return Column(mainAxisSize: MainAxisSize.min, children: [
          Tooltip(
            message: 'Account · $name',
            child: Material(
              color: Colors.transparent,
              shape: CircleBorder(side: BorderSide(color: border, width: selected ? 2 : 1)),
              child: InkWell(customBorder: const CircleBorder(), onTap: onOpen, child: Padding(padding: const EdgeInsets.all(2), child: avatar)),
            ),
          ),
          if (onToggleCollapse != null) ...[
            const SizedBox(height: Gsp.sp2),
            ShellCollapseButton(
              collapsed: collapsed,
              onTap: onToggleCollapse!,
              width: 40,
              height: 36,
            ),
          ],
        ]);
      }

      return Row(children: [
        Expanded(
          child: Tooltip(
            message: 'Account',
            waitDuration: GMotion.slow,
            child: Material(
              color: fill,
              shape: RoundedRectangleBorder(borderRadius: Gr.card, side: BorderSide(color: border)),
              child: InkWell(
                borderRadius: Gr.card,
                onTap: onOpen,
                child: Padding(
                  padding: const EdgeInsets.all(Gsp.sp3),
                  child: Row(children: [
                    avatar,
                    const SizedBox(width: Gsp.sp3),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        Text(name, style: GText.body2Bold(c.sidebarTextActive), maxLines: 1, overflow: TextOverflow.ellipsis),
                        Text('${shellRoleTitle(role)} · $branch', style: GText.caption(c.sidebarText), maxLines: 1, overflow: TextOverflow.ellipsis),
                      ]),
                    ),
                    Icon(GIcons.profile, size: GIconSize.sm, color: selected ? c.sidebarActiveLine : c.sidebarText),
                  ]),
                ),
              ),
            ),
          ),
        ),
        if (onToggleCollapse != null) ...[
          const SizedBox(width: Gsp.sp2),
          ShellCollapseButton(
            collapsed: collapsed,
            onTap: onToggleCollapse!,
            width: 44,
            height: 62,
          ),
        ],
      ]);
    });
  }
}

/// Collapse / expand toggle beside the sidebar user card: the shared gmwf_ui [GSidebarToggle].
class ShellCollapseButton extends StatelessWidget {
  const ShellCollapseButton({
    super.key,
    required this.collapsed,
    required this.onTap,
    required this.width,
    required this.height,
  });

  final bool collapsed;
  final VoidCallback onTap;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) =>
      GSidebarToggle(collapsed: collapsed, onTap: onTap, width: width, height: height);
}

String shellRoleTitle(String role) => role
    .split(RegExp(r'[\s_]+'))
    .where((p) => p.isNotEmpty)
    .map((p) => p.length <= 3 && p == 'ceo' ? 'CEO' : p == 'hq' ? 'HQ' : '${p[0].toUpperCase()}${p.substring(1)}')
    .join(' ');

// ── Profile menu ────────────────────────────────────────────────────────────

enum _ShellProfileAction { photo, settings, simulator, integrity, support, logout }

class ShellProfileMenu extends StatelessWidget {
  const ShellProfileMenu({
    super.key,
    required this.name,
    required this.role,
    required this.version,
    required this.photoUrl,
    required this.onSettings,
    required this.onSupport,
    required this.onLogout,
    this.onRoleSimulator,
    this.onDataIntegrity,
    this.onEditPhoto,
  });

  final String name;
  final String role;
  final String version;
  final String photoUrl;
  final VoidCallback? onEditPhoto;
  final VoidCallback onSettings;
  final VoidCallback onSupport;
  final VoidCallback onLogout;
  final VoidCallback? onRoleSimulator;
  final VoidCallback? onDataIntegrity;

  @override
  Widget build(BuildContext context) {
    PopupMenuItem<_ShellProfileAction> item(GComfortColors c, _ShellProfileAction v, IconData icon, String label, {bool danger = false}) => PopupMenuItem(
          value: v,
          child: Row(children: [
            Icon(icon, size: GIconSize.md, color: danger ? c.danger : c.textSecondary),
            const SizedBox(width: Gsp.sp3),
            Text(label, style: GText.body2(danger ? c.danger : c.textPrimary)),
          ]),
        );

    return PopupMenuButton<_ShellProfileAction>(
      tooltip: 'Account',
      position: PopupMenuPosition.under,
      offset: const Offset(0, Gsp.sp2),
      onSelected: (a) => switch (a) {
        _ShellProfileAction.photo => onEditPhoto?.call(),
        _ShellProfileAction.settings => onSettings(),
        _ShellProfileAction.simulator => onRoleSimulator?.call(),
        _ShellProfileAction.integrity => onDataIntegrity?.call(),
        _ShellProfileAction.support => onSupport(),
        _ShellProfileAction.logout => onLogout(),
      },
      itemBuilder: (context) {
        // The menu's own context, so its colours follow the theme it is shown in.
        final c = context.comfort;
        return [
        PopupMenuItem<_ShellProfileAction>(
          enabled: false,
          child: Row(children: [
            ShellAvatar(name: name, photoUrl: photoUrl, size: 40),
            const SizedBox(width: Gsp.sp3),
            Flexible(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(name, style: GText.body2Bold(c.textPrimary), maxLines: 1, overflow: TextOverflow.ellipsis),
                Text('${shellRoleTitle(role)} · v$version', style: GText.caption(c.textMuted)),
              ]),
            ),
          ]),
        ),
        const PopupMenuDivider(),
        if (onEditPhoto != null) item(c, _ShellProfileAction.photo, GIcons.profile, 'Profile photo'),
        item(c, _ShellProfileAction.settings, GIcons.profile, 'Account'),
        if (onRoleSimulator != null) item(c, _ShellProfileAction.simulator, GIcons.visibility, 'Role simulator'),
        if (onDataIntegrity != null) item(c, _ShellProfileAction.integrity, GIcons.shield, 'Data integrity'),
        item(c, _ShellProfileAction.support, GIcons.info, 'Support'),
        const PopupMenuDivider(),
        const PopupMenuItem(value: _ShellProfileAction.logout, child: GmwfLogoutMenuRow()),
      ];
      },
      child: Padding(
        padding: const EdgeInsets.all(Gsp.sp1),
        child: ShellAvatar(name: name, photoUrl: photoUrl, size: 34),
      ),
    );
  }
}

// ── Whole frame ─────────────────────────────────────────────────────────────

/// The executive dashboard's frame for a module that runs as its own login (School
/// principal, teachers, …): same sidebar, profile card + collapse tile at the foot, same
/// top bar (title, search, extra controls, dark mode, notifications, profile menu).
/// Desktop = sidebar, tablet = rail, phone = drawer, exactly like HomeShell.
class DashboardFrame extends StatefulWidget {
  const DashboardFrame({
    super.key,
    required this.header,
    required this.items,
    required this.selectedId,
    required this.onSelect,
    required this.title,
    required this.subtitle,
    required this.userName,
    required this.role,
    required this.branchLabel,
    required this.version,
    required this.onAccount,
    required this.onLogout,
    required this.onSupport,
    required this.body,
    this.photoUrl = '',
    this.accountSelected = false,
    this.onEditPhoto,
    this.actions = const [],
    this.phoneActions,
    this.searchHint = 'Search',
    this.onSearchSubmitted,
    this.notifications,
  });

  final Widget header;
  final List<GNavItem> items;
  final String? selectedId;
  final ValueChanged<String> onSelect;
  final String title;
  final String subtitle;
  final String userName;
  final String role;
  final String branchLabel;
  final String version;
  final String photoUrl;
  final bool accountSelected;
  final VoidCallback onAccount;
  final VoidCallback onLogout;
  final VoidCallback onSupport;
  final VoidCallback? onEditPhoto;

  /// Controls shown before dark mode (branch picker, sync state …).
  final List<Widget> actions;

  /// Phones: shown beside the search box on the second row.
  final Widget? phoneActions;
  final String searchHint;
  final ValueChanged<String>? onSearchSubmitted;

  /// The notifications bell, when this role has one.
  final Widget? notifications;
  final Widget body;

  /// Name and photo of the signed-in account, read the way the dashboard reads them.
  static ({String name, String photo}) activeUser({String fallbackName = 'User'}) {
    final d = Map<String, dynamic>.from(LocalStorageService.getActiveUserData());
    final photo = (d['profileImage'] ?? d['profilePictureUrl'] ?? d['photoUrl'] ?? '').toString();
    return (name: resolveUserDisplayName(d, fallback: fallbackName), photo: photo);
  }

  @override
  State<DashboardFrame> createState() => _DashboardFrameState();
}

class _DashboardFrameState extends State<DashboardFrame> {
  bool? _collapsedOverride;
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final w = GBreakpoint.widthOf(context);
    final drawerMode = w < GBreakpoint.mobile;
    final collapsed = _collapsedOverride ?? w < GBreakpoint.desktop;
    final dark = UserThemeService.isDarkMode();

    Widget sidebar({required bool inDrawer}) => AppSidebar(
          items: widget.items,
          selectedId: widget.selectedId,
          expandedWidth: 268,
          header: widget.header,
          collapsed: inDrawer ? false : collapsed,
          footer: ShellUserCard(
            name: widget.userName,
            role: widget.role,
            branch: widget.branchLabel,
            photoUrl: widget.photoUrl,
            selected: widget.accountSelected,
            collapsed: inDrawer ? false : collapsed,
            onToggleCollapse: inDrawer ? null : () => setState(() => _collapsedOverride = !collapsed),
            onOpen: () {
              // Close the drawer itself: never pop (an open page takes a pop as "close me").
              if (inDrawer) _scaffoldKey.currentState?.closeDrawer();
              widget.onAccount();
            },
          ),
          onSelect: (id) {
            if (inDrawer) _scaffoldKey.currentState?.closeDrawer();
            widget.onSelect(id);
          },
        );

    final actions = <Widget>[
      if (w >= 600) ...widget.actions,
      IconButton(
        tooltip: dark ? 'Light mode' : 'Dark mode',
        onPressed: () => UserThemeService.toggleDarkMode(),
        icon: Icon(dark ? GIcons.lightMode : GIcons.darkMode, color: c.textSecondary),
      ),
      if (widget.notifications != null) widget.notifications!,
      const SizedBox(width: Gsp.sp1),
      ShellProfileMenu(
        name: widget.userName,
        role: widget.role,
        version: widget.version,
        photoUrl: widget.photoUrl,
        onEditPhoto: widget.onEditPhoto,
        onSettings: widget.onAccount,
        onSupport: widget.onSupport,
        onLogout: widget.onLogout,
      ),
    ];

    final page = Column(children: [
      ShellTopBar(
        title: widget.title,
        subtitle: widget.subtitle,
        menuTooltip: 'Menu',
        onMenu: drawerMode ? () => _scaffoldKey.currentState?.openDrawer() : null,
        searchCtrl: _searchCtrl,
        onSearch: (_) {},
        searchHint: widget.searchHint,
        onSearchSubmitted: widget.onSearchSubmitted == null
            ? null
            : (q) {
                widget.onSearchSubmitted!(q);
                _searchCtrl.clear();
              },
        compactSearch: w < 900,
        actions: actions,
        belowActions: w < 600
            ? (widget.phoneActions ??
                (widget.actions.isEmpty
                    ? null
                    : SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: widget.actions))))
            : null,
      ),
      Expanded(child: widget.body),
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
      body: Row(children: [sidebar(inDrawer: false), Expanded(child: page)]),
    );
  }
}