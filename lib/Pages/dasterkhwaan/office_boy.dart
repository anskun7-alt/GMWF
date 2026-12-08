// lib/pages/dasterkhwaan/office_boy.dart
//
// Dasterkhwaan "Office boy" desk: issue food tokens, today's tokens, donations,
// donors, donation boxes and history.
// Rebuilt 2026-12-02 on the Office ERP kit (lib/widgets/erp/office_erp.dart):
// page header with tabs · upload strip · slim stat strip · a flat issue card with
// large touch targets · dense tables for every list.
// Data, numbering, saving and sync are unchanged. Colours come from
// context.comfort only (the user's theme: GMWF / Nexus / Twilight, light or dark).
//
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'dart:async';
import 'package:gmwf_ui/gmwf_ui.dart' show GEmptyIllustration, GEmptyIllustrationKind, GIcons, GText, Gsp;
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/pages/home/home_module_host.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../widgets/gmwf_loading_view.dart';
import '../donations/donations_screen.dart';
import '../donations/donation_boxes_screen.dart';
import '../donations/donors_registry.dart';
import '../donations/donations_shared.dart';
import '../../services/donations_local_storage.dart';
import '../../services/donation_box_storage.dart';
import '../../models/donation_box_models.dart';
import '../../widgets/app_feedback.dart';
import '../../services/local_storage_service.dart';
import '../../services/branch_desk_settings.dart';
import '../../services/camp_session_service.dart';
import '../../services/branch_directory.dart';
import '../../utils/formatters.dart';
import '../settings_page.dart';
import '../../theme/app_theme.dart' show RoleTheme;
import '../../theme/role_theme_provider.dart';
import '../../realtime/realtime_manager.dart';
import '../../realtime/realtime_events.dart';
import '../../services/sync_service.dart';
import '../../services/auto_update_service.dart';
import '../../services/pre_login_security_service.dart';
import 'food_log_screen.dart';
import 'widgets/food_token_upload_strip.dart';

class DasterkhwaanOfficeBoy extends StatefulWidget {
  static const String routeName = '/dasterkhwaan-office-boy';
  final String? branchId;
  final String? userName;
  final String? role;

  const DasterkhwaanOfficeBoy({
    super.key,
    this.branchId,
    this.userName,
    this.role,
  });

  @override
  State<DasterkhwaanOfficeBoy> createState() => _DasterkhwaanOfficeBoyState();
}

class _DasterkhwaanOfficeBoyState extends State<DasterkhwaanOfficeBoy> {
  int _currentNav = 0;
  String _userName = 'User';
  String? _branchId;

  bool _isRefreshing = false;
  bool _isGenerating = false;
  bool _isReversing = false;
  DateTime? _lastManualRefresh;
  static const Duration _refreshCooldown = Duration(seconds: 30);

  final _qtyCtrl = TextEditingController(text: '1');
  final double _pricePerToken = 10.0;
  late String _selectedSession;

  bool get _isOfficeBoy {
    final r = (widget.role ?? '').toLowerCase().trim();
    if (r.isEmpty) return true;
    final isExecutive = r.contains('admin') ||
        r.contains('chairman') ||
        r.contains('ceo') ||
        r.contains('manager') ||
        r.contains('supervisor') ||
        r.contains('principal');
    if (isExecutive && !r.contains('office boy') && !r.contains('officeboy')) {
      return false;
    }
    return true;
  }

  bool get _isExecutive {
    final r = (widget.role ?? '').toLowerCase().trim();
    if (r.isEmpty) return false;
    return r.contains('admin') ||
        r.contains('chairman') ||
        r.contains('ceo') ||
        r.contains('manager') ||
        r.contains('supervisor') ||
        r.contains('principal');
  }

  final DateFormat _dateFmt   = DateFormat('yyyy-MM-dd');
  final DateFormat _displayFmt = DateFormat('EEE, dd-MM-yyyy');
  String get today => _dateFmt.format(DateTime.now()); // not frozen at screen open: tokens after midnight went to yesterday

  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _dayDocSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _tokensSub;

  Map<String, dynamic> _stats = {
    'total': 0,
    'served': 0,
    'breakfastTotal': 0,
    'breakfastServed': 0,
    'lunchTotal': 0,
    'lunchServed': 0,
    'dinnerTotal': 0,
    'dinnerServed': 0,
    'donations': 0,
    'donationAmount': 0.0,
  };

  @override
  void initState() {
    super.initState();

    LocalStorageService.initForRoles([
      if (widget.role != null) widget.role!,
      'office_boy',
      'office boy',
      'dasterkhwaan',
      'welfare',
      'donation',
    ]);
    DonationsLocalStorage.init().then((_) {
      if (mounted) setState(() => _recalculateLocalStats());
    });
    DonationBoxStorage.init().then((_) {
      if (mounted) setState(() {});
      DonationBoxStorage.backfillUnsyncedBoxes(_branchId);
    });
    LocalStorageService.openBoxSafe('dasterkhwaan_tokens').then((_) {
      if (mounted) {
        setState(() {
          _recalculateLocalStats();
        });
        _backfillUnsyncedTokens();
      }
    });

    final resolvedBranch = LocalStorageService.isValidBranchId(widget.branchId)
        ? LocalStorageService.sanitizeBranchId(widget.branchId)
        : null;
    if (resolvedBranch != null) {
      _branchId = resolvedBranch;
      _userName = widget.userName ?? 'Office Boy';
      SyncService().start(_branchId!);
      _recalculateLocalStats();
      _setupRealtimeListeners();
      unawaited(_downloadBranchData(_branchId!));
    } else {
      _loadUserAndBranch();
    }
    _selectedSession = CampSessionService.resolveDasterkhwaanSession(null, _branchId);
    // Who records food details / meal timings can change at HQ: show it without a restart.
    BranchDeskSettings.revision.addListener(_onBranchSettingsChanged);
  }

  void _onBranchSettingsChanged() {
    if (mounted) setState(() {});
  }

  void _goToTab(int index) {
    HapticFeedback.selectionClick();
    setState(() => _currentNav = index);
  }

  String get _effectiveUserName {
    final activeUser = LocalStorageService.getActiveUserData();
    final resolved = resolveUserDisplayName(activeUser, fallback: '');
    if (resolved.isNotEmpty && resolved != 'User' && resolved != 'Office Boy') {
      return resolved;
    }
    if (widget.userName != null &&
        widget.userName!.trim().isNotEmpty &&
        widget.userName != 'User' &&
        widget.userName != 'Office Boy') {
      return widget.userName!.trim();
    }
    if (_userName.isNotEmpty && _userName != 'User' && _userName != 'Office Boy') {
      return _userName;
    }
    final email = FirebaseAuth.instance.currentUser?.email;
    if (email != null && email.contains('@')) {
      final prefix = email.split('@').first;
      if (prefix.isNotEmpty) return prefix[0].toUpperCase() + prefix.substring(1);
    }
    return 'Office Boy';
  }

  String get _effectiveUserId {
    final activeUser = LocalStorageService.getActiveUserData();
    final uid = (activeUser['uid'] ?? activeUser['id'] ?? activeUser['userId'] ?? '').toString().trim();
    if (uid.isNotEmpty) return uid;
    final fbUid = FirebaseAuth.instance.currentUser?.uid;
    if (fbUid != null && fbUid.isNotEmpty) return fbUid;
    return '';
  }

  @override
  void dispose() {
    BranchDeskSettings.revision.removeListener(_onBranchSettingsChanged);
    _dayDocSub?.cancel();
    _tokensSub?.cancel();
    _qtyCtrl.dispose();
    super.dispose();
  }

  // ── Data ───────────────────────────────────────────────────────────────────

  Future<void> _downloadBranchData(String b) async {
    try {
      await LocalStorageService.downloadDasterkhwaanTokens(b, days: 7, force: true);
      await DonationsLocalStorage.downloadAllDonations(b, days: 7, force: true);
      await DonationsLocalStorage.downloadDonors(b);
      await DonationBoxStorage.downloadBoxes(b);
      if (mounted) {
        setState(() => _recalculateLocalStats());
      }
    } catch (e) {
      debugPrint('[OfficeBoy] _downloadBranchData error: $e');
    }
  }

  Future<void> _loadUserAndBranch() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    try {
      // Check local Hive cache first (0 cloud reads)
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final u = box.get('user_data') ?? box.get('currentUser');
        if (u is Map) {
          final uMap = Map<String, dynamic>.from(u);
          final b = (uMap['branchId'] ?? uMap['branch'] ?? uMap['selectedBranchId'])?.toString();
          if (b != null && b.isNotEmpty && b != 'all') {
            SyncService().start(b);
            setState(() {
              _userName = resolveUserDisplayName(
                uMap,
                fallback: (uMap['username'] ?? uMap['name'] ?? user.email?.split('@').first ?? 'Office Boy').toString(),
              );
              _branchId = b;
              _selectedSession = CampSessionService.resolveDasterkhwaanSession(null, _branchId);
            });
            _recalculateLocalStats();
            _setupRealtimeListeners();
            _backfillUnsyncedTokens();
            unawaited(_downloadBranchData(b));
            return;
          }
        }
        final cb = box.get('current_branch_id')?.toString();
        if (cb != null && cb.isNotEmpty && cb != 'all') {
          SyncService().start(cb);
          setState(() {
            _userName = user.email?.split('@').first ?? 'Office Boy';
            _branchId = cb;
            _selectedSession = CampSessionService.resolveDasterkhwaanSession(null, _branchId);
          });
          _recalculateLocalStats();
          _setupRealtimeListeners();
          _backfillUnsyncedTokens();
          unawaited(_downloadBranchData(cb));
          return;
        }
      }

      final branches =
          await FirebaseFirestore.instance.collection('branches').get();
      for (final branch in branches.docs) {
        final userDoc =
            await branch.reference.collection('users').doc(user.uid).get();
        if (userDoc.exists) {
          final data = userDoc.data()!;
          SyncService().start(branch.id);
          setState(() {
            _userName = resolveUserDisplayName(
              data,
              fallback: data['username'] ?? user.email?.split('@').first ?? 'Office Boy',
            );
            _branchId = branch.id;
            _selectedSession = CampSessionService.resolveDasterkhwaanSession(null, _branchId);
          });
          _recalculateLocalStats();
          _setupRealtimeListeners();
          _backfillUnsyncedTokens();
          unawaited(_downloadBranchData(branch.id));
          return;
        }
      }
    } catch (e) {
      debugPrint('Error loading user/branch: $e');
    }
  }

  DocumentReference<Map<String, dynamic>> get _dayDoc {
    if (_branchId == null) throw Exception('Branch not found');
    return FirebaseFirestore.instance
        .collection('branches')
        .doc(_branchId)
        .collection('dasterkhwaan')
        .doc(today);
  }

  CollectionReference<Map<String, dynamic>> get _tokensCol {
    if (_branchId == null) throw Exception('Branch not found');
    return _dayDoc.collection('tokens');
  }

  Future<Box> _getTokensBox() async {
    return await LocalStorageService.openBoxSafe('dasterkhwaan_tokens');
  }

  void _recalculateLocalStats() {
    if (_branchId == null) return;
    int localTotal = 0;
    int localServed = 0;
    int localBreakfast = 0, localBreakfastServed = 0;
    int localLunch = 0, localLunchServed = 0;
    int localDinner = 0, localDinnerServed = 0;

    try {
      if (Hive.isBoxOpen('dasterkhwaan_tokens')) {
        final box = Hive.box('dasterkhwaan_tokens');
        final Set<String> seenTokenNumbers = {};
        // Filter on the raw record (date first, then branch); nothing is copied. The box
        // holds every day and branch, and this used to copy each record.
        final todayKey = today;
        final activeB = (_branchId ?? '').toLowerCase().trim();
        for (final raw in box.values) {
          if (raw is Map) {
            if (raw['dateKey'] != todayKey) continue;
            final t = raw;
            final tB = (t['branchId']?.toString() ?? '').toLowerCase().trim();
            final isBranchMatch = tB == activeB || (activeB == 'karachi' && (tB.contains('karachi') || tB == 'saddar' || tB == 'haji'));
            if (isBranchMatch) {
              final n = (t['number'] as num?)?.toInt() ?? 0;
              if (n > 0 && !seenTokenNumbers.add(foodTokenShowKey(t))) {
                // duplicate token number for today, skip it
                continue;
              }
              localTotal++;
              final isServed = t['served'] == true;
              if (isServed) localServed++;

              final s = (t['session'] ?? 'lunch').toString().toLowerCase();
              if (s == 'breakfast') {
                localBreakfast++;
                if (isServed) localBreakfastServed++;
              } else if (s == 'dinner' || s == 'evening' || s == 'night') {
                localDinner++;
                if (isServed) localDinnerServed++;
              } else {
                localLunch++;
                if (isServed) localLunchServed++;
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[OfficeBoy] Local tokens calculation error: $e');
    }

    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final isExec = _isExecutive;
    final localDonations = DonationsLocalStorage.getAllDonations(_branchId!)
        .where((d) => d.date == today && (isExec || (uid.isNotEmpty && d.collectorId == uid) || (_effectiveUserName.isNotEmpty && d.recordedBy.toLowerCase().trim() == _effectiveUserName.toLowerCase().trim()) || (d.collectorId == null || d.collectorId!.isEmpty)));
    double donTotal = 0.0;
    int donCount = 0;
    final Set<String> seenDonKeys = {};
    for (var d in localDonations) {
      final key = d.localId.isNotEmpty ? d.localId : (d.receiptNo.isNotEmpty ? d.receiptNo : '${d.date}_${d.amount}_${d.donorName}');
      if (seenDonKeys.add(key)) {
        donTotal += d.amount > 0 ? d.amount : (d.probableAmount ?? 0.0);
        donCount++;
      }
    }

    final updated = {
      'total': localTotal > (_stats['total'] as int? ?? 0) ? localTotal : _stats['total'],
      'served': localServed > (_stats['served'] as int? ?? 0) ? localServed : _stats['served'],
      'breakfastTotal': localBreakfast > (_stats['breakfastTotal'] as int? ?? 0) ? localBreakfast : _stats['breakfastTotal'],
      'breakfastServed': localBreakfastServed > (_stats['breakfastServed'] as int? ?? 0) ? localBreakfastServed : _stats['breakfastServed'],
      'lunchTotal': localLunch > (_stats['lunchTotal'] as int? ?? 0) ? localLunch : _stats['lunchTotal'],
      'lunchServed': localLunchServed > (_stats['lunchServed'] as int? ?? 0) ? localLunchServed : _stats['lunchServed'],
      'dinnerTotal': localDinner > (_stats['dinnerTotal'] as int? ?? 0) ? localDinner : _stats['dinnerTotal'],
      'dinnerServed': localDinnerServed > (_stats['dinnerServed'] as int? ?? 0) ? localDinnerServed : _stats['dinnerServed'],
      'donations': donCount > (_stats['donations'] as int? ?? 0) ? donCount : _stats['donations'],
      'donationAmount': donTotal > (_stats['donationAmount'] as double? ?? 0.0) ? donTotal : _stats['donationAmount'],
    };

    if (mounted) {
      setState(() => _stats = updated);
    } else {
      _stats = updated;
    }
  }

  void _setupRealtimeListeners() {
    _dayDocSub?.cancel();
    _tokensSub?.cancel();
    if (_branchId == null) return;
    _recalculateLocalStats();
  }

  Future<void> _generateTokens() async {
    if (_isGenerating) return;
    _isGenerating = true;
    try {
      final quantity = int.tryParse(_qtyCtrl.text.trim()) ?? 0;
      if (quantity <= 0) {
        _showSnack('Enter a valid quantity', isError: true);
        return;
      }
      // Strict: never fall back to Karachi for a PC whose branch is unknown (its tokens went
      // into Karachi's cloud data and its own branch showed nothing).
      final strictBranch = LocalStorageService.sanitizeBranchIdStrict(_branchId);
      if (strictBranch == null || !LocalStorageService.isValidBranchId(strictBranch)) {
        _showSnack('Branch not set for this user — tokens not issued. Please log in again or set the branch.', isError: true);
        return;
      }
      _branchId = strictBranch;
      HapticFeedback.mediumImpact();

      // 1. Calculate next sequential start number
      int startNum = 1;
      try {
        final tokenBox = await _getTokensBox();
        int maxNum = 0;
        for (final raw in tokenBox.values) {
          if (raw is Map) {
            final t = Map<String, dynamic>.from(raw);
            if (t['dateKey'] == today && t['branchId'] == _branchId) {
              final n = (t['number'] as num?)?.toInt() ?? 0;
              if (n > maxNum) maxNum = n;
            }
          }
        }
        startNum = maxNum + 1;
      } catch (e, st) { logQuiet(e, st, 'office_boy#1'); }

      final nowIso = DateTime.now().toIso8601String();
      final tokensList = <Map<String, dynamic>>[];
      // Marks the PC that issued these tokens: only it uploads them (see
      // SyncService.isFoodTokenOwnedHere); LAN copies on other PCs are never re-uploaded.
      final originDevice = await PreLoginSecurityService.getDeviceId();
      final devTag = SyncService.foodTokenDeviceTag(originDevice);

      for (int i = 0; i < quantity; i++) {
        final num = startNum + i;
        // Device tag in the id: two PCs issuing the same number no longer overwrite each
        // other's token in the cloud. 'number' (what staff see) is unchanged.
        final tid = 'dst_${_branchId}_${today}_${num}_$devTag';
        tokensList.add({
          'id': tid,
          'localId': tid,
          'number': num,
          'time': nowIso,
          'served': false,
          'session': _selectedSession,
          'branchId': _branchId,
          'dateKey': today,
          'issuedBy': _effectiveUserName,
          'pricePerToken': _pricePerToken,
          'syncStatus': 'pending',
          'originDevice': originDevice,
        });
      }

      // ── STEP 1: Save Locally First (Hive) ──────────────────────────────
      try {
        final tokenBox = await _getTokensBox();
        for (final t in tokensList) {
          await tokenBox.put(t['id'], t);
        }
      } catch (e) {
        debugPrint('[OfficeBoy] Local token write error: $e');
      }

      final firstNum = tokensList.isNotEmpty ? tokensList.first['number'] : 1;
      final lastNum = tokensList.isNotEmpty ? tokensList.last['number'] : quantity;
      final batchId = 'dst_batch_${_branchId}_${today}_${firstNum}_${lastNum}_${DateTime.now().millisecondsSinceEpoch}';

      // ── STEP 2: Send to LAN Server (if connected) ──────────────────────
      final isLanConnected = RealtimeManager().isConnected;
      if (isLanConnected) {
        try {
          RealtimeManager().sendMessage(
            RealtimeEvents.payload(
              type: RealtimeEvents.saveOfficeBoyToken,
              data: {
                'branchId': _branchId,
                'dateKey': today,
                'session': _selectedSession,
                'quantity': quantity,
                'tokens': tokensList,
                'issuedBy': _effectiveUserName,
                'pricePerToken': _pricePerToken,
                'timestamp': nowIso,
                'batchId': batchId,
              },
            ),
          );
        } catch (e) {
          debugPrint('[OfficeBoy] Realtime LAN broadcast error: $e');
        }
      }

      // ── STEP 3: Upload through the cloud queue ─────────────────────────
      // Always queued and sent at once (urgent). This used to be a direct Firestore SDK write
      // with 4–6 s timeouts: on Windows a "timed out" SDK write could still be sent later
      // while the queue sent it too (count doubled), and when the day total landed but the
      // token docs timed out nothing was queued, so the tokens never reached the cloud.
      // The queue retries until written and marks the tokens synced only then.
      {
        try {
          if (_branchId != null && _branchId!.isNotEmpty) {
            SyncService().start(_branchId!);
          }
          await LocalStorageService.enqueueSync({
            'type': 'save_dasterkhwan_tokens',
            'entityId': batchId,
            'batchId': batchId,
            'branchId': _branchId,
            'dateKey': today,
            'data': {
              'branchId': _branchId,
              'dateKey': today,
              'session': _selectedSession,
              'quantity': quantity,
              'tokens': tokensList,
              'issuedBy': _effectiveUserName,
              'pricePerToken': _pricePerToken,
              'batchId': batchId,
            },
          });
          SyncService().triggerUpload(urgent: true);
        } catch (e) {
          debugPrint('[OfficeBoy] Sync enqueue error: $e');
        }
      }

      if (!mounted) return;
      _recalculateLocalStats();
      String sessionDisplayName = 'Meal';
      if (_selectedSession == 'breakfast') {
        sessionDisplayName = 'Breakfast (ناشتہ)';
      } else if (_selectedSession == 'lunch') {
        sessionDisplayName = 'Lunch (دوپہر)';
      } else if (_selectedSession == 'dinner') {
        sessionDisplayName = 'Dinner (رات)';
      }
      _showSnack(
          '$quantity $sessionDisplayName Token${quantity > 1 ? 's' : ''} Issued · PKR ${(quantity * _pricePerToken).toStringAsFixed(0)}');
      _qtyCtrl.text = '1';
      setState(() {});
    } finally {
      _isGenerating = false;
    }
  }

  Future<void> _showReverseTokensDialog() async {
    if (_isReversing) return;
    _isReversing = true;
    try {
      if (_branchId == null) {
        _showSnack('Branch not found!', isError: true);
        return;
      }

    // Load unserved tokens from local Hive first
    final List<Map<String, dynamic>> localUnserved = [];
    try {
      final tokenBox = await _getTokensBox();
      for (final raw in tokenBox.values) {
        if (raw is Map) {
          final t = Map<String, dynamic>.from(raw);
          if (t['dateKey'] == today && t['branchId'] == _branchId && t['served'] != true) {
            localUnserved.add(t);
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'office_boy#2'); }

    // Also fetch cloud docs if reachable to get full list
    try {
      // Token uploads only ever write served:true (never false, so a serve is not undone),
      // so an unserved token may have no 'served' field: filter here, not in the query.
      final daySnap = await _tokensCol.get().timeout(const Duration(seconds: 2));
      for (final d in daySnap.docs) {
        final data = d.data();
        if (data['served'] == true) continue;
        final docId = data['localId'] ?? d.id;
        if (!localUnserved.any((x) => x['id'] == docId || x['localId'] == docId)) {
          localUnserved.add({
            'id': docId,
            'localId': docId,
            'number': data['number'] ?? 0,
            'session': data['session'] ?? 'lunch',
            'served': false,
            'branchId': _branchId,
            'dateKey': today,
          });
        }
      }
    } catch (e, st) { logQuiet(e, st, 'office_boy#3'); }

    localUnserved.sort((a, b) {
      final numA = (a['number'] as num?)?.toInt() ?? 0;
      final numB = (b['number'] as num?)?.toInt() ?? 0;
      return numB.compareTo(numA);
    });

    if (localUnserved.isEmpty) {
      _showSnack('No unserved tokens available to reverse today.', isError: true);
      return;
    }

    final reverseQtyCtrl = TextEditingController(text: '1');

    final confirmQty = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setS) {
          final c = dialogCtx.comfort;
          final qty = int.tryParse(reverseQtyCtrl.text) ?? 0;
          return GmwfDialog(
            icon: Icons.undo_rounded,
            tone: c.danger,
            title: 'Reverse Food Tokens',
            scrollBody: false,
            body: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Unintentionally issued tokens can be voided. ${localUnserved.length} unserved token(s) available today.',
                      style: TextStyle(fontSize: 13, color: c.textSecondary),
                    ),
                    const SizedBox(height: 16),
                    Text('TOKENS TO REVERSE',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.6, color: c.textMuted)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [1, 2, 3, 5, 10].map((q) {
                        final sel = reverseQtyCtrl.text == q.toString();
                        return ChoiceChip(
                          label: Text('$q'),
                          selected: sel,
                          onSelected: (_) => setS(() => reverseQtyCtrl.text = q.toString()),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: reverseQtyCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onChanged: (_) => setS(() {}),
                      decoration: InputDecoration(
                        labelText: 'Custom quantity',
                        suffixText: '= PKR ${(qty * _pricePerToken).toStringAsFixed(0)}',
                        suffixStyle: TextStyle(color: c.danger, fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              GmwfPrimaryButton(
                onPressed: (qty <= 0 || qty > localUnserved.length)
                    ? null
                    : () => Navigator.pop(ctx, qty),
                icon: Icons.history_toggle_off_rounded,
                label: 'Reverse $qty Token${qty != 1 ? "s" : ""}',
                danger: true,
              ),
            ],
          );
        },
      ),
    );

    if (confirmQty == null || confirmQty <= 0) return;

    final tokensToVoid = localUnserved.take(confirmQty).toList();
      final voidIds = tokensToVoid.map((t) => t['id']?.toString() ?? t['localId']?.toString() ?? '').where((id) => id.isNotEmpty).toList();
      final Map<String, int> sessionCounts = {};

      for (final t in tokensToVoid) {
        final s = (t['session'] ?? 'lunch').toString().toLowerCase();
        sessionCounts[s] = (sessionCounts[s] ?? 0) + 1;
      }

      // ── STEP 1: Delete from Local Hive First ─────────────────────────
      try {
        final tokenBox = await _getTokensBox();
        for (final tid in voidIds) {
          await tokenBox.delete(tid);
        }
      } catch (e, st) { logQuiet(e, st, 'office_boy#4'); }

      // Short, unique id (joining every token id made keys longer than Hive's 255-char limit).
      final revBatchId = 'dst_rev_${_branchId}_${today}_${DateTime.now().millisecondsSinceEpoch}_${voidIds.length}';

      // ── STEP 2: Send over LAN (if connected) ────────────────────────
      final isLanConnected = RealtimeManager().isConnected;
      if (isLanConnected) {
        try {
          RealtimeManager().sendMessage(
            RealtimeEvents.payload(
              type: RealtimeEvents.saveOfficeBoyToken,
              data: {
                'action': 'reverse',
                'branchId': _branchId,
                'dateKey': today,
                'quantity': confirmQty,
                'tokenIds': voidIds,
                'sessionCounts': sessionCounts,
                'timestamp': DateTime.now().toIso8601String(),
                'batchId': revBatchId,
              },
            ),
          );
        } catch (e, st) { logQuiet(e, st, 'office_boy#5'); }
      }

      // ── STEP 3: Reverse in the cloud through the queue ──────────────────
      // Tokens whose issue is still waiting in this PC's queue are simply taken out of it
      // (they never reached the cloud). Only the rest get a cloud reversal, sent at once.
      // This used to be a direct SDK write with short timeouts (see _generateTokens).
      try {
        final withdrawn = await SyncService.withdrawQueuedFoodTokens(voidIds);
        final cloudIds = voidIds.where((id) => !withdrawn.contains(id)).toList();
        if (cloudIds.isNotEmpty) {
          final cloudSessionCounts = <String, int>{};
          for (final t in tokensToVoid) {
            final id = t['id']?.toString() ?? t['localId']?.toString() ?? '';
            if (!cloudIds.contains(id)) continue;
            final s = (t['session'] ?? 'lunch').toString().toLowerCase();
            cloudSessionCounts[s] = (cloudSessionCounts[s] ?? 0) + 1;
          }
          await LocalStorageService.enqueueSync({
            'type': 'reverse_dasterkhwan_tokens',
            'entityId': revBatchId,
            'batchId': revBatchId,
            'branchId': _branchId,
            'dateKey': today,
            'data': {
              'branchId': _branchId,
              'dateKey': today,
              'quantity': cloudIds.length,
              'tokenIds': cloudIds,
              'sessionCounts': cloudSessionCounts,
              'batchId': revBatchId,
            },
          });
          SyncService().triggerUpload(urgent: true);
        }
      } catch (e) {
        debugPrint('[OfficeBoy] Reversal queue error: $e');
      }

      if (!mounted) return;
      _recalculateLocalStats();
      _showSnack('Reversed $confirmQty Token${confirmQty > 1 ? "s" : ""} · PKR ${(confirmQty * _pricePerToken).toStringAsFixed(0)} voided', isError: false);
      setState(() {});
    } catch (e) {
      _showSnack('Error reversing tokens: $e', isError: true);
    } finally {
      _isReversing = false;
    }
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (isError) {
      AppFeedback.showError(context, msg);
    } else {
      AppFeedback.showSuccess(context, msg);
    }
  }

  Future<void> _backfillUnsyncedTokens() async {
    try {
      final effectiveBranch = LocalStorageService.sanitizeBranchId(_branchId);
      _branchId = effectiveBranch;
      if (!LocalStorageService.isValidBranchId(_branchId)) return;
      final box = await _getTokensBox();
      for (final raw in box.values.toList()) {
        if (raw is Map) {
          final t = Map<String, dynamic>.from(raw);
          var tBranch = (t['branchId']?.toString() ?? '').toLowerCase().trim();
          // If token had 'unknown', 'all', or invalid branch, reparent to current branch
          if (!LocalStorageService.isValidBranchId(tBranch)) {
            tBranch = _branchId!.toLowerCase().trim();
            t['branchId'] = tBranch;
            await box.put(t['id'], t);
          }
        }
      }
      // Same rules as the background sweep: only tokens this PC issued, and none already
      // waiting in the queue. This used a fresh timestamped batch id on every screen open,
      // so tokens still waiting in their first batch were queued (and counted) again, and
      // tokens that came from other PCs over the LAN were uploaded a second time.
      await SyncService().enqueueMissingFoodTokens(_branchId!, onlyBranch: _branchId, backlog: false);
      SyncService().triggerUpload(urgent: true);
    } catch (e) {
      debugPrint('[OfficeBoy] Token backfill error: $e');
    }
  }

  Future<void> _refresh() async {
    if (_isRefreshing) return;

    // Recalculate local Hive stats immediately (zero cloud quota cost)
    _recalculateLocalStats();

    final now = DateTime.now();
    if (_lastManualRefresh != null && now.difference(_lastManualRefresh!) < _refreshCooldown) {
      final remainingSec = _refreshCooldown.inSeconds - now.difference(_lastManualRefresh!).inSeconds;
      if (mounted) {
        setState(() {});
        _showSnack('Local data refreshed. Cloud sync on cooldown (${remainingSec}s remaining)', isError: false);
      }
      return;
    }

    _lastManualRefresh = now;
    _isRefreshing = true;

    try {
      if (_branchId != null) {
        SyncService().start(_branchId!);
        await _backfillUnsyncedTokens();
        await DonationBoxStorage.backfillUnsyncedBoxes(_branchId);
        SyncService().triggerUpload(force: true);
        try {
          await LocalStorageService.downloadDasterkhwaanTokens(_branchId!, days: 7, force: true);
          await DonationsLocalStorage.downloadAllDonations(_branchId!, days: 7);
          await DonationsLocalStorage.downloadDonors(_branchId!);
          await DonationBoxStorage.downloadBoxes(_branchId!);
          if (mounted) _recalculateLocalStats();
        } catch (e, st) { logQuiet(e, st, 'office_boy#6'); }
      }
      if (mounted) {
        setState(() {});
        _showSnack('Refreshed data & checked cloud sync', isError: false);
      }
    } finally {
      if (mounted) {
        setState(() => _isRefreshing = false);
      } else {
        _isRefreshing = false;
      }
    }
  }

  // ── Header helpers ─────────────────────────────────────────────────────────

  String? _branchLabelFor;
  String _branchLabelCache = '';

  /// The branch's display name, so the user always sees which branch this is.
  String get _branchLabel {
    final id = (_branchId ?? '').trim();
    if (id.isEmpty) return 'Branch not set';
    if (_branchLabelFor == id) return _branchLabelCache;
    var name = id;
    try {
      final canon = BranchDirectory.canonical(id) ?? id;
      for (final b in BranchDirectory.list()) {
        if (b['id'] == canon) {
          name = b['name'] ?? id;
          break;
        }
      }
    } catch (e, st) { logQuiet(e, st, 'office_boy#7'); }
    _branchLabelFor = id;
    return _branchLabelCache = name;
  }

  void _openFoodLog() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DasterkhwaanFoodLogScreen(
          branchId: _branchId ?? 'all',
          userName: _effectiveUserName,
        ),
      ),
    );
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final showDonations = _isOfficeBoy || _isExecutive;
    final labels = showDonations
        ? const ['Tokens', 'Donations', 'Donors', 'Boxes', 'History']
        : const ['Tokens', 'History'];
    final icons = showDonations
        ? const [
            Icons.confirmation_number_rounded,
            Icons.volunteer_activism_rounded,
            Icons.people_alt_rounded,
            Icons.inventory_2_rounded,
            Icons.history_rounded,
          ]
        : const [
            Icons.confirmation_number_rounded,
            Icons.history_rounded,
          ];
    final historyIndex = labels.length - 1;
    final nav = _currentNav.clamp(0, historyIndex);
    final isDesk = nav == 0;
    final isHistory = nav == historyIndex;

    // One header: inside the executive shell the shell shows the title, sync
    // and the profile; OfficeErpPage then keeps only the tabs and actions.
    final hosted = HomeModuleHost.isModuleRoot(context);
    final narrow = MediaQuery.sizeOf(context).width < 900;
    final canLogFood = LocalStorageService.canOfficeBoyLogFoodDetails(_branchId ?? '');

    final Widget body;
    if (isDesk) {
      body = _TokensScreen(
        branchId:           _branchId,
        today:              today,
        quantityController: _qtyCtrl,
        pricePerToken:      _pricePerToken,
        selectedSession:    _selectedSession,
        onSessionChanged:   (s) => setState(() => _selectedSession = s),
        onGenerate:         _generateTokens,
        onReverse:          _showReverseTokensDialog,
        todayStats:         _stats,
        showDonationStat:   showDonations,
        narrow:             narrow,
        onSelectQty: (qty) {
          _qtyCtrl.text = qty.toString();
          setState(() {});
        },
      );
    } else if (_branchId == null) {
      body = const GmwfLoadingView();
    } else if (isHistory) {
      body = _HistoryScreen(
        branchId:      _branchId!,
        dateFmt:       _dateFmt,
        pricePerToken: _pricePerToken,
        username:      _effectiveUserName,
      );
    } else if (nav == 1) {
      body = DonationsScreen.embedded(
        branchId:   _branchId!,
        branchName: (LocalStorageService.getActiveUserData()['branchName'] as String?) ?? 'Dasterkhwaan',
        username:   _effectiveUserName,
        userId:     _effectiveUserId,
        role:       UserRole.officeBoy,
      );
    } else if (nav == 2) {
      body = DonorRegistryWidget(
        branchId:   _branchId!,
        branchName: (LocalStorageService.getActiveUserData()['branchName'] as String?) ?? 'Gujrat',
      );
    } else {
      body = DonationBoxesWidget(
        branchId:   _branchId!,
        branchName: 'Dasterkhwaan',
        username:   _effectiveUserName,
        role:       UserRole.officeBoy,
      );
    }

    final page = OfficeErpPage(
      title: 'Office boy',
      subtitle: '$_branchLabel · $_effectiveUserName · ${_displayFmt.format(DateTime.now())}',
      icon: Icons.confirmation_number_rounded,
      breadcrumbs: const ['Dasterkhwaan'],
      actions: [
        // Always visible (the subtitle is dropped inside the shell and on phones).
        Tooltip(
          message: 'Branch',
          child: OfficeErpChip(_branchLabel, icon: Icons.storefront_rounded),
        ),
        if (canLogFood)
          narrow
              ? IconButton(
                  tooltip: 'Food Details & Log',
                  onPressed: _openFoodLog,
                  icon: const Icon(Icons.restaurant_menu_rounded),
                )
              : OutlinedButton.icon(
                  onPressed: _openFoodLog,
                  icon: const Icon(Icons.restaurant_menu_rounded, size: 16),
                  label: const Text('Food Details & Log'),
                ),
        IconButton(
          tooltip: 'Refresh',
          onPressed: _refresh,
          icon: const Icon(Icons.refresh_rounded),
        ),
        // App version, always visible on the office boy's own screen (the shell shows its own).
        if (!hosted)
          Tooltip(
            message: 'App version',
            child: OfficeErpChip('v${AutoUpdateService.currentVersion}'),
          ),
        if (!hosted)
          IconButton(
            tooltip: 'Profile & Settings',
            onPressed: _openSettings,
            icon: const Icon(Icons.person_rounded),
          ),
      ],
      tabs: OfficeErpTabs(
        labels: labels,
        icons: icons,
        selected: nav,
        onChanged: _goToTab,
      ),
      // Upload progress for food tokens, directly under the header.
      banner: (isDesk || isHistory) && _branchId != null ? FoodTokenUploadStrip(branchId: _branchId!) : null,
      // Phones: the whole desk scrolls (issue card first). Wide: the table fills the height.
      scroll: isDesk && narrow,
      // Donations / Donors / Boxes bring their own layout.
      flush: !(isDesk || isHistory),
      child: body,
    );

    // The donation screens opened from here read the role scope; it is kept
    // for them. Colours of this screen come from the app theme only.
    return RoleThemeScope(
      role: RoleTheme.supervisor,
      child: Scaffold(
        backgroundColor: c.background,
        body: SafeArea(child: page),
      ),
    );
  }

  void _openSettings() {
    final uData = LocalStorageService.getActiveUserData();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SettingsPage(userData: Map<String, dynamic>.from(uData)),
      ),
    ).then((_) {
      final refreshed = LocalStorageService.getActiveUserData();
      if (refreshed['name'] != null || refreshed['username'] != null) {
        setState(() {
          _userName = refreshed['name'] as String? ?? refreshed['username'] as String? ?? _userName;
        });
      }
    });
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// DESK: ISSUE FOOD TOKENS + TODAY'S TOKENS
// ─────────────────────────────────────────────────────────────────────────────

typedef _SessionMeta = ({String title, String shortTitle, String urdu, IconData icon});

const Map<String, _SessionMeta> _sessionMeta = {
  'breakfast': (
    title: 'Breakfast (ناشتہ)',
    shortTitle: 'Breakfast',
    urdu: 'ناشتہ کا دسترخوان',
    icon: Icons.wb_sunny_rounded,
  ),
  'lunch': (
    title: 'Lunch (دوپہر)',
    shortTitle: 'Lunch',
    urdu: 'دوپہر کا دسترخوان',
    icon: Icons.sunny,
  ),
  'dinner': (
    title: 'Dinner (رات)',
    shortTitle: 'Dinner',
    urdu: 'رات کا دسترخوان',
    icon: Icons.nightlight_round,
  ),
};

/// One of today's tokens, read once per box change.
class _TokenRow {
  const _TokenRow({
    required this.rowKey,
    required this.number,
    required this.served,
    required this.session,
    required this.time,
    required this.issuedBy,
    required this.notUploaded,
  });
  final String rowKey;
  final int number;
  final bool served;
  final String session;
  final DateTime? time;
  final String issuedBy;

  /// Issued here and still waiting for the cloud.
  final bool notUploaded;
}

class _TokensScreen extends StatefulWidget {
  final String? branchId;
  final String today;
  final TextEditingController quantityController;
  final double pricePerToken;
  final String selectedSession;
  final ValueChanged<String> onSessionChanged;
  final VoidCallback onGenerate;
  final VoidCallback onReverse;
  final Map<String, dynamic> todayStats;
  final bool showDonationStat;
  final bool narrow;
  final Function(int) onSelectQty;

  const _TokensScreen({
    this.branchId,
    required this.today,
    required this.quantityController,
    required this.pricePerToken,
    required this.selectedSession,
    required this.onSessionChanged,
    required this.onGenerate,
    required this.onReverse,
    required this.todayStats,
    required this.showDonationStat,
    required this.narrow,
    required this.onSelectQty,
  });

  @override
  State<_TokensScreen> createState() => _TokensScreenState();
}

class _TokensScreenState extends State<_TokensScreen> {
  String _feedFilter = 'all';
  final DateFormat _timeFmt = DateFormat('hh:mm a');

  // Today's tokens are read when the box changes (debounced), never during a
  // rebuild: typing a quantity or tapping a session no longer scans the box.
  Box? _box;
  DebouncedBoxListenable? _boxListenable;
  List<_TokenRow> _allRows = const [];
  List<_TokenRow> _shownRows = const [];

  @override
  void initState() {
    super.initState();
    if (Hive.isBoxOpen('dasterkhwaan_tokens')) {
      _attachBox(Hive.box('dasterkhwaan_tokens'));
    } else {
      LocalStorageService.openBoxSafe('dasterkhwaan_tokens').then((box) {
        if (!mounted) return;
        setState(() => _attachBox(box));
      });
    }
  }

  void _attachBox(Box box) {
    _box = box;
    _boxListenable = DebouncedBoxListenable.shared(box)..addListener(_onBoxChanged);
    _readRows();
  }

  void _onBoxChanged() {
    if (!mounted) return;
    setState(_readRows);
  }

  @override
  void didUpdateWidget(covariant _TokensScreen old) {
    super.didUpdateWidget(old);
    if (old.today != widget.today || old.branchId != widget.branchId) _readRows();
  }

  @override
  void dispose() {
    _boxListenable?.removeListener(_onBoxChanged);
    super.dispose();
  }

  /// Today's tokens of this branch, newest number first. The raw record is
  /// checked first (the box holds every day and branch); only matches are read.
  void _readRows() {
    final box = _box;
    final rows = <_TokenRow>[];
    if (box != null && box.isOpen && widget.branchId != null) {
      final Set<String> seenTokenNumbers = {};
      for (final raw in box.values) {
        if (raw is Map && raw['dateKey'] == widget.today && raw['branchId'] == widget.branchId) {
          final tokenNum = (raw['number'] as num?)?.toInt() ?? 0;
          if (tokenNum > 0 && !seenTokenNumbers.add(foodTokenShowKey(raw))) continue;
          String rawSession = (raw['session'] as String? ?? 'lunch').toLowerCase();
          if (rawSession == 'evening' || rawSession == 'night') {
            rawSession = 'dinner';
          } else if (rawSession == 'morning') {
            rawSession = 'lunch';
          }
          DateTime? tTime;
          if (raw['time'] is String) {
            tTime = DateTime.tryParse(raw['time']);
          } else if (raw['timestamp'] is String) {
            tTime = DateTime.tryParse(raw['timestamp']);
          }
          final id = (raw['id'] ?? raw['localId'] ?? '').toString();
          rows.add(_TokenRow(
            rowKey: id.isNotEmpty ? id : 'row_${rows.length}_$tokenNum',
            number: tokenNum,
            served: raw['served'] == true,
            session: rawSession,
            time: tTime,
            issuedBy: (raw['issuedBy'] ?? '').toString(),
            notUploaded: raw['syncStatus'] == 'pending' && raw['synced'] != true,
          ));
        }
      }
      rows.sort((a, b) => b.number.compareTo(a.number));
    }
    _allRows = rows;
    _applyFilter();
  }

  void _applyFilter() {
    _shownRows = _feedFilter == 'all' ? _allRows : [for (final r in _allRows) if (r.session == _feedFilter) r];
  }

  void _setFilter(String v) => setState(() {
        _feedFilter = v;
        _applyFilter();
      });

  List<String> _sessionsToRender() {
    final conf = CampSessionService.getDasterkhwaanSessionConfig(widget.branchId);
    final availableSessions = ['breakfast', 'lunch', 'dinner']
        .where((s) => conf.containsKey(s) && (conf[s] is Map && (conf[s] as Map)['enabled'] == true))
        .toList();
    return availableSessions.isNotEmpty ? availableSessions : ['breakfast', 'lunch', 'dinner'];
  }

  int _stat(String key) => (widget.todayStats[key] as num?)?.toInt() ?? 0;

  @override
  Widget build(BuildContext context) {
    final sessions = _sessionsToRender();
    final stats = _statStrip(context, sessions);
    final issue = _issueCard(context, sessions);
    final tokens = _tokensCard(context, sessions);

    if (widget.narrow) {
      // Phones: the page scrolls; issuing comes first, figures and the list follow.
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          issue,
          const SizedBox(height: Gsp.sp3),
          stats,
          const SizedBox(height: Gsp.sp3),
          SizedBox(height: 520, child: tokens),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        stats,
        const SizedBox(height: Gsp.sp3),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: 440, child: SingleChildScrollView(child: issue)),
              const SizedBox(width: Gsp.sp4),
              Expanded(child: tokens),
            ],
          ),
        ),
      ],
    );
  }

  // ── Figures (only what the screen already counted) ─────────────────────────
  Widget _statStrip(BuildContext context, List<String> sessions) {
    final c = context.comfort;
    final total = _stat('total');
    final served = _stat('served');
    final donCount = _stat('donations');
    final donAmount = (widget.todayStats['donationAmount'] as num? ?? 0.0).toDouble();
    return OfficeErpStatStrip([
      OfficeErpStat(
        label: 'Issued',
        value: '$total',
        icon: Icons.confirmation_number_rounded,
        onTap: () => _setFilter('all'),
      ),
      OfficeErpStat(label: 'Pending', value: '${total - served}', icon: Icons.hourglass_top_rounded, color: c.warning),
      OfficeErpStat(label: 'Served', value: '$served', icon: Icons.check_circle_rounded, color: c.success),
      for (final sKey in sessions)
        OfficeErpStat(
          label: (_sessionMeta[sKey] ?? _sessionMeta['dinner']!).shortTitle,
          value: '${_stat('${sKey}Total')}',
          caption: '${_stat('${sKey}Total') - _stat('${sKey}Served')} wait',
          icon: (_sessionMeta[sKey] ?? _sessionMeta['dinner']!).icon,
          color: c.textSecondary,
          onTap: () => _setFilter(sKey),
        ),
      OfficeErpStat(
        label: "Today's Food Revenue",
        value: 'PKR ${(total * widget.pricePerToken).toStringAsFixed(0)}',
        caption: 'PKR ${widget.pricePerToken.toInt()} / token',
        icon: Icons.toll_rounded,
      ),
      if (widget.showDonationStat || donCount > 0)
        OfficeErpStat(
          label: "Today's Donations",
          value: 'PKR ${donAmount.toStringAsFixed(0)}',
          caption: '$donCount contributions recorded',
          icon: Icons.volunteer_activism_rounded,
          color: c.textSecondary,
        ),
    ]);
  }

  // ── Issue card: large touch targets, flat style ────────────────────────────
  Widget _issueCard(BuildContext context, List<String> sessions) {
    final c = context.comfort;
    final qty = int.tryParse(widget.quantityController.text) ?? 1;
    final currentKey = widget.selectedSession.toLowerCase();
    final meta = _sessionMeta[currentKey] ?? _sessionMeta['dinner']!;
    final nextStart = _stat('total') + 1;
    final endNum = nextStart + qty - 1;
    final rangeText = qty == 1 ? 'Token #$nextStart' : 'Tokens #$nextStart → #$endNum';
    final totalPKR = (qty * widget.pricePerToken).toStringAsFixed(0);
    // Phones (user, 2026-12-08: "way too big"): the same steps in about half the
    // height, so the Issue button and today's tokens show without scrolling. Touch
    // targets stay 44 px or more.
    final phone = MediaQuery.sizeOf(context).width < 600;

    return OfficeErpCard(
      expand: false,
      title: 'Food Tokens',
      subtitle: 'PKR ${widget.pricePerToken.toInt()} / token',
      actions: [
        Padding(
          padding: const EdgeInsetsDirectional.only(end: Gsp.sp2),
          child: Text('طعام لنگر', style: GText.urdu(c.textSecondary, size: 14)),
        ),
      ],
      padding: EdgeInsets.all(phone ? Gsp.sp3 : Gsp.sp4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. Session
          if (!phone) ...[
            Text('SESSION', style: GText.overline(c.textMuted)),
            const SizedBox(height: Gsp.sp2),
          ],
          Row(
            children: [
              for (final (i, sKey) in sessions.indexed) ...[
                if (i > 0) const SizedBox(width: Gsp.sp2),
                Expanded(child: _sessionButton(context, sKey, compact: phone)),
              ],
            ],
          ),
          SizedBox(height: phone ? Gsp.sp2 : Gsp.sp4),

          // 2. What will be issued
          Container(
            padding: EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: phone ? Gsp.sp2 : Gsp.sp3),
            decoration: BoxDecoration(
              color: c.surfaceSunken,
              borderRadius: OfficeErp.radius,
              border: Border.all(color: c.border),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('NEXT IN QUEUE', style: GText.overline(c.textMuted)),
                      const SizedBox(height: 2),
                      Text(rangeText,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: phone ? GText.body1Bold(c.textPrimary) : GText.h3(c.textPrimary)),
                      if (!phone)
                        Text(
                          '${meta.shortTitle} Session · ${_sessionUrdu(currentKey)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GText.caption(c.textSecondary),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: Gsp.sp3),
                Text(
                  '$qty Meal${qty > 1 ? "s" : ""} · PKR $totalPKR',
                  style: GText.body2Bold(c.textPrimary),
                ),
              ],
            ),
          ),
          SizedBox(height: phone ? Gsp.sp2 : Gsp.sp4),

          // 3. Quantity
          if (!phone) ...[
            Row(
              children: [
                Expanded(child: Text('TOKEN QUANTITY', style: GText.overline(c.textMuted))),
                Text('= PKR $totalPKR', style: GText.body2Bold(c.textPrimary)),
              ],
            ),
            const SizedBox(height: Gsp.sp2),
          ],
          Row(
            children: [
              _stepButton(
                context,
                icon: Icons.remove_rounded,
                tooltip: 'Less',
                onTap: qty > 1
                    ? () {
                        HapticFeedback.selectionClick();
                        widget.onSelectQty(qty - 1);
                      }
                    : null,
              ),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '$qty',
                      style: (phone ? GText.h2(c.textPrimary) : GText.statLg(c.textPrimary))
                          .copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                    if (!phone)
                      Text(
                        '${qty == 1 ? "1 Meal" : "$qty Meals"} · PKR $totalPKR',
                        style: GText.caption(c.textSecondary),
                      ),
                  ],
                ),
              ),
              _stepButton(
                context,
                icon: Icons.add_rounded,
                tooltip: 'More',
                onTap: () {
                  HapticFeedback.selectionClick();
                  widget.onSelectQty(qty + 1);
                },
              ),
            ],
          ),
          SizedBox(height: phone ? Gsp.sp2 : Gsp.sp3),
          if (phone)
            // One line of quick amounts that scrolls sideways.
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (final (i, preset) in const [1, 2, 3, 5, 10, 20, 50].indexed) ...[
                  if (i > 0) const SizedBox(width: Gsp.sp2),
                  _presetButton(context, preset, selected: qty == preset),
                ],
              ]),
            )
          else
            Wrap(
              spacing: Gsp.sp2,
              runSpacing: Gsp.sp2,
              children: [
                for (final preset in const [1, 2, 3, 5, 10, 20, 50]) _presetButton(context, preset, selected: qty == preset),
              ],
            ),
          SizedBox(height: phone ? Gsp.sp2 : Gsp.sp3),
          TextField(
            controller: widget.quantityController,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (_) => setState(() {}),
            style: GText.body1Bold(c.textPrimary),
            decoration: InputDecoration(
              isDense: phone,
              prefixIcon: const Icon(Icons.dialpad_rounded, size: 20),
              suffixText: '= PKR $totalPKR',
              hintText: phone ? 'Other quantity…' : 'Enter custom token quantity…',
            ),
          ),
          SizedBox(height: phone ? Gsp.sp3 : Gsp.sp4),

          // 4. Issue (the one primary action)
          SizedBox(
            height: phone ? 52 : 64,
            child: FilledButton(
              onPressed: widget.onGenerate,
              style: FilledButton.styleFrom(
                backgroundColor: c.brand,
                foregroundColor: c.onBrand,
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4),
              ),
              child: Row(
                children: [
                  Icon(meta.icon, size: 24, color: c.onBrand),
                  const SizedBox(width: Gsp.sp3),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Issue $qty ${meta.shortTitle} Token${qty > 1 ? "s" : ""}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GText.body1Bold(c.onBrand),
                        ),
                        Text(
                          'PKR $totalPKR · ${_sessionUrdu(widget.selectedSession)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GText.caption(c.onBrand),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: Gsp.sp2),

          // 5. Reverse
          SizedBox(
            height: phone ? 44 : 48,
            child: OutlinedButton.icon(
              onPressed: widget.onReverse,
              style: OutlinedButton.styleFrom(
                foregroundColor: c.danger,
                side: BorderSide(color: c.danger.withValues(alpha: 0.45)),
              ),
              icon: const Icon(Icons.undo_rounded, size: 18),
              label: const Text('Reverse / Void Issued Tokens'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sessionButton(BuildContext context, String id, {bool compact = false}) {
    final c = context.comfort;
    final meta = _sessionMeta[id] ?? _sessionMeta['dinner']!;
    final active = widget.selectedSession.toLowerCase() == id.toLowerCase();
    final fg = active ? c.brand : c.textSecondary;
    return Semantics(
      button: true,
      selected: active,
      child: Material(
        color: active ? c.brandSoft : c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: OfficeErp.radius,
          side: BorderSide(color: active ? c.brand : c.border, width: active ? 2 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            widget.onSessionChanged(id);
          },
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: compact ? 46 : 76),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Gsp.sp2, horizontal: Gsp.sp1),
              child: compact
                  // Phones: icon, name and Urdu name on one line.
                  ? Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(meta.icon, size: 18, color: fg),
                      const SizedBox(width: Gsp.sp2),
                      Flexible(
                        child: Text(
                          meta.shortTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GText.body2Bold(active ? c.brand : c.textPrimary),
                        ),
                      ),
                      const SizedBox(width: Gsp.sp2),
                      Flexible(
                        child: Text(
                          meta.urdu.replaceAll(' کا دسترخوان', ''),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GText.urdu(fg, size: 13),
                        ),
                      ),
                    ])
                  : Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(meta.icon, size: 22, color: fg),
                  const SizedBox(height: 2),
                  Text(
                    meta.shortTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GText.body2Bold(active ? c.brand : c.textPrimary),
                  ),
                  Text(
                    meta.urdu.replaceAll(' کا دسترخوان', ''),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GText.urdu(fg, size: 13),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _stepButton(BuildContext context, {required IconData icon, required String tooltip, VoidCallback? onTap}) {
    final c = context.comfort;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: c.surfaceSunken,
        shape: RoundedRectangleBorder(borderRadius: OfficeErp.radius, side: BorderSide(color: c.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: MediaQuery.sizeOf(context).width < 600 ? 56 : 64,
            height: MediaQuery.sizeOf(context).width < 600 ? 44 : 56,
            child: Icon(icon, size: 24, color: onTap == null ? c.textMuted : c.textPrimary),
          ),
        ),
      ),
    );
  }

  Widget _presetButton(BuildContext context, int preset, {required bool selected}) {
    final c = context.comfort;
    return Material(
      color: selected ? c.brandSoft : c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: OfficeErp.radius,
        side: BorderSide(color: selected ? c.brand : c.border, width: selected ? 2 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          widget.onSelectQty(preset);
        },
        child: SizedBox(
          width: 52,
          height: 48,
          child: Center(
            child: Text('$preset', style: GText.body1Bold(selected ? c.brand : c.textPrimary)),
          ),
        ),
      ),
    );
  }

  // ── Today's tokens: a table, not a feed of cards ───────────────────────────
  Widget _tokensCard(BuildContext context, List<String> sessions) {
    final c = context.comfort;
    return OfficeErpCard(
      title: "Today's Issued Tokens",
      subtitle: 'Live feed of meal tickets for today',
      toolbar: OfficeErpToolbar(
        filters: [
          OfficeErpFilter<String>(
            label: 'Session',
            value: _feedFilter,
            width: 170,
            options: {
              'all': 'All',
              for (final sKey in sessions) sKey: (_sessionMeta[sKey] ?? _sessionMeta['dinner']!).shortTitle,
            },
            onChanged: _setFilter,
          ),
        ],
      ),
      child: _box == null
          ? Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)))
          : OfficeErpTable<_TokenRow>(
              rows: _shownRows,
              rowKey: (r) => r.rowKey,
              minWidth: 560,
              pageSizes: const [25, 50, 100],
              empty: _emptyTokens(context),
              columns: [
                OfficeErpColumn(
                  label: 'Token',
                  width: 76,
                  sortValue: (r) => r.number,
                  cell: (r) => OfficeErpCell.mono(context, '#${r.number}'),
                ),
                OfficeErpColumn(
                  label: 'Session',
                  flex: 3,
                  sortValue: (r) => r.session,
                  cell: (r) {
                    final meta = _sessionMeta[r.session] ?? _sessionMeta['dinner']!;
                    return Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(meta.icon, size: 14, color: c.textMuted),
                      const SizedBox(width: Gsp.sp2),
                      Flexible(child: OfficeErpCell.text(context, meta.shortTitle)),
                    ]);
                  },
                ),
                OfficeErpColumn(
                  label: 'Time',
                  flex: 2,
                  sortValue: (r) => r.time?.millisecondsSinceEpoch ?? 0,
                  cell: (r) => OfficeErpCell.mono(context, r.time != null ? _timeFmt.format(r.time!) : 'Today'),
                ),
                OfficeErpColumn(
                  label: 'Issued by',
                  flex: 3,
                  hideBelow: 640,
                  sortValue: (r) => r.issuedBy.toLowerCase(),
                  cell: (r) => OfficeErpCell.text(context, r.issuedBy, muted: true),
                ),
                OfficeErpColumn(
                  label: 'Status',
                  flex: 2,
                  sortValue: (r) => r.served ? 1 : 0,
                  cell: (r) => r.served
                      ? OfficeErpChip('Served', color: c.success, icon: Icons.check_circle_rounded)
                      : OfficeErpChip('Waiting', color: c.warning, icon: Icons.hourglass_top_rounded),
                ),
                OfficeErpColumn(
                  label: 'Upload',
                  flex: 3,
                  sortValue: (r) => r.notUploaded ? 0 : 1,
                  cell: (r) => r.notUploaded
                      ? OfficeErpChip('Not uploaded', color: c.warning, icon: Icons.cloud_upload_outlined)
                      : const SizedBox.shrink(),
                ),
              ],
            ),
    );
  }

  Widget _emptyTokens(BuildContext context) {
    return const Center(
      child: SingleChildScrollView(
        child: GmwfEmptyState(
          illustration: GEmptyIllustrationKind.kitchen,
          title: 'No tokens issued today yet',
          message: 'Choose the session and quantity above to issue tokens.',
          compact: true,
        ),
      ),
    );
  }

  String _sessionUrdu(String session) {
    final s = session.toLowerCase();
    if (s == 'breakfast') return 'ناشتہ کا دسترخوان';
    if (s == 'lunch' || s == 'morning') return 'دوپہر کا دسترخوان';
    return 'رات کا دسترخوان';
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// HISTORY
// ═══════════════════════════════════════════════════════════════════════════

/// One token of the selected day (from this PC and, when reachable, the cloud).
class _HistTokenRow {
  _HistTokenRow(Map<String, dynamic> t, int index)
      : rowKey = '${t['key'] ?? ''}#$index',
        number = (t['number'] as int?) ?? 0,
        served = t['served'] == true,
        time = t['time'] is DateTime ? t['time'] as DateTime : null,
        servedTime = t['servedTime'] is DateTime ? t['servedTime'] as DateTime : null,
        notUploaded = t['notUploaded'] == true;
  final String rowKey;
  final int number;
  final bool served;
  final DateTime? time;
  final DateTime? servedTime;
  final bool notUploaded;
}

/// One donation of the selected day or month.
class _HistDonationRow {
  _HistDonationRow(this.data, int index) : rowKey = 'don#$index';
  final Map<String, dynamic> data;
  final String rowKey;

  String get donor => data['donorName']?.toString() ?? 'Walk-in Donor';
  String get type => (data['type'] ?? 'General').toString();
  double get amount => (data['amount'] as num? ?? 0).toDouble();
  String get status => data['status']?.toString() ?? 'pending';
  DateTime? get time => data['time'] is DateTime ? data['time'] as DateTime : null;
}

class _HistoryScreen extends StatefulWidget {
  final String branchId;
  final DateFormat dateFmt;
  final double pricePerToken;
  final String username;

  const _HistoryScreen({
    required this.branchId,
    required this.dateFmt,
    required this.pricePerToken,
    this.username = '',
  });

  @override
  State<_HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<_HistoryScreen> {
  DateTime _selectedDate = DateTime.now();
  bool _isMonthView = false;

  /// Which list the table shows: 0 tokens (day view only), 1 donations, 2 boxes.
  int _list = 0;

  // The history is read when the day / month changes (or on Reload), not on
  // every rebuild: picking a list or sorting a column must not fetch again.
  late Future<Map<String, dynamic>> _future;
  Map<String, dynamic>? _rowsFor;
  List<_HistTokenRow> _tokenRows = const [];
  List<_HistDonationRow> _donationRows = const [];

  final DateFormat _timeFmt = DateFormat('hh:mm a');
  final DateFormat _dayTimeFmt = DateFormat('dd MMM, hh:mm a');

  @override
  void initState() {
    super.initState();
    _future = _fetchHistoryData();
  }

  @override
  void didUpdateWidget(covariant _HistoryScreen old) {
    super.didUpdateWidget(old);
    if (old.branchId != widget.branchId || old.username != widget.username) {
      _future = _fetchHistoryData();
    }
  }

  void _show({DateTime? date, bool? month}) {
    setState(() {
      if (date != null) _selectedDate = date;
      if (month != null) _isMonthView = month;
      _future = _fetchHistoryData();
    });
  }

  bool get _atLatest {
    final now = DateTime.now();
    return _isMonthView
        ? (_selectedDate.year == now.year && _selectedDate.month == now.month)
        : widget.dateFmt.format(_selectedDate) == widget.dateFmt.format(now);
  }

  void _step(int dir) {
    if (_isMonthView) {
      _show(date: DateTime(_selectedDate.year, _selectedDate.month + dir, 1));
    } else {
      _show(date: dir < 0 ? _selectedDate.subtract(const Duration(days: 1)) : _selectedDate.add(const Duration(days: 1)));
    }
  }

  Future<void> _pickDate() async {
    final picked = await showGmwfDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2024),
      lastDate: DateTime.now(),
    );
    if (picked != null) _show(date: picked);
  }

  Future<Map<String, dynamic>> _fetchHistoryData() async {
    await DonationsLocalStorage.init();
    await DonationBoxStorage.init();
    final box = await LocalStorageService.openBoxSafe('dasterkhwaan_tokens');
    final activeUser = LocalStorageService.getActiveUserData();
    final uid = (activeUser['uid'] ?? activeUser['id'] ?? activeUser['userId'] ?? FirebaseAuth.instance.currentUser?.uid ?? '').toString().trim();
    final userRole = (activeUser['role'] ?? '').toString().toLowerCase().trim();
    final isExecutive = userRole.contains('admin') ||
        userRole.contains('chairman') ||
        userRole.contains('ceo') ||
        userRole.contains('manager') ||
        userRole.contains('supervisor') ||
        userRole.contains('principal');
    final cleanBranch = LocalStorageService.sanitizeBranchId(widget.branchId);
    final dateKey = widget.dateFmt.format(_selectedDate);
    final monthKey = '${_selectedDate.year}-${_selectedDate.month.toString().padLeft(2, '0')}';
    final myUsername = widget.username.toLowerCase().trim();

    // Tokens entered on other PCs: the regular download brings only the last 7 days, so an
    // older day or a whole month showed only what this PC itself had issued.
    try {
      final now = DateTime.now();
      final monthEnd = DateTime(_selectedDate.year, _selectedDate.month + 1, 0);
      final end = _isMonthView ? (monthEnd.isAfter(now) ? now : monthEnd) : _selectedDate;
      if (_isMonthView || now.difference(_selectedDate).inDays >= 7) {
        await LocalStorageService.downloadDasterkhwaanTokens(
          cleanBranch,
          days: _isMonthView ? end.day : 1,
          endDate: end,
        ).timeout(const Duration(seconds: 25));
      }
    } catch (_) {
      // Shown from this PC's copy; the failure is in the sync log.
    }

    int totalTokens = 0;
    int servedTokens = 0;
    int dayTokens = 0, dayServed = 0;
    int nightTokens = 0, nightServed = 0;
    final List<Map<String, dynamic>> tokenList = [];
    final List<Map<String, dynamic>> donationList = [];
    final Set<String> seenTokenUniqueKeys = {};
    final Set<String> seenDonationKeys = {};

    // 1. Read tokens from Local Hive Box first (Instant offline access)
    try {
      for (final raw in box.values) {
        if (raw is Map) {
          final t = Map<String, dynamic>.from(raw);
          final tDate = t['dateKey']?.toString() ?? '';
          final tBranch = LocalStorageService.sanitizeBranchId(t['branchId']?.toString());
          final matchesBranch = tBranch.isEmpty || tBranch == cleanBranch;
          final matchesDate = _isMonthView ? tDate.startsWith(monthKey) : tDate == dateKey;

          if (matchesBranch && matchesDate) {
            final tNum = (t['number'] as num?)?.toInt() ?? 0;
            final tUniqueKey = '${tDate}_${foodTokenShowKey(t)}';
            final tId = (t['id'] ?? t['localId'] ?? tUniqueKey).toString();

            if (tNum > 0 && seenTokenUniqueKeys.contains(tUniqueKey)) {
              // Second copy of the same token (same number, same issuing PC); merge served status
                Map<String, dynamic>? existing;
                for (final item in tokenList) {
                  if (item['key'] == tUniqueKey) {
                    existing = item;
                    break;
                  }
                }
                if (existing != null && existing['served'] != true) {
                  existing['served'] = true;
                  servedTokens++;
                  final sess = (t['session'] ?? '').toString().toLowerCase();
                  if (sess == 'dinner' || sess == 'night' || sess == 'evening') {
                    nightServed++;
                  } else {
                    dayServed++;
                  }
                }
              continue;
            }

            seenTokenUniqueKeys.add(tUniqueKey);
            seenTokenUniqueKeys.add(tId);
            totalTokens++;
            final isServed = t['served'] == true;
            if (isServed) servedTokens++;

            final sess = (t['session'] ?? '').toString().toLowerCase();
            final isNight = sess == 'dinner' || sess == 'night' || sess == 'evening';
            if (isNight) {
              nightTokens++;
              if (isServed) nightServed++;
            } else {
              dayTokens++;
              if (isServed) dayServed++;
            }

            if (!_isMonthView) {
              DateTime? tTime;
              if (t['time'] is DateTime) {
                tTime = t['time'];
              } else if (t['time'] is String) {
                tTime = DateTime.tryParse(t['time']);
              }
              DateTime? sTime;
              if (t['servedTime'] is DateTime) {
                sTime = t['servedTime'];
              } else if (t['servedTime'] is String) {
                sTime = DateTime.tryParse(t['servedTime']);
              }

              tokenList.add({
                'key': tUniqueKey,
                'number': tNum,
                'served': isServed,
                'time': tTime,
                'servedTime': sTime,
                // Shown as "not uploaded yet" in the history list.
                'notUploaded': (t['syncStatus'] ?? '').toString() == 'pending' && t['synced'] != true,
              });
            }
          }
        }
      }
      tokenList.sort((a, b) => ((a['number'] as int?) ?? 0).compareTo((b['number'] as int?) ?? 0));
    } catch (e) {
      debugPrint('[OfficeBoyHistory] Local token read error: $e');
    }

    // 2. Read local donations from Hive for this office boy
    try {
      final allLocalDonations = DonationsLocalStorage.getAllDonations(widget.branchId);
      final localList = allLocalDonations.where((d) {
        final matchesDate = _isMonthView ? d.date.startsWith(monthKey) : d.date == dateKey;
        if (!matchesDate) return false;
        final dCollector = (d.collectorId ?? '').trim();
        final dRecorded = d.recordedBy.toLowerCase().trim();
        final matchesUser = isExecutive ||
            (uid.isNotEmpty && dCollector == uid) ||
            (myUsername.isNotEmpty && dRecorded == myUsername) ||
            dCollector.isEmpty;
        return matchesUser;
      }).toList();

      for (var d in localList) {
        final lid = d.localId.trim();
        final fid = (d.firestoreId ?? '').trim();
        final rno = (d.receiptNo).trim();
        final amt = d.amount > 0 ? d.amount : (d.probableAmount ?? 0.0);
        final contentKey = '${d.date}_${amt.toStringAsFixed(0)}_${d.donorName.trim().toLowerCase()}';

        if (seenDonationKeys.contains(lid) ||
            (fid.isNotEmpty && seenDonationKeys.contains(fid)) ||
            (rno.isNotEmpty && seenDonationKeys.contains(rno)) ||
            seenDonationKeys.contains(contentKey)) {
          continue;
        }

        if (lid.isNotEmpty) seenDonationKeys.add(lid);
        if (fid.isNotEmpty) seenDonationKeys.add(fid);
        if (rno.isNotEmpty) seenDonationKeys.add(rno);
        seenDonationKeys.add(contentKey);

        donationList.add({
          'donorName':  d.donorName,
          'amount':     amt,
          'type':       d.categoryId,
          'status':     d.status,
          'syncStatus': d.syncStatus,
          'localId':    d.localId,
          'time':       DateTime.tryParse(d.timestamp ?? ''),
        });
      }
    } catch (e) {
      debugPrint('[OfficeBoyHistory] Local donation read error: $e');
    }

    // 3. Optional Non-blocking Cloud Sync Merge (with short timeout)
    try {
      if (!_isMonthView) {
        final tokensSnap = await FirebaseFirestore.instance
            .collection('branches').doc(cleanBranch)
            .collection('dasterkhwaan').doc(dateKey)
            .collection('tokens')
            .get()
            .timeout(const Duration(seconds: 3));

        for (final doc in tokensSnap.docs) {
          final data = doc.data();
          final tNum = (data['number'] as num?)?.toInt() ?? 0;
          final tUniqueKey = '${dateKey}_${foodTokenShowKey(data, doc.id)}';
          final tId = doc.id;

          if (tNum > 0 && (seenTokenUniqueKeys.contains(tUniqueKey) || seenTokenUniqueKeys.contains(tId))) {
            // Already counted from Hive; update served status if needed
            if (data['served'] == true) {
              Map<String, dynamic>? existing;
              for (final item in tokenList) {
                if (item['key'] == tUniqueKey) {
                  existing = item;
                  break;
                }
              }
              if (existing != null && existing['served'] != true) {
                existing['served'] = true;
                servedTokens++;
                final sess = (data['session'] ?? '').toString().toLowerCase();
                if (sess == 'dinner' || sess == 'night' || sess == 'evening') {
                  nightServed++;
                } else {
                  dayServed++;
                }
              }
            }
            continue;
          }

          seenTokenUniqueKeys.add(tUniqueKey);
          seenTokenUniqueKeys.add(tId);
          totalTokens++;
          final isServed = data['served'] == true;
          if (isServed) servedTokens++;

          final sess = (data['session'] ?? '').toString().toLowerCase();
          final isNight = sess == 'dinner' || sess == 'night' || sess == 'evening';
          if (isNight) {
            nightTokens++;
            if (isServed) nightServed++;
          } else {
            dayTokens++;
            if (isServed) dayServed++;
          }

          tokenList.add({
            'key':        tUniqueKey,
            'number':     tNum,
            'served':     isServed,
            'time':       (data['time'] as Timestamp?)?.toDate(),
            'servedTime': (data['servedTime'] as Timestamp?)?.toDate(),
          });
        }
        tokenList.sort((a, b) => ((a['number'] as int?) ?? 0).compareTo((b['number'] as int?) ?? 0));

        try {
          final donationsSnap = await FirebaseFirestore.instance
              .collection('branches')
              .doc(cleanBranch)
              .collection('donations')
              .where('branchId', isEqualTo: cleanBranch)
              .where('date', isEqualTo: dateKey)
              .get()
              .timeout(const Duration(seconds: 3));

          for (var d in donationsSnap.docs) {
            final data = d.data();
            final dCollector = (data['collectorId'] ?? '').toString().trim();
            final dRecorded = (data['recordedBy'] ?? '').toString().toLowerCase().trim();
            final matchesUser = isExecutive ||
                (uid.isNotEmpty && dCollector == uid) ||
                (myUsername.isNotEmpty && dRecorded == myUsername) ||
                dCollector.isEmpty;
            if (!matchesUser) continue;

            final lid = (data['localId'] as String? ?? '').trim();
            final fid = d.id.trim();
            final rno = (data['receiptNo'] as String? ?? '').trim();
            final amt = (data['amount'] as num? ?? 0.0).toDouble();
            final dDate = (data['date'] as String? ?? dateKey).trim();
            final dDonor = (data['donorName'] as String? ?? 'Walk-in Donor').trim().toLowerCase();
            final contentKey = '${dDate}_${amt.toStringAsFixed(0)}_$dDonor';

            if ((lid.isNotEmpty && seenDonationKeys.contains(lid)) ||
                seenDonationKeys.contains(fid) ||
                (rno.isNotEmpty && seenDonationKeys.contains(rno)) ||
                seenDonationKeys.contains(contentKey)) {
              continue;
            }

            if (lid.isNotEmpty) seenDonationKeys.add(lid);
            seenDonationKeys.add(fid);
            if (rno.isNotEmpty) seenDonationKeys.add(rno);
            seenDonationKeys.add(contentKey);

            donationList.add({
              ...data,
              'donorName':  data['donorName']  ?? 'Walk-in Donor',
              'amount':     amt,
              'type':       data['categoryId'] ?? 'GMWF',
              'status':     data['status']     ?? 'pending',
              'time':       (data['time']      as Timestamp?)?.toDate(),
            });
          }
        } catch (e, st) { logQuiet(e, st, 'office_boy#8'); }
      } else {
        try {
          final donationsSnap = await FirebaseFirestore.instance
              .collection('branches')
              .doc(cleanBranch)
              .collection('donations')
              .where('branchId', isEqualTo: cleanBranch)
              .get()
              .timeout(const Duration(seconds: 3));

          for (var d in donationsSnap.docs) {
            final data = d.data();
            final dtStr = data['date']?.toString() ?? '';
            if (dtStr.startsWith(monthKey)) {
              final dCollector = (data['collectorId'] ?? '').toString().trim();
              final dRecorded = (data['recordedBy'] ?? '').toString().toLowerCase().trim();
              final matchesUser = isExecutive ||
                  (uid.isNotEmpty && dCollector == uid) ||
                  (myUsername.isNotEmpty && dRecorded == myUsername) ||
                  dCollector.isEmpty;
              if (!matchesUser) continue;

              final lid = (data['localId'] as String? ?? '').trim();
              final fid = d.id.trim();
              final rno = (data['receiptNo'] as String? ?? '').trim();
              final amt = (data['amount'] as num? ?? 0.0).toDouble();
              final dDate = dtStr.trim();
              final dDonor = (data['donorName'] as String? ?? 'Walk-in Donor').trim().toLowerCase();
              final contentKey = '${dDate}_${amt.toStringAsFixed(0)}_$dDonor';

              if ((lid.isNotEmpty && seenDonationKeys.contains(lid)) ||
                  seenDonationKeys.contains(fid) ||
                  (rno.isNotEmpty && seenDonationKeys.contains(rno)) ||
                  seenDonationKeys.contains(contentKey)) {
                continue;
              }

              if (lid.isNotEmpty) seenDonationKeys.add(lid);
              seenDonationKeys.add(fid);
              if (rno.isNotEmpty) seenDonationKeys.add(rno);
              seenDonationKeys.add(contentKey);

              donationList.add({
                ...data,
                'donorName':  data['donorName']  ?? 'Walk-in Donor',
                'amount':     amt,
                'type':       data['categoryId'] ?? 'GMWF',
                'status':     data['status']     ?? 'pending',
                'time':       (data['time']      as Timestamp?)?.toDate(),
              });
            }
          }
        } catch (e, st) { logQuiet(e, st, 'office_boy#9'); }
      }
    } catch (e, st) { logQuiet(e, st, 'office_boy#10'); }

    final totalRevenue = totalTokens * widget.pricePerToken;
    final totalDonations = donationList.fold<double>(
        0.0, (acc, d) => acc + (d['amount'] as num? ?? 0).toDouble());

    // ── Physical Box Openings ──
    final allOpenings = DonationBoxStorage.getOpenings(widget.branchId);
    final boxOpenings = allOpenings.where((op) {
      final opDate = DateTime.tryParse(op.openDate);
      if (opDate == null) return false;
      if (_isMonthView) {
        return opDate.year == _selectedDate.year && opDate.month == _selectedDate.month;
      } else {
        return widget.dateFmt.format(opDate) == dateKey;
      }
    }).toList();
    final totalBoxAmount = boxOpenings.fold<double>(0.0, (acc, op) => acc + op.amount);

    return {
      'totalTokens':    totalTokens,
      'servedTokens':   servedTokens,
      'dayTokens':      dayTokens,
      'dayServed':      dayServed,
      'nightTokens':    nightTokens,
      'nightServed':    nightServed,
      'totalRevenue':   totalRevenue,
      'tokenList':      tokenList,
      'donationList':   donationList,
      'totalDonations': totalDonations,
      'boxOpenings':    boxOpenings,
      'totalBoxAmount': totalBoxAmount,
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final todayStr   = widget.dateFmt.format(DateTime.now());
    final dateKey    = widget.dateFmt.format(_selectedDate);
    final monthLabel = DateFormat('MMMM yyyy').format(_selectedDate);
    final isToday    = dateKey == todayStr;
    final displayDate = DateFormat('dd-MM-yyyy').format(_selectedDate);

    return FutureBuilder<Map<String, dynamic>>(
      future: _future,
      builder: (context, snap) {
        final loading = snap.connectionState == ConnectionState.waiting;
        final d = (!loading && snap.hasData) ? snap.data : null;

        // Rows are built once per loaded result, not per rebuild.
        if (!identical(d, _rowsFor)) {
          _rowsFor = d;
          final tokenList = d == null ? const <Map<String, dynamic>>[] : d['tokenList'] as List<Map<String, dynamic>>;
          final donationList = d == null ? const <Map<String, dynamic>>[] : d['donationList'] as List<Map<String, dynamic>>;
          _tokenRows = [for (final (i, t) in tokenList.indexed) _HistTokenRow(t, i)];
          _donationRows = [for (final (i, don) in donationList.indexed) _HistDonationRow(don, i)];
        }

        final totalTokens    = (d?['totalTokens'] as num?)?.toInt() ?? 0;
        final servedTokens   = (d?['servedTokens'] as num?)?.toInt() ?? 0;
        final dayTokens      = (d?['dayTokens'] as num?)?.toInt() ?? 0;
        final dayServed      = (d?['dayServed'] as num?)?.toInt() ?? 0;
        final nightTokens    = (d?['nightTokens'] as num?)?.toInt() ?? 0;
        final nightServed    = (d?['nightServed'] as num?)?.toInt() ?? 0;
        final totalRevenue   = (d?['totalRevenue'] as num?)?.toDouble() ?? 0.0;
        final totalDonations = (d?['totalDonations'] as num?)?.toDouble() ?? 0.0;
        final boxOpenings    = d == null ? const <BoxOpening>[] : d['boxOpenings'] as List<BoxOpening>;
        final totalBoxAmount = (d?['totalBoxAmount'] as num?)?.toDouble() ?? 0.0;

        // The token list exists per day only; the month view shows totals.
        final list = (_isMonthView && _list == 0) ? 1 : _list;

        final toolbar = OfficeErpToolbar(
          filters: [
            SegmentedButton<bool>(
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: const [
                ButtonSegment(value: false, label: Text('Day')),
                ButtonSegment(value: true, label: Text('Month')),
              ],
              selected: {_isMonthView},
              onSelectionChanged: (s) => _show(month: s.first),
            ),
            Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                tooltip: _isMonthView ? 'Previous month' : 'Previous day',
                visualDensity: VisualDensity.compact,
                onPressed: () => _step(-1),
                icon: const Icon(GIcons.back, size: 18),
              ),
              OutlinedButton.icon(
                onPressed: _pickDate,
                icon: const Icon(Icons.calendar_today_rounded, size: 15),
                label: Text(_isMonthView ? monthLabel : (isToday ? 'Today · $displayDate' : displayDate)),
              ),
              IconButton(
                tooltip: _isMonthView ? 'Next month' : 'Next day',
                visualDensity: VisualDensity.compact,
                onPressed: _atLatest ? null : () => _step(1),
                icon: const Icon(GIcons.forward, size: 18),
              ),
            ]),
            SegmentedButton<int>(
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: [
                if (!_isMonthView) ButtonSegment(value: 0, label: Text('Tokens (${_tokenRows.length})')),
                ButtonSegment(value: 1, label: Text('Donations (${_donationRows.length})')),
                ButtonSegment(value: 2, label: Text('Donation Boxes (${boxOpenings.length})')),
              ],
              selected: {list},
              onSelectionChanged: (s) => setState(() => _list = s.first),
            ),
          ],
          trailing: [
            IconButton(
              tooltip: 'Reload',
              visualDensity: VisualDensity.compact,
              onPressed: loading ? null : () => _show(),
              icon: const Icon(Icons.refresh_rounded, size: 18),
            ),
          ],
        );

        final Widget content;
        if (loading) {
          content = GmwfLoading.inline(message: 'Loading food tokens…');
        } else if (snap.hasError || d == null) {
          content = Center(
            child: Padding(
              padding: const EdgeInsets.all(Gsp.sp5),
              child: Text('Error: ${snap.error}', textAlign: TextAlign.center, style: GText.body2(c.textMuted)),
            ),
          );
        } else if (totalTokens == 0 && _donationRows.isEmpty && boxOpenings.isEmpty) {
          content = _emptyState(context, _isMonthView ? 'No records for $monthLabel' : 'No records for $displayDate', illustration: true);
        } else if (list == 0) {
          content = _tokensTable(context, _isMonthView ? 'No records for $monthLabel' : 'No records for $displayDate');
        } else if (list == 1) {
          content = _donationsTable(context);
        } else {
          content = _boxesTable(context, boxOpenings);
        }

        final card = OfficeErpCard(
          title: _isMonthView ? 'Monthly History' : 'Daily History',
          subtitle: _isMonthView ? 'Cumulative tokens, boxes & donations' : 'Tokens, boxes & donations by date',
          toolbar: toolbar,
          child: content,
        );

        final Widget? stats = d == null
            ? null
            : OfficeErpStatStrip([
                OfficeErpStat(label: 'Issued', value: '$totalTokens', icon: Icons.confirmation_number_rounded),
                OfficeErpStat(
                  label: 'Served',
                  value: '$servedTokens',
                  // Serving progress.
                  caption: totalTokens > 0 ? '${((servedTokens / totalTokens) * 100).toStringAsFixed(0)}%' : '0%',
                  icon: Icons.check_circle_rounded,
                  color: c.success,
                ),
                OfficeErpStat(label: 'Pending', value: '${totalTokens - servedTokens}', icon: Icons.hourglass_top_rounded, color: c.warning),
                OfficeErpStat(
                  label: 'Day (Lunch)',
                  value: '$dayTokens',
                  caption: '$dayServed served',
                  icon: Icons.sunny,
                  color: c.textSecondary,
                ),
                OfficeErpStat(
                  label: 'Night (Dinner)',
                  value: '$nightTokens',
                  caption: '$nightServed served',
                  icon: Icons.nightlight_round,
                  color: c.textSecondary,
                ),
                OfficeErpStat(label: 'Revenue', value: 'PKR ${totalRevenue.toStringAsFixed(0)}', icon: Icons.toll_rounded),
                OfficeErpStat(
                  label: 'Total Donations',
                  value: 'PKR ${totalDonations.toStringAsFixed(0)}',
                  caption: '${_donationRows.length}',
                  icon: Icons.volunteer_activism_rounded,
                  color: c.textSecondary,
                  onTap: () => setState(() => _list = 1),
                ),
                OfficeErpStat(
                  label: 'Total Box Collections',
                  value: 'PKR ${totalBoxAmount.toStringAsFixed(0)}',
                  caption: '${boxOpenings.length}',
                  icon: Icons.inventory_2_rounded,
                  color: c.textSecondary,
                  onTap: () => setState(() => _list = 2),
                ),
              ]);

        return LayoutBuilder(builder: (context, box) {
          // Short or narrow screens: figures and the table scroll together.
          if (box.maxWidth < 900 || box.maxHeight < 560) {
            return ListView(children: [
              if (stats != null) ...[stats, const SizedBox(height: Gsp.sp3)],
              SizedBox(height: 560, child: card),
            ]);
          }
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (stats != null) ...[stats, const SizedBox(height: Gsp.sp3)],
            Expanded(child: card),
          ]);
        });
      },
    );
  }

  Widget _emptyState(BuildContext context, String text, {bool illustration = false}) {
    final c = context.comfort;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Gsp.sp5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (illustration) ...[
              const GEmptyIllustration(
                GEmptyIllustrationKind.kitchen,
                size: 148,
                fallbackIcon: Icons.event_note_rounded,
              ),
              const SizedBox(height: Gsp.sp3),
            ],
            Text(text, textAlign: TextAlign.center, style: GText.body2(c.textMuted)),
          ],
        ),
      ),
    );
  }

  Widget _tokensTable(BuildContext context, String emptyText) {
    final c = context.comfort;
    return OfficeErpTable<_HistTokenRow>(
      rows: _tokenRows,
      rowKey: (r) => r.rowKey,
      minWidth: 520,
      pageSizes: const [50, 100, 200],
      empty: _emptyState(context, emptyText),
      columns: [
        OfficeErpColumn(
          label: 'Token',
          width: 76,
          sortValue: (r) => r.number,
          cell: (r) => OfficeErpCell.mono(context, '#${r.number}'),
        ),
        OfficeErpColumn(
          label: 'Issued at',
          flex: 2,
          sortValue: (r) => r.time?.millisecondsSinceEpoch ?? 0,
          cell: (r) => OfficeErpCell.mono(context, r.time != null ? _timeFmt.format(r.time!) : ''),
        ),
        OfficeErpColumn(
          label: 'Served at',
          flex: 2,
          hideBelow: 640,
          sortValue: (r) => r.servedTime?.millisecondsSinceEpoch ?? 0,
          cell: (r) => OfficeErpCell.mono(context, r.servedTime != null ? _timeFmt.format(r.servedTime!) : ''),
        ),
        OfficeErpColumn(
          label: 'Status',
          flex: 2,
          sortValue: (r) => r.served ? 1 : 0,
          cell: (r) => r.served
              ? OfficeErpChip('Served', color: c.success, icon: Icons.check_circle_rounded)
              : OfficeErpChip('Pending', color: c.warning, icon: Icons.hourglass_top_rounded),
        ),
        OfficeErpColumn(
          label: 'Upload',
          flex: 3,
          sortValue: (r) => r.notUploaded ? 0 : 1,
          cell: (r) => r.notUploaded
              ? OfficeErpChip('Not uploaded', color: c.warning, icon: Icons.cloud_upload_outlined)
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _donationsTable(BuildContext context) {
    final c = context.comfort;
    return OfficeErpTable<_HistDonationRow>(
      rows: _donationRows,
      rowKey: (r) => r.rowKey,
      minWidth: 560,
      pageSizes: const [50, 100, 200],
      empty: _emptyState(context, 'No donations recorded for this period.'),
      columns: [
        OfficeErpColumn(
          label: 'Donor',
          flex: 4,
          sortValue: (r) => r.donor.toLowerCase(),
          cell: (r) => OfficeErpCell.primary(context, r.donor),
        ),
        OfficeErpColumn(
          label: 'Category',
          flex: 2,
          sortValue: (r) => r.type.toLowerCase(),
          cell: (r) => OfficeErpCell.text(context, r.type),
        ),
        OfficeErpColumn(
          label: 'Amount (PKR)',
          flex: 2,
          numeric: true,
          sortValue: (r) => r.amount,
          cell: (r) => OfficeErpCell.mono(context, r.amount.toStringAsFixed(0)),
        ),
        OfficeErpColumn(
          label: 'Time',
          flex: 3,
          hideBelow: 700,
          sortValue: (r) => r.time?.millisecondsSinceEpoch ?? 0,
          cell: (r) => OfficeErpCell.text(
            context,
            r.time == null ? '' : (_isMonthView ? _dayTimeFmt.format(r.time!) : _timeFmt.format(r.time!)),
            muted: true,
          ),
        ),
        OfficeErpColumn(
          label: 'Status',
          flex: 2,
          sortValue: (r) => r.status,
          cell: (r) => OfficeErpChip(
            r.status,
            color: r.status == 'approved'
                ? c.success
                : r.status == 'rejected'
                    ? c.danger
                    : c.warning,
          ),
        ),
      ],
    );
  }

  Widget _boxesTable(BuildContext context, List<BoxOpening> openings) {
    return OfficeErpTable<BoxOpening>(
      rows: openings,
      rowKey: (op) => op.id,
      minWidth: 480,
      pageSizes: const [50, 100, 200],
      empty: _emptyState(context, 'No donation boxes opened on this date.'),
      columns: [
        OfficeErpColumn(
          label: 'Box',
          flex: 2,
          sortValue: (op) => op.boxNumber,
          cell: (op) => OfficeErpCell.primary(context, 'Box #${op.boxNumber}'),
        ),
        OfficeErpColumn(
          label: 'Collected by',
          flex: 3,
          sortValue: (op) => op.collectedBy.toLowerCase(),
          cell: (op) => OfficeErpCell.text(context, op.collectedBy),
        ),
        OfficeErpColumn(
          label: 'Date',
          flex: 2,
          hideBelow: 640,
          sortValue: (op) => op.openDate,
          cell: (op) => OfficeErpCell.text(context, op.openDate, muted: true),
        ),
        OfficeErpColumn(
          label: 'Amount (PKR)',
          flex: 2,
          numeric: true,
          sortValue: (op) => op.amount,
          cell: (op) => OfficeErpCell.mono(context, op.amount.toStringAsFixed(0)),
        ),
      ],
    );
  }
}
