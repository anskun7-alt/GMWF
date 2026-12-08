// lib/pages/dasterkhwaan/kitchen.dart
//
// Kitchen desk — initialises state, loads Firebase data, and builds the three
// tabs (Issue Token · Serve Queue · History).
// Rebuilt 2026-12-02 on the Office ERP kit (lib/widgets/erp/office_erp.dart):
// one page header with tabs · slim stat strips · large flat desk controls for
// issuing and serving · dense tables for every list · record panel on the right
// (bottom sheet on narrow screens). Data, saving, sync and LAN messages are
// unchanged. Colours come from context.comfort only.
//   • widgets/cook_dialog.dart   — food logging (cook / received / saved)

import 'package:gmwf/widgets/gmwf_logout.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/design/components/decorative_image.dart' show GDecor;
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GDecor;
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'dart:async';
import '../../widgets/lazy_indexed_stack.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/utils/base64_image_cache.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:intl/intl.dart';
import '../../models/stock_item.dart';
import 'widgets/cook_dialog.dart';
import '../../widgets/global_module_wrapper.dart';
import '../home/home_module_host.dart';
import '../../services/auth_service.dart';
import '../../services/local_storage_service.dart';
import '../../services/branch_desk_settings.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../services/camp_session_service.dart';
import '../../realtime/realtime_manager.dart';
import '../../realtime/realtime_events.dart';
import '../../services/sync_service.dart';
import '../../services/pre_login_security_service.dart';
import '../../services/cloud/cloud_db.dart';
import '../../services/stock_floor.dart';
import '../settings_page.dart';
import 'food_log_screen.dart';

// Session names and icons. Sessions carry no colour of their own: colour is
// kept for status (waiting / served) and the one primary action.
typedef _KitchenSessionMeta = ({String title, String shortTitle, String urdu, IconData icon});

final Map<String, _KitchenSessionMeta> _kitchenSessionMeta = {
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

String _kitchenNormalizeSession(String? raw) {
  final s = (raw ?? 'lunch').toLowerCase().trim();
  if (s == 'breakfast' || s == 'morning') return 'breakfast';
  if (s == 'dinner' || s == 'evening' || s == 'night') return 'dinner';
  return 'lunch';
}

String _kitchenSessionUrdu(String session) {
  final s = _kitchenNormalizeSession(session);
  if (s == 'breakfast') return 'ناشتہ کا دسترخوان';
  if (s == 'dinner') return 'رات کا دسترخوان';
  return 'دوپہر کا دسترخوان';
}

class DasterkhwaanKitchen extends StatefulWidget {
  static const String routeName = '/dasterkhwaan-kitchen';
  final String? branchId;
  final String? username;
  final String? role;
  /// Which bottom-nav tab to start on: 0=Tokens 1=Cooking 2=Inventory 3=History
  final int initialTab;

  const DasterkhwaanKitchen({
    super.key,
    this.branchId,
    this.username,
    this.role,
    this.initialTab = 0,
  });

  @override
  State<DasterkhwaanKitchen> createState() => _DasterkhwaanKitchenState();
}

class _DasterkhwaanKitchenState extends State<DasterkhwaanKitchen>
    with TickerProviderStateMixin {
  late int _currentNav;
  String _username = 'Kitchen Staff';
  String? _branchId;
  String? _role;

  final DateFormat _dateFmt    = DateFormat('yyyy-MM-dd');
  final DateFormat _displayFmt = DateFormat('dd-MM-yyyy');
  String get today => _dateFmt.format(DateTime.now()); // not frozen at screen open: tokens after midnight went to yesterday

  List<StockItem> _allStockItems = [];
  bool _stockLoaded = false;

  late AnimationController _animCtrl;
  late AnimationController _pulseCtrl;
  late Animation<double> _pulseAnim;

  final _qtyCtrl = TextEditingController(text: '1');
  final double _pricePerToken = 10.0;
  late String _selectedSession;
  bool _isGenerating = false;
  bool _isReversing = false;

  Map<String, dynamic> _stats = {
    'total': 0,
    'served': 0,
    'breakfastTotal': 0,
    'breakfastServed': 0,
    'lunchTotal': 0,
    'lunchServed': 0,
    'dinnerTotal': 0,
    'dinnerServed': 0,
  };

  // ── Default stock seeds ──────────────────────────────────────────────────
  static const List<Map<String, String>> _defaultStockItems = [
    {'name': 'Piyaz',        'unit': 'kg'},
    {'name': 'Tamatar',      'unit': 'kg'},
    {'name': 'Aloo',         'unit': 'kg'},
    {'name': 'Gobi',         'unit': 'kg'},
    {'name': 'Matar',        'unit': 'kg'},
    {'name': 'Palak',        'unit': 'kg'},
    {'name': 'Shaljam',      'unit': 'kg'},
    {'name': 'Band Gobi',    'unit': 'kg'},
    {'name': 'Phool Gobi',   'unit': 'kg'},
    {'name': 'Kheera',       'unit': 'kg'},
    {'name': 'Turai',        'unit': 'kg'},
    {'name': 'Karela',       'unit': 'kg'},
    {'name': 'Baingan',      'unit': 'kg'},
    {'name': 'Arvi',         'unit': 'kg'},
    {'name': 'Methi',        'unit': 'kg'},
    {'name': 'Sarson',       'unit': 'kg'},
    {'name': 'Gajar',        'unit': 'kg'},
    {'name': 'Mooli',        'unit': 'kg'},
    {'name': 'Shimla Mirch', 'unit': 'kg'},
    {'name': 'Bara Gosht',   'unit': 'kg'},
    {'name': 'Chota Gosht',  'unit': 'kg'},
    {'name': 'Murgh',        'unit': 'kg'},
    {'name': 'Keema',        'unit': 'kg'},
    {'name': 'Machli',       'unit': 'kg'},
    {'name': 'Anda',         'unit': 'piece'},
    {'name': 'Chawal',       'unit': 'kg'},
    {'name': 'Daal Masoor',  'unit': 'kg'},
    {'name': 'Daal Chana',   'unit': 'kg'},
    {'name': 'Daal Mash',    'unit': 'kg'},
    {'name': 'Daal Moong',   'unit': 'kg'},
    {'name': 'Maida',        'unit': 'kg'},
    {'name': 'Atta',         'unit': 'kg'},
    {'name': 'Suji',         'unit': 'kg'},
    {'name': 'Besan',        'unit': 'kg'},
    {'name': 'Ghee',         'unit': 'kg'},
    {'name': 'Oil',          'unit': 'liter'},
    {'name': 'Makhan',       'unit': 'kg'},
    {'name': 'Masala',       'unit': 'gram'},
    {'name': 'Namak',        'unit': 'kg'},
    {'name': 'Hari Mirch',   'unit': 'kg'},
    {'name': 'Lal Mirch',    'unit': 'gram'},
    {'name': 'Haldi',        'unit': 'gram'},
    {'name': 'Zeera',        'unit': 'gram'},
    {'name': 'Dhania',       'unit': 'gram'},
    {'name': 'Garam Masala', 'unit': 'gram'},
    {'name': 'Adrak',        'unit': 'kg'},
    {'name': 'Lehsan',       'unit': 'kg'},
    {'name': 'Pudina',       'unit': 'gram'},
    {'name': 'Limu',         'unit': 'piece'},
    {'name': 'Dahi',         'unit': 'kg'},
    {'name': 'Doodh',        'unit': 'liter'},
    {'name': 'Paneer',       'unit': 'kg'},
    {'name': 'Malai',        'unit': 'kg'},
    {'name': 'Khajoor',      'unit': 'kg'},
    {'name': 'Chini',        'unit': 'kg'},
    {'name': 'Chai Patti',   'unit': 'gram'},
    {'name': 'Paani',        'unit': 'liter'},
    {'name': 'Imli',         'unit': 'gram'},
    {'name': 'Sirka',        'unit': 'liter'},
    {'name': 'Soya Sauce',   'unit': 'liter'},
    {'name': 'Ketchup',      'unit': 'liter'},
    {'name': 'Bread',        'unit': 'piece'},
    {'name': 'Roti',         'unit': 'piece'},
  ];

  @override
  void initState() {
    super.initState();
    _currentNav = widget.initialTab.clamp(0, 2);
    _animCtrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 400))
      ..forward();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    // Same as office_boy: no endless pulse with reduced motion (every pulse frame repaints).
    if (!GDecor.reduceMotion) _pulseCtrl.repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 1.0, end: 1.025).animate(
      CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut),
    );
    _selectedSession = CampSessionService.resolveDasterkhwaanSession(null, widget.branchId);
    _role = widget.role;
    // Who records food details / meal timings can change at HQ: show it without a restart.
    BranchDeskSettings.revision.addListener(_onBranchSettingsChanged);

    if (widget.branchId != null && widget.branchId!.isNotEmpty && widget.branchId != 'all') {
      _branchId = LocalStorageService.sanitizeBranchId(widget.branchId);
      _username = widget.username ?? 'Kitchen Staff';
      SyncService().start(_branchId!);
      _loadAllStockItems().then((_) => _applyPreviousDaySaved());
      _recalculateLocalStats();
    } else {
      _loadUserAndBranch();
    }
  }

  @override
  void dispose() {
    BranchDeskSettings.revision.removeListener(_onBranchSettingsChanged);
    _animCtrl.dispose();
    _pulseCtrl.dispose();
    _qtyCtrl.dispose();
    super.dispose();
  }

  void _onBranchSettingsChanged() {
    if (mounted) setState(() {});
  }

  // ── Firebase helpers ─────────────────────────────────────────────────────

  Future<void> _loadUserAndBranch() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    // Check local Hive cache first (0 cloud reads)
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final u = box.get('user_data') ?? box.get('currentUser');
        if (u is Map) {
          final b = (u['branchId'] ?? u['branch'] ?? u['selectedBranchId'])?.toString();
          if (b != null && b.isNotEmpty && b != 'all') {
            SyncService().start(b);
            setState(() {
              _username = (u['username'] ?? u['name'] ?? user.email?.split('@').first ?? 'Kitchen Staff').toString();
              _branchId = LocalStorageService.sanitizeBranchId(b);
              _role ??= u['role']?.toString();
            });
            await _loadAllStockItems();
            await _applyPreviousDaySaved();
            _recalculateLocalStats();
            return;
          }
        }
        final cb = box.get('current_branch_id')?.toString();
        if (cb != null && cb.isNotEmpty && cb != 'all') {
          SyncService().start(cb);
          setState(() {
            _username = user.email?.split('@').first ?? 'Kitchen Staff';
            _branchId = LocalStorageService.sanitizeBranchId(cb);
          });
          await _loadAllStockItems();
          await _applyPreviousDaySaved();
          _recalculateLocalStats();
          unawaited(LocalStorageService.downloadDasterkhwaanTokens(cb));
          return;
        }
      }
    } catch (_) {}

    try {
      final userDoc = await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .get()
          .timeout(const Duration(seconds: 3));
      if (userDoc.exists && userDoc.data() != null) {
        final data = userDoc.data()!;
        final b = (data['branchId'] ?? data['branch'])?.toString();
        if (b != null && b.isNotEmpty && b != 'all') {
          SyncService().start(b);
          if (mounted) {
            setState(() {
              _username = data['username'] ??
                  user.email?.split('@').first ??
                  'Kitchen Staff';
              _branchId = LocalStorageService.sanitizeBranchId(b);
              _role ??= data['role'];
            });
          }
          await _loadAllStockItems();
          await _applyPreviousDaySaved();
          _recalculateLocalStats();
          unawaited(LocalStorageService.downloadDasterkhwaanTokens(b));
          return;
        }
      }
    } catch (_) {}

    try {
      final branches = await FirebaseFirestore.instance
          .collection('branches')
          .get()
          .timeout(const Duration(seconds: 4));
      for (final branch in branches.docs) {
        final doc = await branch.reference
            .collection('users')
            .doc(user.uid)
            .get()
            .timeout(const Duration(seconds: 2));
        if (doc.exists) {
          final data = doc.data()!;
          SyncService().start(branch.id);
          if (mounted) {
            setState(() {
              _username = data['username'] ??
                  user.email?.split('@').first ??
                  'Kitchen Staff';
              _branchId = LocalStorageService.sanitizeBranchId(branch.id);
              _role ??= data['role'];
            });
          }
          await _loadAllStockItems();
          await _applyPreviousDaySaved();
          _recalculateLocalStats();
          unawaited(LocalStorageService.downloadDasterkhwaanTokens(branch.id));
          return;
        }
      }
    } catch (_) {}
  }

  Future<void> _loadAllStockItems() async {
    if (_branchId == null) return;
    try {
      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(_branchId)
          .collection('dasterkhwaan_stock')
          .orderBy('name')
          .get()
          .timeout(const Duration(seconds: 4));

      List<StockItem> items =
          snap.docs.map((e) => StockItem.fromMap(e.data(), e.id)).toList();

      // Stock cannot be below 0: set negative cloud values back to 0 (StockItem already
      // shows them as 0).
      final negativePaths = <String>[
        for (final d in snap.docs)
          if ((d.data()['quantity'] is num) && (d.data()['quantity'] as num) < 0)
            d.reference.path,
      ];
      if (negativePaths.isNotEmpty) unawaited(StockFloor.repairAll(negativePaths));

      if (items.isEmpty) {
        final batch = CloudDb.instance.batch();
        for (final item in _defaultStockItems) {
          batch.set(
            FirebaseFirestore.instance
                .collection('branches')
                .doc(_branchId)
                .collection('dasterkhwaan_stock')
                .doc(item['name']!),
            {
              'name':        item['name'],
              'quantity':    0.0,
              'unit':        item['unit'],
              'lastUpdated': FieldValue.serverTimestamp(),
            },
          );
        }
        await batch.commit().timeout(const Duration(seconds: 4));
        final newSnap = await FirebaseFirestore.instance
            .collection('branches')
            .doc(_branchId)
            .collection('dasterkhwaan_stock')
            .orderBy('name')
            .get()
            .timeout(const Duration(seconds: 4));
        items = newSnap.docs
            .map((e) => StockItem.fromMap(e.data(), e.id))
            .toList();
      }

      if (mounted) {
        setState(() {
          _allStockItems = items..sort((a, b) => a.name.compareTo(b.name));
          _stockLoaded   = true;
        });
      }
    } catch (e) {
      debugPrint('[Kitchen] Stock load warning: $e');
      if (mounted) {
        setState(() {
          _allStockItems = _defaultStockItems.map((item) => StockItem(
            id: item['name']!,
            name: item['name']!,
            quantity: 0.0,
            unit: item['unit']!,
            lastUpdated: Timestamp.now(),
          )).toList();
          _stockLoaded = true;
        });
      }
    }
  }

  Future<void> _applyPreviousDaySaved() async {
    if (_branchId == null) return;
    try {
      final yesterday = _dateFmt
          .format(DateTime.now().subtract(const Duration(days: 1)));
      final dayRef = FirebaseFirestore.instance
          .collection('branches')
          .doc(_branchId)
          .collection('dasterkhwaan')
          .doc(yesterday);

      final daySnap = await dayRef.get().timeout(const Duration(seconds: 4));
      if (!daySnap.exists) return;
    final dayData = daySnap.data()!;
    if (dayData['savedCarriedOver'] == true) return;

    final cookingSnap =
        await dayRef.collection('cooking_sessions').get();
    if (cookingSnap.docs.isEmpty) return;

    final batch = CloudDb.instance.batch();
    bool hasCarryOver = false;

    for (final doc in cookingSnap.docs) {
      final data    = doc.data();
      final savedKg = (data['savedKg'] as num? ?? 0).toDouble();
      if (savedKg <= 0) continue;
      hasCarryOver = true;
      final dish    = (data['dish'] as String? ?? 'Saved Food').trim();
      final stockRef = FirebaseFirestore.instance
          .collection('branches')
          .doc(_branchId)
          .collection('dasterkhwaan_stock')
          .doc('Saved: $dish');
      batch.set(
        stockRef,
        {
          'name':        'Saved: $dish',
          'quantity':    FieldValue.increment(savedKg),
          'unit':        'kg',
          'lastUpdated': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    }

    if (hasCarryOver) {
      batch.update(dayRef, {'savedCarriedOver': true});
      await batch.commit();
      await _loadAllStockItems();
    } else {
      await CloudDb.instance.ref(dayRef).update({'savedCarriedOver': true});
    }
  } catch (e) {
    debugPrint('[Kitchen] _applyPreviousDaySaved error: $e');
  }
}

  Future<void> _adjustStock(String itemName, double delta) async {
    final ref = FirebaseFirestore.instance
        .collection('branches')
        .doc(_branchId)
        .collection('dasterkhwaan_stock')
        .doc(itemName);
    await CloudDb.instance.ref(ref).update({
      'quantity':    FieldValue.increment(delta),
      'lastUpdated': FieldValue.serverTimestamp(),
    });
    // Stock cannot go below 0: floor the cloud value after a deduction.
    if (delta < 0) unawaited(StockFloor.repair(ref.path));
    final idx = _allStockItems.indexWhere((i) => i.name == itemName);
    if (idx != -1) {
      setState(() {
        final next = _allStockItems[idx].quantity + delta;
        _allStockItems[idx].quantity     = next < 0 ? 0.0 : next;
        _allStockItems[idx].lastUpdated  = Timestamp.now();
      });
    }
  }

  DocumentReference<Map<String, dynamic>> _dayDoc(String date) =>
      FirebaseFirestore.instance
          .collection('branches')
          .doc(_branchId!)
          .collection('dasterkhwaan')
          .doc(date);

  CollectionReference<Map<String, dynamic>> _tokensCol(String date) =>
      _dayDoc(date).collection('tokens');

  CollectionReference<Map<String, dynamic>> _cookingCol(String date) =>
      _dayDoc(date).collection('cooking_sessions');

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    AppToast.showSnackBar(
      context,
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? context.comfort.danger : context.comfort.success,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  Future<void> _recalculateLocalStats() async {
    if (_branchId == null) return;
    int localTotal = 0;
    int localServed = 0;
    int localBreakfast = 0;
    int localBreakfastServed = 0;
    int localLunch = 0;
    int localLunchServed = 0;
    int localDinner = 0;
    int localDinnerServed = 0;

    try {
      if (Hive.isBoxOpen(LocalStorageService.dasterkhwaanTokensBox)) {
        final box = Hive.box(LocalStorageService.dasterkhwaanTokensBox);
        final seenNumbers = <int>{};
        for (final raw in box.values) {
          if (raw is Map) {
            final t = Map<String, dynamic>.from(raw);
            if (t['dateKey'] == today && t['branchId'] == _branchId) {
              final n = (t['number'] as num?)?.toInt() ?? 0;
              if (n > 0 && !seenNumbers.add(n)) continue;
              localTotal++;
              final isServed = t['served'] == true;
              if (isServed) localServed++;
              final s = _kitchenNormalizeSession(t['session'] as String?);
              if (s == 'breakfast') {
                localBreakfast++;
                if (isServed) localBreakfastServed++;
              } else if (s == 'dinner') {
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
      debugPrint('[Kitchen] Local stats recalculate error: $e');
    }

    final updated = {
      'total': localTotal,
      'served': localServed,
      'breakfastTotal': localBreakfast,
      'breakfastServed': localBreakfastServed,
      'lunchTotal': localLunch,
      'lunchServed': localLunchServed,
      'dinnerTotal': localDinner,
      'dinnerServed': localDinnerServed,
    };

    if (mounted) {
      setState(() => _stats = updated);
    } else {
      _stats = updated;
    }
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
      _branchId = LocalStorageService.sanitizeBranchId(_branchId);
      if (_branchId == null || !LocalStorageService.isValidBranchId(_branchId)) {
        _showSnack('Branch not found!', isError: true);
        return;
      }
      HapticFeedback.mediumImpact();

      // 1. Calculate next sequential start number
      int startNum = 1;
      try {
        final box = await LocalStorageService.openBoxSafe(LocalStorageService.dasterkhwaanTokensBox);
        int maxNum = 0;
        for (final raw in box.values) {
          if (raw is Map) {
            final t = Map<String, dynamic>.from(raw);
            if (t['dateKey'] == today && t['branchId'] == _branchId) {
              final n = (t['number'] as num?)?.toInt() ?? 0;
              if (n > maxNum) maxNum = n;
            }
          }
        }
        startNum = maxNum + 1;
      } catch (_) {}

      final nowIso = DateTime.now().toIso8601String();
      final tokensList = <Map<String, dynamic>>[];
      final originDevice = await PreLoginSecurityService.getDeviceId();
      final devTag = SyncService.foodTokenDeviceTag(originDevice);

      for (int i = 0; i < quantity; i++) {
        final num = startNum + i;
        // Device tag in the id so two PCs never overwrite each other's token; 'number' unchanged.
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
          'issuedBy': _username,
          'pricePerToken': _pricePerToken,
          'syncStatus': 'pending',
          'originDevice': originDevice,
        });
      }

      // ── STEP 1: Save Locally First (Hive) ──────────────────────────────
      try {
        final box = await LocalStorageService.openBoxSafe(LocalStorageService.dasterkhwaanTokensBox);
        for (final t in tokensList) {
          await box.put(t['id'], t);
        }
      } catch (e) {
        debugPrint('[Kitchen] Local token write error: $e');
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
                'issuedBy': _username,
                'pricePerToken': _pricePerToken,
                'timestamp': nowIso,
                'batchId': batchId,
              },
            ),
          );
        } catch (e) {
          debugPrint('[Kitchen] Realtime LAN broadcast error: $e');
        }
      }

      // ── STEP 3: Upload through the cloud queue ─────────────────────────
      // Always queued and sent at once (urgent), like the Office Boy screen. The direct SDK
      // batch with a 6 s timeout could "time out" yet still be sent later by the SDK while the
      // queue sent the same batch, counting it twice.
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
              'issuedBy': _username,
              'pricePerToken': _pricePerToken,
              'batchId': batchId,
            },
          });
          SyncService().triggerUpload(urgent: true);
        } catch (e) {
          debugPrint('[Kitchen] Sync enqueue error: $e');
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
      _showSnack('$quantity $sessionDisplayName Token${quantity > 1 ? 's' : ''} Issued · PKR ${(quantity * _pricePerToken).toStringAsFixed(0)}');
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

      final List<Map<String, dynamic>> localUnserved = [];
      try {
        final box = await LocalStorageService.openBoxSafe(LocalStorageService.dasterkhwaanTokensBox);
        for (final raw in box.values) {
          if (raw is Map) {
            final t = Map<String, dynamic>.from(raw);
            if (t['dateKey'] == today && t['branchId'] == _branchId && t['served'] != true) {
              localUnserved.add(t);
            }
          }
        }
      } catch (_) {}

      try {
        final daySnap = await _tokensCol(today).get().timeout(const Duration(seconds: 2));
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
      } catch (_) {}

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
            return AlertDialog(
              title: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.danger.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(Icons.undo_rounded, color: c.danger, size: 18),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(child: Text('Reverse Food Tokens')),
                ],
              ),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Unintentionally issued tokens can be voided. ${localUnserved.length} unserved token(s) available today.',
                        style: GText.body2(c.textSecondary),
                      ),
                      const SizedBox(height: 16),
                      Text('TOKENS TO REVERSE', style: GText.overline(c.textMuted)),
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
                          suffixText:
                              '= PKR ${(qty * _pricePerToken).toStringAsFixed(0)}',
                          suffixStyle: GText.label(c.danger),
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
                FilledButton.icon(
                  onPressed: (qty <= 0 || qty > localUnserved.length)
                      ? null
                      : () => Navigator.pop(ctx, qty),
                  icon: const Icon(Icons.history_toggle_off_rounded, size: 18),
                  label: Text('Reverse $qty Token${qty != 1 ? "s" : ""}'),
                  style: FilledButton.styleFrom(
                    backgroundColor: c.danger,
                    foregroundColor: c.onBrand,
                  ),
                ),
              ],
            );
          },
        ),
      );

      if (confirmQty == null || confirmQty <= 0) return;

      final tokensToVoid = localUnserved.take(confirmQty).toList();
      final voidIds = tokensToVoid
          .map((t) => t['id']?.toString() ?? t['localId']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toList();
      final Map<String, int> sessionCounts = {};

      for (final t in tokensToVoid) {
        final s = _kitchenNormalizeSession(t['session'] as String?);
        sessionCounts[s] = (sessionCounts[s] ?? 0) + 1;
      }

      // ── STEP 1: Delete from Local Hive First ─────────────────────────
      try {
        final box = await LocalStorageService.openBoxSafe(LocalStorageService.dasterkhwaanTokensBox);
        for (final tid in voidIds) {
          await box.delete(tid);
        }
      } catch (_) {}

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
        } catch (_) {}
      }

      // ── STEP 3: Reverse in the cloud through the queue ──────────────────
      // Tokens still waiting in this PC's queue are taken out of it; only the rest get a cloud
      // reversal (same as the Office Boy screen).
      try {
        final withdrawn = await SyncService.withdrawQueuedFoodTokens(voidIds);
        final cloudIds = voidIds.where((id) => !withdrawn.contains(id)).toList();
        if (cloudIds.isNotEmpty) {
          final cloudSessionCounts = <String, int>{};
          for (final t in tokensToVoid) {
            final id = t['id']?.toString() ?? t['localId']?.toString() ?? '';
            if (!cloudIds.contains(id)) continue;
            final s = _kitchenNormalizeSession(t['session'] as String?);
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
        debugPrint('[Kitchen] Sync reverse enqueue error: $e');
      }

      if (!mounted) return;
      _recalculateLocalStats();
      _showSnack('$confirmQty Token${confirmQty != 1 ? "s" : ""} Voided & Reversed');
      setState(() {});
    } finally {
      _isReversing = false;
    }
  }

  Future<void> _serveToken(String tokenId, int tokenNumber, {String session = 'lunch'}) async {
    final cleanSession = _kitchenNormalizeSession(session);
    HapticFeedback.mediumImpact();

    // 1. Update local Hive box immediately (zero UI lag, works offline)
    try {
      final box = await LocalStorageService.openBoxSafe(LocalStorageService.dasterkhwaanTokensBox);
      final localItem = box.get(tokenId);
      if (localItem is Map) {
        final updated = Map<String, dynamic>.from(localItem);
        updated['served'] = true;
        updated['servedTime'] = DateTime.now().toIso8601String();
        await box.put(tokenId, updated);
      }
    } catch (e) {
      debugPrint('[Kitchen] Local serve token write error: $e');
    }

    _recalculateLocalStats();

    // 2. Direct Cloud Write if online, fallback to sync queue if offline
    bool directServeSucceeded = false;
    try {
      if (_branchId != null && _branchId!.isNotEmpty && LocalStorageService.isValidBranchId(_branchId)) {
        final batch = FirebaseFirestore.instance.batch();
        batch.set(_tokensCol(today).doc(tokenId), {
          'served': true,
          'servedTime': FieldValue.serverTimestamp(),
          'servedBy': _username,
        }, SetOptions(merge: true));

        batch.set(_dayDoc(today), {
          'servedTokens': FieldValue.increment(1),
          'session_${cleanSession}_served': FieldValue.increment(1),
          'servedTokenIds': FieldValue.arrayUnion([tokenId]),
          'lastUpdated': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));

        await batch.commit().timeout(const Duration(seconds: 5));
        directServeSucceeded = true;
        debugPrint('[Kitchen] ✅ Direct Firestore serve write succeeded for token $tokenId');
      }
    } catch (e) {
      debugPrint('[Kitchen] Direct serve write failed/offline ($e) -> Falling back to sync queue');
    }

    if (!directServeSucceeded) {
      try {
        final ts = DateTime.now().toIso8601String();
        await LocalStorageService.enqueueSync({
          'type': 'serve_dasterkhwan_token',
          'entityId': 'serve_$tokenId',
          'branchId': _branchId,
          'dateKey': today,
          'data': {
            'branchId': _branchId,
            'dateKey': today,
            'tokenId': tokenId,
            'tokenNumber': tokenNumber,
            'session': cleanSession,
            'servedBy': _username,
            'timestamp': ts,
          },
        });
        SyncService().triggerUpload();
      } catch (e) {
        debugPrint('[Kitchen] Serve enqueue error: $e');
      }
    }

    // 3. Tell the LAN so other PCs show the token as served.
    final isLanConnected = RealtimeManager().isConnected;
    if (isLanConnected) {
      try {
        RealtimeManager().sendMessage(
          RealtimeEvents.payload(
            type: RealtimeEvents.saveKitchenServeLog,
            data: {
              'branchId': _branchId,
              'dateKey': today,
              'tokenId': tokenId,
              'tokenNumber': tokenNumber,
              'session': cleanSession,
              'servedBy': _username,
              'timestamp': DateTime.now().toIso8601String(),
            },
          ),
        );
      } catch (e) {
        debugPrint('[Kitchen] Realtime LAN broadcast error: $e');
      }
    }

    if (mounted) {
      AppToast.showSnackBar(context, SnackBar(
        content: Text('Token #$tokenNumber served ✓'),
        backgroundColor: context.comfort.success,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12)),
      ));
    }
  }

  Future<void> _deleteCookSession(
      String docId, Map<String, dynamic> data) async {
    final isReceived  = data['isReceivedFood'] as bool? ?? false;
    final isSavedFood = data['isSavedFood']    as bool? ?? false;
    final batch       = CloudDb.instance.batch();

    // Only restore stock for cooked-in-house sessions
    if (!isReceived && !isSavedFood) {
      final ingredients = List<Map<String, dynamic>>.from(
          (data['ingredients'] as List<dynamic>? ?? [])
              .map((e) => Map<String, dynamic>.from(e as Map)));
      for (final ing in ingredients) {
        batch.update(
          FirebaseFirestore.instance
              .collection('branches')
              .doc(_branchId)
              .collection('dasterkhwaan_stock')
              .doc(ing['name'] as String),
          {
            'quantity':    FieldValue.increment((ing['qty'] as num).toDouble()),
            'lastUpdated': FieldValue.serverTimestamp(),
          },
        );
      }
    }

    batch.delete(_cookingCol(today).doc(docId));
    if (!await commitKitchenBatch(context, batch)) return;
    await _loadAllStockItems();

    if (mounted) {
      AppToast.showSnackBar(context, SnackBar(
        content: Text(isSavedFood
            ? 'Saved food entry deleted'
            : isReceived
                ? 'Entry deleted'
                : 'Cooking session deleted — stock restored'),
        backgroundColor: context.comfort.success,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.all(16),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ));
    }
  }

  Future<void> _logout() async {
    if (!await confirmLogout(context)) return;
    try {
      await AuthService().signOut();
    } catch (e) {
      debugPrint('[DasterkhwaanKitchen] Sign out error: $e');
    }
    if (mounted) {
      Navigator.pushNamedAndRemoveUntil(context, '/login', (_) => false);
    }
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
          _username = refreshed['name'] as String? ?? refreshed['username'] as String? ?? _username;
        });
      }
    });
  }

  // ── Build ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (_branchId == null) {
      return Scaffold(
        backgroundColor: c.background,
        body: Center(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            CircularProgressIndicator(color: c.brand, strokeWidth: 3),
            const SizedBox(height: Gsp.sp5),
            Text('Loading Kitchen Panel…', style: GText.h3(c.textPrimary)),
            const SizedBox(height: Gsp.sp2),
            Text('Preparing your workspace', style: GText.body2(c.textMuted)),
          ]),
        ),
      );
    }

    // One header (CLAUDE.md §4b): inside the executive shell OfficeErpPage
    // draws no title bar, only the tabs and these controls in a slim row.
    final hosted = HomeModuleHost.isModuleRoot(context);
    final branchLabel = 'Branch: ${_branchId!.toUpperCase()}';

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: OfficeErpPage(
          title: 'Kitchen',
          subtitle: '$branchLabel • ${_displayFmt.format(DateTime.now())}',
          icon: Icons.restaurant_rounded,
          breadcrumbs: const ['Dasterkhwaan'],
          tabs: OfficeErpTabs(
            labels: const ['Issue Token', 'Serve Queue', 'History'],
            icons: const [Icons.confirmation_number_rounded, Icons.restaurant_rounded, Icons.history_rounded],
            selected: _currentNav,
            onChanged: (idx) {
              setState(() => _currentNav = idx);
              HapticFeedback.selectionClick();
            },
          ),
          actions: [
            if (!hosted && Navigator.canPop(context))
              OutlinedButton.icon(
                onPressed: () => Navigator.maybePop(context),
                icon: const Icon(GIcons.back, size: 16),
                label: const Text('Back'),
              ),
            // The shell header has no branch name, so it is always shown here.
            if (hosted) OfficeErpChip(branchLabel, icon: Icons.storefront_rounded),
            OfficeErpChip('PKR ${_pricePerToken.toInt()} / token'),
            if (LocalStorageService.canKitchenLogFoodDetails(_branchId!))
              Tooltip(
                message: 'Food Details & Logs',
                child: OutlinedButton.icon(
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => DasterkhwaanFoodLogScreen(
                          branchId: _branchId!,
                          userName: _username,
                        ),
                      ),
                    );
                  },
                  icon: const Icon(Icons.restaurant_menu_rounded, size: 16),
                  label: const Text('Food log'),
                ),
              ),
            // Settings and the avatar are in the shell header when hosted.
            if (!hosted) ...[
              OutlinedButton.icon(
                onPressed: _openSettings,
                icon: const Icon(Icons.settings_outlined, size: 16),
                label: const Text('Settings'),
              ),
              _UserAvatar(userName: _username, onTap: _openSettings),
            ],
          ],
          child: LazyIndexedStack(
            index: _currentNav,
            children: [
              _KitchenIssueTokenTab(
                userName: _username,
                branchId: _branchId,
                today: today,
                displayFormat: _displayFmt,
                quantityController: _qtyCtrl,
                pricePerToken: _pricePerToken,
                selectedSession: _selectedSession,
                onSessionChanged: (s) => setState(() => _selectedSession = s),
                onGenerate: _generateTokens,
                onReverse: _showReverseTokensDialog,
                pulseAnim: _pulseAnim,
                todayStats: _stats,
                onLogout: _logout,
                onSettings: _openSettings,
                showLogout: !GlobalModuleWrapper.isWrapped(context),
                onSelectQty: (q) => setState(() => _qtyCtrl.text = q.toString()),
                onGoToServeQueue: () => setState(() => _currentNav = 1),
              ),
              _KitchenServeQueueTab(
                branchId: _branchId!,
                today: today,
                tokensCol: _tokensCol(today),
                serveToken: _serveToken,
                username: _username,
                onLogout: _logout,
                onSettings: _openSettings,
                onGoToIssueToken: () => setState(() => _currentNav = 0),
              ),
              _HistoryTab(
                branchId: _branchId!,
                dateFmt: _dateFmt,
                displayFmt: _displayFmt,
                username: _username,
                onLogout: _logout,
                onSettings: _openSettings,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// SHARED PIECES
// ═══════════════════════════════════════════════════════════════════════════

final DateFormat _kitchenTimeFmt = DateFormat('hh:mm a');

DateTime? _kitchenParseTime(dynamic raw) =>
    raw is Timestamp ? raw.toDate() : (raw is String ? DateTime.tryParse(raw) : (raw is DateTime ? raw : null));

/// The sessions switched on for this branch (all three when none is set up).
List<String> _kitchenSessionsToRender(String? branchId) {
  final conf = CampSessionService.getDasterkhwaanSessionConfig(branchId);
  final availableSessions = ['breakfast', 'lunch', 'dinner']
      .where((s) => conf.containsKey(s) && (conf[s] is Map && (conf[s] as Map)['enabled'] == true))
      .toList();
  return availableSessions.isNotEmpty ? availableSessions : ['breakfast', 'lunch', 'dinner'];
}

Widget _kitchenStatusChip(BuildContext context, bool served) {
  final c = context.comfort;
  return served
      ? OfficeErpChip('Served', color: c.success, icon: Icons.check_circle_rounded)
      : OfficeErpChip('Waiting', color: c.warning, icon: Icons.hourglass_top_rounded);
}

Widget _kitchenSessionChip(String session) {
  final meta = _kitchenSessionMeta[session] ?? _kitchenSessionMeta['dinner']!;
  return OfficeErpChip(meta.shortTitle, icon: meta.icon);
}

/// One food token of today, read once per change of the tokens box.
class _KitchenTokenRow {
  _KitchenTokenRow({
    required this.key,
    required this.id,
    required this.rawNumber,
    required this.numberText,
    required this.served,
    required this.session,
    required this.time,
    required this.servedTime,
    required this.issuedBy,
  });

  final String key;
  final String id;

  /// Null when the record has no number.
  final int? rawNumber;
  final String numberText;
  final bool served;
  final String session;
  final DateTime? time;
  final DateTime? servedTime;
  final String? issuedBy;

  int get number => rawNumber ?? 0;
}

/// Keeps today's token rows for a tab. The tokens box holds every day and
/// branch, so it is filtered on the raw record and read once per box change
/// (through [DebouncedBoxListenable.shared]), never per rebuild or per row.
mixin _TodayTokenRows<T extends StatefulWidget> on State<T> {
  DebouncedBoxListenable? _tokensSource;
  String? _tokensScope;

  /// Null while the box is still opening.
  List<_KitchenTokenRow>? tokenRows;

  /// Changes when the rows must be read again (day or branch changed).
  String get tokensScope;

  List<_KitchenTokenRow> readTokenRows(Box box);

  Future<void> openTokensBox() async {
    if (Hive.isBoxOpen(LocalStorageService.dasterkhwaanTokensBox)) return;
    try {
      await LocalStorageService.openBoxSafe(LocalStorageService.dasterkhwaanTokensBox);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  /// Call at the top of build: attaches to the box (again if it was reopened)
  /// and re-reads the rows only when the day or branch changed.
  void syncTokenRows() {
    if (!Hive.isBoxOpen(LocalStorageService.dasterkhwaanTokensBox)) return;
    final source = DebouncedBoxListenable.shared(Hive.box(LocalStorageService.dasterkhwaanTokensBox));
    final scope = tokensScope;
    if (identical(source, _tokensSource) && scope == _tokensScope && tokenRows != null) return;
    if (!identical(source, _tokensSource)) {
      _tokensSource?.removeListener(_onTokensChanged);
      source.addListener(_onTokensChanged);
      _tokensSource = source;
    }
    _tokensScope = scope;
    tokenRows = readTokenRows(source.value);
  }

  void _onTokensChanged() {
    final source = _tokensSource;
    if (source == null || !mounted) return;
    setState(() => tokenRows = readTokenRows(source.value));
  }

  @override
  void dispose() {
    _tokensSource?.removeListener(_onTokensChanged);
    super.dispose();
  }
}

/// A large, flat choice button for the floor desk (session switch, presets).
class _DeskChoice extends StatelessWidget {
  const _DeskChoice({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.urduSub,
    this.minHeight = 56,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final String? urduSub;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final fg = selected ? c.brand : c.textSecondary;
    return Material(
      color: selected ? c.brandSoft : c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: OfficeErp.radius,
        side: BorderSide(color: selected ? c.brand : c.border, width: selected ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: Gsp.sp1),
            child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                if (icon != null) ...[Icon(icon, size: 16, color: fg), const SizedBox(width: Gsp.sp1 + 2)],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GText.label(fg).copyWith(fontWeight: selected ? FontWeight.w700 : FontWeight.w600),
                  ),
                ),
              ]),
              if (urduSub != null && urduSub!.isNotEmpty)
                Text(urduSub!, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.urdu(selected ? c.brand : c.textMuted, size: 12)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A flat bordered box (the desk "hero" cards).
class _DeskBox extends StatelessWidget {
  const _DeskBox({required this.child, this.sunken = false, this.padding = const EdgeInsets.all(Gsp.sp3)});
  final Widget child;
  final bool sunken;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: sunken ? c.surfaceSunken : c.surface,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: child,
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// KITCHEN ISSUE TOKEN TAB
// ═══════════════════════════════════════════════════════════════════════════

class _KitchenIssueTokenTab extends StatefulWidget {
  final String userName;
  final String? branchId;
  final String today;
  final DateFormat displayFormat;
  final TextEditingController quantityController;
  final double pricePerToken;
  final String selectedSession;
  final ValueChanged<String> onSessionChanged;
  final VoidCallback onGenerate;
  final VoidCallback onReverse;
  final Animation<double> pulseAnim;
  final Map<String, dynamic> todayStats;
  final VoidCallback onLogout;
  final VoidCallback onSettings;
  final bool showLogout;
  final Function(int) onSelectQty;
  final VoidCallback onGoToServeQueue;

  const _KitchenIssueTokenTab({
    required this.userName,
    this.branchId,
    required this.today,
    required this.displayFormat,
    required this.quantityController,
    required this.pricePerToken,
    required this.selectedSession,
    required this.onSessionChanged,
    required this.onGenerate,
    required this.onReverse,
    required this.pulseAnim,
    required this.todayStats,
    required this.onLogout,
    required this.onSettings,
    required this.showLogout,
    required this.onSelectQty,
    required this.onGoToServeQueue,
  });

  @override
  State<_KitchenIssueTokenTab> createState() => _KitchenIssueTokenTabState();
}

class _KitchenIssueTokenTabState extends State<_KitchenIssueTokenTab> with _TodayTokenRows<_KitchenIssueTokenTab> {
  String _feedFilter = 'all';

  @override
  void initState() {
    super.initState();
    openTokensBox();
  }

  @override
  String get tokensScope => '${widget.today}|${widget.branchId}';

  /// Today's tokens of this branch, newest number first; a number is listed
  /// once (same rule as before).
  @override
  List<_KitchenTokenRow> readTokenRows(Box box) {
    final rows = <_KitchenTokenRow>[];
    final Set<int> seenTokenNumbers = {};
    // Filter on the raw record first; only today's tokens are read (the box holds every day and branch).
    for (final raw in box.values) {
      if (raw is Map && raw['dateKey'] == widget.today && raw['branchId'] == widget.branchId) {
        final tokenNum = (raw['number'] as num?)?.toInt() ?? 0;
        if (tokenNum > 0 && !seenTokenNumbers.add(tokenNum)) continue;
        DateTime? tTime;
        if (raw['time'] is String) {
          tTime = DateTime.tryParse(raw['time']);
        } else if (raw['timestamp'] is String) {
          tTime = DateTime.tryParse(raw['timestamp']);
        }
        rows.add(_KitchenTokenRow(
          key: 'feed_${rows.length}',
          id: (raw['id'] ?? raw['localId'] ?? '').toString(),
          rawNumber: tokenNum,
          numberText: '$tokenNum',
          served: raw['served'] == true,
          session: _kitchenNormalizeSession(raw['session'] as String?),
          time: tTime,
          servedTime: _kitchenParseTime(raw['servedTime']),
          issuedBy: raw['issuedBy']?.toString(),
        ));
      }
    }
    rows.sort((a, b) => b.number.compareTo(a.number));
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    syncTokenRows();
    final c = context.comfort;
    final sessionsToRender = _kitchenSessionsToRender(widget.branchId);

    final total = widget.todayStats['total'] as int? ?? 0;
    final served = widget.todayStats['served'] as int? ?? 0;

    final stats = OfficeErpStatStrip([
      for (final sKey in sessionsToRender)
        () {
          final meta = _kitchenSessionMeta[sKey] ?? _kitchenSessionMeta['dinner']!;
          final int sTotal = widget.todayStats['${sKey}Total'] ?? 0;
          final int sServed = widget.todayStats['${sKey}Served'] ?? 0;
          return OfficeErpStat(
            label: '${meta.shortTitle} issued',
            value: '$sTotal',
            caption: '${sTotal - sServed} wait',
            icon: meta.icon,
            color: c.textSecondary,
          );
        }(),
      OfficeErpStat(
        label: 'Combined',
        value: '$total',
        caption: '${total - served} Pending',
        icon: Icons.receipt_long_rounded,
        color: c.textSecondary,
      ),
      OfficeErpStat(
        label: 'Amount',
        value: 'PKR ${(total * widget.pricePerToken).toStringAsFixed(0)}',
        icon: Icons.payments_outlined,
        color: c.textSecondary,
      ),
    ]);

    return LayoutBuilder(builder: (context, box) {
      // Narrow or short screens scroll as one column; the table keeps a fixed height.
      if (box.maxWidth < 900 || box.maxHeight < 520) {
        return SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            stats,
            const SizedBox(height: Gsp.sp3),
            _buildDesk(context, sessionsToRender),
            const SizedBox(height: Gsp.sp3),
            SizedBox(height: 520, child: _buildFeedCard(context, sessionsToRender)),
          ]),
        );
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        stats,
        const SizedBox(height: Gsp.sp3),
        Expanded(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(width: 440, child: SingleChildScrollView(child: _buildDesk(context, sessionsToRender))),
            const SizedBox(width: Gsp.sp4),
            Expanded(child: _buildFeedCard(context, sessionsToRender)),
          ]),
        ),
      ]);
    });
  }

  // ── The issuing desk: session switch, voucher, quantity, Issue ────────────
  Widget _buildDesk(BuildContext context, List<String> sessionsToRender) {
    final c = context.comfort;
    final qty = int.tryParse(widget.quantityController.text) ?? 1;
    final currentKey = _kitchenNormalizeSession(widget.selectedSession);
    final meta = _kitchenSessionMeta[currentKey] ?? _kitchenSessionMeta['dinner']!;
    final total = widget.todayStats['total'] as int? ?? 0;
    final nextStart = total + 1;

    return OfficeErpCard(
      expand: false,
      title: 'Food Tokens',
      subtitle: 'Meal Distribution · ${widget.displayFormat.format(DateTime.now())}',
      actions: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2),
          decoration: BoxDecoration(color: c.brandSoft, borderRadius: Gr.chip),
          child: Text('طعام لنگر', style: GText.urdu(c.brand, size: 13)),
        ),
      ],
      padding: const EdgeInsets.all(Gsp.sp4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        // Meal session switch (large touch targets).
        Text('MEAL SESSION', style: GText.overline(c.textMuted)),
        const SizedBox(height: Gsp.sp2),
        Row(children: [
          for (final (i, sKey) in sessionsToRender.indexed) ...[
            if (i > 0) const SizedBox(width: Gsp.sp2),
            Expanded(
              child: Builder(builder: (_) {
                final m = _kitchenSessionMeta[sKey] ?? _kitchenSessionMeta['dinner']!;
                return _DeskChoice(
                  label: m.shortTitle,
                  urduSub: m.urdu.replaceAll(' کا دسترخوان', ''),
                  icon: m.icon,
                  minHeight: 64,
                  selected: currentKey == sKey.toLowerCase(),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    widget.onSessionChanged(sKey);
                  },
                );
              }),
            ),
          ],
        ]),
        const SizedBox(height: Gsp.sp4),

        // 1. Meal voucher preview
        _buildVoucherPreview(nextStart: nextStart, qty: qty, sessionKey: currentKey, meta: meta),
        const SizedBox(height: Gsp.sp4),

        // 2. Quantity selection
        _buildQuantitySection(context, qty),
        const SizedBox(height: Gsp.sp4),

        // 3. Issue button (the one primary action)
        ScaleTransition(
          scale: widget.pulseAnim,
          child: SizedBox(
            height: 64,
            child: FilledButton(
              onPressed: widget.onGenerate,
              style: FilledButton.styleFrom(
                backgroundColor: c.brand,
                foregroundColor: c.onBrand,
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4),
                shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
              ),
              child: Row(children: [
                Icon(meta.icon, size: 22),
                const SizedBox(width: Gsp.sp3),
                Expanded(
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(
                      'Issue $qty ${meta.shortTitle} Token${qty > 1 ? "s" : ""}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GText.buttonLg(c.onBrand),
                    ),
                    Text(
                      'PKR ${(qty * widget.pricePerToken).toStringAsFixed(0)} · ${_kitchenSessionUrdu(widget.selectedSession)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GText.caption(c.onBrand),
                    ),
                  ]),
                ),
                const Icon(GIcons.forward, size: 20),
              ]),
            ),
          ),
        ),
        const SizedBox(height: Gsp.sp3),

        // 4. Reverse tokens
        OutlinedButton.icon(
          onPressed: widget.onReverse,
          icon: const Icon(Icons.undo_rounded, size: 18),
          label: const Text('Reverse / Void Issued Tokens'),
          style: OutlinedButton.styleFrom(
            foregroundColor: c.danger,
            side: BorderSide(color: c.danger.withValues(alpha: 0.4)),
            minimumSize: const Size.fromHeight(50),
            shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
          ),
        ),
        const SizedBox(height: Gsp.sp3),

        // 5. Serve queue shortcut
        Material(
          color: c.surface,
          shape: RoundedRectangleBorder(borderRadius: OfficeErp.radius, side: BorderSide(color: c.border)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onGoToServeQueue,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp3),
              child: Row(children: [
                Icon(Icons.restaurant_rounded, color: c.brand, size: 20),
                const SizedBox(width: Gsp.sp3),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Ready to distribute food?', style: GText.body2Bold(c.textPrimary)),
                    Text('Open Serve Queue to mark meals as served', style: GText.caption(c.textMuted)),
                  ]),
                ),
                Icon(GIcons.forward, color: c.textMuted, size: 16),
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  // ── Meal voucher preview (content card, flat) ─────────────────────────────
  Widget _buildVoucherPreview({
    required int nextStart,
    required int qty,
    required String sessionKey,
    required _KitchenSessionMeta meta,
  }) {
    final c = context.comfort;
    final endNum = nextStart + qty - 1;
    final rangeText = qty == 1 ? 'Token #$nextStart' : 'Tokens #$nextStart → #$endNum';
    final totalPKR = (qty * widget.pricePerToken).toStringAsFixed(0);

    return _DeskBox(
      sunken: true,
      padding: EdgeInsets.zero,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2, Gsp.sp3, Gsp.sp2),
          child: Row(children: [
            Icon(meta.icon, size: 18, color: c.textSecondary),
            const SizedBox(width: Gsp.sp2),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('DASTERKHWAAN MEAL VOUCHER', style: GText.overline(c.textMuted)),
                Text(
                  '${meta.shortTitle} Session · ${_kitchenSessionUrdu(sessionKey)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GText.body2Bold(c.textPrimary),
                ),
              ]),
            ),
            OfficeErpChip(meta.shortTitle.toUpperCase()),
          ]),
        ),
        Divider(color: c.border, height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2, Gsp.sp3, Gsp.sp3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('NEXT IN QUEUE', style: GText.overline(c.textMuted)),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(rangeText, style: GText.h2(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                ),
              ]),
            ),
            const SizedBox(width: Gsp.sp3),
            Text('$qty Meal${qty > 1 ? "s" : ""} · PKR $totalPKR', style: GText.label(c.textSecondary)),
          ]),
        ),
      ]),
    );
  }

  // ── Quantity section ──────────────────────────────────────────────────────
  Widget _buildQuantitySection(BuildContext context, int currentQty) {
    final c = context.comfort;

    Widget stepBtn(IconData icon, {required bool enabled, required VoidCallback onTap}) => Material(
          color: c.surfaceSunken,
          shape: RoundedRectangleBorder(borderRadius: OfficeErp.radius, side: BorderSide(color: c.border)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(width: 56, height: 56, child: Icon(icon, size: 24, color: enabled ? c.textPrimary : c.textMuted.withValues(alpha: 0.4))),
          ),
        );

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text('TOKEN QUANTITY', style: GText.overline(c.textMuted)),
        Text('= PKR ${(currentQty * widget.pricePerToken).toStringAsFixed(0)}', style: GText.label(c.textSecondary)),
      ]),
      const SizedBox(height: Gsp.sp2),
      Row(children: [
        stepBtn(Icons.remove_rounded, enabled: currentQty > 1, onTap: () {
          if (currentQty > 1) {
            HapticFeedback.selectionClick();
            widget.onSelectQty(currentQty - 1);
          }
        }),
        Expanded(
          child: Column(children: [
            Text('$currentQty', style: GText.statLg(c.textPrimary)),
            Text(
              '${currentQty == 1 ? "1 Meal" : "$currentQty Meals"} · PKR ${(currentQty * widget.pricePerToken).toStringAsFixed(0)}',
              style: GText.caption(c.textSecondary),
            ),
          ]),
        ),
        stepBtn(Icons.add_rounded, enabled: true, onTap: () {
          HapticFeedback.selectionClick();
          widget.onSelectQty(currentQty + 1);
        }),
      ]),
      const SizedBox(height: Gsp.sp3),
      Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
        for (final preset in const [1, 2, 3, 5, 10, 20, 50])
          SizedBox(
            width: 52,
            child: _DeskChoice(
              label: '$preset',
              minHeight: 44,
              selected: currentQty == preset,
              onTap: () {
                HapticFeedback.selectionClick();
                widget.onSelectQty(preset);
              },
            ),
          ),
      ]),
      const SizedBox(height: Gsp.sp3),
      TextField(
        controller: widget.quantityController,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        onChanged: (_) => setState(() {}),
        style: GText.body1Bold(c.textPrimary),
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.dialpad_rounded, size: 20),
          suffixText: '= PKR ${(currentQty * widget.pricePerToken).toStringAsFixed(0)}',
          suffixStyle: GText.label(c.textSecondary),
          hintText: 'Enter custom token quantity…',
        ),
      ),
    ]);
  }

  // ── Today's issued tokens (table) ─────────────────────────────────────────
  Widget _buildFeedCard(BuildContext context, List<String> sessionsToRender) {
    final c = context.comfort;
    final all = tokenRows;
    final shown = all == null
        ? const <_KitchenTokenRow>[]
        : _feedFilter == 'all'
            ? all
            : [for (final r in all) if (r.session == _feedFilter) r];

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
              for (final sKey in sessionsToRender) sKey: (_kitchenSessionMeta[sKey] ?? _kitchenSessionMeta['dinner']!).shortTitle,
            },
            onChanged: (v) => setState(() => _feedFilter = v),
          ),
        ],
      ),
      child: all == null
          ? Center(child: CircularProgressIndicator(color: c.brand, strokeWidth: 2))
          : OfficeErpTable<_KitchenTokenRow>(
              rows: shown,
              rowKey: (r) => r.key,
              minWidth: 420,
              empty: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(Gsp.sp5),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.confirmation_number_outlined, size: 40, color: c.textMuted),
                    const SizedBox(height: Gsp.sp2),
                    Text('No tokens issued today yet', textAlign: TextAlign.center, style: GText.body2Bold(c.textPrimary)),
                    const SizedBox(height: Gsp.sp1),
                    Text('Select session and quantity above to issue tickets', textAlign: TextAlign.center, style: GText.caption(c.textMuted)),
                  ]),
                ),
              ),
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
                  cell: (r) => _kitchenSessionChip(r.session),
                ),
                OfficeErpColumn(
                  label: 'Issued',
                  flex: 2,
                  sortValue: (r) => r.time?.millisecondsSinceEpoch ?? 0,
                  cell: (r) => OfficeErpCell.mono(context, r.time != null ? _kitchenTimeFmt.format(r.time!) : 'Today'),
                ),
                OfficeErpColumn(
                  label: 'Served',
                  flex: 2,
                  hideBelow: 520,
                  sortValue: (r) => r.servedTime?.millisecondsSinceEpoch ?? 0,
                  cell: (r) => OfficeErpCell.mono(context, r.servedTime != null ? _kitchenTimeFmt.format(r.servedTime!) : ''),
                ),
                OfficeErpColumn(
                  label: 'Status',
                  flex: 2,
                  sortValue: (r) => r.served ? 1 : 0,
                  cell: (r) => _kitchenStatusChip(context, r.served),
                ),
              ],
            ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// SERVE QUEUE TAB
// ═══════════════════════════════════════════════════════════════════════════

class _KitchenServeQueueTab extends StatefulWidget {
  final String branchId, today, username;
  final CollectionReference<Map<String, dynamic>> tokensCol;
  final Function(String, int, {String session}) serveToken;
  final VoidCallback onLogout;
  final VoidCallback onSettings;
  final VoidCallback onGoToIssueToken;

  const _KitchenServeQueueTab({
    required this.branchId,
    required this.today,
    required this.tokensCol,
    required this.serveToken,
    required this.username,
    required this.onLogout,
    required this.onSettings,
    required this.onGoToIssueToken,
  });

  @override
  State<_KitchenServeQueueTab> createState() => _KitchenServeQueueTabState();
}

class _KitchenServeQueueTabState extends State<_KitchenServeQueueTab> with _TodayTokenRows<_KitchenServeQueueTab> {
  String _selectedSessionFilter = 'all';
  String _statusFilter = 'waiting'; // waiting, served, all
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';
  String? _selectedKey;

  @override
  void initState() {
    super.initState();
    final active = CampSessionService.resolveDasterkhwaanSession(null, widget.branchId);
    _selectedSessionFilter = _kitchenNormalizeSession(active);
    openTokensBox();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  String get tokensScope => '${widget.today}|${widget.branchId}';

  /// Today's tokens of this branch (waiting and served), lowest number first.
  @override
  List<_KitchenTokenRow> readTokenRows(Box box) {
    final rows = <_KitchenTokenRow>[];
    // Check today's date and the branch on the raw record (the box holds every day).
    for (final key in box.keys) {
      final raw = box.get(key);
      if (raw is! Map) continue;
      final dateMatches = raw['dateKey'] == widget.today || raw['date'] == widget.today;
      final branchMatches = raw['branchId'] == null || raw['branchId'] == widget.branchId;
      if (!dateMatches || !branchMatches) continue;
      final rawTime = raw['time'] ?? raw['timestamp'] ?? raw['createdAt'];
      final DateTime time;
      if (rawTime is Timestamp) {
        time = rawTime.toDate();
      } else if (rawTime is String) {
        time = DateTime.tryParse(rawTime) ?? DateTime.now();
      } else if (rawTime is DateTime) {
        time = rawTime;
      } else {
        time = DateTime.now();
      }
      rows.add(_KitchenTokenRow(
        key: key.toString(),
        id: (raw['id'] ?? key.toString()).toString(),
        rawNumber: (raw['number'] as num?)?.toInt(),
        numberText: raw['number']?.toString() ?? '',
        served: raw['served'] == true,
        session: _kitchenNormalizeSession(raw['session'] as String?),
        time: time,
        servedTime: _kitchenParseTime(raw['servedTime']),
        issuedBy: raw['issuedBy'] as String?,
      ));
    }
    rows.sort((a, b) => a.number.compareTo(b.number));
    return rows;
  }

  bool _matchesFilters(_KitchenTokenRow d) {
    if (_selectedSessionFilter != 'all' && d.session != _selectedSessionFilter) {
      return false;
    }
    if (_searchQuery.isNotEmpty) {
      final q = _searchQuery.replaceAll('#', '').trim();
      if (!d.numberText.contains(q)) return false;
    }
    return true;
  }

  void _serve(_KitchenTokenRow r, int number) {
    HapticFeedback.mediumImpact();
    widget.serveToken(r.id, number, session: r.session);
  }

  @override
  Widget build(BuildContext context) {
    syncTokenRows();
    final c = context.comfort;
    final all = tokenRows;
    if (all == null) {
      return Center(child: CircularProgressIndicator(color: c.brand, strokeWidth: 2));
    }

    // Counts (same figures as before: every token of today for this branch).
    int unservedCount = 0;
    int bfCount = 0;
    int lunchCount = 0;
    int dinCount = 0;
    for (final r in all) {
      if (r.served) continue;
      unservedCount++;
      if (r.session == 'breakfast') {
        bfCount++;
      } else if (r.session == 'dinner') {
        dinCount++;
      } else {
        lunchCount++;
      }
    }
    final servedCount = all.length - unservedCount;

    // The waiting queue under the session filter and the search, lowest number first.
    final pending = [for (final r in all) if (!r.served && _matchesFilters(r)) r];
    // A token without a number shows its place in the queue (as before).
    int numberOf(_KitchenTokenRow r) {
      if (r.rawNumber != null) return r.rawNumber!;
      final i = pending.indexOf(r);
      return i < 0 ? 0 : i + 1;
    }

    final shown = _statusFilter == 'waiting'
        ? pending
        : _statusFilter == 'served'
            ? [for (final r in all) if (r.served && _matchesFilters(r)) r]
            : [for (final r in all) if (_matchesFilters(r)) r];

    _KitchenTokenRow? selected;
    if (_selectedKey != null) {
      for (final r in shown) {
        if (r.key == _selectedKey) {
          selected = r;
          break;
        }
      }
    }

    final stats = OfficeErpStatStrip([
      OfficeErpStat(
        label: 'Waiting',
        value: '$unservedCount',
        caption: 'B $bfCount · L $lunchCount · D $dinCount',
        icon: Icons.hourglass_top_rounded,
        color: c.warning,
      ),
      OfficeErpStat(label: 'Served Meals', value: '$servedCount', icon: Icons.check_circle_rounded, color: c.success),
      OfficeErpStat(label: 'Total Issued', value: '${all.length}', icon: Icons.confirmation_number_rounded, color: c.textSecondary),
    ]);

    Widget sessionChoice(String id, String label, IconData? icon) => Expanded(
          child: _DeskChoice(
            label: label,
            icon: icon,
            selected: _selectedSessionFilter == id,
            onTap: () => setState(() {
              _selectedSessionFilter = id;
              _selectedKey = null;
            }),
          ),
        );

    // Session switch (large touch targets, with the waiting count of each).
    final sessionSwitch = Row(children: [
      sessionChoice('all', 'All ($unservedCount)', null),
      const SizedBox(width: Gsp.sp2),
      sessionChoice('breakfast', 'Breakfast ($bfCount)', _kitchenSessionMeta['breakfast']!.icon),
      const SizedBox(width: Gsp.sp2),
      sessionChoice('lunch', 'Lunch ($lunchCount)', _kitchenSessionMeta['lunch']!.icon),
      const SizedBox(width: Gsp.sp2),
      sessionChoice('dinner', 'Dinner ($dinCount)', _kitchenSessionMeta['dinner']!.icon),
    ]);

    final next = pending.isEmpty ? null : pending.first;
    final nextCard = next == null ? _buildAllServed(context) : _buildNextToken(context, next, numberOf(next));

    return LayoutBuilder(builder: (context, box) {
      final wide = OfficeErp.wide(context);
      final tableCard = OfficeErpCard(
        toolbar: OfficeErpToolbar(
          search: _searchCtrl,
          searchHint: 'Search token number (e.g. 15)...',
          onSearch: (val) => setState(() => _searchQuery = val.trim()),
          filters: [
            OfficeErpFilter<String>(
              label: 'Status',
              value: _statusFilter,
              options: const {'waiting': 'Waiting', 'served': 'Served', 'all': 'All'},
              onChanged: (v) => setState(() {
                _statusFilter = v;
                _selectedKey = null;
              }),
            ),
          ],
        ),
        child: _buildTable(context, shown, selected, numberOf, wide),
      );
      final master = OfficeErpMasterDetail(
        master: tableCard,
        detail: (wide && selected != null)
            ? _detailPanel(selected, numberOf(selected), onClose: () => setState(() => _selectedKey = null))
            : null,
      );

      // Narrow or short screens scroll as one column; the table keeps a fixed height.
      if (box.maxWidth < 700 || box.maxHeight < 560) {
        return SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            stats,
            const SizedBox(height: Gsp.sp3),
            sessionSwitch,
            const SizedBox(height: Gsp.sp3),
            nextCard,
            const SizedBox(height: Gsp.sp3),
            SizedBox(height: 520, child: master),
          ]),
        );
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        stats,
        const SizedBox(height: Gsp.sp3),
        sessionSwitch,
        const SizedBox(height: Gsp.sp3),
        nextCard,
        const SizedBox(height: Gsp.sp3),
        Expanded(child: master),
      ]);
    });
  }

  // ── Next token to serve (large number, large Serve button) ────────────────
  Widget _buildNextToken(BuildContext context, _KitchenTokenRow r, int number) {
    final c = context.comfort;
    final meta = _kitchenSessionMeta[r.session] ?? _kitchenSessionMeta['lunch']!;

    final numberBox = Container(
      width: 124,
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: Gsp.sp2),
      decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('NEXT TOKEN', style: GText.overline(c.textMuted)),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text('#$number', style: GText.statXl(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
        ),
      ]),
    );

    final details = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Row(children: [
        OfficeErpChip(meta.shortTitle, icon: meta.icon),
        const SizedBox(width: Gsp.sp2),
        Expanded(child: Text(meta.urdu, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.urdu(c.textMuted, size: 14))),
      ]),
      const SizedBox(height: Gsp.sp1),
      Row(children: [
        Icon(Icons.schedule_rounded, size: 14, color: c.textMuted),
        const SizedBox(width: Gsp.sp1),
        Text(_kitchenTimeFmt.format(r.time ?? DateTime.now()), style: GText.body2Bold(c.textSecondary)),
        if (r.issuedBy != null && r.issuedBy!.isNotEmpty) ...[
          Text(' · ', style: GText.body2(c.textMuted)),
          Icon(Icons.person_outline_rounded, size: 14, color: c.textMuted),
          const SizedBox(width: 3),
          Flexible(child: Text(r.issuedBy!, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textMuted))),
        ],
      ]),
    ]);

    Widget serveButton({double? width}) => SizedBox(
          width: width,
          height: 72,
          child: FilledButton.icon(
            onPressed: () => _serve(r, number),
            style: FilledButton.styleFrom(
              backgroundColor: c.brand,
              foregroundColor: c.onBrand,
              shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
            ),
            icon: const Icon(Icons.check_circle_rounded, size: 22),
            label: Text('Serve', style: GText.buttonLg(c.onBrand)),
          ),
        );

    return _DeskBox(
      child: LayoutBuilder(builder: (context, box) {
        if (box.maxWidth < 520) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            Row(children: [numberBox, const SizedBox(width: Gsp.sp3), Expanded(child: details)]),
            const SizedBox(height: Gsp.sp3),
            serveButton(),
          ]);
        }
        return Row(children: [
          numberBox,
          const SizedBox(width: Gsp.sp4),
          Expanded(child: details),
          const SizedBox(width: Gsp.sp4),
          serveButton(width: 200),
        ]);
      }),
    );
  }

  // ── Nothing waiting ───────────────────────────────────────────────────────
  Widget _buildAllServed(BuildContext context) {
    final c = context.comfort;
    return _DeskBox(
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Gsp.sp4,
        runSpacing: Gsp.sp3,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.check_circle_outline_rounded, size: 36, color: c.success),
            const SizedBox(width: Gsp.sp3),
            Flexible(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(
                  _selectedSessionFilter == 'all'
                      ? 'All Tokens Served!'
                      : 'No pending ${_kitchenSessionMeta[_selectedSessionFilter]?.shortTitle ?? _selectedSessionFilter} tokens',
                  style: GText.h3(c.textPrimary),
                ),
                Text(
                  'New tokens will appear instantly when generated.\nOr tap below to issue meal tokens.',
                  style: GText.caption(c.textMuted),
                ),
              ]),
            ),
          ]),
          OutlinedButton.icon(
            onPressed: widget.onGoToIssueToken,
            icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
            label: const Text('Issue Food Tokens'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
          ),
        ],
      ),
    );
  }

  // ── Tokens table (waiting / served) ───────────────────────────────────────
  Widget _buildTable(
    BuildContext context,
    List<_KitchenTokenRow> rows,
    _KitchenTokenRow? selected,
    int Function(_KitchenTokenRow) numberOf,
    bool wide,
  ) {
    return OfficeErpTable<_KitchenTokenRow>(
      rows: rows,
      rowKey: (r) => r.key,
      selectedKey: selected?.key,
      rowHeight: 56,
      minWidth: 560,
      pageSizes: const [50, 100, 200],
      onRowTap: (r) {
        if (wide) {
          setState(() => _selectedKey = r.key == _selectedKey ? null : r.key);
        } else {
          OfficeErp.showDetail(context, (sheetCtx) => _detailPanel(r, numberOf(r), onClose: () => Navigator.pop(sheetCtx), closeAfterServe: true));
        }
      },
      columns: [
        OfficeErpColumn(
          label: 'Token',
          width: 76,
          sortValue: (r) => r.number,
          cell: (r) => OfficeErpCell.mono(context, '#${numberOf(r)}'),
        ),
        OfficeErpColumn(
          label: 'Session',
          flex: 3,
          sortValue: (r) => r.session,
          cell: (r) => _kitchenSessionChip(r.session),
        ),
        OfficeErpColumn(
          label: 'Issued',
          flex: 2,
          sortValue: (r) => r.time?.millisecondsSinceEpoch ?? 0,
          cell: (r) => OfficeErpCell.mono(context, r.time != null ? _kitchenTimeFmt.format(r.time!) : ''),
        ),
        OfficeErpColumn(
          label: 'Served',
          flex: 2,
          hideBelow: 700,
          sortValue: (r) => r.servedTime?.millisecondsSinceEpoch ?? 0,
          cell: (r) => OfficeErpCell.mono(context, r.servedTime != null ? _kitchenTimeFmt.format(r.servedTime!) : ''),
        ),
        OfficeErpColumn(
          label: 'Issued by',
          flex: 3,
          hideBelow: 860,
          sortValue: (r) => (r.issuedBy ?? '').toLowerCase(),
          cell: (r) => OfficeErpCell.text(context, r.issuedBy ?? '', muted: true),
        ),
        OfficeErpColumn(
          label: 'Status',
          flex: 2,
          sortValue: (r) => r.served ? 1 : 0,
          cell: (r) => _kitchenStatusChip(context, r.served),
        ),
        OfficeErpColumn(
          label: '',
          width: 96,
          cell: (r) => r.served
              ? const SizedBox.shrink()
              : OutlinedButton(
                  onPressed: () => _serve(r, numberOf(r)),
                  style: OutlinedButton.styleFrom(minimumSize: const Size(88, 40), padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3)),
                  child: const Text('Serve'),
                ),
        ),
      ],
    );
  }

  /// The record panel of one token; Serve is its only action.
  Widget _detailPanel(_KitchenTokenRow r, int number, {VoidCallback? onClose, bool closeAfterServe = false}) {
    final meta = _kitchenSessionMeta[r.session] ?? _kitchenSessionMeta['lunch']!;
    return OfficeErpDetailPanel(
      title: 'Token #$number',
      subtitle: '${meta.shortTitle} Session',
      onClose: onClose,
      chips: [_kitchenStatusChip(context, r.served), OfficeErpChip(meta.shortTitle, icon: meta.icon)],
      actions: [
        if (!r.served)
          FilledButton.icon(
            onPressed: () {
              if (closeAfterServe) onClose?.call();
              _serve(r, number);
            },
            icon: const Icon(Icons.check_circle_rounded, size: 18),
            label: const Text('Serve'),
            style: FilledButton.styleFrom(minimumSize: const Size(120, 48)),
          ),
      ],
      children: [
        OfficeErpFacts(title: 'Token', facts: [
          ('Number', '#$number'),
          ('Session', meta.shortTitle),
          ('Issued', r.time != null ? _kitchenTimeFmt.format(r.time!) : ''),
          ('Served', r.servedTime != null ? _kitchenTimeFmt.format(r.servedTime!) : ''),
          ('Issued by', r.issuedBy ?? ''),
          ('Status', r.served ? 'Served' : 'Waiting'),
        ]),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// HISTORY TAB
// ═══════════════════════════════════════════════════════════════════════════

class _HistoryTab extends StatefulWidget {
  final String branchId, username;
  final DateFormat dateFmt, displayFmt;
  final VoidCallback onLogout;
  final VoidCallback onSettings;

  const _HistoryTab({
    required this.branchId,
    required this.dateFmt,
    required this.displayFmt,
    required this.username,
    required this.onLogout,
    required this.onSettings,
  });

  @override
  State<_HistoryTab> createState() => _HistoryTabState();
}

/// One food-log entry (cooked / received / saved) of the selected day.
class _HistFoodRow {
  _HistFoodRow(this.key, this.session);
  final String key;
  final Map<String, dynamic> session;

  static String fmt(num? v) {
    final d = (v ?? 0).toDouble();
    return d == d.roundToDouble() ? d.toInt().toString() : d.toStringAsFixed(1);
  }

  bool get isReceived => session['isReceivedFood'] as bool? ?? false;
  bool get isSavedFood => session['isSavedFood'] as bool? ?? false;

  IconData get typeIcon {
    if (isSavedFood) return Icons.recycling_rounded;
    if (isReceived) return Icons.delivery_dining_rounded;
    return Icons.soup_kitchen_rounded;
  }

  String get typeLabel {
    if (isSavedFood) return 'Saved Food';
    if (isReceived) return 'Received';
    return 'Cooked';
  }

  String get source => (session['source'] ?? '').toString();
  String get dish => isSavedFood ? '${session['dish']}'.replaceFirst('Saved: ', '') : '${session['dish']}';
  String get notes => (session['notes'] ?? '').toString();
  double get usedKg => (session['usedKg'] as num? ?? 0).toDouble();
  double get savedKg => (session['savedKg'] as num? ?? 0).toDouble();
  double get wastedKg => (session['wastedKg'] as num? ?? 0).toDouble();

  /// The line under the dish name (same texts as the old card).
  String get sourceLine => isSavedFood ? 'Carry-over from previous day' : (isReceived ? source : '');

  /// Ingredients are listed for food cooked in-house only.
  List<Map<String, dynamic>> get ingredients => (isReceived || isSavedFood)
      ? const []
      : List<Map<String, dynamic>>.from(
          (session['ingredients'] as List<dynamic>? ?? []).map((e) => Map<String, dynamic>.from(e as Map)));
}

class _HistoryTabState extends State<_HistoryTab> {
  DateTime _selectedDate = DateTime.now();
  String? _selectedKey;

  // The day is fetched once per date (and on Refresh), not on every rebuild.
  Future<Map<String, dynamic>>? _dayFuture;
  String? _dayFutureKey;

  Future<Map<String, dynamic>> _dayData(String dateKey) {
    if (_dayFuture == null || _dayFutureKey != dateKey) {
      _dayFutureKey = dateKey;
      _dayFuture = _fetchDayData(dateKey).then((d) {
        final sessions = d['sessions'] as List<Map<String, dynamic>>;
        d['rows'] = [for (final (i, s) in sessions.indexed) _HistFoodRow('hist_$i', s)];
        return d;
      });
    }
    return _dayFuture!;
  }

  void _setDate(DateTime d) => setState(() {
        _selectedDate = d;
        _selectedKey = null;
      });

  Future<Map<String, dynamic>> _fetchDayData(String dateKey) async {
    final dayDoc = await FirebaseFirestore.instance
        .collection('branches')
        .doc(widget.branchId)
        .collection('dasterkhwaan')
        .doc(dateKey)
        .get();
    final dayData    = dayDoc.data() ?? {};
    final tokensSnap = await FirebaseFirestore.instance
        .collection('branches')
        .doc(widget.branchId)
        .collection('dasterkhwaan')
        .doc(dateKey)
        .collection('tokens')
        .get();
    final cookingSnap = await FirebaseFirestore.instance
        .collection('branches')
        .doc(widget.branchId)
        .collection('dasterkhwaan')
        .doc(dateKey)
        .collection('cooking_sessions')
        .get();

    final totalTokens  = tokensSnap.docs.length;
    final servedTokens = tokensSnap.docs
        .where((d) => (d.data())['served'] == true)
        .length;
    final sessions = cookingSnap.docs.map((d) {
      final data = d.data();
      return {
        'dish':           data['dish'] ?? '—',
        'isReceivedFood': data['isReceivedFood'] as bool? ?? false,
        'isSavedFood':    data['isSavedFood']    as bool? ?? false,
        'source':         data['source'] ?? '',
        'usedKg':         (data['usedKg']   as num? ?? data['cookedKg'] as num? ?? 0).toDouble(),
        'savedKg':        (data['savedKg']  as num? ?? 0).toDouble(),
        'wastedKg':       (data['wastedKg'] as num? ?? 0).toDouble(),
        'notes':          data['notes'] ?? '',
        'ingredients':    data['ingredients'] ?? [],
      };
    }).toList();

    return {
      'menu':         dayData['menu'] ?? '',
      'totalTokens':  totalTokens,
      'servedTokens': servedTokens,
      'sessions':     sessions,
    };
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final dateKey     = widget.dateFmt.format(_selectedDate);
    final displayDate = widget.displayFmt.format(_selectedDate);
    final isToday     = dateKey == widget.dateFmt.format(DateTime.now());
    // Already kept per day: a new load only for another date or after Refresh.
    final dayFuture   = _dayData(dateKey);

    // Date controls: a slim row, the same inside the shell and standalone.
    final dateRow = Row(children: [
      IconButton(
        tooltip: 'Previous day',
        icon: const Icon(GIcons.back),
        onPressed: () => _setDate(_selectedDate.subtract(const Duration(days: 1))),
      ),
      Flexible(
        child: OutlinedButton.icon(
          onPressed: () async {
            final picked = await showGmwfDatePicker(
              context: context,
              initialDate: _selectedDate,
              firstDate: DateTime(2024),
              lastDate: DateTime.now(),
            );
            if (picked != null) {
              _setDate(picked);
            }
          },
          icon: const Icon(Icons.calendar_today_rounded, size: 16),
          label: Text(isToday ? 'Today — $displayDate' : displayDate, maxLines: 1, overflow: TextOverflow.ellipsis),
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
        ),
      ),
      IconButton(
        tooltip: 'Next day',
        icon: const Icon(GIcons.forward),
        onPressed: isToday ? null : () => _setDate(_selectedDate.add(const Duration(days: 1))),
      ),
      const Spacer(),
      IconButton(
        tooltip: 'Refresh',
        icon: const Icon(Icons.refresh_rounded),
        onPressed: () => setState(() => _dayFuture = null),
      ),
    ]);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      dateRow,
      const SizedBox(height: Gsp.sp3),
      Expanded(
        child: FutureBuilder<Map<String, dynamic>>(
          key: ValueKey(dateKey),
          future: dayFuture,
          builder: (_, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return Center(child: CircularProgressIndicator(color: c.brand, strokeWidth: 2));
            }
            if (snap.hasError) {
              return Center(child: Text('Error: ${snap.error}', style: GText.body2(c.danger)));
            }
            final d            = snap.data!;
            final menu         = d['menu'] as String;
            final totalTokens  = d['totalTokens'] as int;
            final servedTokens = d['servedTokens'] as int;
            final rows         = d['rows'] as List<_HistFoodRow>;

            if (totalTokens == 0 && rows.isEmpty && menu.isEmpty) {
              return Center(
                child: SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const GEmptyIllustration(
                      GEmptyIllustrationKind.kitchen,
                      size: 148,
                      fallbackIcon: Icons.event_note_rounded,
                    ),
                    const SizedBox(height: Gsp.sp4),
                    Text('No records for $displayDate', style: GText.body1Bold(c.textMuted)),
                  ]),
                ),
              );
            }

            _HistFoodRow? selected;
            if (_selectedKey != null) {
              for (final r in rows) {
                if (r.key == _selectedKey) {
                  selected = r;
                  break;
                }
              }
            }

            final stats = OfficeErpStatStrip([
              OfficeErpStat(label: 'Total', value: '$totalTokens', icon: Icons.confirmation_number_rounded, color: c.textSecondary),
              OfficeErpStat(label: 'Served', value: '$servedTokens', icon: Icons.check_circle_rounded, color: c.success),
              OfficeErpStat(label: 'Pending', value: '${totalTokens - servedTokens}', icon: Icons.hourglass_top_rounded, color: c.warning),
            ]);

            final menuCard = menu.isEmpty
                ? null
                : OfficeErpCard(
                    expand: false,
                    title: 'Menu',
                    padding: const EdgeInsets.all(Gsp.sp4),
                    child: Text(menu, style: GText.body2(c.textPrimary)),
                  );

            return LayoutBuilder(builder: (context, box) {
              final wide = OfficeErp.wide(context);
              final master = OfficeErpMasterDetail(
                master: OfficeErpCard(
                  title: 'FOOD LOG (${rows.length})',
                  child: _buildTable(context, rows, selected, wide),
                ),
                detail: (wide && selected != null) ? _detailPanel(selected, onClose: () => setState(() => _selectedKey = null)) : null,
              );

              // Narrow or short screens scroll as one column; the table keeps a fixed height.
              if (box.maxWidth < 700 || box.maxHeight < 480) {
                return ListView(children: [
                  stats,
                  const SizedBox(height: Gsp.sp3),
                  if (menuCard != null) ...[menuCard, const SizedBox(height: Gsp.sp3)],
                  SizedBox(height: 420, child: master),
                ]);
              }
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                stats,
                const SizedBox(height: Gsp.sp3),
                if (menuCard != null) ...[menuCard, const SizedBox(height: Gsp.sp3)],
                Expanded(child: master),
              ]);
            });
          },
        ),
      ),
    ]);
  }

  Widget _typeChip(_HistFoodRow r) {
    final c = context.comfort;
    final tone = r.isSavedFood ? c.success : (r.isReceived ? c.info : c.warning);
    return OfficeErpChip(r.typeLabel, color: tone, icon: r.typeIcon);
  }

  Widget _buildTable(BuildContext context, List<_HistFoodRow> rows, _HistFoodRow? selected, bool wide) {
    return OfficeErpTable<_HistFoodRow>(
      rows: rows,
      rowKey: (r) => r.key,
      selectedKey: selected?.key,
      minWidth: 620,
      onRowTap: (r) {
        if (wide) {
          setState(() => _selectedKey = r.key == _selectedKey ? null : r.key);
        } else {
          OfficeErp.showDetail(context, (sheetCtx) => _detailPanel(r, onClose: () => Navigator.pop(sheetCtx)));
        }
      },
      columns: [
        OfficeErpColumn(
          label: 'Dish',
          flex: 4,
          sortValue: (r) => r.dish.toLowerCase(),
          cell: (r) => OfficeErpCell.primary(context, r.dish, sub: r.sourceLine),
        ),
        OfficeErpColumn(
          label: 'Type',
          flex: 2,
          sortValue: (r) => r.typeLabel,
          cell: _typeChip,
        ),
        OfficeErpColumn(
          label: 'Used (kg)',
          flex: 2,
          numeric: true,
          sortValue: (r) => r.usedKg,
          cell: (r) => OfficeErpCell.mono(context, _HistFoodRow.fmt(r.usedKg)),
        ),
        OfficeErpColumn(
          label: 'Saved (kg)',
          flex: 2,
          numeric: true,
          sortValue: (r) => r.savedKg,
          cell: (r) => OfficeErpCell.mono(context, _HistFoodRow.fmt(r.savedKg)),
        ),
        OfficeErpColumn(
          label: 'Wasted (kg)',
          flex: 2,
          numeric: true,
          sortValue: (r) => r.wastedKg,
          cell: (r) => OfficeErpCell.mono(context, _HistFoodRow.fmt(r.wastedKg)),
        ),
        OfficeErpColumn(
          label: 'Note',
          flex: 3,
          hideBelow: 900,
          cell: (r) => OfficeErpCell.text(context, r.notes, muted: true),
        ),
      ],
    );
  }

  /// The record panel. The old card had no actions, so the panel has none: it
  /// shows the full entry (ingredients and note included).
  Widget _detailPanel(_HistFoodRow r, {VoidCallback? onClose}) {
    final ingredients = r.ingredients;
    return OfficeErpDetailPanel(
      title: r.dish,
      subtitle: r.sourceLine.isEmpty ? null : r.sourceLine,
      onClose: onClose,
      chips: [_typeChip(r)],
      children: [
        OfficeErpFacts(title: 'Food', facts: [
          ('Type', r.typeLabel),
          if (r.isReceived) ('Source', r.source),
          ('Used', '${_HistFoodRow.fmt(r.usedKg)} kg'),
          ('Saved', '${_HistFoodRow.fmt(r.savedKg)} kg'),
          ('Wasted', '${_HistFoodRow.fmt(r.wastedKg)} kg'),
          ('Note', r.notes),
        ]),
        if (ingredients.isNotEmpty)
          OfficeErpFacts(title: 'Ingredients', facts: [
            for (final ing in ingredients) ('${ing['name']}', '${_HistFoodRow.fmt(ing['qty'] as num?)} ${ing['unit']}'),
          ]),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// SHARED HELPERS
// ═══════════════════════════════════════════════════════════════════════════

class _UserAvatar extends StatelessWidget {
  final String userName;
  final VoidCallback onTap;
  const _UserAvatar({required this.userName, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final userData = LocalStorageService.getActiveUserData();
    final photoStr = (userData['profileImage'] ?? userData['photoUrl'] ?? userData['profilePictureUrl']) as String?;
    ImageProvider? imageProvider;
    if (photoStr != null && photoStr.isNotEmpty) {
      if (photoStr.startsWith('http://') || photoStr.startsWith('https://')) {
        imageProvider = NetworkImage(photoStr);
      } else {
        try {
          final cleanBase64 = photoStr.contains(',') ? photoStr.split(',').last : photoStr;
          imageProvider = Base64ImageCache.of(cleanBase64);
        } catch (_) {}
      }
    }

    final initial = userName.trim().isNotEmpty ? userName.trim()[0].toUpperCase() : 'K';
    final fallback = Container(
      color: c.brandSoft,
      alignment: Alignment.center,
      child: Text(initial, style: GText.label(c.brand)),
    );

    return Tooltip(
      message: userName,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: c.border)),
          child: ClipOval(
            child: imageProvider != null
                ? Image(image: imageProvider, fit: BoxFit.cover, errorBuilder: (_, _, _) => fallback)
                : fallback,
          ),
        ),
      ),
    );
  }
}
