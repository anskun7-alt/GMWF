// lib/pages/dispensary/dispensar/dispensar_screen.dart

import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:gmwf/design/components/flushbar_compat.dart';

import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/branch_desk_settings.dart';
import 'package:gmwf/services/stock/medicine_name_gate.dart';
import 'package:gmwf/services/sync_service.dart';
import 'package:gmwf/services/auth_service.dart';
import 'package:gmwf/realtime/connection_manager.dart';
import 'package:gmwf/realtime/realtime_manager.dart';
import 'package:gmwf/realtime/realtime_events.dart';
import 'package:gmwf/services/camp_session_service.dart';
import 'package:gmwf/widgets/clock_skew_warning_banner.dart';
import 'package:gmwf/widgets/gmwf_app_bar.dart';
import 'package:gmwf/widgets/update_dialog_widget.dart';
import 'package:gmwf/utils/notification_deduper.dart';
import 'package:gmwf/utils/formatters.dart';
import '../user_settings_dialog.dart';
import 'inventory.dart';
import 'patient_form.dart';
import 'patient_list.dart';
import 'dispense_queue.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/widgets/patient_audit_history_dialog.dart';
import '../widgets/connection_status_same.dart';
import '../widgets/desk_theme.dart';

class DispensarScreen extends StatefulWidget {
  final String branchId;
  final String? dispenserId;
  final String? dispenserName;
  final bool isEmbedded;
  /// Whether to show the compact top toolbar (Inventory + user settings) when
  /// [isEmbedded] is true. Set to false when the host (e.g. Hybrid Desk)
  /// already provides Stock & Inventory and user settings.
  final bool showEmbeddedToolbar;

  /// Hybrid "Pharmacy" tab: no UI, only the dispenser's realtime work (writing
  /// prescriptions/entries/dispense events locally, keeping the open patient fresh,
  /// "Prescription ready" popups). The host shows the dispense form itself.
  /// Restock requests are left to the host (the Hybrid desk already listens).
  final bool headless;

  /// Headless only: the patient open in the host's dispense form.
  final Map<String, dynamic>? selectedEntry;

  /// Headless only: that patient was updated (new prescription) or dispensed
  /// elsewhere (null).
  final ValueChanged<Map<String, dynamic>?>? onSelectedEntryChanged;

  const DispensarScreen({
    super.key,
    required this.branchId,
    this.dispenserId,
    this.dispenserName,
    this.isEmbedded = false,
    this.showEmbeddedToolbar = true,
    this.headless = false,
    this.selectedEntry,
    this.onSelectedEntryChanged,
  });

  @override
  State<DispensarScreen> createState() => _DispensarScreenState();
}

class _DispensarScreenState extends State<DispensarScreen> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  StreamSubscription<List<ConnectivityResult>>? _connSub;
  StreamSubscription<Map<String, dynamic>>? _realtimeSub;
  StreamSubscription<ConnectionStatus>? _connectionSub;
  final List<StreamSubscription> _inventoryLiveSubs = [];

  bool _online = true;
  bool _isSyncing = false;
  bool _isLoggingOut = false;
  bool _showingForm = false;

  ConnectionStatus _connectionStatus = ConnectionManager().status;

  String? _dispenserName;
  String? _branchName;
  bool _loadingBranch = true;

  Map<String, dynamic>? _selectedQueueEntry;
  bool _isDispenseBusy = false;

  // [BUG-13] Remove function returned by addReconnectListener
  VoidCallback? _removeReconnectListener;

  // [BUG-12] Debounce + guard for reconnect-triggered sync
  Timer? _syncDebounce;
  bool _reconnectSyncing = false;

  // Debounce rapid catch-up setState storms on dispenser screen
  Timer? _refreshDebounce;
  void _scheduleRefresh() {
    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(const Duration(milliseconds: 100), () {
      if (mounted) setState(() {});
    });
  }

  Color get _teal => context.comfort.brand;

  StreamSubscription? _restockSub;
  List<Map<String, dynamic>> _pendingRestockAlerts = [];

  @override
  void initState() {
    super.initState();
    BranchDeskSettings.revision.addListener(_onDeskSettingsChanged);
    _dispenserName = _resolveInitialDispenserName();
    if (widget.headless) _selectedQueueEntry = widget.selectedEntry;
    LocalStorageService.ensureDoctorBoxesOpen();
    if (!widget.isEmbedded) {
      SyncService().start(widget.branchId, moduleScope: 'dispensary');
    }
    if (!widget.headless) {
      _listenConnectivity();
    }
    _startLiveInventoryListener();
    // Embedded (Hybrid desk): the host owns restock requests and this screen hides
    // its banner, so a second Firestore listener would only cost reads and CPU.
    if (!widget.isEmbedded) {
      _listenPendingRestockRequests();
    }

    // [FIX-USERNAME] Load/refresh name and start ConnectionManager with it.
    _fetchDispenserName();
    _loadBranchName();

    _connectionStatus = ConnectionManager().status;
    _connectionSub = ConnectionManager().statusStream.listen((status) {
      // The status is only shown in the standalone app bar; skip repeats and embedded rebuilds.
      final changed = !status.sameAs(_connectionStatus);
      _connectionStatus = status;
      if (mounted && changed && !widget.isEmbedded) setState(() {});
      // [BUG-12] Debounce: only trigger sync after 300 ms of stable connection
      if (status.isConnected && !widget.isEmbedded) {
        _syncDebounce?.cancel();
        _syncDebounce = Timer(const Duration(milliseconds: 300), _syncOnReconnect);
      }
    });

    // [BUG-13] Register via listener list — safe alongside DoctorScreen
    if (!widget.isEmbedded) {
      _removeReconnectListener = ConnectionManager().addReconnectListener(_syncOnReconnect);
    }

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!widget.isEmbedded) {
        _startBackgroundSync();
        if (mounted) UpdateDialogWidget.showUpdateDialogIfNeeded(context);
      }
    });

    _realtimeSub = RealtimeManager().messageStream.listen(_handleRealtimeMessage);
  }

  @override
  void didUpdateWidget(DispensarScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.headless) _selectedQueueEntry = widget.selectedEntry;
    if (widget.dispenserName != null &&
        widget.dispenserName!.trim().isNotEmpty &&
        widget.dispenserName != oldWidget.dispenserName) {
      final newName = widget.dispenserName!.trim();
      setState(() {
        _dispenserName = newName;
      });
      RealtimeManager().updateUsername(newName);
    }
  }

  /// Synchronously resolve the dispenser's name on widget initialization so the UI
  /// immediately renders with a known username instead of showing "Loading...".
  String _resolveInitialDispenserName() {
    if (widget.dispenserName != null &&
        widget.dispenserName!.trim().isNotEmpty &&
        widget.dispenserName!.trim().toLowerCase() != 'loading...') {
      return widget.dispenserName!.trim();
    }
    final uid = widget.dispenserId ?? FirebaseAuth.instance.currentUser?.uid;
    if (uid != null && uid.isNotEmpty) {
      final local = LocalStorageService.getLocalUserByUid(uid);
      if (local != null) {
        final n = resolveUserDisplayName(local);
        if (n.isNotEmpty && n != 'User' && n != 'Dispenser') return n;
      }
    }
    final activeData = LocalStorageService.getActiveUserData();
    if (activeData.isNotEmpty) {
      final n = resolveUserDisplayName(activeData);
      if (n.isNotEmpty && n != 'User' && n != 'Dispenser') return n;
    }
    final activeName = LocalStorageService.getActiveUsername();
    if (activeName.isNotEmpty && activeName != 'Admin' && activeName != 'User') {
      return activeName;
    }
    final email = FirebaseAuth.instance.currentUser?.email;
    if (email != null && email.contains('@')) {
      return email.split('@').first;
    }
    return widget.dispenserName?.trim().isNotEmpty == true
        ? widget.dispenserName!.trim()
        : 'Dispenser';
  }

  void _startLiveInventoryListener() {
    for (final s in _inventoryLiveSubs) {
      s.cancel();
    }
    _inventoryLiveSubs.clear();
    // Pure Local/LAN Architecture: inventory updates are received reactively via LAN events and Hive
  }

  // [FIX-USERNAME] Resolve dispenser name then start/update connection with it.
  Future<void> _fetchDispenserName() async {
    bool isInvalid(String? s) {
      if (s == null) return true;
      final t = s.trim().toLowerCase();
      return t.isEmpty || t == 'dispenser' || t == 'user' || t == 'null' || t.startsWith('loading');
    }

    String? resolvedName = !isInvalid(_dispenserName) ? _dispenserName : null;

    // 1. Try local cache if not yet resolved or placeholder
    final uid = widget.dispenserId ?? FirebaseAuth.instance.currentUser?.uid;
    if (resolvedName == null) {
      if (uid != null && uid.isNotEmpty) {
        final local = LocalStorageService.getLocalUserByUid(uid);
        if (local != null) {
          final n = resolveUserDisplayName(local);
          if (!isInvalid(n)) {
            resolvedName = n;
          }
        }
      }
    }

    // 2. Check active app_settings cache
    if (resolvedName == null) {
      final activeData = LocalStorageService.getActiveUserData();
      if (activeData.isNotEmpty) {
        final n = resolveUserDisplayName(activeData);
        if (!isInvalid(n)) {
          resolvedName = n;
        }
      }
    }

    // 3. Fall back to active username or email prefix
    if (resolvedName == null) {
      final activeUser = LocalStorageService.getActiveUsername();
      if (!isInvalid(activeUser) && activeUser != 'Admin') {
        resolvedName = activeUser;
      } else {
        final email = FirebaseAuth.instance.currentUser?.email;
        if (email != null && email.contains('@')) {
          resolvedName = email.split('@').first;
        }
      }
    }

    // Fall back to widget dispenserName if available
    if (widget.dispenserName != null && !isInvalid(widget.dispenserName)) {
      resolvedName ??= widget.dispenserName!.trim();
    }

    resolvedName ??= 'Dispenser';

    // Update state only with a valid resolved name (never overwrite with loading!)
    if (mounted && resolvedName != _dispenserName && !isInvalid(resolvedName)) {
      setState(() => _dispenserName = resolvedName);
    }

    // 4. Start connection with whatever name we have so far.
    if (!widget.isEmbedded) {
      ConnectionManager().start(
        role:     'dispenser',
        branchId: widget.branchId,
        username: resolvedName,
      );
      RealtimeManager().updateUsername(resolvedName);
    }

    // 5. Fetch from Firestore for the authoritative display name if available online.
    if (uid != null && uid.isNotEmpty) {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('users')
            .doc(uid)
            .get()
            .timeout(const Duration(seconds: 3));
        if (doc.exists && doc.data() != null) {
          final firestoreName = resolveUserDisplayName(doc.data());
          if (!isInvalid(firestoreName) && firestoreName != _dispenserName) {
            if (mounted) setState(() => _dispenserName = firestoreName);
            if (!widget.isEmbedded) {
              RealtimeManager().updateUsername(firestoreName);
            }
          }
        }
      } catch (e) {
        debugPrint('[Dispenser] Could not fetch dispenser name from Firestore: $e');
      }
    }
  }

  // FIX-SYNC-2: Upload first, then let triggerUpload() decide whether it is
  // safe to download. Do NOT call downloadTodayTokens() directly here —
  // that would pull stale Firestore data before pending items are uploaded.
  Future<void> _syncOnReconnect() async {
    if (!mounted || _reconnectSyncing) return;
    _reconnectSyncing = true;
    try {
      if (RealtimeManager().isConnected) {
        await RealtimeManager().forceFlushAndCatchUp();
        debugPrint('[Dispenser] ✅ Requested catchup from LAN Server on reconnect');
        return;
      }
      // triggerUpload() handles upload → conditional download in the right order
      await SyncService().triggerUpload();
      if (mounted) setState(() {});
      debugPrint('[Dispenser] ✅ Synced on reconnect');
    } catch (e) {
      debugPrint('[Dispenser] Reconnect sync failed: $e');
    } finally {
      _reconnectSyncing = false;
    }
  }

  Future<void> _startBackgroundSync() async {
    try {
      await LocalStorageService.downloadInventory(widget.branchId);
      await SyncService().initialFullDownload(widget.branchId);
    } catch (e) {
      debugPrint('Background sync error: $e');
    }
  }

  void _handleRealtimeMessage(Map<String, dynamic> event) {
    final type = event['event_type'] as String?;
    final rawData = event['data'];
    final data = (rawData is Map) ? Map<String, dynamic>.from(rawData) : Map<String, dynamic>.from(event);
    if (type == null || data.isEmpty) return;

    final senderId = event['_clientId']?.toString() ?? '';
    final myId = RealtimeManager().clientId;
    if (senderId.isNotEmpty && myId != null && senderId == myId) return;

    final serial = (data['serial'] ?? data['id'])?.toString().trim();
    final branch = (data['branchId'] ?? event['branchId'] ?? event['_senderBranch'] ?? '')
        .toString().toLowerCase().trim();

    if (branch.isNotEmpty &&
        branch != 'all' &&
        branch != 'default' &&
        widget.branchId.isNotEmpty &&
        widget.branchId.toLowerCase().trim() != 'all' &&
        widget.branchId.toLowerCase().trim() != 'default' &&
        !CampSessionService.areBranchesMatching(branch, widget.branchId)) {
      return;
    }

    // ── Handle INVENTORY events (no patient serial) ───────────────────────────
    if (type == RealtimeEvents.saveStockItem || type == 'save_stock_item' || type == 'medicine_registered' ||
        type == 'inventory_stock_sync' || type == 'stock_moves' || type == 'stock_snapshot' || type == 'stock_details') {
      _scheduleRefresh();
      return;
    } else if (type == RealtimeEvents.deleteStockItem || type == 'delete_stock_item') {
      // The router hides the batch in its own pool (stock book); only refresh here.
      _scheduleRefresh();
      return;
    } else if (type == RealtimeEvents.restockRequest || type == 'restock_request') {
      final medName = (data['medicineName'] ?? data['name'] ?? 'Medicine').toString();
      final currentQty = data['currentQty'] ?? data['quantity'] ?? 'low';
      final doctor = (data['requestedBy'] ?? 'Doctor').toString();
      final notes = (data['notes'] ?? '').toString();
      final reqId = data['id']?.toString() ?? 'restock_${DateTime.now().millisecondsSinceEpoch}';

      // Kept on this PC too, so it survives the cloud list refresh and a restart.
      if (!LocalStorageService.isLocalRequestDecided(reqId)) {
        unawaited(LocalStorageService.saveRestockRequest(widget.branchId, {...data, 'id': reqId, 'status': data['status'] ?? 'pending'}));
      }
      final exists = _pendingRestockAlerts.any((r) => r['id'] == reqId || (r['medicineName'] == medName && r['status'] == 'pending'));
      if (!exists) {
        _pendingRestockAlerts.insert(0, {
          'id': reqId,
          'medicineName': medName,
          'currentQty': currentQty,
          'requestedBy': doctor,
          'notes': notes,
          'status': 'pending',
        });
      }
      if (mounted) setState(() {});

      // In the Hybrid Desk restock requests are shown only in Stock & Inventory.
      if (mounted && !widget.isEmbedded) {
        AppToast.hideCurrent();
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: context.comfort.onBrand, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'RESTOCK ALERT: ${_restockShown(medName)}',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: context.comfort.onBrand),
                      ),
                      Text(
                        '$doctor reported low stock (Current: $currentQty). Please restock soon!${notes.isNotEmpty ? ' ($notes)' : ''}',
                        style: TextStyle(fontSize: 12, color: context.comfort.onBrand.withValues(alpha: 0.85)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            backgroundColor: context.comfort.danger,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 8),
            action: SnackBarAction(
              label: 'OPEN THIS MEDICINE',
              textColor: context.comfort.onBrand,
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => InventoryPage(
                      branchId: widget.branchId,
                      isDispenser: true,
                      initialSearch: _restockSearch(medName),
                    ),
                  ),
                );
              },
            ),
          ),
        );
      }
      return;
    }

    if (serial == null) return;

    final isReplay = event['_serverPush'] == true ||
        event['_resent'] == true ||
        event['isCatchUp'] == true ||
        event['_isReplay'] == true ||
        data['_serverPush'] == true ||
        data['_resent'] == true ||
        data['isCatchUp'] == true ||
        data['_isReplay'] == true;

    final today = CampSessionService.resolveShiftAndDateKey().dateKey;
    final itemDateKey = (data['dateKey'] ?? event['dateKey'])?.toString().trim();
    final parts = serial.contains('-') ? serial.split('-') : <String>[];
    final serialDk = (parts.isNotEmpty && parts[0].toUpperCase() == 'X')
        ? (parts.length > 1 ? parts[1] : '')
        : (parts.isNotEmpty ? parts[0] : '');
    final isToday = (itemDateKey == null || itemDateKey.isEmpty || itemDateKey == today) &&
        (serialDk.length != 6 || serialDk == today);

    final hasMultiCamps = CampSessionService.hasCampsForBranch(widget.branchId);
    final activeCamp = CampSessionService.getActiveCamp(widget.branchId);
    final matchesActiveCamp = (!hasMultiCamps || activeCamp == null || activeCamp.isEmpty || activeCamp == 'all')
        ? true
        : CampSessionService.matchesCamp(
            selectedCamp: activeCamp,
            dispensaryId: data['dispensaryId']?.toString(),
            campId: data['campId']?.toString(),
            dispensaryTag: data['dispensaryTag']?.toString(),
            serial: serial,
          );

    if (type == RealtimeEvents.savePrescription || type == 'prescription_created') {
      LocalStorageService.saveLocalPrescription(data);

      dynamic entry;
      dynamic actualKey;
      final cleanSerial = serial.trim();
      final normBranch = widget.branchId.toLowerCase().trim();
      final normSerial = cleanSerial.toLowerCase();
      final upperSerial = cleanSerial.toUpperCase();
      final box = Hive.box(LocalStorageService.entriesBox);
      if (cleanSerial.isNotEmpty) {
        for (final k in [
          '$normBranch-$cleanSerial',
          '$normBranch-$upperSerial',
          '$normBranch-$normSerial',
          cleanSerial,
          upperSerial,
          normSerial
        ]) {
          if (box.containsKey(k)) {
            actualKey = k;
            entry = box.get(k);
            break;
          }
        }
      }
      // An older snapshot (LAN catch-up / replay) must not replace the doctor's later edit.
      // Older, or without medicines while the stored copy has them (mayReplacePrescription).
      final isStale = entry is Map && !LocalStorageService.mayReplacePrescription(data, entry['prescription']);
      if (cleanSerial.isNotEmpty && !isStale) {
        final updated = (entry != null && entry is Map)
            ? Map<String, dynamic>.from(entry)
            : <String, dynamic>{
                'branchId': normBranch,
                'serial': upperSerial,
                'tokenNumber': upperSerial,
                'dateKey': data['dateKey'] ?? DateTime.now().toIso8601String().substring(0, 10),
                'createdAt': data['createdAt'] ?? DateTime.now().toIso8601String(),
              };

        updated['status'] = 'completed';
        updated['completedAt'] = data['completedAt'] ?? DateTime.now().toIso8601String();
        updated['prescription'] = LocalStorageService.prescriptionForEmbedding(data);
        updated['prescriptionId'] = data['id'] ?? cleanSerial;
        // From the unwrapped copy: `prescriptions ?? medicines` took an empty list over a
        // filled one, and a replay wrapper keeps the medicines nested.
        final pMeds = [
          updated['prescription']['medicines'],
          updated['prescription']['prescriptions'],
          data['medicines'],
          data['prescriptions'],
        ].firstWhere((v) => v is List && v.isNotEmpty, orElse: () => null);
        if (pMeds is List && pMeds.isNotEmpty) {
          updated['prescriptions'] = pMeds;
          updated['medicines'] = pMeds;
        }
        if (data['patientName'] != null) updated['patientName'] = data['patientName'];
        if (data['name'] != null) updated['name'] = data['name'];
        if (data['patientCnic'] != null) updated['patientCnic'] = data['patientCnic'];
        if (data['cnic'] != null) updated['cnic'] = data['cnic'];
        if (data['doctorName'] != null) updated['doctorName'] = data['doctorName'];
        if (data['doctorId'] != null) updated['doctorId'] = data['doctorId'];
        if (data['daysOfMedicine'] != null) updated['daysOfMedicine'] = data['daysOfMedicine'];
        if (data['dispenseStatus'] != null) updated['dispenseStatus'] = data['dispenseStatus'];
        if (data['campId'] != null) updated['campId'] = data['campId'];
        if (data['dispensaryTag'] != null) updated['dispensaryTag'] = data['dispensaryTag'];

        // A replayed/stale prescription event must never bring a dispensed token back
        // to "waiting" (the first key found may be an old duplicate copy).
        final variantKeys = {'$normBranch-$cleanSerial', '$normBranch-$upperSerial', '$normBranch-$normSerial', cleanSerial, upperSerial, normSerial};
        DispenseQueue.keepDispensedState(updated, variantKeys.map(box.get));

        // Write the found key and the canonical key; only refresh other variants that
        // already exist (creating new duplicate keys let stale copies resurface).
        final writeKey = actualKey ?? '$normBranch-$upperSerial';
        box.put(writeKey, updated);
        if ('$normBranch-$upperSerial' != writeKey) box.put('$normBranch-$upperSerial', updated);
        final lowerKey = '$normBranch-$normSerial';
        if (lowerKey != writeKey && lowerKey != '$normBranch-$upperSerial' && box.containsKey(lowerKey)) {
          box.put(lowerKey, updated);
        }

        final curSelectedSerial = (_selectedQueueEntry?['serial'] ?? _selectedQueueEntry?['id'] ?? '').toString();
        if (CampSessionService.isSameSerial(cleanSerial, curSelectedSerial, widget.branchId)) {
          // Same token, new prescription: keep the serial as the list knows it, so the open
          // patient is never taken for a different (or missing) one (2026-12-18).
          final open = <String, dynamic>{...updated, 'serial': curSelectedSerial};
          if (mounted) {
            setState(() {
              _selectedQueueEntry = open;
            });
          } else {
            _selectedQueueEntry = open;
          }
          if (widget.headless) widget.onSelectedEntryChanged?.call(open);
        }
      }
      _scheduleRefresh();

      final entryMap = (entry is Map) ? entry : null;
      final isAlreadyDispensed = (entryMap?['dispenseStatus'] ?? data['dispenseStatus']) == 'dispensed';

      final rawTime = data['completedAt'] ?? data['createdAt'] ?? data['timestamp'];
      final dt = rawTime != null ? DateTime.tryParse(rawTime.toString()) : null;
      final isRecent = dt == null || DateTime.now().difference(dt).inMinutes <= 3;

      // Hybrid Desk: the Dispenser tab badge shows waiting patients instead of a popup each;
      // the Pharmacy tab (headless engine) shows the popup like the standalone Dispenser.
      if ((!widget.isEmbedded || widget.headless) && !isReplay && isToday && !isAlreadyDispensed && isRecent && matchesActiveCamp) {
        if (NotificationDeduper.shouldShow('dispenser_presc_${widget.branchId}_$serial', window: const Duration(minutes: 5))) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              Flushbar(
                message: '💊 Prescription ready for #$serial',
                backgroundColor: context.comfort.info,
                duration: const Duration(seconds: 5),
              ).show(context);
            }
          });
        }
      }

    } else if (type == RealtimeEvents.saveEntry || type == 'token_created') {
      // [BUG-14] Use saveEntryLocal for proper sanitisation
      LocalStorageService.saveEntryLocal(widget.branchId, serial, data);
      _scheduleRefresh();

      final status = (data['status'] ?? 'waiting').toString().toLowerCase();
      final isWaiting = status == 'waiting';
      final isAlreadyDispensed = data['dispenseStatus'] == 'dispensed';

      final rawTime = data['createdAt'] ?? data['timestamp'];
      final dt = rawTime != null ? DateTime.tryParse(rawTime.toString()) : null;
      final isRecent = dt == null || DateTime.now().difference(dt).inMinutes <= 3;

      if (!widget.isEmbedded && !isReplay && isToday && isWaiting && !isAlreadyDispensed && isRecent && matchesActiveCamp) {
        if (NotificationDeduper.shouldShow('dispenser_token_${widget.branchId}_$serial', window: const Duration(minutes: 5))) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              Flushbar(
                message: '🎟️ New token: #$serial',
                backgroundColor: context.comfort.success,
                duration: const Duration(seconds: 4),
              ).show(context);
            }
          });
        }
      }

    } else if (type == 'dispense_completed') {
      LocalStorageService.updateDispenseStatus(widget.branchId, serial, 'dispensed', receivedViaLan: true);
      final cleanSerial = serial.trim();
      final normBranch = widget.branchId.toLowerCase().trim();
      final normSerial = cleanSerial.toLowerCase();
      final upperSerial = cleanSerial.toUpperCase();
      if (Hive.isBoxOpen(LocalStorageService.entriesBox)) {
        final box = Hive.box(LocalStorageService.entriesBox);
        for (final k in [
          '$normBranch-$cleanSerial',
          '$normBranch-$upperSerial',
          '$normBranch-$normSerial',
          cleanSerial,
          upperSerial,
          normSerial
        ]) {
          final entry = box.get(k);
          if (entry != null && entry is Map) {
            final updated = Map<String, dynamic>.from(entry);
            updated['dispenseStatus'] = 'dispensed';
            updated['status'] = 'completed';
            box.put(k, updated);
          }
        }
      }
      final curSerial = (_selectedQueueEntry?['serial'] ?? _selectedQueueEntry?['id'] ?? '').toString();
      if (CampSessionService.isSameSerial(upperSerial, curSerial, widget.branchId) && mounted) {
        setState(() {
          _selectedQueueEntry = null;
          _showingForm = false;
        });
        if (widget.headless) widget.onSelectedEntryChanged?.call(null);
      }
      _scheduleRefresh();
    }
  }

  static final Map<String, String> _cachedBranchNames = {};

  Future<void> _loadBranchName() async {
    if (widget.branchId.isEmpty) {
      if (mounted) {
        setState(() { _branchName = 'Free Dispensary'; _loadingBranch = false; });
      }
      return;
    }
    if (_cachedBranchNames.containsKey(widget.branchId)) {
      if (mounted) {
        setState(() {
          _branchName = _cachedBranchNames[widget.branchId];
          _loadingBranch = false;
        });
      }
      return;
    }
    try {
      final doc = await FirebaseFirestore.instance.collection('branches').doc(widget.branchId).get(const GetOptions(source: Source.cache));
      final name = doc.data()?['name'] ?? 'Free Dispensary';
      _cachedBranchNames[widget.branchId] = name;
      if (mounted) setState(() { _branchName = name; _loadingBranch = false; });
    } catch (_) {
      if (mounted) setState(() { _branchName = 'Free Dispensary'; _loadingBranch = false; });
    }
  }

  void _listenConnectivity() {
    _connSub = Connectivity().onConnectivityChanged.listen((results) async {
      final isOnline = results.any((r) => r != ConnectivityResult.none);
      if (_online != isOnline && mounted) {
        setState(() => _online = isOnline);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            Flushbar(
              message: isOnline ? 'Internet restored — syncing...' : 'Offline (LAN still works)',
              backgroundColor: isOnline ? context.comfort.success : context.comfort.warning,
              duration: const Duration(seconds: 4),
            ).show(context);
          }
        });
        if (isOnline) {
          RealtimeManager().forceFlushAndCatchUp().ignore();
          if (!RealtimeManager().isConnected) {
            SyncService().triggerUpload().ignore();
          }
        }
      }
    });
  }

  Future<void> _forceSync() async {
    if (_isSyncing || !mounted) return;
    setState(() => _isSyncing = true);
    try {
      // 1. Force-flush LAN WebSocket outbox & request catch-up from LAN server
      await RealtimeManager().forceFlushAndCatchUp();

      // 2. If online and not connected to LAN server, sync pending and today records with cloud (server handles cloud sync when connected)
      if (_online && !RealtimeManager().isConnected) {
        await SyncService().syncTodayOnly(widget.branchId);
        await SyncService().triggerUpload();
      }
      if (mounted) setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Flushbar(
            message: _online ? 'Full sync completed (LAN & Cloud)' : 'LAN Sync completed (Outbox flushed)',
            backgroundColor: context.comfort.success,
            duration: const Duration(seconds: 4),
          ).show(context);
        }
      });
    } catch (e) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Flushbar(message: 'Sync failed: $e', backgroundColor: context.comfort.danger, duration: const Duration(seconds: 5)).show(context);
        }
      });
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  Future<void> _logout() async {
    if (_isLoggingOut) return;
    final confirm = await showLogoutDialog(context);
    if (confirm != true || !mounted) return;
    if (mounted) setState(() => _isLoggingOut = true);
    try { _connectionSub?.cancel(); _connSub?.cancel(); _realtimeSub?.cancel(); } catch (e, st) { logQuiet(e, st, 'dispensar_screen#1'); }
    ConnectionManager().stop().catchError((_) {});
    await AuthService().signOut();
    if (mounted) Navigator.pushNamedAndRemoveUntil(context, '/login', (r) => false);
  }

  PreferredSizeWidget _buildAppBar(bool isMobile) {
    return GmwfAppBar(
      isFloating: false,
      title: 'Dispensary – ${_dispenserName?.isNotEmpty == true ? _dispenserName! : (widget.dispenserName?.isNotEmpty == true ? widget.dispenserName! : 'Dispenser')}',
      subtitle: CampSessionService.getBranchAndCampDisplayName(
        branchName: _branchName ?? LocalStorageService.getBranchName(widget.branchId),
        branchId: widget.branchId,
        campId: CampSessionService.getActiveCamp(widget.branchId),
      ),
      onTitleLongPress: () => DispensaryUserSettingsDialog.show(
        context,
        branchId: widget.branchId,
        onUserUpdated: () {
          if (mounted) setState(() { _fetchDispenserName(); });
        },
      ),
      titleTooltip: 'Long press for Settings',
      connectionStatus: _connectionStatus,
      onRetryConnection: () => ConnectionManager().reconnectNow(),
      isOnline: _online,
      isSyncing: _isSyncing,
      onSync: _forceSync,
      onLogout: _logout,
      onInventory: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => InventoryPage(
            branchId: widget.branchId,
            isDispenser: true,
          ),
        ),
      ),
      onUserSettings: () => DispensaryUserSettingsDialog.show(
        context,
        branchId: widget.branchId,
        onUserUpdated: () {
          if (mounted) setState(() { _fetchDispenserName(); });
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (widget.headless) return const SizedBox.shrink();
    final isMobile = GBreakpoint.isMobile(context);

    return ValueListenableBuilder<Box>(
      valueListenable: Hive.box('app_settings').listenable(
        keys: ['is_dark_mode', 'theme_choice', 'visual_theme'],
      ),
      builder: (context, box, _) {
        final isDark = box.get('is_dark_mode', defaultValue: false) == true;

        final bgColor = Theme.of(context).scaffoldBackgroundColor;
        final bodyContent = DeskBackdrop(
          child: Column(
            children: [
              ClockSkewWarningBanner(branchId: widget.branchId),
              _buildRestockBanner(isDark),
              Expanded(
                child: isMobile ? _buildMobileLayout() : _buildDesktopLayout(),
              ),
            ],
          ),
        );

        // Embedded (executive shell): sync and logout live in the shell; keep
        // Inventory and the dispensary user settings, which exist only here.
        if (widget.isEmbedded) {
          if (!widget.showEmbeddedToolbar) return bodyContent;
          final fg = context.comfort.brand;
          return Column(children: [
            Material(
              color: context.comfort.surface,
              child: Container(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: context.comfort.border)),
                ),
                child: Row(children: [
                  const Spacer(),
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: fg),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => InventoryPage(branchId: widget.branchId, isDispenser: true)),
                    ),
                    icon: const Icon(Icons.inventory_2_rounded, size: 18),
                    label: const Text('Inventory'),
                  ),
                  IconButton(
                    tooltip: 'Dispensary user settings',
                    color: fg,
                    icon: const Icon(Icons.manage_accounts_rounded, size: 20),
                    onPressed: () => DispensaryUserSettingsDialog.show(
                      context,
                      branchId: widget.branchId,
                      onUserUpdated: () {
                        if (mounted) setState(() => _fetchDispenserName());
                      },
                    ),
                  ),
                ]),
              ),
            ),
            Expanded(child: bodyContent),
          ]);
        }

        return Scaffold(
          backgroundColor: bgColor,
          appBar: _buildAppBar(isMobile),
          body: bodyContent,
        );
      },
    );
  }

  Widget _buildMobileLayout() {
    if (_showingForm && _selectedQueueEntry != null) {
      return Column(children: [
        Container(
          color: context.comfort.surface,
          child: Row(children: [
            TextButton.icon(
              onPressed: () => setState(() { _showingForm = false; }),
              icon: Icon(Icons.arrow_back, color: _teal),
              label: Text('Queue', style: TextStyle(color: _teal)),
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                '#${_selectedQueueEntry!['serial'] ?? ''}',
                style: TextStyle(fontWeight: FontWeight.bold, color: _teal),
              ),
            ),
          ]),
        ),
        Divider(height: 1, color: context.comfort.border),
        Expanded(
          child: PatientForm(
            key: ValueKey(_selectedQueueEntry!['serial'] ?? _selectedQueueEntry!['id']),
            branchId: widget.branchId,
            queueEntry: _selectedQueueEntry!,
            onDispensed: () {
              if (mounted) setState(() { _selectedQueueEntry = null; _showingForm = false; });
            },
            onDispenseBusyChanged: (busy) {
              if (_isDispenseBusy != busy && mounted) {
                setState(() => _isDispenseBusy = busy);
              } else {
                _isDispenseBusy = busy;
              }
            },
            dispenserName: _dispenserName,
          ),
        ),
      ]);
    }

    return Padding(
      padding: const EdgeInsets.all(12),
      child: PatientList(
        branchId: widget.branchId,
        dispenserId: widget.dispenserId,
        dispenserName: _dispenserName ?? widget.dispenserName,
        selectedPatient: _selectedQueueEntry,
        isDispenseBusy: _isDispenseBusy,
        onPatientSelected: (e) {
          if (e.isEmpty) return;
          setState(() {
            _selectedQueueEntry = e;
            _showingForm = true;
          });
        },
      ),
    );
  }

  Widget _buildDesktopLayout() {
    return LayoutBuilder(builder: (context, constraints) {
      final isTablet = constraints.maxWidth >= 1100;
      final queueWidth = isTablet ? 470.0 : constraints.maxWidth * 0.40;
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Left Queue Column
            SizedBox(
              width: queueWidth,
              child: PatientList(
                branchId: widget.branchId,
                dispenserId: widget.dispenserId,
                dispenserName: _dispenserName ?? widget.dispenserName,
                selectedPatient: _selectedQueueEntry,
                isDispenseBusy: _isDispenseBusy,
                onPatientSelected: (e) {
                  if (mounted) {
                    // The queue sends {} when nobody is waiting any more: that means "no
                    // patient", so the "Select a patient" placeholder shows instead of an
                    // empty form saying "No prescription found yet".
                    setState(() => _selectedQueueEntry = e.isEmpty ? null : e);
                  }
                },
              ),
            ),
            const SizedBox(width: 20),

            // Right Form Column
            Expanded(
              child: Builder(
                builder: (context) {
                  final c = context.comfort;
                  final entry = _selectedQueueEntry;
                  return DeskCard(
                    accentTop: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                          child: Row(
                            children: [
                              Icon(Icons.person_rounded, size: 17, color: c.brand),
                              const SizedBox(width: 8),
                              Text(
                                'Active Patient',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: c.textPrimary,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              const Spacer(),
                              if (entry != null)
                                InkWell(
                                  borderRadius: BorderRadius.circular(20),
                                  onTap: () {
                                    final pId = (entry['patientId'] ?? entry['id'] ?? entry['cnic'] ?? '').toString();
                                    final pName = (entry['patientName'] ?? entry['name'])?.toString();
                                    PatientAuditHistoryDialog.show(
                                      context,
                                      patientId: pId,
                                      patientName: pName,
                                      branchId: widget.branchId,
                                    );
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                    decoration: BoxDecoration(
                                      color: c.brandSoft,
                                      borderRadius: BorderRadius.circular(20),
                                      border: Border.all(color: c.brand.withValues(alpha: 0.35)),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          'Patient Details',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                            color: c.brand,
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                        Icon(Icons.arrow_forward_rounded, size: 13, color: c.brand),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Divider(height: 1, thickness: 1, color: c.border),
                        Expanded(
                          child: entry == null
                              ? Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(24),
                                    child: Column(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        const GEmptyIllustration(
                                          GEmptyIllustrationKind.inventory,
                                          size: 156,
                                          fallbackIcon: Icons.medication_outlined,
                                        ),
                                        const SizedBox(height: 16),
                                        Text(
                                          'Select a patient to dispense medicines',
                                          style: TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w600,
                                            color: context.comfort.textSecondary,
                                          ),
                                          textAlign: TextAlign.center,
                                        ),
                                      ],
                                    ),
                                  ),
                                )
                              : PatientForm(
                                  key: ValueKey(entry['serial'] ?? entry['id']),
                                  branchId: widget.branchId,
                                  queueEntry: entry,
                                  onDispensed: () {
                                    if (mounted) {
                                      setState(() => _selectedQueueEntry = null);
                                    }
                                  },
                                  onDispenseBusyChanged: (busy) {
                                    if (_isDispenseBusy != busy && mounted) {
                                      setState(() => _isDispenseBusy = busy);
                                    } else {
                                      _isDispenseBusy = busy;
                                    }
                                  },
                                  dispenserName: _dispenserName,
                                ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      );
    });
  }

  void _listenPendingRestockRequests() {
    if (widget.branchId.isEmpty) return;
    try {
      // 1. Initial load from local Hive (instant, works offline or while LAN is searching)
      _pendingRestockAlerts = LocalStorageService.getPendingRestockRequests(widget.branchId);

      _restockSub?.cancel();
      _restockSub = FirebaseFirestore.instance
          .collection('branches')
          .doc(widget.branchId)
          .collection('restock_requests')
          .where('status', isEqualTo: 'pending')
          .limit(50)
          .snapshots()
          .listen((snap) {
        if (!mounted) return;
        // Dismissed here but the cloud has not caught up yet: keep it dismissed.
        final alerts = snap.docs.where((d) => !LocalStorageService.isLocalRequestDecided(d.id)).map((d) {
          final data = Map<String, dynamic>.from(d.data());
          data['id'] = d.id;
          LocalStorageService.saveRestockRequest(widget.branchId, data);
          return data;
        }).toList();
        // Plus alerts that came over the LAN and are not in the cloud yet (a LAN desk's cloud
        // view is its cache, which lacks them): replacing the list made them vanish.
        final ids = alerts.map((a) => a['id']).toSet();
        for (final local in LocalStorageService.getPendingRestockRequests(widget.branchId)) {
          if (!ids.contains(local['id'])) alerts.add(local);
        }
        setState(() {
          _pendingRestockAlerts = alerts;
        });
      }, onError: (e) {
        debugPrint('[DispensarScreen] Restock requests stream error: $e');
      });
    } catch (e, st) { logQuiet(e, st, 'dispensar_screen#2'); }
  }

  Future<void> _dismissRestockAlert(String reqId) async {
    if (mounted) {
      setState(() {
        _pendingRestockAlerts.removeWhere((r) => r['id'] == reqId);
      });
    } else {
      _pendingRestockAlerts.removeWhere((r) => r['id'] == reqId);
    }
    await LocalStorageService.acknowledgeRestockRequest(widget.branchId, reqId);
  }

  // ── Medicine names for the dispenser (user, 2026-12-09) ─────────────────────
  // A restock alert carries only the medicine's NAME: while this branch / camp hides
  // names from the dispenser, its barcode (looked up in this branch's stock) is shown,
  // and "Open this medicine" searches Med Inventory by that barcode.
  bool get _hideMedNames => MedicineNameGate.hidesNames(widget.branchId);

  String _restockShown(String name) =>
      MedicineNameGate.labelByName(hide: _hideMedNames, name: name, branchId: widget.branchId);

  String _restockSearch(String name) => _restockShown(name);

  void _onDeskSettingsChanged() {
    if (mounted) setState(() {});
  }

  Widget _buildRestockBanner(bool isDark) {
    // If embedded, the parent screen (e.g. HybridDispensaryScreen) displays the global restock banner
    if (widget.isEmbedded) return const SizedBox.shrink();
    if (_pendingRestockAlerts.isEmpty) return const SizedBox.shrink();

    // Auto-dismiss alerts for medicines that have already been restocked in stockBox
    final toRemove = <String>[];
    final displayedAlerts = <Map<String, dynamic>>[];

    if (Hive.isBoxOpen(LocalStorageService.stockBox)) {
      final stockBox = Hive.box(LocalStorageService.stockBox);
      final normBranch = widget.branchId.toLowerCase().trim();

      for (final rawAlert in _pendingRestockAlerts) {
        final alert = Map<String, dynamic>.from(rawAlert);
        final alertMed = (alert['medicineName'] ?? alert['name'] ?? '').toString().toLowerCase().trim();
        if (alertMed.isEmpty) {
          displayedAlerts.add(alert);
          continue;
        }
        double liveQty = 0;
        for (final val in stockBox.values) {
          if (val is Map) {
            final b = (val['branchId'] ?? val['branch'] ?? '').toString().toLowerCase().trim();
            final bMatches = b.isEmpty || normBranch.isEmpty || normBranch == 'all' ||
                CampSessionService.areBranchesMatching(normBranch, b) ||
                (CampSessionService.isKarachiFamily(normBranch) && CampSessionService.isKarachiFamily(b)) ||
                b == normBranch || b.contains(normBranch) || normBranch.contains(b);
            if (!bMatches) continue;
            final vName = (val['name'] ?? val['formula'] ?? '').toString().toLowerCase().trim();
            if (vName == alertMed || (alertMed.length > 3 && vName.contains(alertMed)) || (vName.length > 3 && alertMed.contains(vName))) {
              final q = val['quantity'] ?? val['stock'] ?? 0;
              liveQty += (q is num ? q.toDouble() : double.tryParse(q.toString()) ?? 0.0);
            }
          }
        }
        // If stock is now replenished (> 15), mark to auto-dismiss safely after frame
        if (liveQty >= 15) {
          final id = alert['id']?.toString();
          if (id != null) {
            toRemove.add(id);
          }
        } else {
          alert['liveQty'] = liveQty.toInt();
          displayedAlerts.add(alert);
        }
      }

      if (toRemove.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          for (final id in toRemove) {
            _dismissRestockAlert(id);
          }
        });
      }
    } else {
      displayedAlerts.addAll(_pendingRestockAlerts);
    }

    if (displayedAlerts.isEmpty) return const SizedBox.shrink();

    final first = displayedAlerts.first;
    final count = displayedAlerts.length;
    final medName = first['medicineName'] ?? first['name'] ?? 'Medicine';
    final doctor = first['requestedBy'] ?? 'Doctor';
    final currentQty = first['liveQty'] ?? first['currentQty'] ?? first['quantity'] ?? '0';

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: context.comfort.warningBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.comfort.warning.withValues(alpha: 0.55), width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: context.comfort.warning, size: 24),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  count > 1
                      ? '⚠️ Restock Requests ($count pending): ${_restockShown(medName.toString())} and ${count - 1} more'
                      : '⚠️ Restock Alert: ${_restockShown(medName.toString())} (Qty: $currentQty)',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                    color: context.comfort.warning,
                  ),
                ),
                Text(
                  '$doctor reported stock is running low. Please restock soon.',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: context.comfort.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => InventoryPage(
                    branchId: widget.branchId,
                    isDispenser: true,
                    initialSearch: _restockSearch(medName.toString()),
                  ),
                ),
              );
            },
            style: TextButton.styleFrom(
              backgroundColor: context.comfort.warning,
              foregroundColor: context.comfort.onBrand,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Open this medicine', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(Icons.close, size: 18),
            color: context.comfort.textSecondary,
            tooltip: 'Dismiss alert',
            onPressed: () {
              final id = first['id']?.toString();
              if (id != null) _dismissRestockAlert(id);
            },
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    BranchDeskSettings.revision.removeListener(_onDeskSettingsChanged);
    _refreshDebounce?.cancel();
    _syncDebounce?.cancel();
    _restockSub?.cancel();
    for (final s in _inventoryLiveSubs) {
      s.cancel();
    }
    // [BUG-13] Unregister from ConnectionManager's listener list
    _removeReconnectListener?.call();
    // The LAN link is shared by every desk screen and only logout stops it. Stopping it here
    // (e.g. when this screen was replaced or popped) left the PC disconnected, with Retry
    // doing nothing, until the next login.
    _connectionSub?.cancel();
    _connSub?.cancel();
    _realtimeSub?.cancel();
    super.dispose();
  }
}
