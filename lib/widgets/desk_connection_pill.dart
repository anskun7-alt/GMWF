// lib/widgets/desk_connection_pill.dart
//
// One connection pill for the desk header (Hybrid, Dispensar, Receptionist…),
// replacing three separate chips (local server, internet, cloud queue) and the
// version chip. Line 1 is the server PC (LAN), line 2 the internet / cloud, each
// labelled ("Server PC:" / "This PC:" / "Internet:") with its own icon and colour,
// so staff can tell WHOSE side is offline (user, 2026-12-05). The wording comes from
// DeskLinkStatus (lib/services/desk_link_status.dart). Tapping it opens the
// Connection & sync panel with the same wording, a "What to check" list and the
// repair tools that used to sit in the ⋮ menu (force upload, queue doctor, server
// settings).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../realtime/connection_manager.dart';
import '../realtime/realtime_manager.dart';
import '../services/cloud/cloud_db.dart';
import '../services/desk_link_status.dart';
import '../services/hidden_force_uploader.dart';
import '../services/local_storage_service.dart';
import '../services/quota_service.dart';
import 'lan_server_config_dialog.dart';
import 'queue_doctor_dialog.dart';

/// A snapshot of the desk's connection, recomputed every 2 s and on queue changes.
class _DeskState {
  _DeskState({required this.status, required this.isOnline});

  final ConnectionStatus? status;
  final bool isOnline;

  final rm = RealtimeManager();

  bool get hasLan => status != null;
  bool get lanConnected => rm.isLinkAlive;
  bool get lanSearching => hasLan && !lanConnected && (status!.isSearching || status!.isConnecting);
  int get unsent => rm.unsentCount;
  int get missing => RealtimeManager.unconfirmedTokensNotifier.value;

  int get cloudPending => Hive.isBoxOpen(LocalStorageService.syncBox) ? Hive.box(LocalStorageService.syncBox).length : 0;
  DateTime? get pausedUntil => QuotaService.dailyResetPauseUntil;

  String? get serverIp => status?.ip ?? rm.serverIp;

  String? get serverAddress {
    final ip = serverIp;
    return ip == null ? null : '$ip:${status?.port ?? rm.port}';
  }

  late final LanCause lanCause = DeskLinkStatus.lanCause(
    usesLan: hasLan,
    linkAlive: lanConnected,
    localNetworkUp: LocalNetworkProbe.isUp,
    searching: lanSearching,
    versionRejected: RealtimeManager.versionRejectedNotifier.value != null,
    branchRefused: RealtimeManager.branchRefusedNotifier.value != null,
    behindServer: rm.isBehindServer && missing > 0,
    unsent: unsent,
  );

  late final LinkText lan = DeskLinkStatus.lanText(
    lanCause,
    serverAddress: serverIp,
    searchingFor: ServerSearchClock.update(lanCause == LanCause.searching),
    unsent: unsent,
    missing: missing,
  );

  late final LinkText cloud = DeskLinkStatus.netText(
    DeskLinkStatus.netCause(online: isOnline, limitUntil: pausedUntil, pending: cloudPending),
    pending: cloudPending,
    limitUntil: pausedUntil,
    serverConnected: hasLan && lanConnected,
  );

  LinkTone get worst {
    final tones = [if (hasLan) lan.tone, cloud.tone];
    return tones.contains(LinkTone.bad) ? LinkTone.bad : (tones.contains(LinkTone.busy) ? LinkTone.busy : LinkTone.good);
  }

  /// Icon for the server line: a struck-out PC when THIS PC has no network.
  IconData get lanIcon => switch (lanCause) {
        LanCause.noNetworkOnThisPc => Icons.desktop_access_disabled_rounded,
        LanCause.serverUnreachable => Icons.dns_rounded,
        _ => Icons.lan_rounded,
      };

  IconData get netIcon => isOnline ? (pausedUntil != null ? Icons.cloud_off_rounded : Icons.wifi_rounded) : Icons.wifi_off_rounded;

  static String count(int n) => NumberFormat.decimalPattern('en_PK').format(n);
}

Color _toneColor(GComfortColors c, LinkTone t) => switch (t) {
      LinkTone.good => c.success,
      LinkTone.busy => c.warning,
      LinkTone.bad => c.danger,
    };

/// Rebuilds [builder] every 2 s and whenever the cloud queue or quota changes.
class _Live extends StatelessWidget {
  const _Live({required this.builder});
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) {
    final Listenable queue = Hive.isBoxOpen(LocalStorageService.syncBox)
        ? DebouncedBoxListenable.shared(Hive.box(LocalStorageService.syncBox))
        : const _NoChange();
    return StreamBuilder<int>(
      stream: Stream<int>.periodic(const Duration(seconds: 2), (i) => i),
      builder: (context, _) => ListenableBuilder(
        listenable: Listenable.merge([QuotaService.isQuotaExhaustedNotifier, queue]),
        builder: (context, _) => builder(context),
      ),
    );
  }
}

/// A Listenable that never fires (the sync box is not open yet).
class _NoChange implements Listenable {
  const _NoChange();
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}

class DeskConnectionPill extends StatelessWidget {
  const DeskConnectionPill({
    super.key,
    required this.isDark,
    required this.isOnline,
    this.connectionStatus,
    this.onRetryConnection,
    this.onForceSync,
    this.isSyncing = false,
    this.compact = false,
    this.dense = false,
  });

  final bool isDark;
  final bool isOnline;
  final ConnectionStatus? connectionStatus;
  final VoidCallback? onRetryConnection;
  final VoidCallback? onForceSync;
  final bool isSyncing;

  /// Phones: a dot and the waiting count only.
  final bool compact;

  /// Tablets: one line.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return _Live(builder: (context) {
      final s = _DeskState(status: connectionStatus, isOnline: isOnline);
      final lan = s.lan;
      final cloud = s.cloud;
      final c = context.comfort;
      final dot = _toneColor(c, s.worst);
      final muted = c.textSecondary;
      final strong = c.textPrimary;

      final searching = s.lanCause == LanCause.searching;
      final indicator = SizedBox(
        width: 10,
        height: 10,
        child: searching
            ? CircularProgressIndicator(strokeWidth: 2, color: dot)
            : DecoratedBox(decoration: BoxDecoration(shape: BoxShape.circle, color: dot)),
      );

      // Internet: always visible as an icon (green online, red offline / cloud limit).
      final net = Icon(s.netIcon, size: 14, color: _toneColor(c, cloud.tone == LinkTone.busy ? LinkTone.good : cloud.tone));

      // One labelled line: icon + "Server PC:" / "Internet:" + state, in the line's colour.
      Widget line(IconData icon, LinkText t, {required bool primary}) {
        final color = t.tone == LinkTone.good ? (primary ? strong : muted) : _toneColor(c, t.tone);
        return Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: primary ? 13 : 11, color: _toneColor(c, t.tone)),
          const SizedBox(width: 4),
          Flexible(
            child: Text.rich(
              TextSpan(children: [
                TextSpan(text: '${t.label} ', style: TextStyle(fontWeight: FontWeight.w500, color: muted)),
                TextSpan(text: t.short, style: TextStyle(fontWeight: primary ? FontWeight.w700 : FontWeight.w600, color: color)),
              ]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: primary ? 12 : 10.5),
            ),
          ),
        ]);
      }

      final Widget content;
      if (compact) {
        content = Row(mainAxisSize: MainAxisSize.min, children: [
          indicator,
          const SizedBox(width: 6),
          if (s.hasLan) ...[
            Icon(s.lanIcon, size: 14, color: _toneColor(c, lan.tone)),
            const SizedBox(width: 4),
          ],
          net,
          if (s.cloudPending > 0) ...[
            const SizedBox(width: 6),
            Text('${s.cloudPending}', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: strong)),
          ],
        ]);
      } else {
        content = Row(mainAxisSize: MainAxisSize.min, children: [
          indicator,
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: dense ? 240 : 320),
            child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (s.hasLan) line(s.lanIcon, lan, primary: true) else line(s.netIcon, cloud, primary: true),
              if (s.hasLan && !dense) line(s.netIcon, cloud, primary: false),
            ]),
          ),
          // Narrow (one line): never hide the internet / cloud state; icon + count.
          if (s.hasLan && dense) ...[
            const SizedBox(width: 8),
            net,
            if (s.cloudPending > 0) ...[
              const SizedBox(width: 3),
              Text(_DeskState.count(s.cloudPending),
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: _toneColor(c, cloud.tone))),
            ],
          ],
          const SizedBox(width: 6),
          Icon(Icons.expand_more_rounded, size: 16, color: muted),
        ]);
      }

      return Semantics(
        button: true,
        label: 'Connection and sync. ${s.hasLan ? '${lan.pillText}. ' : ''}${cloud.pillText}',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => DeskSyncPanel.show(
              context,
              isOnline: isOnline,
              connectionStatus: connectionStatus,
              onRetryConnection: onRetryConnection,
              onForceSync: onForceSync,
            ),
            child: Container(
              constraints: const BoxConstraints(minHeight: 40),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: c.surfaceSunken,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.border),
              ),
              child: content,
            ),
          ),
        ),
      );
    });
  }
}

/// The Connection & sync panel: server PC, internet / cloud, and the repair tools.
abstract final class DeskSyncPanel {
  static Future<void> show(
    BuildContext context, {
    required bool isOnline,
    ConnectionStatus? connectionStatus,
    VoidCallback? onRetryConnection,
    VoidCallback? onForceSync,
  }) {
    return showDialog<void>(
      context: context,
      builder: (ctx) {
        final tk = ctx.comfort;
        final strong = tk.textPrimary;
        final muted = tk.textSecondary;
        final rule = tk.border;
        final accent = tk.brand;

        Widget section(String title, IconData icon, LinkText state, List<String> lines, List<Widget> actions) {
          final tone = _toneColor(tk, state.tone);
          return Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: state.tone == LinkTone.good ? rule : tone.withValues(alpha: 0.45)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                  child: Icon(icon, size: 16, color: tone),
                ),
                const SizedBox(width: 8),
                Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: strong)),
                const Spacer(),
                Flexible(
                  flex: 3,
                  child: Text(state.short,
                      textAlign: TextAlign.end,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: state.tone == LinkTone.good ? strong : tone)),
                ),
              ]),
              const SizedBox(height: 8),
              Text(state.headline, style: TextStyle(fontSize: 12.5, height: 1.4, fontWeight: FontWeight.w600, color: strong)),
              if (state.check.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('What to check', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: strong)),
                for (final (i, l) in state.check.indexed) ...[
                  const SizedBox(height: 3),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 18, child: Text('${i + 1}.', style: TextStyle(fontSize: 12, color: muted))),
                    Expanded(child: Text(l, style: TextStyle(fontSize: 12, height: 1.35, color: muted))),
                  ]),
                ],
              ],
              for (final l in lines) ...[
                const SizedBox(height: 4),
                Text(l, style: TextStyle(fontSize: 12, color: muted)),
              ],
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, children: actions),
              ],
            ]),
          );
        }

        Widget action(String label, IconData icon, VoidCallback? onTap) => OutlinedButton.icon(
              onPressed: onTap,
              style: OutlinedButton.styleFrom(
                foregroundColor: accent,
                side: BorderSide(color: rule),
                visualDensity: VisualDensity.compact,
                textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
              icon: Icon(icon, size: 16),
              label: Text(label),
            );

        final time = DateFormat('h:mm a');
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              // Header (offboard_dialog shell).
              Container(
                padding: const EdgeInsetsDirectional.fromSTEB(18, 12, 8, 12),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: rule))),
                child: Row(children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: tk.brandSoft, borderRadius: BorderRadius.circular(8)),
                    child: Icon(Icons.cloud_sync_rounded, size: 18, color: accent),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text('Connection & sync', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: strong))),
                  IconButton(
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.of(ctx).pop(),
                    icon: Icon(Icons.close_rounded, size: 20, color: muted),
                  ),
                ]),
              ),
              Flexible(
              child: _Live(builder: (context) {
                final s = _DeskState(status: connectionStatus, isOnline: isOnline);
                return SingleChildScrollView(padding: const EdgeInsets.fromLTRB(18, 14, 18, 14), child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (s.hasLan) ...[
                    section(
                      s.lanCause == LanCause.noNetworkOnThisPc ? 'This PC' : 'Server PC',
                      s.lanIcon,
                      s.lan,
                      [
                        if (s.serverAddress != null) 'Server PC address: ${s.serverAddress}',
                        s.unsent > 0 ? '${s.unsent} change(s) on this desk not yet confirmed by the server PC.' : 'Everything on this desk is confirmed by the server PC.',
                      ],
                      [
                        if (!s.lanConnected && onRetryConnection != null) action('Reconnect', Icons.refresh_rounded, onRetryConnection),
                        action('Server settings', Icons.settings_ethernet_rounded, () => LanServerConfigDialog.show(ctx)),
                      ],
                    ),
                    const SizedBox(height: 10),
                  ],
                  section(
                    'Internet & cloud',
                    s.netIcon,
                    s.cloud,
                    [
                      if (CloudDb.lastSuccessAt.value != null) 'Last upload: ${time.format(CloudDb.lastSuccessAt.value!)}',
                      'Cloud writes from this device today: ${QuotaService.dailyWriteCount}',
                    ],
                    [
                      action('Upload everything now', Icons.cloud_upload_outlined, () {
                        if (onForceSync != null) {
                          onForceSync();
                        } else {
                          unawaited(HiddenForceUploader.instance.runSilentForceUpload());
                        }
                      }),
                      action('Queue doctor', Icons.medical_services_outlined, () => QueueDoctorDialog.show(ctx)),
                    ],
                  ),
                ]));
              }),
              ),
            ]),
          ),
        );
      },
    );
  }
}
