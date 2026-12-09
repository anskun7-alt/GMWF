// lib/services/desk_link_status.dart
//
// WHOSE side is offline, in plain words (user, 2026-12-05: "users always assume the
// server is down and never check their own PC"). One clear cause for the server-PC
// line and one for the internet line of the desk pill and the Connection & sync
// dialog, each with a short "What to check" list.
//
// Pure wording (tested in sandbox/desk_link_status_test.dart) plus a passive check
// of this PC's own network adapters (dart:io NetworkInterface.list). Nothing here
// pings, sends LAN messages, or touches Windows settings / firewall.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

enum LinkTone { good, busy, bad }

/// The server-PC (LAN) side.
enum LanCause {
  /// This PC does not use a LAN server (no line shown).
  notUsed,
  connected,
  catchingUp,
  sending,

  /// This PC has no network address at all: the problem is on THIS computer.
  noNetworkOnThisPc,

  /// Looking for the server PC (discovery / connecting).
  searching,

  /// This PC's network works, but the server PC does not answer.
  serverUnreachable,

  /// The server PC refused this PC (older app version).
  updateRequired,

  /// The server PC belongs to another branch than the one this PC is signed in to.
  otherBranch,
}

/// The internet / cloud side.
enum NetCause { noInternet, cloudLimit, uploading, allUploaded }

/// Text for one line: [label] ("Server PC:" / "This PC:" / "Internet:"), the short
/// pill text, the full sentence for the dialog, and what to check.
@immutable
class LinkText {
  const LinkText({
    required this.label,
    required this.short,
    required this.headline,
    required this.tone,
    this.check = const [],
  });

  final String label;
  final String short;
  final String headline;
  final LinkTone tone;
  final List<String> check;

  /// "Server PC: connected" — what the pill shows.
  String get pillText => '$label $short';
}

abstract final class DeskLinkStatus {
  static final _count = NumberFormat.decimalPattern('en_PK');
  static String count(int n) => _count.format(n);

  /// "45 s", "1 min 20 s", "12 min".
  static String duration(Duration d) {
    final s = d.inSeconds < 0 ? 0 : d.inSeconds;
    if (s < 60) return '$s s';
    final m = s ~/ 60;
    final r = s % 60;
    if (m >= 10 || r == 0) return '$m min';
    return '$m min $r s';
  }

  /// Picks the one server-side cause. Priority: a live link is fine whatever else
  /// the PC reports; then an old app; then "this PC has no network" (no search can
  /// succeed then); then searching; else the server PC is not answering.
  static LanCause lanCause({
    required bool usesLan,
    required bool linkAlive,
    required bool localNetworkUp,
    required bool searching,
    required bool versionRejected,
    bool branchRefused = false,
    bool behindServer = false,
    int unsent = 0,
  }) {
    if (!usesLan) return LanCause.notUsed;
    if (linkAlive) {
      if (behindServer) return LanCause.catchingUp;
      if (unsent > 0) return LanCause.sending;
      return LanCause.connected;
    }
    if (versionRejected) return LanCause.updateRequired;
    if (branchRefused) return LanCause.otherBranch;
    if (!localNetworkUp) return LanCause.noNetworkOnThisPc;
    if (searching) return LanCause.searching;
    return LanCause.serverUnreachable;
  }

  static LinkText lanText(
    LanCause cause, {
    String? serverAddress,
    Duration? searchingFor,
    int unsent = 0,
    int missing = 0,
  }) {
    final server = serverAddress == null || serverAddress.isEmpty ? 'the server PC' : 'the server PC ($serverAddress)';
    final unsentNote = unsent > 0 ? ' $unsent change(s) from this desk are kept here and sent when the link is back.' : '';
    switch (cause) {
      case LanCause.notUsed:
        return const LinkText(label: 'Server PC:', short: 'not used', headline: 'This PC does not use a server PC.', tone: LinkTone.good);
      case LanCause.connected:
        return LinkText(label: 'Server PC:', short: 'connected', headline: 'Connected to $server.', tone: LinkTone.good);
      case LanCause.catchingUp:
        return LinkText(
          label: 'Server PC:',
          short: 'connected · catching up ($missing)',
          headline: 'Connected to $server. Getting $missing token(s) this desk has not seen yet.',
          tone: LinkTone.busy,
        );
      case LanCause.sending:
        return LinkText(
          label: 'Server PC:',
          short: 'connected · sending $unsent',
          headline: 'Connected to $server. Sending $unsent change(s) from this desk.',
          tone: LinkTone.busy,
        );
      case LanCause.noNetworkOnThisPc:
        return LinkText(
          label: 'This PC:',
          short: 'not connected to the network',
          headline: 'This PC is not connected to the network — check this PC\'s cable / Wi-Fi. '
              'The problem is on this computer, not the server.$unsentNote',
          tone: LinkTone.bad,
          check: const [
            'Is the network cable plugged into THIS PC (or its Wi-Fi connected)?',
            'Do the small lights next to the cable socket blink?',
            'If another desk in the room still works, the problem is only this PC.',
            'You can keep working: everything is saved on this PC.',
          ],
        );
      case LanCause.searching:
        final dur = searchingFor == null ? '' : ' (${duration(searchingFor)})';
        return LinkText(
          label: 'Server PC:',
          short: 'looking for it…${searchingFor == null ? '' : ' ${duration(searchingFor)}'}',
          headline: 'Looking for the server PC…$dur This PC\'s network is working.$unsentNote',
          tone: LinkTone.busy,
          check: const [
            'Wait a moment: finding the server PC normally takes under a minute.',
            'If it keeps looking: is the server PC switched on, with the GMWF app open?',
            'Server settings lets you type the server PC\'s address.',
          ],
        );
      case LanCause.serverUnreachable:
        return LinkText(
          label: 'Server PC:',
          short: serverAddress == null || serverAddress.isEmpty ? 'can\'t reach it' : 'can\'t reach $serverAddress',
          headline: 'Can\'t reach $server — this PC\'s network is working; '
              'check that the server PC is on and the app is open there.$unsentNote',
          tone: LinkTone.bad,
          check: const [
            'Is the server PC switched on?',
            'Is the GMWF app open and signed in on the server PC?',
            'Is the server PC on the same network (cable / Wi-Fi) as this PC?',
            'Then press Reconnect.',
          ],
        );
      case LanCause.updateRequired:
        return LinkText(
          label: 'Server PC:',
          short: 'update this PC\'s app',
          headline: 'The server PC refused this PC because the app on THIS PC is older. Update the app on this PC.',
          tone: LinkTone.bad,
          check: const ['Install the latest GMWF app on this PC, then open it again.'],
        );
      case LanCause.otherBranch:
        return const LinkText(
          label: 'Server PC:',
          short: 'other branch',
          headline: 'The server PC here belongs to another branch, so it does not take this PC. '
              'This PC works through the internet under its own branch.',
          tone: LinkTone.bad,
          check: [
            'Is the right account signed in on this PC (check its branch)?',
            'If this PC belongs to this branch, ask an HQ Manager to correct the account\'s branch.',
          ],
        );
    }
  }

  static NetCause netCause({required bool online, required DateTime? limitUntil, required int pending}) {
    if (!online) return NetCause.noInternet;
    if (limitUntil != null) return NetCause.cloudLimit;
    if (pending > 0) return NetCause.uploading;
    return NetCause.allUploaded;
  }

  static LinkText netText(NetCause cause, {required int pending, DateTime? limitUntil, bool serverConnected = false}) {
    final n = count(pending);
    switch (cause) {
      case NetCause.noInternet:
        return LinkText(
          label: 'Internet:',
          short: pending > 0 ? 'none · $n waiting to upload' : 'none',
          headline: serverConnected
              ? 'Server connected · no internet (uploads wait). '
                  '${pending > 0 ? '$n item(s) wait on this PC and upload by themselves when the internet is back.' : 'Nothing is waiting to upload.'}'
              : 'This PC has no internet. '
                  '${pending > 0 ? '$n item(s) wait on this PC and upload by themselves when it is back.' : 'Nothing is waiting to upload.'}',
          tone: LinkTone.bad,
          check: [
            'Open any website on this PC to check its internet.',
            if (serverConnected) 'Patients and tokens still reach the server PC over the local network.',
          ],
        );
      case NetCause.cloudLimit:
        final at = limitUntil == null ? 'tomorrow' : DateFormat('h:mm a').format(limitUntil.toLocal());
        return LinkText(
          label: 'Internet:',
          short: 'working · cloud daily limit (until $at)',
          headline: 'The internet works, but the cloud\'s daily limit is reached. '
              'Uploads resume at $at${pending > 0 ? ' ($n waiting)' : ''}; all data is safe on this PC.',
          tone: LinkTone.bad,
          check: ['Nothing to fix here: uploads start again by themselves at $at.'],
        );
      case NetCause.uploading:
        return LinkText(
          label: 'Internet:',
          short: 'working · $n waiting to upload',
          headline: 'The internet works. $n item(s) are being uploaded to the cloud.',
          tone: LinkTone.busy,
        );
      case NetCause.allUploaded:
        return const LinkText(
          label: 'Internet:',
          short: 'working · all uploaded',
          headline: 'The internet works. Everything is uploaded.',
          tone: LinkTone.good,
        );
    }
  }
}

/// Whether THIS PC has any network address (passive: reads its own adapters).
///
/// No real (non-loopback, non-169.254 / fe80 self-assigned) address on any adapter
/// = no network on this PC. Virtual adapters (Hyper-V, VirtualBox, VMware, WSL,
/// Bluetooth) are ignored, because they keep an address with the cable unplugged.
/// Read at most every 5 s; the answer is cached between reads.
class LocalNetworkProbe {
  LocalNetworkProbe._();

  static bool _up = true; // optimistic until the first read
  static DateTime? _readAt;
  static bool _reading = false;

  static bool get isUp {
    _refreshIfOld();
    return _up;
  }

  static final _virtual = RegExp(r'vethernet|virtualbox|vmware|hyper-v|wsl|bluetooth|loopback|vpn|tap-|tun', caseSensitive: false);

  /// True when [addresses] (adapter name → addresses) include a real network address.
  static bool hasRealAddress(Map<String, List<InternetAddress>> addresses) {
    for (final e in addresses.entries) {
      if (_virtual.hasMatch(e.key)) continue;
      for (final a in e.value) {
        if (a.isLoopback) continue;
        if (a.type == InternetAddressType.IPv4) {
          if (a.address.startsWith('169.254.')) continue; // self-assigned: no DHCP / no network
          return true;
        }
        if (a.type == InternetAddressType.IPv6) {
          if (a.isLinkLocal) continue;
          return true;
        }
      }
    }
    return false;
  }

  static void _refreshIfOld() {
    if (kIsWeb || _reading) return;
    final at = _readAt;
    if (at != null && DateTime.now().difference(at).inSeconds < 5) return;
    _reading = true;
    unawaited(() async {
      try {
        final list = await NetworkInterface.list(includeLoopback: false, includeLinkLocal: true)
            .timeout(const Duration(seconds: 3));
        _up = hasRealAddress({for (final i in list) i.name: i.addresses});
      } catch (_) {
        // Unknown: keep the last answer rather than blame this PC.
      } finally {
        _readAt = DateTime.now();
        _reading = false;
      }
    }());
  }
}

/// How long this desk has been looking for the server PC (null when not looking).
abstract final class ServerSearchClock {
  static DateTime? _since;

  /// Call on every refresh with whether the desk is looking now.
  static Duration? update(bool searching, {DateTime? now}) {
    final t = now ?? DateTime.now();
    if (!searching) {
      _since = null;
      return null;
    }
    _since ??= t;
    return t.difference(_since!);
  }

  /// For tests.
  static void reset() => _since = null;
}