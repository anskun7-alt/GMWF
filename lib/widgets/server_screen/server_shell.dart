// lib/widgets/server_screen/server_shell.dart
//
// Frame of the LAN server screen (redesign 2026-12-09, user: "does not match the whole
// app"): the app's own sidebar (gmwf_ui AppSidebar, like the home shell) and a top bar
// in the home-shell style. Colours come only from the signed-in user's theme
// (context.comfort); there is no separate server theme any more.

import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notifications
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../gmwf_logout.dart';
import '../gmwf_menu_button.dart';

/// The seven parts of the server screen (12 menu items before 2026-12-09).
enum ServerSection { overview, desks, attendance, network, records, log, settings }

extension ServerSectionText on ServerSection {
  String get label => switch (this) {
        ServerSection.overview => 'Overview',
        ServerSection.desks => 'Desks & staff',
        ServerSection.attendance => 'Attendance devices',
        ServerSection.network => 'Network',
        ServerSection.records => 'Saved records',
        ServerSection.log => 'Activity log',
        ServerSection.settings => 'Settings',
      };

  String get blurb => switch (this) {
        ServerSection.overview => 'How this server is doing right now',
        ServerSection.desks => 'Desks linked to this server and who is signed in',
        ServerSection.attendance => 'Fingerprint machines and the service that reads them',
        ServerSection.network => 'This server on the local network, and the other server PCs',
        ServerSection.records => 'Records saved on this server, by day (read only)',
        ServerSection.log => 'What this server did since it started',
        ServerSection.settings => 'Look, server location and stock tools',
      };

  IconData get icon => switch (this) {
        ServerSection.overview => GIcons.dashboard,
        ServerSection.desks => GIcons.desktop,
        ServerSection.attendance => GIcons.fingerprint,
        ServerSection.network => GIcons.network,
        ServerSection.records => GIcons.layers,
        ServerSection.log => GIcons.history,
        ServerSection.settings => GIcons.settings,
      };
}

/// Pages inside a section. Shown as a drop-down group in the sidebar, like the dashboard's
/// sidebar (user, 2026-12-09: no tabs on top).
extension ServerSectionPages on ServerSection {
  List<(String, IconData)> get pages => switch (this) {
        ServerSection.desks => const [
            ('Desks', GIcons.desktop),
            ('Staff', GIcons.users),
            ('By department', GIcons.layers),
            ('Other LAN devices', GIcons.network),
          ],
        ServerSection.attendance => const [
            ('Devices', GIcons.fingerprint),
            ('PINs', GIcons.users),
            ('Punches', GIcons.history),
            ('Sending', GIcons.sync),
            ('Reader service', GIcons.cpu),
            ('Setup guide', GIcons.info),
          ],
        ServerSection.network => const [('This server', GIcons.server), ('Server PCs', GIcons.layers)],
        _ => const [],
      };
}

// ── Sidebar ─────────────────────────────────────────────────────────────────

class ServerSidebar extends StatelessWidget {
  const ServerSidebar({
    super.key,
    required this.selected,
    required this.page,
    required this.onSelect,
    required this.branchLabel,
    required this.version,
    required this.isRunning,
    required this.serverAddress,
    required this.onToggleServer,
    this.deskCount = 0,
    this.logWarnings = 0,
    this.unknownPins = 0,
    this.alert,
    this.collapsed = false,
    this.onToggleCollapsed,
  });

  final ServerSection selected;

  /// Page inside [selected] (0 when the section has no pages).
  final int page;
  final void Function(ServerSection section, int page) onSelect;
  final String branchLabel;
  final String version;
  final bool isRunning;
  final String serverAddress;
  final VoidCallback? onToggleServer;
  final int deskCount;
  final int logWarnings;
  final int unknownPins;

  /// Short problem shown in red on the status card (e.g. another server on the network).
  final String? alert;
  final bool collapsed;
  final VoidCallback? onToggleCollapsed;

  static String idOf(ServerSection s, int page) => s.pages.isEmpty ? s.name : '${s.name}:$page';

  GNavItem _item(ServerSection s, {int? badge}) {
    final pages = s.pages;
    if (pages.isEmpty) return GNavItem(id: s.name, label: s.label, icon: s.icon, badge: badge);
    return GNavItem(id: '${s.name}:group', label: s.label, icon: s.icon, badge: badge, children: [
      for (final (i, (label, icon)) in pages.indexed)
        GNavItem(
          id: idOf(s, i),
          label: label,
          icon: icon,
          badge: s == ServerSection.attendance && i == 1 && unknownPins > 0 ? unknownPins : null,
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return AppSidebar(
      collapsed: collapsed,
      onToggleCollapsed: onToggleCollapsed,
      expandedWidth: 256,
      selectedId: idOf(selected, page),
      onSelect: (id) {
        final parts = id.split(':');
        final s = ServerSection.values.firstWhere((x) => x.name == parts.first, orElse: () => ServerSection.overview);
        onSelect(s, parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0);
      },
      header: AppSidebarHeader(brand: GBrand.gmwf, title: 'GMWF Server', subtitle: branchLabel, version: version),
      items: [
        const GNavItem.section('Today'),
        _item(ServerSection.overview),
        _item(ServerSection.desks, badge: deskCount > 0 ? deskCount : null),
        _item(ServerSection.attendance),
        const GNavItem.section('Server'),
        _item(ServerSection.network),
        _item(ServerSection.records),
        _item(ServerSection.log, badge: logWarnings > 0 ? logWarnings : null),
        _item(ServerSection.settings),
      ],
      footer: _ServerStatusCard(
        isRunning: isRunning,
        address: serverAddress,
        onToggle: onToggleServer,
        compact: collapsed,
        alert: alert,
      ),
    );
  }
}

/// Foot of the sidebar: running / stopped, the address desks use, Start / Stop, and in red
/// any problem the server has right now (another server on the network).
class _ServerStatusCard extends StatelessWidget {
  const _ServerStatusCard({required this.isRunning, required this.address, required this.onToggle, required this.compact, this.alert});

  final String? alert;
  final bool isRunning;
  final String address;
  final VoidCallback? onToggle;
  final bool compact;

  void _copy() {
    Clipboard.setData(ClipboardData(text: address));
    toast.AppToast.fromSnackBar(SnackBar(content: Text('Server address $address copied'), duration: const Duration(seconds: 2)));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final tone = alert != null ? c.danger : (isRunning ? c.success : c.warning);
    final label = isRunning ? 'Stop server' : 'Start server';
    final icon = isRunning ? GIcons.pause : GIcons.play;
    if (compact) {
      return Tooltip(
        message: '${alert ?? (isRunning ? 'Server running' : 'Server stopped')} · $label',
        child: IconButton.filled(
          onPressed: onToggle,
          style: IconButton.styleFrom(backgroundColor: isRunning ? c.danger : c.brand, foregroundColor: c.onBrand),
          icon: Icon(icon, size: 18),
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: alert != null ? c.danger.withValues(alpha: 0.18) : c.sidebarTextActive.withValues(alpha: 0.06),
        borderRadius: Gr.card,
        border: Border.all(color: alert != null ? c.danger : c.sidebarBorder, width: alert != null ? 1.5 : 1),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        if (alert != null) ...[
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(GIcons.warning, size: 16, color: c.danger),
            const SizedBox(width: Gsp.sp2),
            Expanded(child: Text(alert!, style: GText.body2Bold(c.sidebarTextActive))),
          ]),
          const SizedBox(height: Gsp.sp2),
        ],
        Row(children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: tone, shape: BoxShape.circle)),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Text(isRunning ? 'Server running' : 'Server stopped',
                style: GText.body2Bold(c.sidebarTextActive), maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ]),
        const SizedBox(height: Gsp.sp1),
        Tooltip(
          message: 'Copy the address desks use',
          child: InkWell(
            onTap: _copy,
            borderRadius: Gr.button,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Gsp.sp1),
              child: Row(children: [
                Expanded(child: Text(address, style: GFonts.mono(size: 12, color: c.sidebarText), maxLines: 1, overflow: TextOverflow.ellipsis)),
                Icon(GIcons.copy, size: 14, color: c.sidebarText),
              ]),
            ),
          ),
        ),
        const SizedBox(height: Gsp.sp2),
        FilledButton.icon(
          onPressed: onToggle,
          style: FilledButton.styleFrom(
            backgroundColor: isRunning ? c.danger : c.brand,
            foregroundColor: c.onBrand,
            minimumSize: const Size(0, 36),
          ),
          icon: Icon(icon, size: 16),
          label: Text(label),
        ),
      ]),
    );
  }
}

// ── Top bar ─────────────────────────────────────────────────────────────────

class ServerTopBar extends StatelessWidget {
  const ServerTopBar({
    super.key,
    required this.title,
    required this.subtitle,
    required this.branchLabel,
    required this.onBranchTap,
    required this.queueSize,
    required this.isOnline,
    required this.onOpenQueue,
    required this.onSendNow,
    required this.onCheckDesks,
    required this.onLogout,
    this.branchWarning,
    this.isSyncing = false,
    this.isCatchingUp = false,
    this.onMenu,
  });

  final String title;
  final String subtitle;
  final String branchLabel;
  final String? branchWarning;
  final VoidCallback onBranchTap;
  final int queueSize;
  final bool isOnline;
  final bool isSyncing;
  final bool isCatchingUp;
  final VoidCallback onOpenQueue;

  /// Null = disabled (offline).
  final VoidCallback? onSendNow;

  /// Null = disabled (server stopped).
  final VoidCallback? onCheckDesks;
  final VoidCallback onLogout;

  /// Opens the menu drawer on narrow windows.
  final VoidCallback? onMenu;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      decoration: BoxDecoration(color: c.surface, border: Border(bottom: BorderSide(color: c.border))),
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp4, Gsp.sp3),
      child: LayoutBuilder(builder: (context, box) {
        final wide = box.maxWidth >= 1180;
        final mid = box.maxWidth >= 760;
        final busySpin = SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand));
        final actions = <Widget>[
          _BranchChip(label: branchLabel, warning: branchWarning, onTap: onBranchTap),
          _UploadsPill(queueSize: queueSize, isOnline: isOnline, onTap: onOpenQueue),
          if (wide) ...[
            OutlinedButton.icon(
              onPressed: isSyncing ? null : onSendNow,
              icon: isSyncing ? busySpin : const Icon(GIcons.upload, size: 16),
              label: const Text('Send uploads now'),
            ),
            OutlinedButton.icon(
              onPressed: isCatchingUp ? null : onCheckDesks,
              icon: isCatchingUp ? busySpin : const Icon(GIcons.sync, size: 16),
              label: const Text('Check desks'),
            ),
          ] else
            GmwfMenuButton<int>(
              items: [
                GmwfMenuItem(0, 'Send uploads now', icon: GIcons.upload, enabled: !isSyncing && onSendNow != null),
                GmwfMenuItem(1, 'Check desks', icon: GIcons.sync, enabled: !isCatchingUp && onCheckDesks != null),
              ],
              onSelected: (v) => v == 0 ? onSendNow?.call() : onCheckDesks?.call(),
            ),
          GmwfLogoutButton(onPressed: onLogout, compact: true),
        ];

        final head = Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          if (onMenu != null) ...[
            IconButton.outlined(tooltip: 'Menu', onPressed: onMenu, icon: Icon(GIcons.menu, color: c.textSecondary)),
            const SizedBox(width: Gsp.sp3),
          ],
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(title, style: GText.h3(c.textPrimary), maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(subtitle, style: GText.caption(c.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
            ]),
          ),
          if (mid) ...[
            const SizedBox(width: Gsp.sp3),
            Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: actions),
          ],
        ]);

        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          head,
          if (!mid) ...[
            const SizedBox(height: Gsp.sp2),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [for (final (i, a) in actions.indexed) ...[if (i > 0) const SizedBox(width: Gsp.sp2), a]]),
            ),
          ],
        ]);
      }),
    );
  }
}

/// Branch (+ camp) of this server; opens Server location. Amber when it needs a look.
class _BranchChip extends StatelessWidget {
  const _BranchChip({required this.label, required this.warning, required this.onTap});
  final String label;
  final String? warning;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final warn = warning != null;
    final fg = warn ? c.warning : c.textPrimary;
    return Tooltip(
      message: warning ?? 'Server location: $label (click to change the camp)',
      child: Material(
        color: warn ? c.warningBg : c.surfaceSunken,
        shape: RoundedRectangleBorder(borderRadius: Gr.button, side: BorderSide(color: warn ? c.warning : c.border)),
        child: InkWell(
          borderRadius: Gr.button,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(warn ? GIcons.warning : GIcons.location, size: 16, color: fg),
              const SizedBox(width: Gsp.sp2),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 200),
                child: Text(label, style: GText.label(fg), maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// "n waiting to upload" / "All uploaded" / "Offline · n waiting"; opens the upload queue.
class _UploadsPill extends StatelessWidget {
  const _UploadsPill({required this.queueSize, required this.isOnline, required this.onTap});
  final int queueSize;
  final bool isOnline;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final (tone, bg, icon, text) = !isOnline
        ? (c.danger, c.dangerBg, GIcons.cloudOff, queueSize > 0 ? 'Offline · $queueSize waiting' : 'Offline')
        : queueSize > 0
            ? (c.warning, c.warningBg, GIcons.upload, '$queueSize waiting to upload')
            : (c.success, c.successBg, GIcons.checkCircle, 'All uploaded');
    return Tooltip(
      message: 'Open the upload queue',
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(borderRadius: Gr.button, side: BorderSide(color: tone.withValues(alpha: 0.4))),
        child: InkWell(
          borderRadius: Gr.button,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 16, color: tone),
              const SizedBox(width: Gsp.sp2),
              Text(text, style: GText.label(tone)),
            ]),
          ),
        ),
      ),
    );
  }
}
