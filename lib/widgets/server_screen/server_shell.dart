// lib/widgets/server_screen/server_shell.dart
//
// Pieces of the LAN server screen (redesign 2026-12-09). The frame itself is the shared
// DashboardFrame (lib/pages/home/shell_chrome.dart, user: "exactly like the dashboard");
// this file gives its sidebar items and top-bar controls. Colours come only from the signed-in user's theme
// (context.comfort); there is no separate server theme any more.

import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notifications
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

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

// ── Sidebar items (for the shared DashboardFrame) ───────────────────────────

/// The server screen's sidebar items, built for `DashboardFrame` (user, 2026-12-09: the
/// server screen looks exactly like the dashboard). Sections with pages are drop-down groups.
class ServerNav {
  ServerNav._();

  static String idOf(ServerSection s, int page) => s.pages.isEmpty ? s.name : '${s.name}:$page';

  /// Section + page of a sidebar id.
  static (ServerSection, int) parse(String id) {
    final parts = id.split(':');
    final s = ServerSection.values.firstWhere((x) => x.name == parts.first, orElse: () => ServerSection.overview);
    return (s, parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0);
  }

  /// First section / page whose name contains [query] (top-bar search), or null.
  static (ServerSection, int)? find(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return null;
    for (final s in ServerSection.values) {
      for (final (i, (label, _)) in s.pages.indexed) {
        if (label.toLowerCase().contains(q)) return (s, i);
      }
      if (s.label.toLowerCase().contains(q)) return (s, 0);
    }
    return null;
  }

  static List<GNavItem> items({int deskCount = 0, int logWarnings = 0, int unknownPins = 0}) {
    GNavItem item(ServerSection s, {int? badge}) {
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

    return [
      const GNavItem.section('Today'),
      // User, 2026-12-09: these three as boxes side by side; their pages open below.
      GNavItem.tiles('today', [
        item(ServerSection.overview),
        item(ServerSection.desks, badge: deskCount > 0 ? deskCount : null),
        item(ServerSection.attendance),
      ]),
      const GNavItem.section('Server'),
      item(ServerSection.network),
      item(ServerSection.records),
      item(ServerSection.log, badge: logWarnings > 0 ? logWarnings : null),
      item(ServerSection.settings),
    ];
  }
}

// ── Top-bar controls (DashboardFrame `actions`) ─────────────────────────────

/// Running / stopped + the address desks use, in one pill. The menu copies the address and
/// starts / stops the server. Red with "Two servers" while another server is heard.
class ServerStatusPill extends StatelessWidget {
  const ServerStatusPill({super.key, required this.isRunning, required this.address, required this.onToggle, this.alert});

  final bool isRunning;
  final String address;
  final VoidCallback? onToggle;
  final String? alert;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final tone = alert != null ? c.danger : (isRunning ? c.success : c.warning);
    final bg = alert != null ? c.dangerBg : (isRunning ? c.successBg : c.warningBg);
    final text = alert ?? (isRunning ? 'Server running' : 'Server stopped');
    return PopupMenuButton<int>(
      tooltip: 'Server: $address',
      position: PopupMenuPosition.under,
      onSelected: (v) {
        if (v == 0) {
          Clipboard.setData(ClipboardData(text: address));
          toast.AppToast.fromSnackBar(SnackBar(content: Text('Server address $address copied'), duration: const Duration(seconds: 2)));
        } else {
          onToggle?.call();
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(value: 0, child: Row(children: [const Icon(GIcons.copy, size: 18), const SizedBox(width: Gsp.sp2), Text('Copy address $address')])),
        PopupMenuItem(
          value: 1,
          enabled: onToggle != null,
          child: Row(children: [
            Icon(isRunning ? GIcons.pause : GIcons.play, size: 18, color: isRunning ? c.danger : c.brand),
            const SizedBox(width: Gsp.sp2),
            Text(isRunning ? 'Stop server' : 'Start server', style: TextStyle(color: isRunning ? c.danger : c.brand)),
          ]),
        ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
        decoration: BoxDecoration(color: bg, borderRadius: Gr.button, border: Border.all(color: tone.withValues(alpha: alert != null ? 1 : 0.4))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (alert != null)
            Icon(GIcons.warning, size: 16, color: tone)
          else
            Container(width: 8, height: 8, decoration: BoxDecoration(color: tone, shape: BoxShape.circle)),
          const SizedBox(width: Gsp.sp2),
          Text(text, style: GText.label(alert != null ? tone : c.textPrimary)),
          const SizedBox(width: Gsp.sp2),
          Text(address, style: GFonts.mono(size: 12, color: c.textSecondary)),
          const SizedBox(width: Gsp.sp1),
          Icon(GIcons.chevronDown, size: 16, color: c.textSecondary),
        ]),
      ),
    );
  }
}

/// Branch (+ camp) of this server; opens Server location. Amber when it needs a look.
class ServerBranchChip extends StatelessWidget {
  const ServerBranchChip({super.key, required this.label, required this.warning, required this.onTap});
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

/// "More ▾": the upload queue, send uploads now, check desks. The upload count itself is
/// NOT shown in the top bar (user, 2026-12-09: the Windows status bar already shows it).
class ServerMoreMenu extends StatelessWidget {
  const ServerMoreMenu({
    super.key,
    required this.queueSize,
    required this.onOpenQueue,
    required this.onSendNow,
    required this.onCheckDesks,
    this.isSyncing = false,
    this.isCatchingUp = false,
  });

  final int queueSize;
  final VoidCallback onOpenQueue;

  /// Null = disabled (offline).
  final VoidCallback? onSendNow;

  /// Null = disabled (server stopped).
  final VoidCallback? onCheckDesks;
  final bool isSyncing;
  final bool isCatchingUp;

  @override
  Widget build(BuildContext context) {
    return GmwfMenuButton<int>(
      items: [
        GmwfMenuItem(0, queueSize > 0 ? 'Upload queue ($queueSize)…' : 'Upload queue…', icon: GIcons.queue),
        GmwfMenuItem(1, 'Send uploads now', icon: GIcons.upload, enabled: !isSyncing && onSendNow != null),
        GmwfMenuItem(2, 'Check desks', icon: GIcons.sync, enabled: !isCatchingUp && onCheckDesks != null),
      ],
      onSelected: (v) => switch (v) {
        0 => onOpenQueue(),
        1 => onSendNow?.call(),
        _ => onCheckDesks?.call(),
      },
    );
  }
}
