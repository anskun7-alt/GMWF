import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/injection_visit.dart';
import 'package:gmwf/utils/perf_log.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/services/cloud/cloud_db.dart';
import 'package:gmwf/services/cloud/lan_firestore_gate.dart';
import 'package:gmwf/services/network_health_service.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:intl/intl.dart';
import 'package:rxdart/rxdart.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../services/sync_service.dart';
import '../services/local_storage_service.dart';
import '../services/family_name_rules.dart';
import '../services/patient_record_rules.dart';
import '../services/request_cloud_feed.dart';
import '../services/request_approval_rules.dart';
import '../services/camp_session_service.dart';
import '../services/stock/expiry_format.dart';
import '../services/stock/expiry_service.dart';
import '../services/stock/batch_merge.dart';
import '../services/stock/stock_request_wipe_guard.dart';
import '../services/stock/stock_delete_archive.dart';
import '../services/stock/stock_removal.dart';
import '../services/stock/stock_add_approval.dart';
import '../services/family_fix.dart';
import '../services/stock/stock_actions.dart';
import '../services/stock/stock_ledger.dart';
import '../services/stock/stock_log.dart';
import '../services/stock/stock_pool.dart';
import '../services/stock/stock_reader.dart';
import '../realtime/realtime_manager.dart';
import '../realtime/realtime_events.dart';
import '../utils/formatters.dart';
import '../widgets/global_module_wrapper.dart';
import '../utils/branch_labels.dart';
import 'home/home_module_host.dart';
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf/widgets/gmwf_loading.dart';

class RequestUtils {
  /// HQ Manager, admins (incl. global/super), chairman and CEO: approve or deny anything.
  static bool isHigherAuthorityRole(String role) {
    final r = role.toLowerCase().trim();
    return r.contains('hq') ||
        r.contains('head office') ||
        r.contains('admin') ||
        r.contains('chairman') ||
        r.contains('ceo');
  }

  static IconData iconFor(String type) {
    final t = type.toLowerCase();
    if (t.contains('token_exception')) return Icons.event_busy_rounded;
    if (t.contains('reversal')) return Icons.undo_rounded;
    if (t.contains('patient')) return Icons.person_search_rounded;
    if (t.contains('delete')) return Icons.delete_outline_rounded;
    if (t.contains('edit')) return Icons.edit_note_rounded;
    if (t.contains('stock') || t.contains('restock') || t.contains('medicine') || t.contains('register')) {
      return Icons.inventory_2_outlined;
    }
    if (t.contains('prescription') || t.contains('dispense')) return Icons.medication_outlined;
    return Icons.assignment_outlined;
  }

  static String getTitle(String type, String patient, [Map? data]) {
    if (type == 'token_exception' && InjectionVisit.isRequest(data)) return 'Injection Only Visit: $patient';
    if (type == 'token_exception' && InjectionVisit.isEmergency(data)) return 'Emergency New Visit: $patient';
    return switch (type) {
      'dispense'            => 'Patient: $patient',
      'add_stock'           => 'Stock Request',
      'change_prescription' => 'Prescription Change',
      'token_reversal'      => 'Token Reversal',
      'edit_medicine'       => 'Edit Medicine Request',
      'delete_medicine'     => 'Delete Medicine Request',
      'merge_batches'       => 'Merge Batches Request',
      'remove_stock'        => 'Remove From Stock (damaged / expired / lost)',
      'patient_edit'        => 'Patient Edit: $patient',
      'family_fix'          => 'Fix Family: $patient',
      'token_exception'     => 'Token Exception: $patient',
      _                     => 'Request',
    };
  }

  /// Tone of a request type from a set of theme colours: danger for reversals and
  /// deletions, warning for patient edits and token exceptions, brand for stock work.
  static Color _tone(String type, GComfortColors c) => switch (type) {
        'token_reversal' || 'delete_medicine' || 'remove_stock' => c.danger,
        'patient_edit' || 'token_exception' || 'family_fix' => c.warning,
        'dispense' || 'add_stock' || 'change_prescription' || 'edit_medicine' || 'merge_batches' => c.brand,
        _ => c.textSecondary,
      };

  /// The tone of a request type in the user's current theme (GMWF / Nexus / Twilight).
  static Color toneFor(String type, BuildContext context) => _tone(type, GComfortColors.of(context));

  /// Kept for callers without a [BuildContext] (e.g. the bell popover): the default
  /// theme's colours at this brightness. Prefer [toneFor].
  static Color getBadgeColor(String type, {bool isDark = false}) =>
      _tone(type, GComfortColors.forFamily(GThemeFamily.gmwf, isDark ? Brightness.dark : Brightness.light))
          .withValues(alpha: 0.16);

  static Color getTextColor(String type, {bool isDark = false}) =>
      _tone(type, GComfortColors.forFamily(GThemeFamily.gmwf, isDark ? Brightness.dark : Brightness.light));

  static String resolveRequestCampName(Map<String, dynamic> data, [String defaultBranch = 'karachi']) {
    // 1. Check direct fields
    String? rawCamp = data['campName']?.toString() ??
        data['campLabel']?.toString() ??
        data['campId']?.toString() ??
        data['dispensaryId']?.toString() ??
        data['camp']?.toString();

    // 2. Check draftItems / items
    if (rawCamp == null || rawCamp.isEmpty || rawCamp == 'all') {
      final items = data['items'] ?? data['draftItems'];
      if (items is List && items.isNotEmpty && items.first is Map) {
        rawCamp = items.first['campId']?.toString() ??
            items.first['dispensaryId']?.toString() ??
            items.first['campName']?.toString();
      }
    }

    // 3. Check originalData
    if (rawCamp == null || rawCamp.isEmpty || rawCamp == 'all') {
      final orig = data['originalData'];
      if (orig is Map) {
        rawCamp = orig['campId']?.toString() ??
            orig['dispensaryId']?.toString() ??
            orig['campName']?.toString();
      }
    }

    // 4. Check docId e.g. "saddar--..." or "kapayya--..." or "haji-camp--..."
    if (rawCamp == null || rawCamp.isEmpty || rawCamp == 'all') {
      final docId = (data['docId'] ?? data['id'] ?? '').toString().toLowerCase();
      if (docId.contains('saddar') || docId.contains('sadd') || docId.contains('kapay')) {
        rawCamp = 'saddar';
      } else if (docId.contains('haji')) {
        rawCamp = 'haji_camp';
      }
    }

    // 5. Check serial e.g. "KHI-SADD-1234", "KHI-KAP-1234", "KHI-HAJI-1234"
    if (rawCamp == null || rawCamp.isEmpty || rawCamp == 'all') {
      final serial = (data['serial'] ?? data['tokenSerial'] ?? '').toString().toUpperCase();
      if (serial.contains('-SADD-') || serial.contains('-KAP-') || serial.contains('SADDAR') || serial.contains('KAPAYYA')) {
        rawCamp = 'saddar';
      } else if (serial.contains('-HAJI-') || serial.contains('HAJI')) {
        rawCamp = 'haji_camp';
      }
    }

    if (rawCamp != null && rawCamp.isNotEmpty && rawCamp != 'all') {
      if (rawCamp.toLowerCase().contains('kapay')) {
        rawCamp = 'saddar';
      }
      return CampSessionService.getCampLabel(rawCamp);
    }

    final branch = (data['branchId'] ?? defaultBranch).toString().toLowerCase();
    if (CampSessionService.hasCampsForBranch(branch)) {
      final active = CampSessionService.getActiveCamp();
      if (active != null && active.isNotEmpty && active != 'all') {
        return CampSessionService.getCampLabel(active);
      }
      return 'Saddar Camp';
    }
    return branch.toUpperCase();
  }

  static String generateDocId(
    String name,
    String type,
    String doseOrVariant,
    String expiry, {
    int? distilledWater,
    int? drops,
    String? campId,

    /// Only for finding a record whose id was built by an older build from the text as it
    /// was typed. Ids of NEW batches always use the one stored form of the expiry.
    bool expiryAsWritten = false,
  }) {
    String clean(String s) => s
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), '-')
        .replaceAll(RegExp(r'[^a-z0-9-]'), '');
    // One stored form of an expiry (01-MM-yyyy) inside every new id, so two screens can no
    // longer open two batches for the same medicine + month. Existing ids are never rebuilt.
    final cleanExpiry = clean(expiryAsWritten ? expiry : ExpiryFormat.storedOrAsWritten(expiry));
    // A camp saved as the text "null" (old requests) is no camp: it made ids like
    // "null--multivitamin--tablet--…" that no screen ever matched (2026-12-03).
    String? realCamp(String? c) {
      final s = (c ?? '').trim();
      final l = s.toLowerCase();
      return (s.isEmpty || l == 'null' || l == 'undefined' || l == 'all') ? null : s;
    }
    final activeCamp = realCamp(campId) ?? realCamp(CampSessionService.getActiveCamp());
    final campPrefix = activeCamp != null ? '${clean(activeCamp)}--' : '';
    if (type == 'Nebulization' && distilledWater != null && drops != null) {
      return '$campPrefix${clean(name)}--${clean(type)}--water${distilledWater}ml-drops$drops--$cleanExpiry';
    }
    return '$campPrefix${clean(name)}--${clean(type)}--${clean(doseOrVariant)}--$cleanExpiry';
  }
}

/// Which stored batch an inventory edit request points at, or null when it no longer
/// exists (the edit must then change nothing). Tries the id as sent, then without a
/// "null--" camp prefix from old requests. When [poolHasBatches] is false this PC holds
/// no stock of that pool and cannot tell: the id is returned unchanged.
String? editBatchStillExists(String oldId, {required bool Function(String id) exists, required bool poolHasBatches}) {
  final id = oldId.trim();
  if (id.isEmpty) return null;
  if (!poolHasBatches) return id;
  if (exists(id)) return id;
  if (id.startsWith('null--')) {
    final bare = id.substring(6);
    if (bare.isNotEmpty && exists(bare)) return bare;
  }
  return null;
}

List<Map<String, dynamic>> _safeItemList(dynamic raw) {
  if (raw == null) return [];
  if (raw is! List) return [];
  return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
}

/// One request as a table row (display data worked out once per rebuild).
class _ReqRow {
  _ReqRow({
    required this.doc,
    required this.data,
    required this.type,
    required this.when,
    required this.name,
    required this.place,
    required this.canDecide,
    required this.doctorOnly,
    required this.focused,
  });
  final LocalRequestDoc doc;
  final Map<String, dynamic> data;
  final String type;
  final DateTime? when;
  final String name;
  final String place;

  /// Pending and this user may approve / reject it.
  final bool canDecide;

  /// Pending token exception a supervisor sees but a doctor must decide.
  final bool doctorOnly;

  /// Opened from a notification.
  final bool focused;

  String get id => doc.id;
}

/// Dialog shell of office/offboard_dialog.dart: header (tone icon, title, close),
/// scrolling body, footer actions.
Widget _erpDialog(
  BuildContext ctx, {
  required IconData icon,
  required Color tone,
  required String title,
  String? subtitle,
  required Widget body,
  required List<Widget> actions,
  double maxWidth = 520,
  VoidCallback? onClose,
}) {
  final c = ctx.comfort;
  return Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
    clipBehavior: Clip.antiAlias,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: 860),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                  child: Icon(icon, color: tone, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: GText.h3(c.textPrimary)),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(subtitle, style: GText.caption(c.textSecondary)),
                      ],
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: onClose ?? () => Navigator.pop(ctx),
                  icon: Icon(Icons.close_rounded, color: c.textSecondary),
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: body,
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: actions,
            ),
          ),
        ],
      ),
    ),
  );
}

int _safeInt(dynamic v) {
  if (v == null) return 0;
  if (v is int) return v;
  if (v is double) return v.toInt();
  if (v is String) {
    return int.tryParse(v) ?? (double.tryParse(v)?.toInt() ?? 0);
  }
  return 0;
}

class RequestPage extends StatefulWidget {
  final String branchId;
  final bool isSupervisor;
  final String? initialRequestId;

  /// Reactive notifier so selecting a specific request from the top-bar Bell popover
  /// focuses and highlights that request even if [RequestPage] is already mounted.
  static final ValueNotifier<String?> focusedRequestIdNotifier = ValueNotifier<String?>(null);

  static void focusRequest(String? requestId) {
    focusedRequestIdNotifier.value = (requestId != null && requestId.trim().isNotEmpty)
        ? requestId.trim()
        : null;
  }

  const RequestPage({
    super.key,
    required this.branchId,
    this.isSupervisor = false,
    this.initialRequestId,
  });

  @override
  State<RequestPage> createState() => _RequestPageState();
}

/// The Firestore write stream on Windows desktop can hang forever. Local state + LAN broadcast
/// are the source of truth here and the sync queue pushes to the cloud later, so a cloud write
/// must never block an approval: wait briefly, then carry on.
Future<void> _bestEffort(Future<dynamic> f, [String label = 'cloud write']) async {
  // No internet (or a desk whose LAN server does the uploading): the write cannot finish, so
  // do not make the user wait for the timeout on every approval. Local save + LAN broadcast +
  // the sync queue already carry the change.
  if (LanFirestoreGate.isLanDesk || !NetworkHealthService().isStableOnline) {
    unawaited(f.timeout(const Duration(seconds: 3)).then<void>((_) {}, onError: (Object e) {
      debugPrint('[RequestPage] $label skipped (queued for sync): $e');
    }));
    return;
  }
  try {
    await f.timeout(const Duration(seconds: 3));
  } catch (e) {
    debugPrint('[RequestPage] $label skipped (queued for sync): $e');
  }
}

class _RequestPageState extends State<RequestPage>
    with TickerProviderStateMixin {
  late final TabController _tabCtrl;
  String? _currentUserRole;
  String? _username;
  StreamSubscription<Map<String, dynamic>>? _realtimeSub;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    if (widget.initialRequestId != null && widget.initialRequestId!.trim().isNotEmpty) {
      RequestPage.focusRequest(widget.initialRequestId);
    }
    RequestPage.focusedRequestIdNotifier.addListener(_onFocusedRequestChanged);

    // Fetch current user details
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) {
      try {
        if (Hive.isBoxOpen('app_settings')) {
          final box = Hive.box('app_settings');
          final uData = box.get('user_data') ?? box.get('currentUser');
          if (uData is Map && uData['role'] != null) {
            _currentUserRole = uData['role'].toString().toLowerCase().trim();
            _username = uData['username']?.toString();
          }
        }
      } catch (e, st) { logQuiet(e, st, 'request#1'); }

      final effBId = (widget.branchId.isNotEmpty && widget.branchId != 'all')
          ? widget.branchId
          : (LocalStorageService.getActiveBranchId() ?? 'karachi');

      FirebaseFirestore.instance
          .collection('branches')
          .doc(effBId)
          .collection('users')
          .doc(uid)
          .get()
          .then((snap) {
        if (mounted && snap.exists) {
          setState(() {
            _currentUserRole = snap.data()?['role']?.toString().toLowerCase();
            _username = snap.data()?['username']?.toString();
          });
        }
      });
    }

    _realtimeSub = RealtimeManager().messageStream.listen((event) {
      final type = event['event_type'] as String?;
      if (!mounted) return;
      if (type == 'request_created' ||
          type == 'token_exception_request' ||
          type == 'save_inventory_edit_request' ||
          type == 'save_token_reversal_request' ||
          type == 'request_approved' ||
          type == 'request_rejected' ||
          type == 'token_reversal_approved' ||
          type == 'token_reversal_rejected') {
        if (mounted) setState(() {});
      }
    });
  }

  void _onFocusedRequestChanged() {
    if (!mounted) return;
    final focused = RequestPage.focusedRequestIdNotifier.value;
    if (focused != null && focused.isNotEmpty && _tabCtrl.index != 0) {
      _tabCtrl.animateTo(0);
    }
    setState(() {});
  }

  @override
  void didUpdateWidget(covariant RequestPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialRequestId != oldWidget.initialRequestId &&
        widget.initialRequestId != null &&
        widget.initialRequestId!.trim().isNotEmpty) {
      RequestPage.focusRequest(widget.initialRequestId);
      if (_tabCtrl.index != 0) {
        _tabCtrl.animateTo(0);
      }
    }
  }

  @override
  void dispose() {
    RequestPage.focusedRequestIdNotifier.removeListener(_onFocusedRequestChanged);
    _tabCtrl.dispose();
    _realtimeSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isWrapped = GlobalModuleWrapper.isWrapped(context);
    final c = context.comfort;
    final hosted = isWrapped || HomeModuleHost.isModuleRoot(context);

    // Underlined page tabs (ERP kit); the TabBarView below keeps each tab alive.
    final tabs = AnimatedBuilder(
      animation: _tabCtrl,
      builder: (context, _) => OfficeErpTabs(
        labels: const ['Pending', 'Approved', 'Rejected'],
        icons: const [Icons.pending_actions_rounded, Icons.check_circle_outline_rounded, Icons.cancel_outlined],
        selected: _tabCtrl.index,
        onChanged: (i) => _tabCtrl.animateTo(i),
      ),
    );

    final page = OfficeErpPage(
      title: 'Requests & Approvals',
      subtitle: 'Review pending medicine, token reversal, and patient edit requests',
      icon: Icons.rule_rounded,
      onBack: !hosted && Navigator.of(context).canPop() ? () => Navigator.of(context).maybePop() : null,
      actions: [
      ],
      tabs: tabs,
      child: TabBarView(
        controller: _tabCtrl,
        children: [
          _StableRequestTab(
            branchId: widget.branchId,
            status: 'pending',
            isSupervisor: widget.isSupervisor,
            currentUserRole: _currentUserRole,
            username: _username,
          ),
          _StableRequestTab(
            branchId: widget.branchId,
            status: 'approved',
            isSupervisor: widget.isSupervisor,
            currentUserRole: _currentUserRole,
            username: _username,
          ),
          _StableRequestTab(
            branchId: widget.branchId,
            status: 'rejected',
            isSupervisor: widget.isSupervisor,
            currentUserRole: _currentUserRole,
            username: _username,
          ),
        ],
      ),
    );

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        // Inside a module wrapper the outer screen already has the title: one header.
        child: isWrapped ? OfficeErpOuterHeader(child: page) : page,
      ),
    );
  }
}

class _StableRequestTab extends StatefulWidget {
  final String branchId;
  final String status;
  final bool isSupervisor;
  final String? currentUserRole;
  final String? username;
  const _StableRequestTab({
    required this.branchId, 
    required this.status,
    this.isSupervisor = false,
    this.currentUserRole,
    this.username,
  });

  @override
  State<_StableRequestTab> createState() => _StableRequestTabState();
}

class LocalRequestDoc {
  final String id;
  final Map<String, dynamic> _data;
  final String parentCollection;

  LocalRequestDoc({
    required this.id,
    required Map<String, dynamic> data,
    this.parentCollection = 'edit_requests',
  }) : _data = data;

  Map<String, dynamic> data() => _data;
  LocalRef get reference => LocalRef(parentCollection);
}

class LocalRef {
  final LocalParent parent;
  LocalRef(String parentId) : parent = LocalParent(parentId);
}

class LocalParent {
  final String id;
  LocalParent(this.id);
}

class _StableRequestTabState extends State<_StableRequestTab>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  final Map<String, String> _nameCache = {};
  final List<StreamSubscription> _firestoreSubs = [];

  /// Branch doc each request was read from (shared by the tabs). A decision is written there
  /// only; writing it to every branch alias created half-empty request docs in the others.
  static final Map<String, String> _cloudBranchOf = {};

  /// Requests whose decision this device already re-sent in this app session.
  static final Set<String> _reasserted = {};

  /// This device decided the request (or heard the decision) but the cloud says pending
  /// again: an older PC's unsent "pending" write reached Firestore after the decision (the
  /// SDK keeps unsent writes on disk and sends them when the daily quota resets). Send the
  /// decision again through the upload queue, once per session.
  void _reassertDecision(Map existing, String docId, String col, String bId) {
    if (!_reasserted.add('$col/$docId')) return;
    final decision = <String, dynamic>{
      for (final f in ['reviewedAt', 'reviewedBy', 'reviewedByName', 'doctorReason', 'rejectionReason', 'acknowledgedAt'])
        if (existing[f] != null) f: existing[f],
    };
    debugPrint('[RequestPage] $col/$docId reverted to pending in the cloud; re-sending ${existing['status']}');
    unawaited(LocalStorageService.enqueueSync({
      'type': 'update_request_status',
      'requestId': docId,
      'collection': col,
      'branchId': bId,
      'cloudBranch': bId,
      'status': existing['status'],
      'requestStatus': existing['status'], // enqueueSync overwrites 'status' with the queue state
      'data': decision,
    }).then((_) => SyncService().triggerUpload()).catchError((_) {}));
  }
  bool _isApprovingAll = false;

  /// Requests being decided now (id → approved / rejected): the buttons show it and a second
  /// press does nothing.
  final Map<String, String> _deciding = {};
  bool _toastShownForPending = false;

  @override
  void initState() {
    super.initState();
    _initDataAndSync();
  }

  @override
  void didUpdateWidget(_StableRequestTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId) {
      _cancelSubscriptions();
      _initDataAndSync();
    }
  }

  @override
  void dispose() {
    _cancelSubscriptions();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _cancelSubscriptions() {
    _listenRetry?.cancel();
    _listenRetry = null;
    for (final s in _firestoreSubs) {
      s.cancel();
    }
    _firestoreSubs.clear();
  }

  Future<void> _initDataAndSync() async {
    await _ensureBoxes();
    unawaited(_syncFromFirestore());
    _listenToFirestore();
  }

  Future<void> _ensureBoxes() async {
    if (!Hive.isBoxOpen('local_edit_requests')) {
      await LocalStorageService.openBoxSafe('local_edit_requests');
    }
    if (!Hive.isBoxOpen(LocalStorageService.restockRequestsBox)) {
      await LocalStorageService.openBoxSafe(LocalStorageService.restockRequestsBox);
    }
    if (mounted) setState(() {});
  }

  List<String> _resolveTargetBranches() {
    return RequestCloudFeed.branchesFor(widget.branchId, known: RequestCloudFeed.knownBranchIds());
  }

  Future<void> _syncFromFirestore() async {
    try {
      final branches = _resolveTargetBranches();
      if (!Hive.isBoxOpen('local_edit_requests')) {
        await LocalStorageService.openBoxSafe('local_edit_requests');
      }
      final box = Hive.box('local_edit_requests');

      for (final bId in branches) {
        for (final col in ['edit_requests', 'dispense_edit_requests', 'restock_requests']) {
          // Every pending request, then the latest decided ones (history). It used to be
          // "the first 100 document ids", which left out the newest requests of a busy branch.
          for (final query in [RequestCloudFeed.pending(bId, col), RequestCloudFeed.recentDecided(bId, col)])
          try {
            final snap = await query
                .get(const GetOptions(source: Source.serverAndCache))
                .timeout(const Duration(seconds: 8));

            for (final doc in snap.docs) {
              final d = Map<String, dynamic>.from(doc.data());
              d['id'] ??= doc.id;
              d['requestId'] ??= doc.id;
              d['branchId'] ??= bId;
              d['collection'] = col;
              if (col == 'restock_requests' && d['type'] == null) {
                d['type'] = 'add_stock';
                d['requestType'] = 'add_stock';
              }
              for (final f in ['requestedAt', 'createdAt', 'reviewedAt', 'approvedAt']) {
                if (d[f] is Timestamp) {
                  d[f] = (d[f] as Timestamp).toDate().toIso8601String();
                }
              }
              // [CRITICAL FIX] Protect locally approved/rejected requests from stale remote pending snapshot
              final existing = box.get(doc.id) ??
                  (d['requestId'] != null ? box.get(d['requestId']) : null) ??
                  (Hive.isBoxOpen(LocalStorageService.restockRequestsBox)
                      ? (Hive.box(LocalStorageService.restockRequestsBox).get(doc.id) ?? (d['requestId'] != null ? Hive.box(LocalStorageService.restockRequestsBox).get(d['requestId']) : null))
                      : null);
              _cloudBranchOf[doc.id] = bId;
              if (existing is Map) {
                final remoteStatus = (d['status'] ?? 'pending').toString().toLowerCase().trim();
                if (LocalStorageService.isDecidedRequestStatus(existing['status']) &&
                    !LocalStorageService.isDecidedRequestStatus(remoteStatus)) {
                  _reassertDecision(existing, doc.id, col, bId);
                  continue; // Never revert a local resolution to pending!
                }
              }
              if (col == 'restock_requests' && Hive.isBoxOpen(LocalStorageService.restockRequestsBox)) {
                await Hive.box(LocalStorageService.restockRequestsBox).put(doc.id, d);
              }
              await box.put(doc.id, d);
            }
          } catch (e) {
            debugPrint('[RequestPage] sync $col error for $bId: $e');
          }
        }
      }
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('[RequestPage] _syncFromFirestore failed: $e');
    }
  }

  Timer? _listenRetry;

  void _listenToFirestore() {
    _cancelSubscriptions();
    final branches = _resolveTargetBranches();
    for (final bId in branches) {
      for (final col in ['edit_requests', 'dispense_edit_requests', 'restock_requests']) {
        try {
          final sub = RequestCloudFeed.pending(bId, col).snapshots().listen((snap) {
            if (!Hive.isBoxOpen('local_edit_requests')) return;
            final box = Hive.box('local_edit_requests');
            for (final change in snap.docChanges) {
              final doc = change.doc;
              if (change.type == DocumentChangeType.removed) {
                // Decided on another PC (or deleted): take what the cloud holds now.
                // It used to be deleted here, also when it had only left the 100-row window.
                _cloudBranchOf[doc.id] = bId;
                unawaited(RequestCloudFeed.leftPending(doc, bId, col).then((_) {
                  if (mounted) setState(() {});
                }));
                continue;
              }
              final d = Map<String, dynamic>.from(doc.data() ?? {});
              d['id'] ??= doc.id;
              d['requestId'] ??= doc.id;
              d['branchId'] ??= bId;
              d['collection'] = col;
              if (col == 'restock_requests' && d['type'] == null) {
                d['type'] = 'add_stock';
                d['requestType'] = 'add_stock';
              }
              for (final f in ['requestedAt', 'createdAt', 'reviewedAt', 'approvedAt']) {
                if (d[f] is Timestamp) {
                  d[f] = (d[f] as Timestamp).toDate().toIso8601String();
                }
              }
              // [CRITICAL FIX] Protect locally approved/rejected requests from stale remote pending snapshot
              final existing = box.get(doc.id) ??
                  (d['requestId'] != null ? box.get(d['requestId']) : null) ??
                  (Hive.isBoxOpen(LocalStorageService.restockRequestsBox)
                      ? (Hive.box(LocalStorageService.restockRequestsBox).get(doc.id) ?? (d['requestId'] != null ? Hive.box(LocalStorageService.restockRequestsBox).get(d['requestId']) : null))
                      : null);
              _cloudBranchOf[doc.id] = bId;
              if (existing is Map) {
                final remoteStatus = (d['status'] ?? 'pending').toString().toLowerCase().trim();
                if (LocalStorageService.isDecidedRequestStatus(existing['status']) &&
                    !LocalStorageService.isDecidedRequestStatus(remoteStatus)) {
                  _reassertDecision(existing, doc.id, col, bId);
                  continue; // Never revert a local resolution to pending!
                }
              }
              if (col == 'restock_requests' && Hive.isBoxOpen(LocalStorageService.restockRequestsBox)) {
                Hive.box(LocalStorageService.restockRequestsBox).put(doc.id, d);
              }
              box.put(doc.id, d);
            }
            if (mounted) setState(() {});
          }, onError: (e) {
            debugPrint('[RequestPage] snapshot error on $col for $bId: $e');
            // A listener that failed (no internet, daily limit) used to stay dead while the
            // screen was open: start them again in a minute.
            _listenRetry ??= Timer(const Duration(minutes: 1), () {
              _listenRetry = null;
              if (mounted) _listenToFirestore();
            });
          });
          _firestoreSubs.add(sub);
        } catch (e, st) { logQuiet(e, st, 'request#2'); }
      }
    }
  }

  String _resolveRequesterName(String docId, Map<String, dynamic> data) {
    if (_nameCache.containsKey(docId)) return _nameCache[docId]!;

    final cached = (data['requesterName']?.toString() ?? '').trim();
    if (cached.isNotEmpty) {
      _nameCache[docId] = cached;
      return cached;
    }

    final requesterId = (data['requestedBy']?.toString() ??
            data['requester']?.toString() ??
            '')
        .trim();
    if (requesterId.isEmpty) {
      _nameCache[docId] = 'Unknown';
      return 'Unknown';
    }

    // A user id (e.g. "n3R9Scw…") is not readable: look the person up on this PC.
    for (final k in const ['requestedByName', 'createdByName', 'userName', 'username', 'doctorName']) {
      final v = (data[k]?.toString() ?? '').trim();
      if (v.isNotEmpty) {
        _nameCache[docId] = v;
        return v;
      }
    }
    try {
      final u = LocalStorageService.getLocalUserByUid(requesterId) ?? LocalStorageService.findLocalUser(requesterId);
      final n = (u?['username'] ?? u?['name'] ?? u?['displayName'] ?? u?['fullName'])?.toString().trim() ?? '';
      if (n.isNotEmpty) {
        _nameCache[docId] = n;
        return n;
      }
    } catch (e, st) { logQuiet(e, st, 'request#3'); }
    final looksLikeId = requesterId.length >= 20 && !requesterId.contains(' ');
    return looksLikeId ? 'Staff (${requesterId.substring(0, 6)}…)' : requesterId;
  }

  static Map<String, dynamic> _deepConvertMap(dynamic source) {
    if (source == null || source is! Map) return {};
    final result = <String, dynamic>{};
    for (final e in source.entries) {
      final key = e.key.toString();
      final val = e.value;
      if (val is Map) {
        result[key] = _deepConvertMap(val);
      } else if (val is List) {
        result[key] = val.map((item) => item is Map ? _deepConvertMap(item) : item).toList();
      } else {
        result[key] = val;
      }
    }
    return result;
  }

  int _safeInt(dynamic val) {
    if (val == null) return 0;
    if (val is int) return val;
    if (val is double) return val.toInt();
    if (val is String) return int.tryParse(val) ?? 0;
    return 0;
  }

  List<Map<String, dynamic>> _safeItemList(dynamic list) {
    if (list == null || list is! List) return [];
    return list.whereType<Map>().map((e) => _deepConvertMap(e)).toList();
  }

  // ── Show / hide filters (user, 2026-12-02). Shared by the three tabs and remembered on
  // this PC. View only: they never change which requests exist or what Approve All does.
  static Set<String>? _hiddenTypesShared;
  static Set<String>? _hiddenDecisionShared;
  Set<String> get _hiddenTypes => _hiddenTypesShared ??= OfficeErpPickFilter.loadHidden('requests_type');
  Set<String> get _hiddenDecision => _hiddenDecisionShared ??= OfficeErpPickFilter.loadHidden('requests_decision');
  final TextEditingController _searchCtrl = TextEditingController();
  String _search = '';
  String? _selectedId;

  static const Map<String, String> _decisionOptions = {
    'mine': 'Needs your decision',
    'doctor': 'Doctor review',
    'others': 'Other roles',
  };

  static String _typeLabel(String requestType) => requestType
      .split('_')
      .where((w) => w.isNotEmpty)
      .map((w) => '${w[0].toUpperCase()}${w.substring(1)}')
      .join(' ');

  static DateTime? _whenOf(Map<String, dynamic> data) {
    final rawTs = data['requestedAt'] ?? data['createdAt'];
    if (rawTs is Timestamp) return rawTs.toDate();
    if (rawTs is DateTime) return rawTs;
    if (rawTs is String) return DateTime.tryParse(rawTs);
    return null;
  }

  static String _ago(DateTime? when) {
    if (when == null) return '';
    final d = DateTime.now().difference(when);
    if (d.inMinutes < 1) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    if (d.inDays < 31) return '${d.inDays} day${d.inDays == 1 ? '' : 's'} ago';
    return DateFormat('dd-MM-yyyy').format(when);
  }

  /// One table row: the request plus what the card used to work out per request.
  _ReqRow _rowFor(
    LocalRequestDoc doc, {
    required bool isSupervisorRole,
    required bool isDoctor,
    required bool isHigherAuthority,
    required String? focusedId,
  }) {
    final data = doc.data();
    final requestType = data['requestType']?.toString() ?? data['type']?.toString() ?? 'unknown';
    // Same rules as the old card (HQ Manager, admins, chairman, CEO decide everything).
    final canApproveAsSupervisor = isSupervisorRole && (requestType != 'token_exception' || isHigherAuthority);
    final canApproveAsDoctor = isDoctor &&
        (requestType == 'token_exception' || requestType == 'patient_edit' || requestType == 'token_reversal');
    final canDecide = widget.status == 'pending' && (canApproveAsSupervisor || canApproveAsDoctor);
    final doctorOnly = !canDecide && widget.status == 'pending' && isSupervisorRole && requestType == 'token_exception';
    final focused = widget.status == 'pending' &&
        focusedId != null &&
        focusedId.isNotEmpty &&
        (doc.id == focusedId || data['requestId']?.toString() == focusedId || data['id']?.toString() == focusedId);
    final campLabel = RequestUtils.resolveRequestCampName(data, widget.branchId);
    final branchLabel = (data['branchId'] ?? widget.branchId).toString();
    final place = branchLabel.isEmpty || campLabel.toLowerCase() == branchLabel.toLowerCase()
        ? campLabel
        : '$campLabel · ${branchLabel[0].toUpperCase()}${branchLabel.substring(1)}';
    return _ReqRow(
      doc: doc,
      data: data,
      type: requestType,
      when: _whenOf(data),
      name: _resolveRequesterName(doc.id, data),
      place: place,
      canDecide: canDecide,
      doctorOnly: doctorOnly,
      focused: focused,
    );
  }

  String _decisionKey(_ReqRow r) => r.canDecide ? 'mine' : (r.doctorOnly ? 'doctor' : 'others');

  Widget _decisionChip(_ReqRow r) {
    final c = context.comfort;
    final by = (r.data['reviewedByName'] ?? r.data['approvedByName'])?.toString();
    if (widget.status == 'approved') {
      return OfficeErpChip(by == null ? 'Approved' : 'Approved · $by', color: c.success, icon: Icons.check_circle_rounded);
    }
    if (widget.status == 'rejected') {
      return OfficeErpChip(by == null ? 'Rejected' : 'Rejected · $by', color: c.danger, icon: Icons.cancel_rounded);
    }
    if (r.canDecide) return OfficeErpChip('Needs your decision', color: c.warning, icon: Icons.hourglass_top_rounded);
    if (r.doctorOnly) return OfficeErpChip('Doctor review', color: c.info, icon: Icons.medical_services_outlined);
    return const OfficeErpChip('Other role', icon: Icons.hourglass_top_rounded);
  }

  Widget _typeChip(String requestType) =>
      OfficeErpChip(_typeLabel(requestType), color: RequestUtils.toneFor(requestType, context), icon: RequestUtils.iconFor(requestType));

  Future<void> _refresh() async {
    _nameCache.clear();
    _toastShownForPending = false;
    await _syncFromFirestore();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    if (!Hive.isBoxOpen('local_edit_requests')) {
      return const GmwfLoading(message: 'Loading requests…', detail: 'Opening the requests saved on this PC.');
    }

    final editBox = Hive.box('local_edit_requests');
    final restockBox = Hive.isBoxOpen(LocalStorageService.restockRequestsBox)
        ? Hive.box(LocalStorageService.restockRequestsBox)
        : null;

    final tabListenable = Listenable.merge([
      DebouncedBoxListenable.shared(editBox),
      if (restockBox != null) DebouncedBoxListenable.shared(restockBox),
      RequestPage.focusedRequestIdNotifier,
    ]);

    return ListenableBuilder(
      listenable: tabListenable,
      builder: (context, _) {
        final targetBranch = widget.branchId.toLowerCase().trim();
    // One alias rule for all request branches (gujrat/grt, jalalpur_jattan/jalalpurjattan,
    // karachi/saddar/haji_camp…); an unspecified branch is kept so requests are not hidden.
    bool isBranchMatch(Map<String, dynamic> data) =>
        RequestCloudFeed.sameBranch((data['branchId'] ?? '').toString(), targetBranch);

    final allDocs = <LocalRequestDoc>[];
    final seenIds = <String>{};
    final wantPending = widget.status.toLowerCase().trim() == 'pending';
    // The decided copy wins: a request approved / rejected in one box is not listed as
    // pending because the other box still holds its old pending copy (display only).
    final decidedIds = wantPending
        ? RequestApprovalRules.decidedRequestIds([
            ...editBox.toMap().entries,
            if (restockBox != null) ...restockBox.toMap().entries,
          ])
        : const <String>{};

    void processEntry(dynamic key, dynamic val, String defaultCol) {
      if (val is Map) {
        final data = _deepConvertMap(val);
        if (!isBranchMatch(data)) return;
        final status = (data['status']?.toString() ?? 'pending').toLowerCase().trim();
        if (status == widget.status.toLowerCase().trim()) {
          final id = data['requestId']?.toString() ?? data['id']?.toString() ?? key.toString();
          if (wantPending && (decidedIds.contains(id) || decidedIds.contains(key.toString()))) return;
          if (seenIds.add(id)) {
            final col = data['collection']?.toString() ?? (data['type'] == 'dispense' ? 'dispense_edit_requests' : defaultCol);
            if (col == 'restock_requests' && data['type'] == null) {
              data['type'] = 'add_stock';
              data['requestType'] = 'add_stock';
            }
            allDocs.add(LocalRequestDoc(id: id, data: data, parentCollection: col));
          }
        }
      }
    }

    for (final entry in editBox.toMap().entries) {
      processEntry(entry.key, entry.value, 'edit_requests');
    }
    if (restockBox != null) {
      for (final entry in restockBox.toMap().entries) {
        processEntry(entry.key, entry.value, 'restock_requests');
      }
    }

    final focusedId = RequestPage.focusedRequestIdNotifier.value;
    bool isFocusedDoc(LocalRequestDoc d) {
      if (focusedId == null || focusedId.isEmpty) return false;
      final map = d.data();
      return d.id == focusedId ||
          map['requestId']?.toString() == focusedId ||
          map['id']?.toString() == focusedId;
    }

    allDocs.sort((a, b) {
      if (widget.status == 'pending') {
        final aFocus = isFocusedDoc(a);
        final bFocus = isFocusedDoc(b);
        if (aFocus && !bFocus) return -1;
        if (!aFocus && bFocus) return 1;
      }
      final aData = a.data();
      final bData = b.data();
      final rawA = aData['requestedAt'] ?? aData['createdAt'];
      final rawB = bData['requestedAt'] ?? bData['createdAt'];
      final DateTime dtA = rawA is Timestamp ? rawA.toDate() : (rawA is String ? (DateTime.tryParse(rawA) ?? DateTime(1970)) : DateTime(1970));
      final DateTime dtB = rawB is Timestamp ? rawB.toDate() : (rawB is String ? (DateTime.tryParse(rawB) ?? DateTime(1970)) : DateTime(1970));
      return dtB.compareTo(dtA);
    });

        final role = (widget.currentUserRole ?? '').toLowerCase().trim();
        final isBranchManager = role.contains('branch manager') ||
            role.contains('branch_manager') ||
            role == 'bm' ||
            role.contains('manager');
        final isSupervisorRole = widget.isSupervisor ||
            role.contains('supervisor') ||
            isBranchManager ||
            role.contains('admin') ||
            role.contains('chairman') ||
            role.contains('ceo');
        final isDoctor = role.contains('doctor');
        final isHigherAuthority = RequestUtils.isHigherAuthorityRole(role);
        final canApproveAny = isSupervisorRole || isDoctor || isHigherAuthority;

        final eligibleDocs = allDocs.where((doc) {
          final data = doc.data();
          final requestType = data['requestType']?.toString() ??
              data['type']?.toString() ??
              'unknown';
          if (isHigherAuthority) return true;
          if (isSupervisorRole && requestType != 'token_exception') return true;
          if (isDoctor &&
              (requestType == 'token_exception' ||
                  requestType == 'patient_edit' ||
                  requestType == 'token_reversal')) {
            return true;
          }
          return false;
        }).toList();

        if (widget.status == 'pending' && eligibleDocs.isNotEmpty && !_toastShownForPending) {
          _toastShownForPending = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              AppToast.showSnackBar(context,
                SnackBar(
                  behavior: SnackBarBehavior.floating,
                  backgroundColor: context.comfort.success,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  content: Row(
                    children: [
                      Icon(Icons.notifications_active_rounded, color: context.comfort.onBrand, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'You have ${eligibleDocs.length} pending request${eligibleDocs.length > 1 ? "s" : ""} awaiting your approval',
                          style: TextStyle(color: context.comfort.onBrand, fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                  duration: const Duration(seconds: 4),
                ),
              );
            }
          });
        }

        final c = context.comfort;
        final wide = OfficeErp.wide(context);

        if (allDocs.isEmpty) {
          return OfficeErpCard(child: _emptyState());
        }

        // ── Table rows (display only) ──────────────────────────────────────
        final rows = [
          for (final d in allDocs)
            _rowFor(d,
                isSupervisorRole: isSupervisorRole,
                isDoctor: isDoctor,
                isHigherAuthority: isHigherAuthority,
                focusedId: focusedId),
        ];
        final typeCounts = <String, int>{};
        final decisionCounts = <String, int>{};
        for (final r in rows) {
          typeCounts[r.type] = (typeCounts[r.type] ?? 0) + 1;
          final k = _decisionKey(r);
          decisionCounts[k] = (decisionCounts[k] ?? 0) + 1;
        }
        final typeOptions = {for (final t in typeCounts.keys) t: _typeLabel(t)};
        final q = _search;
        final shown = [
          for (final r in rows)
            if (!_hiddenTypes.contains(r.type) &&
                (widget.status != 'pending' || !_hiddenDecision.contains(_decisionKey(r))) &&
                (q.isEmpty ||
                    RequestUtils.getTitle(r.type, r.data['patientName']?.toString() ?? '—', r.data).toLowerCase().contains(q) ||
                    r.name.toLowerCase().contains(q) ||
                    r.place.toLowerCase().contains(q) ||
                    (r.data['patientName'] ?? '').toString().toLowerCase().contains(q) ||
                    (r.data['tokenSerial'] ?? '').toString().toLowerCase().contains(q) ||
                    _typeLabel(r.type).toLowerCase().contains(q)))
              r,
        ];

        // The selected row; a request opened from a notification is selected first.
        _ReqRow? selected;
        for (final r in shown) {
          if ((_selectedId != null && r.id == _selectedId) || (_selectedId == null && r.focused)) {
            selected = r;
            break;
          }
        }

        final hasEligible = eligibleDocs.isNotEmpty;
        final showBanner = widget.status == 'pending' && canApproveAny;

        final table = OfficeErpTable<_ReqRow>(
          rows: shown,
          rowKey: (r) => r.id,
          selectedKey: selected?.id,
          minWidth: 760,
          pageSizes: const [50, 100, 200],
          rowColor: (r) => r.focused ? c.brand.withValues(alpha: 0.08) : null,
          empty: const GmwfEmptyState.search(
            title: 'No requests match the filters',
            message: 'Clear the search or pick another type or branch.',
            compact: true,
          ),
          onRowTap: (r) {
            if (wide) {
              setState(() => _selectedId = r.id);
            } else {
              OfficeErp.showDetail(
                context,
                (sheetCtx) => _requestPanel(r, onClose: () => Navigator.pop(sheetCtx), sheetContext: sheetCtx),
              );
            }
          },
          columns: [
            OfficeErpColumn(
              label: 'Type',
              width: 190,
              sortValue: (r) => _typeLabel(r.type),
              cell: (r) => _typeChip(r.type),
            ),
            OfficeErpColumn(
              label: 'Request',
              flex: 4,
              sortValue: (r) => RequestUtils.getTitle(r.type, r.data['patientName']?.toString() ?? '—', r.data).toLowerCase(),
              cell: (r) => OfficeErpCell.primary(
                context,
                RequestUtils.getTitle(r.type, r.data['patientName']?.toString() ?? '—', r.data),
                sub: (r.data['reason'] ?? '').toString(),
              ),
            ),
            OfficeErpColumn(
              label: 'Requested by',
              flex: 2,
              sortValue: (r) => r.name.toLowerCase(),
              cell: (r) => OfficeErpCell.text(context, r.name),
            ),
            OfficeErpColumn(
              label: 'Camp / branch',
              flex: 2,
              hideBelow: 900,
              sortValue: (r) => r.place.toLowerCase(),
              cell: (r) => OfficeErpCell.text(context, r.place, muted: true),
            ),
            OfficeErpColumn(
              label: 'Requested',
              width: 110,
              sortValue: (r) => r.when?.millisecondsSinceEpoch ?? 0,
              cell: (r) => Tooltip(
                message: r.when == null ? '' : DateFormat('dd-MM-yyyy, hh:mm a').format(r.when!),
                child: OfficeErpCell.mono(context, _ago(r.when), color: c.textSecondary),
              ),
            ),
            OfficeErpColumn(
              label: widget.status == 'pending' ? 'Decision' : 'Decided',
              flex: 3,
              sortValue: (r) => _decisionKey(r),
              cell: _decisionChip,
            ),
          ],
        );

        final card = OfficeErpCard(
          title: showBanner
              ? (hasEligible
                  ? '${eligibleDocs.length} Pending Request${eligibleDocs.length > 1 ? 's' : ''} to Approve'
                  : '${allDocs.length} Pending Request${allDocs.length > 1 ? 's' : ''} (Other Roles)')
              : null,
          actions: [
            if (showBanner && hasEligible)
              FilledButton.icon(
                icon: _isApprovingAll
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand),
                      )
                    : const Icon(Icons.done_all_rounded, size: 16),
                label: Text(_isApprovingAll ? 'Approving…' : 'Approve All (${eligibleDocs.length})'),
                onPressed: _isApprovingAll ? null : () => _confirmApproveAll(context, allDocs),
              ),
          ],
          toolbar: OfficeErpToolbar(
            search: _searchCtrl,
            searchHint: 'Search requests',
            onSearch: (v) => setState(() => _search = v.trim().toLowerCase()),
            filters: [
              OfficeErpPickFilter(
                label: 'Request type',
                options: typeOptions,
                counts: typeCounts,
                hidden: _hiddenTypes,
                storageKey: 'requests_type',
                width: 200,
                onChanged: (h) => setState(() => _hiddenTypesShared = h),
              ),
              if (widget.status == 'pending')
                OfficeErpPickFilter(
                  label: 'Decision',
                  options: _decisionOptions,
                  counts: decisionCounts,
                  hidden: _hiddenDecision,
                  storageKey: 'requests_decision',
                  width: 200,
                  onChanged: (h) => setState(() => _hiddenDecisionShared = h),
                ),
            ],
            trailing: [
              IconButton(
                tooltip: 'Refresh',
                visualDensity: VisualDensity.compact,
                onPressed: _refresh,
                icon: Icon(Icons.refresh_rounded, size: 20, color: c.textSecondary),
              ),
            ],
          ),
          child: RefreshIndicator(
            onRefresh: _refresh,
            color: c.brand,
            child: table,
          ),
        );

        return OfficeErpMasterDetail(
          master: card,
          detail: (wide && selected != null)
              ? _requestPanel(selected, onClose: () => setState(() {
                    _selectedId = null;
                    if (selected!.focused) RequestPage.focusRequest(null);
                  }))
              : null,
        );
      },
    );
  }

  Widget _emptyState() {
    return Center(
      child: SingleChildScrollView(
        child: GmwfEmptyState(
          illustration: GEmptyIllustrationKind.requests,
          title: widget.status == 'pending'
              ? 'No Pending Requests'
              : widget.status == 'approved'
                  ? 'No Approved Requests'
                  : 'No Rejected Requests',
          message: widget.status == 'pending'
              ? 'All caught up — new requests awaiting review will appear here.'
              : widget.status == 'approved'
                  ? 'Approved requests will be listed here.'
                  : 'Rejected requests will be archived here.',
        ),
      ),
    );
  }

  /// The record panel: everything the old request card showed, plus Approve / Reject.
  /// [sheetContext] is set when it is shown as a bottom sheet (narrow screens): the
  /// sheet closes before the decision runs on the page.
  Widget _requestPanel(_ReqRow r, {VoidCallback? onClose, BuildContext? sheetContext}) {
    final doc = r.doc;
    try {
      final c = context.comfort;
      final data = _deepConvertMap(doc.data());
      final requestType = r.type;
      final collection = doc.reference.parent.id;
      final patientName = data['patientName']?.toString() ?? '—';
      final reason = data['reason']?.toString() ?? '';
      final approverName = data['reviewedByName'] ?? data['approvedByName'];
      final docReason = data['doctorReason']?.toString() ?? '';
      final tone = RequestUtils.toneFor(requestType, context);

      String amountText = '';
      if (requestType == 'token_reversal') {
        final queueType = (data['queueType'] as String?)?.toLowerCase() ?? 'zakat';
        if (queueType.contains('non')) {
          amountText = 'Rs. 100';
        } else if (queueType.contains('gmwf')) {
          amountText = 'PKR 0';
        } else {
          amountText = 'Rs. 20';
        }
      }

      void decide(String newStatus) {
        if (_deciding.containsKey(doc.id)) return;
        if (sheetContext != null) Navigator.pop(sheetContext);
        unawaited(_decide(context, doc.id, newStatus, requestType, collection));
      }
      final busy = _deciding[doc.id];

      return OfficeErpDetailPanel(
        title: RequestUtils.getTitle(requestType, patientName, data),
        subtitle: _typeLabel(requestType),
        onClose: onClose,
        leading: Container(
          width: 36,
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: OfficeErp.radius),
          child: Icon(RequestUtils.iconFor(requestType), size: 18, color: tone),
        ),
        chips: [
          _decisionChip(r),
          if (r.focused)
            InkWell(
              onTap: () => RequestPage.focusRequest(null),
              child: OfficeErpChip('Opened from notifications', color: c.brandStrong, icon: Icons.notifications_active_rounded),
            ),
        ],
        actions: [
          if (r.canDecide) ...[
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: c.danger,
                side: BorderSide(color: c.danger.withValues(alpha: 0.6)),
              ),
              onPressed: busy != null ? null : () => decide('rejected'),
              icon: const Icon(Icons.close_rounded, size: 18),
              label: Text(busy == 'rejected' ? 'Rejecting…' : 'Reject'),
            ),
            FilledButton.icon(
              onPressed: busy != null ? null : () => decide('approved'),
              icon: Icon(busy == 'approved' ? Icons.hourglass_top_rounded : Icons.check_rounded, size: 18),
              label: Text(busy == 'approved' ? 'Approving…' : 'Approve'),
            ),
          ],
        ],
        children: [
          if (r.canDecide)
            Padding(
              padding: const EdgeInsets.only(top: Gsp.sp3),
              child: Text('Your decision is needed', style: GText.caption(c.textSecondary)),
            ),
          // The requester's reason first (user, 2026-12-05): it is what the approver decides on.
          if (reason.isNotEmpty) _reasonBlock(reason, tone, r.name),
          OfficeErpFacts(title: 'Request', facts: [
            ('Type', _typeLabel(requestType)),
            ('Requested by', r.name),
            ('Camp / branch', r.place),
            ('Requested', r.when == null ? '' : DateFormat('dd-MM-yyyy, hh:mm a').format(r.when!)),
            if (amountText.isNotEmpty) ('Amount', amountText),
            if (widget.status == 'approved') ('Approved by', '${approverName ?? '—'}'),
            if (widget.status == 'rejected') ('Rejected by', '${approverName ?? '—'}'),
          ]),
          if (requestType == 'patient_edit')
            _buildPatientChanges(data, doc.id, collection)
          else if (requestType == 'edit_medicine')
            _buildMedicineEditChanges(data)
          else if (requestType == 'token_reversal')
            _buildTokenReversalView(data)
          else if (requestType == 'token_exception')
            _buildTokenExceptionView(data)
          else if (data['items'] != null || data['draftItems'] != null)
            _buildItemsView(data, doc.id, requestType),
          if ((requestType == BatchMerge.requestType || StockAddApproval.isOurs(data) || StockRemoval.isOurs(data) || requestType == FamilyFix.requestType) &&
              (data['summary'] ?? '').toString().trim().isNotEmpty)
            _noteBlock('What approving does:', data['summary'].toString(), c.brand),
          if (requestType == 'delete_medicine')
            _noteBlock('What approving does:', StockDeleteSummary.of(data), c.danger),
          if (docReason.isNotEmpty) _noteBlock('Approval Reason:', docReason, c.brand),
          const SizedBox(height: Gsp.sp4),
          if (!r.canDecide)
            if (r.doctorOnly)
              _buildDoctorOnlyNotice()
            else
              Row(
                children: [
                  Icon(
                    widget.status == 'approved'
                        ? Icons.check_circle_rounded
                        : (widget.status == 'rejected' ? Icons.cancel_rounded : Icons.hourglass_top_rounded),
                    size: 18,
                    color: widget.status == 'approved'
                        ? c.success
                        : (widget.status == 'rejected' ? c.danger : c.warning),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      widget.status == 'approved'
                          ? 'Approved'
                          : (widget.status == 'rejected' ? 'Rejected' : 'Waiting for another role to decide'),
                      style: GText.body2Bold(widget.status == 'approved'
                          ? c.success
                          : (widget.status == 'rejected' ? c.danger : c.warning)),
                    ),
                  ),
                ],
              ),
        ],
      );
    } catch (e, stack) {
      debugPrint('[RequestCard Error] ${doc.id}: $e\n$stack');
      final c = context.comfort;
      return OfficeErpDetailPanel(
        title: 'Could not display request (${doc.id})',
        onClose: onClose,
        children: [
          _notice(c.danger, Icons.error_outline_rounded, Text('$e', style: GText.caption(c.danger))),
        ],
      );
    }
  }

  // ── Detail blocks (dense, bordered; theme colours only) ────────────────────

  /// Overline title + bordered box, the same look as [OfficeErpFacts].
  Widget _section(String title, Widget child, {Widget? trailing}) {
    final c = context.comfort;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
        child: Row(children: [
          Expanded(child: Text(title.toUpperCase(), style: GText.overline(c.textMuted))),
          ?trailing,
        ]),
      ),
      Container(
        decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    ]);
  }

  /// A slim tone notice (tone at 8 % with a tone border).
  Widget _notice(Color tone, IconData icon, Widget child) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: Gsp.sp3),
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
        decoration: BoxDecoration(
          color: tone.withValues(alpha: 0.08),
          borderRadius: OfficeErp.radius,
          border: Border.all(color: tone.withValues(alpha: 0.35)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 16, color: tone)),
          const SizedBox(width: Gsp.sp2),
          Expanded(child: child),
        ]),
      );

  /// The requester's reason, shown at the top of the panel: tinted card with an accent edge
  /// in the request's colour, a quote icon, a heading and the reason in larger text.
  Widget _reasonBlock(String text, Color tone, String requester) {
    final c = context.comfort;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: Gsp.sp3),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.08),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(width: 4, color: tone),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp3, Gsp.sp3, Gsp.sp3),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(Icons.format_quote_rounded, size: 18, color: tone),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      requester.trim().isEmpty || requester == '—'
                          ? 'REASON FOR THIS REQUEST'
                          : 'REASON GIVEN BY ${requester.toUpperCase()}',
                      style: GText.overline(tone),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ]),
                const SizedBox(height: Gsp.sp2),
                SelectableText(
                  text,
                  style: GText.body1(c.textPrimary).copyWith(fontWeight: FontWeight.w600, height: 1.35),
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _noteBlock(String label, String text, Color tone) {
    final c = context.comfort;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: Gsp.sp3),
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: GText.caption(tone).copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 2),
        Text(text, style: GText.body2(c.textPrimary)),
      ]),
    );
  }

  /// Label | original → proposed rows (changed values: old struck through, new bold).
  Widget _compareRows(List<(String, String, String)> rows, {bool onlyChanged = false}) {
    final c = context.comfort;
    final visible = [
      for (final r in rows)
        if (!onlyChanged || (r.$2 != r.$3 && r.$3 != '—')) r,
    ];
    return Column(children: [
      Container(
        color: c.surfaceSunken,
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 6),
        child: Row(children: [
          SizedBox(width: 110, child: Text('FIELD', style: GText.overline(c.textMuted))),
          Expanded(child: Text('ORIGINAL', style: GText.overline(c.textMuted))),
          const SizedBox(width: 18),
          Expanded(child: Text('PROPOSED', style: GText.overline(c.textMuted))),
        ]),
      ),
      for (final r in visible)
        Builder(builder: (context) {
          final isChanged = r.$2 != r.$3 && r.$3 != '—';
          return Container(
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 110, child: Text(r.$1, style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600))),
              Expanded(
                child: Text(
                  r.$2,
                  style: GText.caption(isChanged ? c.textMuted : c.textPrimary).copyWith(
                    decoration: isChanged ? TextDecoration.lineThrough : null,
                    decorationColor: c.danger,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Icon(GIcons.forward, size: 14, color: isChanged ? c.info : c.border),
              ),
              Expanded(
                child: Text(
                  r.$3,
                  style: isChanged
                      ? GText.caption(c.info).copyWith(fontWeight: FontWeight.w700)
                      : GText.caption(c.textPrimary),
                ),
              ),
            ]),
          );
        }),
    ]);
  }

  Widget _buildItemsView(
      Map<String, dynamic> data, String requestId, String requestType) {
    final items = widget.status == 'pending'
        ? (_safeItemList(data['draftItems']).isNotEmpty
            ? _safeItemList(data['draftItems'])
            : _safeItemList(data['items']))
        : _safeItemList(data['items']);
    return _section('Items (${items.length})', _buildCompactItems(items, requestId, requestType));
  }

  Widget _buildCompactItems(List<Map<String, dynamic>> items,
      String requestId, String requestType) {
    final c = context.comfort;
    final canEdit = widget.status == 'pending';
    return Column(
      children: List<Widget>.generate(items.length, (index) {
        final m       = items[index];
        final name    = m['name']?.toString() ?? '';
        final type    = m['type']?.toString() ?? '';
        final dose    = (m['dose']?.toString().isNotEmpty == true)
            ? ' ${m['dose']}'
            : '';
        final qty    = m['quantity'] ?? 0;
        final price  = m['price'] ?? 0;
        final expiry = _formatDate(m['expiryDate']);
        return InkWell(
          onTap: canEdit
              ? () => _showEditItemDialog(requestId, index, m)
              : null,
          child: Container(
            decoration: BoxDecoration(border: index == 0 ? null : Border(top: BorderSide(color: c.border))),
            padding: const EdgeInsets.fromLTRB(Gsp.sp3, 6, Gsp.sp1, 6),
            child: Row(children: [
              _typeIcon(type),
              const SizedBox(width: Gsp.sp3),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('$name ($type$dose) × $qty', style: GText.body2Bold(c.textPrimary)),
                  Text('PKR $price | $expiry', style: GText.caption(c.textMuted)),
                ]),
              ),
              canEdit
                  ? IconButton(
                      tooltip: 'Edit',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.edit_outlined, size: 18, color: c.brand),
                      onPressed: () =>
                          _showEditItemDialog(requestId, index, m),
                    )
                  : const SizedBox.shrink(),
            ]),
          ),
        );
      }),
    );
  }

  Widget _typeIcon(dynamic rawType) {
    final t    = rawType?.toString() ?? 'Others';
    final icon = switch (t) {
      'Tablet'      => FontAwesomeIcons.tablets,
      'Capsule'     => FontAwesomeIcons.capsules,
      'Syrup'       => FontAwesomeIcons.bottleDroplet,
      'Injection'   => FontAwesomeIcons.syringe,
      'Big Bottle'  => FontAwesomeIcons.prescriptionBottleAlt,
      'Nebulization' => FontAwesomeIcons.cloud,
      _             => FontAwesomeIcons.pills,
    };
    return Icon(icon, size: 16, color: context.comfort.textSecondary);
  }

  Widget _buildPatientChanges(
      Map<String, dynamic> data, String requestId, String collection) {
    final c = context.comfort;
    final originalData = data['originalData'] is Map ? _deepConvertMap(data['originalData']) : <String, dynamic>{};
    final proposedRaw  = widget.status == 'pending'
        ? (data['draftData'] ?? data['proposedData'])
        : data['proposedData'];
    final proposedData = proposedRaw is Map ? _deepConvertMap(proposedRaw) : <String, dynamic>{};

    // Standard human labels for patient fields
    final fieldLabels = <String, String>{
      'name': 'Full Name',
      'patientName': 'Patient Name',
      'cnic': 'CNIC',
      'guardianCnic': 'Guardian CNIC',
      'isAdult': 'Patient Type',
      'dob': 'Date of Birth',
      'age': 'Age',
      'phone': 'Phone Number',
      'bloodGroup': 'Blood Group',
      'status': 'Status / Category',
      'gender': 'Gender',
      'address': 'Address',
      'city': 'City',
      'guardianName': 'Guardian Name',
      'relation': 'Relation',
      'uploaded': 'Uploaded',
    };

    // Build the ordered list of keys to display
    final standardKeys = [
      'name',
      'cnic',
      'guardianCnic',
      'isAdult',
      'dob',
      'age',
      'phone',
      'bloodGroup',
      'gender',
      'status',
      'address',
      'city',
      'guardianName',
      'relation',
    ];

    final ignoredKeys = {
      '_id', 'id', 'updatedAt', 'createdAt', 'branchId', 'createdBy',
      'createdByName', 'lastEditedAt', 'lastEditedBy', 'draftData',
      'proposedData', 'originalData', 'dispensaryId', 'campId', 'facility',
      'requestedAt', 'requestedBy', 'requestedByName', 'reviewedAt',
      'reviewedBy', 'reviewedByName', 'requestType', 'type', 'reason',
      'doctorReason', 'status_request', 'vitals', 'patientId',
    };

    // One fact = one row (user, 2026-12-04): the same patient detail is stored under several
    // names (name / fullName / patientName, dob / dateOfBirth …). Fold every alias into its
    // main field — the first filled value wins — and never list the alias as its own row.
    const aliases = <String, List<String>>{
      'name': ['fullName', 'patientName'],
      'cnic': ['patientCnic', 'patientCNIC'],
      'dob': ['dateOfBirth', 'patientDob'],
      'age': ['patientAge'],
      'gender': ['patientGender'],
      'phone': ['patientPhone', 'phoneNumber', 'mobile'],
      'bloodGroup': ['patientBloodGroup'],
    };
    // Display copies only: the request data itself (and the edit dialog) keep every field.
    final shownOriginal = Map<String, dynamic>.from(originalData);
    final shownProposed = Map<String, dynamic>.from(proposedData);
    void fold(Map<String, dynamic> m) {
      bool filled(Object? v) => v != null && v.toString().trim().isNotEmpty && v.toString().trim() != 'null';
      aliases.forEach((main, others) {
        for (final a in others) {
          if (!filled(m[main]) && filled(m[a])) m[main] = m[a];
          m.remove(a);
        }
      });
    }
    fold(shownOriginal);
    fold(shownProposed);
    // Upload state is stored under several flags (synced / syncStatus / pendingSync …):
    // one "Uploaded" row only (user, 2026-12-05). Internal day keys are not shown.
    void foldSync(Map<String, dynamic> m) {
      final state = _uploadState(m);
      m.removeWhere((k, _) => _isSyncKey(k) || _hiddenPatientKeys.contains(k));
      if (state != null) m['uploaded'] = state;
    }
    foldSync(shownOriginal);
    foldSync(shownProposed);

    final allKeysSet = <String>{};
    for (final k in standardKeys) {
      if (shownOriginal.containsKey(k) || shownProposed.containsKey(k)) {
        allKeysSet.add(k);
      }
    }
    // Also include other keys in proposedData or originalData
    for (final k in shownProposed.keys) {
      if (!ignoredKeys.contains(k)) allKeysSet.add(k);
    }
    for (final k in shownOriginal.keys) {
      if (!ignoredKeys.contains(k)) allKeysSet.add(k);
    }

    // Default fallback to core fields if nothing matched
    final fields = allKeysSet.isEmpty
        ? ['name', 'cnic', 'guardianCnic', 'isAdult', 'dob', 'age', 'phone', 'bloodGroup', 'gender', 'status']
        : allKeysSet.toList();

    String getValue(Map<String, dynamic> m, String key) {
      final v = m[key];
      if (v == null || v.toString().trim().isEmpty || v.toString().trim() == 'null') {
        return '—';
      }
      if (key == 'dob') {
        return _friendlyDate(v, withTime: false);
      }
      // Any other date or time (e.g. "2026-11-23T12:26:03.896151") in plain words.
      final when = _friendlyDateOrNull(v);
      if (when != null) return when;
      if (key == 'bloodGroup' && v.toString().trim().toUpperCase() == 'N/A') {
        return '—';
      }
      if (key == 'isAdult') {
        if (v == true || v.toString().toLowerCase() == 'true') return 'Adult';
        if (v == false || v.toString().toLowerCase() == 'false') return 'Child';
      }
      if (key == 'status' || key == 'queueType') {
        return BranchLabels.text(v.toString().trim(), widget.branchId);
      }
      return v.toString().trim();
    }

    String getLabel(String key) {
      if (fieldLabels.containsKey(key)) return fieldLabels[key]!;
      if (key.isEmpty) return key;
      // Convert camelCase to Title Case
      final result = key.replaceAllMapped(RegExp(r'([A-Z])'), (m) => ' ${m.group(1)}');
      return result[0].toUpperCase() + result.substring(1).trim();
    }

    return _section(
      'Patient Data Comparison',
      _compareRows([
        for (final f in fields)
          if (getValue(shownOriginal, f) != '—' || getValue(shownProposed, f) != '—')
            (getLabel(f), getValue(shownOriginal, f), getValue(shownProposed, f)),
      ]),
      trailing: widget.status == 'pending'
          ? TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: c.brand,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: () => _showEditPatientDialog(
                  requestId, proposedData, originalData),
              icon: const Icon(Icons.edit_note_rounded, size: 16),
              label: const Text('Edit Proposed'),
            )
          : null,
    );
  }

  Widget _buildMedicineEditChanges(Map<String, dynamic> data) {
    final originalData = data['originalData'] is Map ? _deepConvertMap(data['originalData']) : <String, dynamic>{};
    final items = widget.status == 'pending'
        ? (_safeItemList(data['draftItems']).isNotEmpty
            ? _safeItemList(data['draftItems'])
            : _safeItemList(data['items']))
        : _safeItemList(data['items']);

    if (items.isEmpty) return const SizedBox.shrink();
    final proposedData = items[0];

    // Only quantity and expiry can be changed by an edit (user, 2026-12-05): the medicine's
    // name, form and strength are shown once as the heading, never compared.
    String filled(Object? v) {
      final s = (v ?? '').toString().trim();
      return (s.isEmpty || s == 'null') ? '' : s;
    }
    final medName = filled(originalData['name']).isNotEmpty
        ? filled(originalData['name'])
        : filled(proposedData['name']);
    final medLine = [
      filled(originalData['type']).isNotEmpty ? filled(originalData['type']) : filled(proposedData['type']),
      filled(originalData['dose']).isNotEmpty ? filled(originalData['dose']) : filled(proposedData['dose']),
    ].where((s) => s.isNotEmpty).join(' · ');
    String qty(Object? v) => filled(v).isEmpty ? '—' : filled(v);

    final c = context.comfort;
    return _section(
      'What will change',
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (medName.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2, Gsp.sp3, Gsp.sp2),
            child: Row(children: [
              _typeIcon(originalData['type'] ?? proposedData['type']),
              const SizedBox(width: Gsp.sp2),
              Expanded(
                child: Text.rich(TextSpan(children: [
                  TextSpan(text: medName, style: GText.body2Bold(c.textPrimary)),
                  if (medLine.isNotEmpty)
                    TextSpan(text: '  $medLine', style: GText.caption(c.textMuted)),
                ])),
              ),
            ]),
          ),
        _compareRows([
          ('Quantity', qty(originalData['quantity']), qty(proposedData['quantity'])),
          ('Expiry', _friendlyExpiry(originalData['expiryDate']), _friendlyExpiry(proposedData['expiryDate'])),
        ]),
      ]),
    );
  }

  // ── Plain dates (user, 2026-12-05: readable by someone who is not technical) ──

  static const _hiddenPatientKeys = {'dateKey', 'day', 'dayKey', 'date_key'};

  static bool _isSyncKey(String k) {
    final l = k.toLowerCase();
    return l.contains('sync') ||
        l == 'cloudpushedat' || l == 'lanpushedat' || l == 'uploadedat';
  }

  /// One upload state from all the sync flags of a record: 'Yes', 'Not yet' or null.
  static String? _uploadState(Map<String, dynamic> m) {
    if (!m.keys.any(_isSyncKey)) return null;
    bool isTrue(Object? v) => v == true || v?.toString().toLowerCase() == 'true';
    final status = (m['syncStatus'] ?? '').toString().toLowerCase().trim();
    final pending = isTrue(m['pendingSync']) || status == 'pending' || status == 'failed';
    if (pending) return 'Not yet';
    if (isTrue(m['synced']) || status == 'synced' || m['syncedAt'] != null || m['cloudSyncedAt'] != null) {
      return 'Yes';
    }
    return 'Not yet';
  }

  /// "Dec 2026" for an expiry stored as 12-2026, 2026-12, 2026-12-01 or 01-12-2026.
  String _friendlyExpiry(Object? raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty || s == 'null') return '—';
    int? y, mo;
    var m = RegExp(r'^(\d{1,2})[-/](\d{4})$').firstMatch(s);
    if (m != null) {
      mo = int.parse(m.group(1)!);
      y = int.parse(m.group(2)!);
    } else if ((m = RegExp(r'^(\d{4})[-/](\d{1,2})(?:[-/]\d{1,2})?').firstMatch(s)) != null) {
      y = int.parse(m!.group(1)!);
      mo = int.parse(m.group(2)!);
    } else if ((m = RegExp(r'^\d{1,2}[-/](\d{1,2})[-/](\d{4})$').firstMatch(s)) != null) {
      mo = int.parse(m!.group(1)!);
      y = int.parse(m.group(2)!);
    }
    if (y == null || mo == null || mo < 1 || mo > 12) return s;
    return DateFormat('MMM yyyy').format(DateTime(y, mo));
  }

  /// "23 Nov 2026" or "23 Nov 2026, 12:26 PM"; null when [raw] is not a date.
  String? _friendlyDateOrNull(Object? raw, {bool withTime = true}) {
    DateTime? dt;
    var hasTime = false;
    if (raw is Timestamp) {
      dt = raw.toDate();
      hasTime = true;
    } else if (raw is DateTime) {
      dt = raw;
      hasTime = true;
    } else if (raw is String) {
      final s = raw.trim();
      // Only real date text: a plain number (phone, CNIC) is never read as a date.
      if (RegExp(r'^\d{4}-\d{2}-\d{2}([T ]\d{2}:\d{2}.*)?$').hasMatch(s)) {
        dt = DateTime.tryParse(s);
        hasTime = s.length > 10;
      } else {
        dt = _tryParseDateString(s);
      }
    }
    if (dt == null) return null;
    final local = dt.isUtc ? dt.toLocal() : dt;
    final showTime = withTime && hasTime && (local.hour != 0 || local.minute != 0);
    return DateFormat(showTime ? 'd MMM yyyy, h:mm a' : 'd MMM yyyy').format(local);
  }

  String _friendlyDate(Object? raw, {bool withTime = true}) {
    if (raw == null || raw.toString().trim().isEmpty || raw.toString().trim() == 'null') return '—';
    return _friendlyDateOrNull(raw, withTime: withTime) ?? raw.toString().trim();
  }

  Widget _buildTokenReversalView(Map<String, dynamic> data) {
    final tokenSerial = data['tokenSerial']?.toString() ??
        data['tokenId']?.toString() ??
        '—';
    final patientId = data['patientId']?.toString() ?? '—';
    final queueType = data['queueType']?.toString() ?? 'unknown';
    return OfficeErpFacts(title: 'Token Details', facts: [
      ('Token Serial', tokenSerial),
      ('Patient ID', patientId),
      ('Queue', BranchLabels.text(queueType, data['branchId']?.toString() ?? widget.branchId)),
    ]);
  }

  Widget _buildTokenExceptionView(Map<String, dynamic> data) {
    final c = context.comfort;
    final restriction = data['restriction'] is Map ? _deepConvertMap(data['restriction']) : null;
    final patientId  = data['patientId']?.toString() ?? '—';
    final remDays    = restriction?['remainingDays'] ?? '—';
    final isLastDay  = restriction?['isLastDay'] == true;

    if (InjectionVisit.isRequest(data) || InjectionVisit.isEmergency(data)) {
      final emergency = InjectionVisit.isEmergency(data);
      return _notice(
        emergency ? c.danger : c.warning,
        emergency ? Icons.emergency_rounded : Icons.vaccines_rounded,
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(emergency ? 'Emergency: ${InjectionVisit.emergencyReason(data)}' : 'Injection only visit',
              style: GText.body2Bold(c.textPrimary)),
          const SizedBox(height: 4),
          if (restriction?['lastBlockedDay'] != null)
            Text(InjectionVisit.takenText(data), style: GText.caption(c.textPrimary)),
          Text(
            emergency
                ? 'Approving allows a full new visit today, with new medicine.'
                : 'Approving allows one token today. ${InjectionVisit.rule}',
            style: GText.caption(c.textPrimary),
          ),
        ]),
      );
    }

    // Plain wording: the patient still has medicine from an earlier visit, so a new token
    // needs approval. 0 days left means the earlier course ends today.
    return _notice(
      c.warning,
      Icons.warning_amber_rounded,
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text("Restriction Details:", style: GText.body2Bold(c.textPrimary)),
        const SizedBox(height: 4),
        Text("Patient ID: $patientId", style: GText.caption(c.textSecondary)),
        const SizedBox(height: 2),
        Text(
          (isLastDay || remDays.toString() == '0')
              ? "Earlier medicine ends today — patient is asking for a new token before it runs out"
              : "Earlier medicine still lasts $remDays more day${remDays.toString() == '1' ? '' : 's'} — patient is asking for a new token early",
          style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600)),
      ]),
    );
  }

  Widget _buildDoctorOnlyNotice() {
    final c = context.comfort;
    return _notice(
      c.info,
      Icons.info_outline,
      Text(
        "This request must be reviewed by a Doctor.",
        style: GText.caption(c.info).copyWith(fontWeight: FontWeight.w700),
      ),
    );
  }

  String _formatDate(dynamic raw) {
    if (raw == null) return '—';
    if (raw is Timestamp) {
      return DateFormat('dd-MM-yyyy').format(raw.toDate());
    }
    if (raw is DateTime) {
      return DateFormat('dd-MM-yyyy').format(raw);
    }
    if (raw is String) {
      final str = raw.trim();
      if (str.isEmpty || str == 'null') return '—';
      // First attempt: ISO-8601 (e.g. 2023-06-12T00:00:00.000)
      final dt = DateTime.tryParse(str);
      if (dt != null) {
        return DateFormat('dd-MM-yyyy').format(dt);
      }
      final parsed = _tryParseDateString(str);
      if (parsed != null) return DateFormat('dd-MM-yyyy').format(parsed);
      return str;
    }
    return raw.toString();
  }

  DateTime? _tryParseDateString(String s) {
    final ddmmyyyy = RegExp(r'^(\d{2})[-\/](\d{2})[-\/](\d{4})$');
    final yyyymmdd = RegExp(r'^(\d{4})[-\/](\d{2})[-\/](\d{2})$');
    var m = ddmmyyyy.firstMatch(s);
    if (m != null) {
      return DateTime(int.parse(m.group(3)!), int.parse(m.group(2)!),
          int.parse(m.group(1)!));
    }
    m = yyyymmdd.firstMatch(s);
    if (m != null) {
      return DateTime(int.parse(m.group(1)!), int.parse(m.group(2)!),
          int.parse(m.group(3)!));
    }
    return null;
  }

  Future<void> _showEditPatientDialog(String requestId,
      Map<String, dynamic> proposed, Map<String, dynamic> original) async {
    bool isChild = original['isAdult'] == false;
    final cnicCtrl = TextEditingController(
      text: isChild
          ? (original['guardianCnic']?.toString() ?? '')
          : (original['cnic']?.toString() ?? ''),
    );
    final nameCtrl = TextEditingController(
        text: proposed['name']?.toString() ??
            original['name']?.toString() ??
            '');
    final phoneCtrl = TextEditingController(
        text: proposed['phone']?.toString() ??
            original['phone']?.toString() ??
            '');
    final dobCtrl        = TextEditingController();
    const validBloodGroups = ['N/A', 'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'];
    final rawBgInit = (proposed['bloodGroup']?.toString() ??
            original['bloodGroup']?.toString() ??
            'N/A')
        .trim()
        .toUpperCase();
    String selectedBloodGroup = validBloodGroups.contains(rawBgInit) ? rawBgInit : 'N/A';
    String selectedStatus = proposed['status']?.toString() ??
        original['status']?.toString() ??
        'Zakat';
    String selectedGender = proposed['gender']?.toString() ??
        original['gender']?.toString() ??
        'Male';

    final rawPropDob = proposed['dob'] ?? proposed['dateOfBirth'] ?? original['dob'] ?? original['dateOfBirth'];
    if (rawPropDob != null) {
      final parsed = LocalStorageService.tryParseDob(rawPropDob);
      if (parsed != null) {
        dobCtrl.text = DateFormat('dd-MM-yyyy').format(parsed);
      } else {
        dobCtrl.text = _formatDate(rawPropDob);
        if (dobCtrl.text == '—') dobCtrl.text = '';
      }
    }


    await showDialog(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setState) {
          final c = ctx.comfort;
          Widget groupLabel(String text) => Padding(
                padding: const EdgeInsets.only(top: Gsp.sp3, bottom: 2),
                child: Text(text, style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600)),
              );
          Widget radio<T>(String label, T value, T group, ValueChanged<T?> onChanged) => Expanded(
                child: RadioListTile<T>(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  title: Text(label, style: GText.body2(c.textPrimary)),
                  value: value,
                  groupValue: group,
                  activeColor: c.brand,
                  onChanged: onChanged,
                ),
              );
          return _erpDialog(
            ctx,
            icon: Icons.edit_note_rounded,
            tone: c.brand,
            title: "Edit Proposed Changes",
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                groupLabel("Patient Type"),
                Row(children: [
                  radio<bool>("Adult", false, isChild, (v) => setState(() => isChild = v!)),
                  radio<bool>("Child", true, isChild, (v) => setState(() => isChild = v!)),
                ]),
                const SizedBox(height: Gsp.sp2),
                TextField(
                  controller: cnicCtrl,
                  readOnly: true,
                  style: GText.body2(c.textPrimary),
                  decoration: InputDecoration(
                    labelText: isChild ? "Guardian CNIC" : "CNIC",
                    prefixIcon: Icon(Icons.badge, size: 18, color: c.textMuted),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  style: GText.body2(c.textPrimary),
                  decoration: InputDecoration(
                    labelText: "Full Name",
                    prefixIcon: Icon(Icons.person, size: 18, color: c.textMuted),
                  ),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: TextField(
                      controller: phoneCtrl,
                      keyboardType: TextInputType.phone,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(11),
                      ],
                      style: GText.body2(c.textPrimary),
                      decoration: InputDecoration(
                        labelText: "Phone (optional)",
                        prefixIcon: Icon(Icons.phone, size: 18, color: c.textMuted),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: dobCtrl,
                      keyboardType: TextInputType.datetime,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9-]')),
                        LengthLimitingTextInputFormatter(10),
                        DobInputFormatter(),
                      ],
                      style: GText.body2(c.textPrimary),
                      decoration: InputDecoration(
                        labelText: "Date of Birth (dd-MM-yyyy)",
                        prefixIcon: Icon(Icons.cake, size: 18, color: c.textMuted),
                      ),
                    ),
                  ),
                ]),
                const SizedBox(height: 12),
                GmwfSelect<String>(
                  label: "Blood Group",
                  icon: Icons.bloodtype_outlined,
                  value: validBloodGroups.contains(selectedBloodGroup) ? selectedBloodGroup : 'N/A',
                  expand: true,
                  height: 44,
                  searchAfter: 12,
                  items: [for (final bg in validBloodGroups) GmwfSelectItem(bg, bg)],
                  onChanged: (v) => setState(() => selectedBloodGroup = v),
                ),
                groupLabel("Status"),
                Row(children: [
                  radio<String>(BranchLabels.zakat(widget.branchId), "Zakat", selectedStatus, (v) => setState(() => selectedStatus = v!)),
                  radio<String>(BranchLabels.nonZakat(widget.branchId), "Non-Zakat", selectedStatus, (v) => setState(() => selectedStatus = v!)),
                  radio<String>("GMWF", "GMWF", selectedStatus, (v) => setState(() => selectedStatus = v!)),
                ]),
                groupLabel("Gender"),
                Row(children: [
                  radio<String>("Male", "Male", selectedGender, (v) => setState(() => selectedGender = v!)),
                  radio<String>("Female", "Female", selectedGender, (v) => setState(() => selectedGender = v!)),
                  radio<String>("Other", "Other", selectedGender, (v) => setState(() => selectedGender = v!)),
                ]),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text("Cancel"),
              ),
              FilledButton(
                onPressed: () async {
                  DateTime? dob;
                  if (dobCtrl.text.trim().isNotEmpty) {
                    dob = LocalStorageService.tryParseDob(dobCtrl.text.trim()) ??
                        parseDobDateTime(dobCtrl.text.trim());
                  }
                  final trimmedName = nameCtrl.text.trim();
                  final isoDob = dob?.toIso8601String();
                  final calcAge = isoDob != null ? LocalStorageService.calculateAgeFromDob(isoDob) : null;
                  final newProposed = <String, dynamic>{
                    'name': trimmedName,
                    'patientName': trimmedName,
                    'fullName': trimmedName,
                    'phone': phoneCtrl.text.trim().isNotEmpty
                        ? phoneCtrl.text.trim()
                        : null,
                    'status': selectedStatus,
                    'bloodGroup': selectedBloodGroup.isNotEmpty
                        ? selectedBloodGroup
                        : 'N/A',
                    'gender': selectedGender,
                    'patientGender': selectedGender,
                    'isAdult': !isChild,
                    if (isoDob != null) 'dob': isoDob,
                    if (isoDob != null) 'dateOfBirth': isoDob,
                    if (calcAge != null && calcAge >= 0) 'age': calcAge,
                    if (calcAge != null && calcAge >= 0) 'patientAge': calcAge,
                    if (isChild)  'guardianCnic': cnicCtrl.text.trim(),
                    if (!isChild) 'cnic': cnicCtrl.text.trim(),
                    if (!isChild) 'patientCnic': cnicCtrl.text.trim(),
                  };
                  try {
                    if (Hive.isBoxOpen('local_edit_requests')) {
                      final box = Hive.box('local_edit_requests');
                      final existingReq = box.get(requestId);
                      if (existingReq is Map) {
                        final updReq = Map<String, dynamic>.from(existingReq);
                        updReq['draftData'] = newProposed;
                        await box.put(requestId, updReq);
                      }
                    }
                  } catch (e, st) { logQuiet(e, st, 'request#4'); }
                  // The cloud copy follows behind (it had no time limit: with no internet or the
                  // daily limit used up the window never closed).
                  if (!LanFirestoreGate.isLanDesk) {
                    unawaited(_bestEffort(
                        FirebaseFirestore.instance
                            .collection('branches')
                            .doc(_cloudBranchOf[requestId] ?? widget.branchId)
                            .collection('edit_requests')
                            .doc(requestId)
                            .update({'draftData': newProposed}),
                        'draft update'));
                  }
                  if (!ctx.mounted) return;
                  Navigator.pop(ctx);
                  AppToast.showSnackBar(context,
                      const SnackBar(content: Text('Draft updated')));
                },
                child: const Text("Save Draft"),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<String?> _showReasonPrompt(BuildContext context, String action) {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        final approve = action == 'approved';
        return _erpDialog(
          ctx,
          icon: approve ? Icons.check_rounded : Icons.close_rounded,
          tone: approve ? c.brand : c.danger,
          title: '${approve ? 'Approval' : 'Rejection'} Reason',
          maxWidth: 460,
          body: TextField(
            controller: ctrl,
            autofocus: true,
            style: GText.body2(c.textPrimary),
            decoration: InputDecoration(
              hintText: 'Enter reason for $action...',
            ),
            maxLines: 3,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: approve ? c.brand : c.danger,
                foregroundColor: c.onBrand,
              ),
              onPressed: () {
                if (ctrl.text.trim().isEmpty) {
                  AppToast.showSnackBar(context,
                    const SnackBar(content: Text('Reason is required'))
                  );
                  return;
                }
                Navigator.pop(ctx, ctrl.text.trim());
              },
              child: Text(action.toUpperCase()),
            ),
          ],
        );
      },
    );
  }

  Future<void> _confirmApproveAll(
      BuildContext context, List<dynamic> allDocs) async {
    final role = (widget.currentUserRole ?? '').toLowerCase().trim();
    final isBranchManager = role.contains('branch manager') ||
        role.contains('branch_manager') ||
        role == 'bm' ||
        role.contains('manager');
    final isSupervisorRole = widget.isSupervisor ||
        role.contains('supervisor') ||
        isBranchManager ||
        role.contains('admin') ||
        role.contains('chairman') ||
        role.contains('ceo');
    final isDoctor = role.contains('doctor');

    // Filter documents the current user is eligible to approve
    final eligibleDocs = allDocs.where((doc) {
      final data = doc.data() as Map<String, dynamic>;
      final requestType = data['requestType']?.toString() ??
          data['type']?.toString() ??
          'unknown';
      if (RequestUtils.isHigherAuthorityRole(role)) return true;
      if (isSupervisorRole && requestType != 'token_exception') return true;
      if (isDoctor && requestType == 'token_exception') return true;
      return false;
    }).toList();

    if (eligibleDocs.isEmpty) {
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text('No requests eligible for your role to approve.'),
          backgroundColor: context.comfort.warning,
        ),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => _erpDialog(
        ctx,
        icon: Icons.done_all_rounded,
        tone: ctx.comfort.brand,
        title: 'Approve All Requests?',
        maxWidth: 460,
        onClose: () => Navigator.pop(ctx, false),
        body: Text(
          'Are you sure you want to approve all ${eligibleDocs.length} pending request${eligibleDocs.length > 1 ? 's' : ''}?\n\n'
          'This will execute and update inventory, tokens, and records for all pending items at once.',
          style: GText.body2(ctx.comfort.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Approve All (${eligibleDocs.length})'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() => _isApprovingAll = true);

    int approvedCount = 0;
    int errorCount = 0;

    // Reviewer from this PC's own sign-in (a cloud read here hung with no internet / quota).
    final String? reviewerName = _localReviewerName();
    final reviewerUid = FirebaseAuth.instance.currentUser?.uid ?? _localReviewerId();

    for (final doc in eligibleDocs) {
      try {
        final data = doc.data() as Map<String, dynamic>;
        final requestType = data['requestType']?.toString() ??
            data['type']?.toString() ??
            'unknown';
        final collection = doc.reference.parent.id;
        final docId = doc.id;

        // Decided meanwhile (another PC, or earlier in this list): skip, never re-run.
        String localStatus = (data['status'] ?? 'pending').toString().toLowerCase().trim();
        for (final boxName in ['local_edit_requests', LocalStorageService.restockRequestsBox]) {
          if (!Hive.isBoxOpen(boxName)) continue;
          final raw = Hive.box(boxName).get(docId);
          if (raw is Map) {
            localStatus = (raw['status'] ?? localStatus).toString().toLowerCase();
            break;
          }
        }
        if (localStatus == 'approved' || localStatus == 'rejected') continue;
        if (requestType == 'token_reversal' && await _reversalBlockedReason(data) != null) {
          errorCount++;
          continue;
        }

        await _processSingleDocApproval(
          docId: docId,
          data: data,
          requestType: requestType,
          collection: collection,
          reviewerUid: reviewerUid,
          reviewerName: reviewerName,
          docReason: 'Approved in bulk',
        );
        approvedCount++;
      } catch (e) {
        debugPrint('Error bulk approving ${doc.id}: $e');
        errorCount++;
      }
      // The screen gets a turn between two requests.
      await Future<void>.delayed(Duration.zero);
    }

    unawaited(SyncService().triggerUpload().catchError((Object e, StackTrace st) {
      logQuiet(e, st, 'request#6');
    }));

    if (mounted) {
      setState(() => _isApprovingAll = false);
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text(
            errorCount == 0
                ? '✅ Successfully approved all $approvedCount requests!'
                : '✅ Approved $approvedCount requests ($errorCount failed).',
          ),
          backgroundColor: !context.mounted
              ? null
              : (errorCount == 0 ? context.comfort.success : context.comfort.warning),
          duration: const Duration(seconds: 4),
        ),
      );
    }
  }

  /// Why a token reversal may not be approved now, or null. Only a token still waiting for
  /// the doctor can be reversed: a late approval used to delete a prescribed or dispensed
  /// token on every PC (stock not returned, prescription left in the cloud).
  /// The approver's name from this PC (screen user, else the signed-in local user). No cloud read.
  String? _localReviewerName() {
    final w = widget.username?.trim() ?? '';
    if (w.isNotEmpty) return w;
    final a = LocalStorageService.getActiveUsername().trim();
    return a.isEmpty ? null : a;
  }

  String? _localReviewerId() => _localReviewerName();

  // Async: a token older than ~6 months is read from the archive before deciding (a recent
  // token is answered at once, the archive is not touched).
  Future<String?> _reversalBlockedReason(Map<String, dynamic> data) async {
    final serial = (data['tokenSerial'] ?? data['tokenId'])?.toString() ?? '';
    if (serial.isEmpty) return null;
    final branch = (data['branchId']?.toString().isNotEmpty == true) ? data['branchId'].toString() : widget.branchId;
    final entry = await LocalStorageService.getLocalEntryAsync(branch, serial);
    if (entry == null) return null;
    final ds = (entry['dispenseStatus'] ?? '').toString().toLowerCase();
    final st = (entry['status'] ?? '').toString().toLowerCase();
    if (ds == 'dispensed' || st == 'dispensed') {
      return 'Token $serial has already been dispensed, so it cannot be reversed.';
    }
    final rx = entry['prescription'];
    final hasOwnRx = rx is Map && rx.isNotEmpty && LocalStorageService.prescriptionFitsToken(rx, entry);
    if (hasOwnRx || st == 'prescribed') {
      return 'The doctor has already prescribed for token $serial, so it cannot be reversed.';
    }
    return null;
  }

  /// The branch a decision on this request applies to, or null when it cannot be known for
  /// certain (see [RequestApprovalRules.certainBranchOf]). The requester's branch comes
  /// from this PC's copy of their account, by exact id, and never from an HQ-level account.
  String? _branchForDecision(String docId, Map<String, dynamic> data) {
    return RequestApprovalRules.certainBranchOf(
      data,
      screenBranch: widget.branchId,
      cloudBranch: _cloudBranchOf[docId],
      requesterBranch: (id) {
        try {
          final u = LocalStorageService.getLocalUserByUid(id);
          if (u == null) return null;
          if (RequestUtils.isHigherAuthorityRole((u['role'] ?? u['userRole'] ?? '').toString())) return null;
          return (u['branchId'] ?? u['branch'])?.toString();
        } catch (_) {
          return null;
        }
      },
    );
  }

  Future<void> _processSingleDocApproval({
    required String docId,
    required Map<String, dynamic> data,
    required String requestType,
    required String collection,
    required String? reviewerUid,
    required String? reviewerName,
    String? docReason,
  }) async {
    // The request's own branch (this page can be open for "all" branches). Never a guess:
    // without a branch nothing is applied and the approver is told why.
    final targetBranch = _branchForDecision(docId, data);
    if (targetBranch == null) throw StateError(RequestApprovalRules.noBranchMessage);
    final reqCampId = data['dispensaryId']?.toString() ??
        data['campId']?.toString() ??
        data['dispensaryTag']?.toString();

    // A restock ALERT (no items): nothing to apply. It is acknowledged, never "approved".
    if (isRestockAlert(data, requestType, collection)) {
      await LocalStorageService.acknowledgeRestockRequest(targetBranch, docId);
      return;
    }

    // 1. Apply the change FIRST. If it throws, the request stays pending (nothing below runs)
    //    and the approver sees what failed. Before, the request was marked approved
    //    everywhere and then the change could fail silently.
    await _applyApprovedChange(
      docId: docId,
      data: data,
      requestType: requestType,
      branch: targetBranch,
      reqCampId: reqCampId,
      reviewerUid: reviewerUid,
      reviewerName: reviewerName,
      docReason: docReason,
    );

    // 2. Record the decision: local box, cloud, queue, LAN event.
    if (Hive.isBoxOpen('local_edit_requests')) {
      final box = Hive.box('local_edit_requests');
      final current = box.get(docId) ?? data;
      if (current is Map) {
        final updated = Map<String, dynamic>.from(current)
          ..addAll({
            'status': 'approved',
            'reviewedAt': DateTime.now().toIso8601String(),
            'reviewedBy': reviewerUid,
            if (reviewerName != null) 'reviewedByName': reviewerName,
            if (docReason != null) 'doctorReason': docReason,
          });
        await box.put(docId, updated);
      }
    }
    if (Hive.isBoxOpen(LocalStorageService.restockRequestsBox)) {
      final box = Hive.box(LocalStorageService.restockRequestsBox);
      final current = box.get(docId);
      if (current is Map) {
        final updated = Map<String, dynamic>.from(current)
          ..addAll({
            'status': 'approved',
            'reviewedAt': DateTime.now().toIso8601String(),
            'reviewedBy': reviewerUid,
            if (reviewerName != null) 'reviewedByName': reviewerName,
            if (docReason != null) 'doctorReason': docReason,
          });
        await box.put(docId, updated);
      }
    }

    // A desk linked to the LAN does not upload: the LAN server uploads the decision once from
    // the request_approved message below (kept in the outbox until the server confirms).
    // Direct write + queue + server made up to three cloud writes per approval.
    final uploadsHere = !LanFirestoreGate.isLanDesk;

    // The other desks first: a cloud write (up to 3 s) used to be waited for before this.
    try {
      RealtimeManager().sendMessage({
        'event_type': 'request_approved',
        'branchId': targetBranch,
        'requestId': docId,
        'id': docId,
        'docId': docId,
        'status': 'approved',
        'collection': collection,
        'reviewedAt': DateTime.now().toIso8601String(),
        'reviewedBy': reviewerUid,
        if (reviewerName != null) 'reviewedByName': reviewerName,
        if (docReason != null) 'doctorReason': docReason,
      });
    } catch (e) {
      debugPrint('[RequestPage] Failed to broadcast request_approved: $e');
    }

    // Offline sync queue so it persists and is pushed to cloud (not on a LAN desk, see above)
    if (uploadsHere) await LocalStorageService.enqueueSync({
      'type': 'update_request_status',
      'requestId': docId,
      'id': docId,
      'status': 'approved',
      'requestStatus': 'approved', // enqueueSync overwrites 'status' with the queue state
      'collection': collection,
      'branchId': targetBranch,
      if (_cloudBranchOf[docId] != null) 'cloudBranch': _cloudBranchOf[docId],
      'reviewedAt': DateTime.now().toIso8601String(),
      'reviewedBy': reviewerUid,
      if (reviewerName != null) 'reviewedByName': reviewerName,
      if (docReason != null) 'doctorReason': docReason,
    });

    // Only the branch doc the request lives in (writing to every alias made empty docs).
    final candidateBranches = {_cloudBranchOf[docId] ?? targetBranch};
    for (final bId in uploadsHere ? candidateBranches : const <String>{}) {
      try {
        final ref = CloudDb.instance
            .collection('branches')
            .doc(bId)
            .collection(collection)
            .doc(docId);

        unawaited(_bestEffort(ref.set({
          'status':     'approved',
          'reviewedAt': FieldValue.serverTimestamp(),
          'reviewedBy': reviewerUid,
          if (reviewerName != null) 'reviewedByName': reviewerName,
          if (docReason != null) 'doctorReason': docReason,
        }, SetOptions(merge: true))));
      } catch (e) {
        debugPrint('[RequestPage] Firestore direct approval failed for $bId: $e');
      }
    }
  }

  /// Applies an approved request to the data, in the request's own [branch]. Throws when the
  /// change could not be made (the caller then leaves the request pending).
  Future<void> _applyApprovedChange({
    required String docId,
    required Map<String, dynamic> data,
    required String requestType,
    required String branch,
    required String? reqCampId,
    required String? reviewerUid,
    required String? reviewerName,
    String? docReason,
  }) async {
    // Stock asked for before this place's stock was wiped never comes back (2026-12-12).
    final wipeBlock = StockRequestWipeGuard.blockReason(
        {...data, 'requestId': docId, 'requestType': requestType},
        StockPool.of(branch, reqCampId, fallbackCamp: CampSessionService.getActiveCamp(branch)));
    if (wipeBlock != null) throw wipeBlock;

    if (requestType == 'patient_edit') {
      final patientId = data['patientId'] as String?;
      final toApplyRaw = data['draftData'] ?? data['proposedData'];
      final toApply   = toApplyRaw is Map ? _deepConvertMap(toApplyRaw) : null;

      if (toApply == null ||
          toApply.isEmpty ||
          patientId == null ||
          patientId.isEmpty) {
        return;
      }

      // The request's own branch (this page can be open for "all" branches).
      final peBranch = branch;
      final patientsRef = FirebaseFirestore.instance
          .collection('branches')
          .doc(peBranch)
          .collection('patients');

      // One name per family (user, 2026-12-07): an edit that gives someone the name of
      // another person on the same CNIC is not applied (the request stays pending).
      final current = LocalStorageService.getLocalPatient(patientId) ?? const <String, dynamic>{};
      final merged = <String, dynamic>{...current, ...toApply};
      final newName = FamilyNameRules.nameOf(merged);
      final clash = await FamilyNameRules.findClashLocal(
        name: newName,
        familyCnic: FamilyNameRules.familyCnicOf(merged, patientId),
        selfId: patientId,
      );
      if (clash != null) throw StateError(clash.message(newName));

      String migratedKey = patientId;
      Map<String, dynamic> appliedPatient = {
        ...toApply,
        'branchId': peBranch,
        'reason': data['reason']?.toString() ?? docReason ?? 'Patient Edit Request Approved',
        if (reviewerName != null) 'approvedBy': reviewerName,
      };
      try {
        migratedKey = await LocalStorageService.updatePatientWithCnicMigration(
          oldPatientId: patientId,
          updatedPatient: appliedPatient,
          isFromSync: LanFirestoreGate.isLanDesk,
        );
        appliedPatient = LocalStorageService.getLocalPatient(migratedKey) ?? appliedPatient;
      } catch (e) {
        debugPrint('Hive patient update error: $e');
        throw StateError('The patient record could not be updated on this PC ($e).');
      }

      // The other desks first; the cloud write runs behind (it was waited for, 3 to 6 s).
      try {
        final sanitizedChanges = LocalStorageService.sanitize(appliedPatient);
        RealtimeManager().sendMessage({
          'event_type': 'patient_edit_approved',
          'branchId': peBranch,
          'data': {
            'branchId': peBranch,
            'patientId': patientId,
            'newPatientId': migratedKey,
            'changes': sanitizedChanges,
          },
        });
      } catch (e) {
        debugPrint('Failed to broadcast patient edit: $e');
      }

      // On a LAN desk the server applies and uploads it (from the message above).
      if (!LanFirestoreGate.isLanDesk) {
        // Local-only flags (pendingSync…) are not uploaded: written into the cloud they made
        // every PC that downloaded the patient treat its copy as an unsent edit for good.
        final cloudPayload = PatientRecordRules.forCloud(LocalStorageService.sanitize(appliedPatient));
        unawaited(() async {
          await _bestEffort(
            patientsRef.doc(migratedKey).set(cloudPayload, SetOptions(merge: true)),
            'patient update',
          );
          if (migratedKey != patientId) {
            await _bestEffort(patientsRef.doc(patientId).delete(), 'old patient key cleanup');
          }
        }());
      }
    }
    else if (requestType == FamilyFix.requestType) {
      // Family fix (user, 2026-12-09): who holds the CNIC, who is a child, names / dates,
      // who leaves the family. Throws a plain sentence when it cannot be applied; the
      // request then stays pending.
      // Each record is saved the normal way, which sends it over the LAN and queues it for
      // the cloud; removals go through the normal patient delete.
      await FamilyFix.apply({...data, 'requestId': docId},
          approvedBy: reviewerName ?? LocalStorageService.getActiveUsername());
    }
    else if (requestType == 'token_reversal') {
      final tokenSerial = data['tokenSerial'] as String? ??
          data['tokenId']     as String?;
      if (tokenSerial == null || tokenSerial.isEmpty) return;

      final queueTypeRaw    =
          (data['queueType'] as String?)?.toLowerCase() ?? 'zakat';
      final queueCollection = queueTypeRaw.contains('non')
          ? 'non-zakat'
          : (queueTypeRaw.contains('gmwf') ||
                  queueTypeRaw.contains('gm wf'))
              ? 'gmwf'
              : 'zakat';

      // The day only (no session letter), and the token's own camp document: the cloud stores
      // tokens under serials/{date}_{camp} in camp branches. Deleting serials/{201126M} hit no
      // document, so the server downloaded the reversed token back as "waiting".
      final dateKey = CampSessionService.getDateKeyFromSerial(tokenSerial);
      final tokenEntry = await LocalStorageService.getLocalEntryAsync(branch, tokenSerial);
      final campDocKey = CampSessionService.getCampDateDocId(
        branchId: branch,
        dateKey: dateKey,
        campId: (tokenEntry?['campId'] ?? tokenEntry?['dispensaryId'] ?? data['campId'] ?? data['dispensaryId'])?.toString(),
        dispensaryTag: (tokenEntry?['dispensaryTag'] ?? data['dispensaryTag'])?.toString(),
        serial: tokenSerial,
      );

      // Local delete + LAN broadcast FIRST so the token reverses instantly everywhere.
      await LocalStorageService.markSerialReversed(branch, tokenSerial);
      await LocalStorageService.deleteLocalEntry(branch, tokenSerial);
      await LocalStorageService.enqueueSync({
        'type': 'token_reversal',
        'branchId': branch,
        'serial': tokenSerial,
        'dateKey': dateKey,
        'data': {
          'tokenSerial': tokenSerial,
          'serial': tokenSerial,
          'queueType': queueCollection,
          'dateKey': dateKey,
          'campDocKey': campDocKey,
        },
      });
      unawaited(_bestEffort(FirebaseFirestore.instance
          .collection('branches')
          .doc(branch)
          .collection('serials')
          .doc(campDocKey)
          .collection(queueCollection)
          .doc(tokenSerial)
          .delete(), 'token delete'));

      try {
        RealtimeManager().sendMessage({
          'event_type': 'token_reversal_approved',
          'data': {
            'branchId':    branch,
            'tokenSerial': tokenSerial,
            'serial':      tokenSerial,
            'queueType':   queueCollection,
            'dateKey':     dateKey,
            'campDocKey':  campDocKey,
          },
        });
      } catch (e) {
        debugPrint('Failed to broadcast token reversal: $e');
      }

    }
    else if (requestType == 'add_stock' && StockAddApproval.isOurs(data)) {
      // New stock that waited for approval (branch setting, 2026-12-09): one once-only
      // movement per line, made from the request id. Throws a plain sentence when a line
      // cannot be added; the request then stays pending.
      await StockAddApproval.applyRequest({...data, 'requestId': docId},
          approvedBy: reviewerName ?? LocalStorageService.getActiveUsername());
    }
    else if (requestType == 'add_stock') {
      final itemsToUse = _safeItemList(data['draftItems']).isNotEmpty
          ? _safeItemList(data['draftItems'])
          : _safeItemList(data['items']);

      if (itemsToUse.isNotEmpty) {
        await _handleAddStock(itemsToUse, branch: branch, campId: reqCampId, requestId: docId);
      }
    }
    else if (requestType == 'edit_medicine') {
      final itemsToUse = _safeItemList(data['draftItems']).isNotEmpty
          ? _safeItemList(data['draftItems'])
          : _safeItemList(data['items']);
      if (itemsToUse.isNotEmpty) {
        final orig = data['originalData'];
        final skipped = await _handleEditMedicine(itemsToUse, reviewerUid ?? '', reviewerName,
            branch: branch,
            campId: reqCampId,
            requestId: docId,
            originalQty: orig is Map ? orig['quantity'] : null);
        if (skipped.isNotEmpty && mounted) {
          AppToast.showSnackBar(context, SnackBar(
            content: Text('Not changed: ${skipped.join(', ')} — that stock entry no longer exists '
                '(already edited, removed, or approved on another PC). No new entry was made.'),
            duration: const Duration(seconds: 8),
          ));
        }
      }
    }
    else if (requestType == 'delete_medicine') {
      final itemsToUse = _safeItemList(data['draftItems']).isNotEmpty
          ? _safeItemList(data['draftItems'])
          : _safeItemList(data['items']);
      if (itemsToUse.isNotEmpty) {
        await _handleDeleteMedicine(itemsToUse, branch: branch, campId: reqCampId, requestId: docId,
            reason: (data['reason'] ?? '').toString(), request: data, approvedBy: reviewerName);
      }
    }
    else if (requestType == BatchMerge.requestType) {
      // Merge two batches of one medicine (Med Inventory › Merge batches). The movement ids
      // come from the request id, so approving twice moves the stock once. Throws a plain
      // sentence when the merge cannot be made; the request then stays pending.
      await BatchMerge.applyRequest({...data, 'requestId': docId},
          approvedBy: reviewerName ?? LocalStorageService.getActiveUsername());
    }
    else if (requestType == StockRemoval.requestType) {
      // Damaged / expired / lost units (stock audit plan part 10): one once-only movement
      // from the request id. Throws a plain sentence when it cannot be done (stays pending).
      await StockRemoval.applyRequest({...data, 'requestId': docId},
          approvedBy: reviewerName ?? LocalStorageService.getActiveUsername());
    }
    else if (requestType == ExpiryService.requestType) {
      // Expired-batch removal / expiry fix asked by a dispenser (Med Inventory › Expiry).
      await ExpiryService.applyRequestItems({...data, 'requestId': docId},
          approvedBy: reviewerName ?? LocalStorageService.getActiveUsername());
    }
    else if (requestType == 'change_prescription') {
      final itemsToUse = _safeItemList(data['draftItems']).isNotEmpty
          ? _safeItemList(data['draftItems'])
          : _safeItemList(data['items']);
      if (itemsToUse.isNotEmpty) {
        await _handleChangePrescription(data, itemsToUse, branch: branch);
      }
    }
    else if (requestType == 'token_exception') {
      final patientId = data['patientId']?.toString();
      final medicineName = data['medicineName']?.toString();
      
      if (patientId != null) {
        // The shift's date, as the token desk looks it up (a night shift past midnight).
        final exceptionDay = CampSessionService.resolveShiftAndDateKey(null, branch).dateKey;
        await LocalStorageService.grantTokenException(
          branch,
          patientId,
          reason: docReason ?? 'Approved by Doctor/Supervisor',
          approvedBy: reviewerName ?? 'Doctor',
          requestId: docId,
          dateKey: exceptionDay,
          emergency: InjectionVisit.isEmergency(data),
        );

        RealtimeManager().sendMessage({
          ...RealtimeEvents.payload(
            type: RealtimeEvents.tokenExceptionApproved,
            branchId: branch,
            data: {
              'requestId': docId,
              'patientId': patientId,
              'reason': docReason ?? 'Approved by Doctor',
              'approvedBy': reviewerName ?? 'Doctor',
              'medicineName': medicineName,
              'approvedAt': DateTime.now().toIso8601String(),
              // A re-sent approval never becomes another day's exception.
              'dateKey': exceptionDay,
              if (InjectionVisit.isEmergency(data)) InjectionVisit.emergencyField: true,
            },
          ),
        });
      }
    }
    else if (requestType == 'register_medicine') {
      final itemsToUse = _safeItemList(data['draftItems']).isNotEmpty
          ? _safeItemList(data['draftItems'])
          : _safeItemList(data['items']);
      
      if (itemsToUse.isNotEmpty) {
        // Through the stock book: details go everywhere (this PC, LAN, cloud) and the first
        // stock is one movement whose id comes from this request, so approving it twice (or
        // on two PCs) adds the stock once. It used to write the full quantity straight into
        // the branch-wide 'inventory' collection, even for a branch with camps.
        final regPool = StockPool.of(branch, reqCampId,
            fallbackCamp: CampSessionService.getActiveCamp(branch));

        for (final item in itemsToUse) {
          final name = item['name']?.toString() ?? '';
          final type = item['type'] ?? '';
          final dose = item['dose'] ?? '';
          final exp  = item['expiryDate'] ?? '';

          final id = RequestUtils.generateDocId(name, type, dose, exp, campId: reqCampId);

          if (regPool != null) {
            final details = <String, dynamic>{
              ...item,
              'isVerified': true,
              'createdBy': data['requestedBy'],
              'createdByName': data['requesterName'],
              'approvedBy': reviewerUid,
              'approvedByName': reviewerName ?? 'Supervisor',
              'addedAt': DateTime.now().toIso8601String(),
            }..remove('quantity');
            await StockActions.addBatch(
              regPool,
              id,
              details,
              initialQty: _safeInt(item['quantity']).toDouble(),
              ref: 'registered (request $docId)',
              opKey: 'req-$docId-$id',
            );
          }

          // Local + LAN + cloud (once, by id) — was a direct cloud write that a LAN desk
          // never sent and that no other PC could see.
          unawaited(StockLog.record({
            'id': 'log_req_${docId}_$id',
            'action': 'medicine_registered',
            'medicineName': name,
            'medicineType': type,
            'dose': dose,
            'quantityAdded': _safeInt(item['quantity']),
            'price': item['price'],
            'expiryDate': exp,
            'performedBy': reviewerUid,
            'performedByName': reviewerName ?? 'Supervisor',
            'medicineId': id,
            'pool': regPool?.key ?? '',
            'approvedRequestId': docId,
            'branchId': branch,
            if (reqCampId != null) 'dispensaryId': reqCampId,
          }));
        }
      }
    }
  }

  /// Decides one request with the buttons showing it; a slow one is written to gmwf_perf.log
  /// so a real PC tells which kind of approval is slow (2026-12-16).
  Future<void> _decide(
    BuildContext context,
    String docId,
    String newStatus,
    String requestType,
    String collection,
  ) async {
    if (_deciding.containsKey(docId)) return;
    setState(() => _deciding[docId] = newStatus);
    // One frame, so "Approving…" is drawn before the work starts.
    await Future<void>.delayed(const Duration(milliseconds: 16));
    final clock = Stopwatch()..start();
    try {
      if (!context.mounted) return;
      await _updateStatus(context, docId, newStatus, requestType, collection);
    } finally {
      // A token exception waits for the reason to be typed: not a slow approval.
      if (clock.elapsedMilliseconds > 500 && requestType != 'token_exception') {
        PerfLog.write('[SlowApproval] $requestType $newStatus: ${clock.elapsedMilliseconds} ms');
      }
      _deciding.remove(docId);
      if (mounted) setState(() {});
    }
  }

  Future<void> _updateStatus(
    BuildContext context,
    String docId,
    String newStatus,
    String requestType,
    String collection,
  ) async {
    // If it's a token exception, prompt for a reason first
    String? docReason;
    if (requestType == 'token_exception') {
      docReason = await _showReasonPrompt(context, newStatus);
      if (docReason == null) return; // User cancelled
    }

    // 1. Resolve local request data from Hive first
    Map<String, dynamic> data = {};
    if (Hive.isBoxOpen('local_edit_requests')) {
      final box = Hive.box('local_edit_requests');
      final raw = box.get(docId);
      if (raw is Map) data = Map<String, dynamic>.from(raw);
    }
    if (data.isEmpty && Hive.isBoxOpen(LocalStorageService.restockRequestsBox)) {
      final box = Hive.box(LocalStorageService.restockRequestsBox);
      final raw = box.get(docId);
      if (raw is Map) data = Map<String, dynamic>.from(raw);
    }

    // Already decided (on another PC, or from a list captured before that decision): a second
    // approve/reject used to overwrite it and run the stock changes again.
    final currentStatus = (data['status'] ?? 'pending').toString().toLowerCase().trim();
    if (currentStatus == 'approved' || currentStatus == 'rejected') {
      if (mounted) {
        final by = (data['approvedByName'] ?? data['reviewedByName'] ?? data['approvedBy'] ?? data['reviewedBy'] ?? '').toString();
        AppToast.showSnackBar(context, SnackBar(
          content: Text('This request was already $currentStatus${by.isNotEmpty ? ' by $by' : ''}.'),
          duration: const Duration(seconds: 3),
        ));
      }
      return;
    }
    if (newStatus == 'approved' && requestType == 'token_reversal') {
      final blocked = await _reversalBlockedReason(data.isNotEmpty ? data : {});
      if (blocked != null) {
        if (mounted) {
          AppToast.showSnackBar(context, SnackBar(content: Text(blocked), duration: const Duration(seconds: 5)));
        }
        return;
      }
    }

    // Never a guess (it used to fall back to Gujrat): no certain branch, no decision.
    final targetBranch = _branchForDecision(docId, data);
    if (targetBranch == null) {
      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(
          content: const Text(RequestApprovalRules.noBranchMessage),
          backgroundColor: context.comfort.warning,
          duration: const Duration(seconds: 8),
        ));
      }
      return;
    }

    final ref = FirebaseFirestore.instance
        .collection('branches')
        .doc(targetBranch)
        .collection(collection)
        .doc(docId);

    try {
      // Reviewer from this PC (a cloud users/<uid> read with no time limit hung the approval
      // with no internet or the daily limit used up).
      final String? reviewerName = _localReviewerName();
      final reviewerUid = FirebaseAuth.instance.currentUser?.uid ?? _localReviewerId();

      if (data.isEmpty) {
        try {
          final snap = await ref.get().timeout(const Duration(seconds: 2));
          if (snap.exists && snap.data() != null) {
            data = snap.data() as Map<String, dynamic>;
          }
        } catch (e, st) { logQuiet(e, st, 'request#7'); }
      }

      // Inventory requests: the decision itself goes in the inventory log (one entry per
      // request, so deciding on two PCs never logs twice).
      final rt = requestType.toLowerCase();
      if (rt.contains('medicine') || rt.contains('stock') || rt.contains('inventory') || rt.contains('restock')) {
        final first = _safeItemList(data['draftItems']).isNotEmpty
            ? _safeItemList(data['draftItems']).first
            : (_safeItemList(data['items']).isNotEmpty ? _safeItemList(data['items']).first : const <String, dynamic>{});
        unawaited(StockLog.record({
          'id': 'log_decision_$docId',
          'action': newStatus == 'approved' ? 'request_approved' : 'request_rejected',
          'requestId': docId,
          'requestType': requestType,
          'medicineName': first['name'] ?? (data['originalData'] is Map ? data['originalData']['name'] : null) ?? '',
          'medicineType': first['type'] ?? '',
          'dose': first['dose'] ?? '',
          'requestedByName': data['requestedByName'] ?? data['requesterName'] ?? '',
          'reason': data['reason'] ?? '',
          if (docReason != null) 'decisionReason': docReason,
          'performedBy': reviewerUid,
          'performedByName': reviewerName ?? LocalStorageService.getActiveUsername(),
          'branchId': targetBranch,
        }));
      }

      if (newStatus == 'approved') {
        await _processSingleDocApproval(
          docId: docId,
          data: data,
          requestType: requestType,
          collection: collection,
          reviewerUid: reviewerUid,
          reviewerName: reviewerName,
          docReason: docReason,
        );

        // Already applied here and sent to the desks: only upload. (A full download of the
        // branch ran here after an approval and slowed this PC down.)
        unawaited(SyncService().triggerUpload().catchError((Object e, StackTrace st) {
          logQuiet(e, st, 'request#approve-upload');
        }));
      } else {
        // Update local Hive box immediately
        if (Hive.isBoxOpen('local_edit_requests')) {
          final box = Hive.box('local_edit_requests');
          final updated = Map<String, dynamic>.from(data)
            ..addAll({
              'status':     newStatus,
              'reviewedAt': DateTime.now().toIso8601String(),
              'reviewedBy': reviewerUid,
              if (reviewerName != null) 'reviewedByName': reviewerName,
              if (docReason != null) 'doctorReason': docReason,
              if (docReason != null && newStatus == 'rejected') 'rejectionReason': docReason,
            });
          await box.put(docId, updated);
        }
        if (Hive.isBoxOpen(LocalStorageService.restockRequestsBox)) {
          final box = Hive.box(LocalStorageService.restockRequestsBox);
          final updated = Map<String, dynamic>.from(data)
            ..addAll({
              'status':     newStatus,
              'reviewedAt': DateTime.now().toIso8601String(),
              'reviewedBy': reviewerUid,
              if (reviewerName != null) 'reviewedByName': reviewerName,
              if (docReason != null) 'doctorReason': docReason,
              if (docReason != null && newStatus == 'rejected') 'rejectionReason': docReason,
            });
          await box.put(docId, updated);
        }

        // A LAN desk does not upload: the server does, once, from request_rejected.
        final uploadsHere = !LanFirestoreGate.isLanDesk;
        // The other desks first (see the approval above).
        try {
          RealtimeManager().sendMessage({
            'event_type': 'request_rejected',
            'branchId': targetBranch,
            'requestId': docId,
            'id': docId,
            'docId': docId,
            'status': newStatus,
            'collection': collection,
            'reviewedAt': DateTime.now().toIso8601String(),
            'reviewedBy': reviewerUid,
            if (reviewerName != null) 'reviewedByName': reviewerName,
            if (docReason != null) 'doctorReason': docReason,
            if (docReason != null && newStatus == 'rejected') 'rejectionReason': docReason,
          });
        } catch (e) {
          debugPrint('[RequestPage] Failed to broadcast request_rejected: $e');
        }

        // Offline sync queue so the rejection is persisted (not on a LAN desk, see above)
        if (uploadsHere) await LocalStorageService.enqueueSync({
          'type': 'update_request_status',
          'requestId': docId,
          'id': docId,
          'status': newStatus,
          'requestStatus': newStatus, // enqueueSync overwrites 'status' with the queue state
          'collection': collection,
          'branchId': targetBranch,
          if (_cloudBranchOf[docId] != null) 'cloudBranch': _cloudBranchOf[docId],
          'reviewedAt': DateTime.now().toIso8601String(),
          'reviewedBy': reviewerUid,
          if (reviewerName != null) 'reviewedByName': reviewerName,
          if (docReason != null) 'doctorReason': docReason,
          if (docReason != null && newStatus == 'rejected') 'rejectionReason': docReason,
        });

        // Only the branch doc the request lives in (writing to every alias made empty docs).
        final candidateBranches = {_cloudBranchOf[docId] ?? targetBranch};
        for (final bId in uploadsHere ? candidateBranches : const <String>{}) {
          try {
            final targetRef = CloudDb.instance
                .collection('branches')
                .doc(bId)
                .collection(collection)
                .doc(docId);

            unawaited(_bestEffort(targetRef.set({
              'status':     newStatus,
              'reviewedAt': FieldValue.serverTimestamp(),
              'reviewedBy': reviewerUid,
              if (reviewerName != null) 'reviewedByName': reviewerName,
              if (docReason != null) 'doctorReason': docReason,
              if (docReason != null && newStatus == 'rejected') 'rejectionReason': docReason,
            }, SetOptions(merge: true))));
          } catch (e) {
            debugPrint('[RequestPage] Firestore direct rejection update failed for $bId: $e');
          }
        }
      }

      // ✅ FIX: Use microtask so the Firestore stream has one event-loop turn
      // to re-emit the updated document before we force a rebuild. Without
      // this the card still briefly shows the old status after approval.
      if (mounted) {
        Future.microtask(() {
          if (mounted) setState(() {});
        });
      }

      AppToast.showSnackBar(context, SnackBar(
        content: Text("Request ${newStatus.toUpperCase()}"),
        backgroundColor: !context.mounted
            ? null
            : (newStatus == 'approved' ? context.comfort.success : context.comfort.danger),
      ));
    } catch (e, stack) {
      debugPrint('❌ _updateStatus error: $e');
      debugPrint(stack.toString());
      AppToast.showSnackBar(context, 
          SnackBar(
              // A rule's own sentence (StateError) is shown as it is, without "Bad state:".
              content: Text(e is StateError
                  ? "Not approved: ${e.message}"
                  : (e is String ? "Not approved: $e" : "Error: $e")),
              duration: const Duration(seconds: 8),
              backgroundColor: context.mounted ? context.comfort.danger : null));
    }
  }

  Future<void> _handleAddStock(List<Map<String, dynamic>> items, {required String branch, String? campId, String? requestId}) async {
    debugPrint('handleAddStock started with ${items.length} items (Target Camp: $campId)');

    if (items.isEmpty) {
      debugPrint('handleAddStock: items list is empty - returning');
      return;
    }

    final branchRef = FirebaseFirestore.instance
        .collection('branches')
        .doc(branch);
    // Dispensary stock goes through the stock book below (the camp's own pool); only the
    // warehouse record is written here.
    final warehouse  = branchRef.collection('warehouse');
    final batch      = FirebaseFirestore.instance.batch();

    int operationCount = 0;

    for (final item in items) {
      final name = item['name']?.toString().trim();
      final type = item['type']?.toString().trim();

      if (name == null || name.isEmpty || type == null || type.isEmpty) {
        debugPrint('Skipping item: missing name or type');
        continue;
      }

      final formula        = (item['formula'] ?? '').toString().trim();
      final formulaLower   = formula.toLowerCase();
      final classification = item['classification']?.toString() ?? '';
      final dose           = item['dose']?.toString() ?? '';
      final distilledWater = (item['distilledWater'] as num?)?.toInt();
      final drops          = (item['drops']          as num?)?.toInt();

      final qty   = _safeInt(item['quantity']);
      final price = _safeInt(item['price']);
      final expiry = item['expiryDate']?.toString() ?? '';

      if (qty <= 0) {
        debugPrint('Skipping item "$name" - quantity <= 0');
        continue;
      }

      final nameLower    = name.toLowerCase();
      final variantForId = type == 'Nebulization'
          ? 'neb${distilledWater ?? 0}-${drops ?? 0}'
          : dose;

      final warehouseId = RequestUtils.generateDocId(
        name, type, variantForId, expiry,
        distilledWater: distilledWater, drops: drops, campId: campId,
        expiryAsWritten: true, // old cloud 'warehouse' documents keep their ids
      );

      // The stock itself goes through the stock book below. The old cloud 'warehouse' record
      // needs a read; with no cloud (LAN desk, offline) it is left out. It used to hold the
      // approval for 5 s and then fail it.
      bool? inWarehouse;
      if (!LanFirestoreGate.isLanDesk && NetworkHealthService().isStableOnline) {
        try {
          inWarehouse = (await warehouse.doc(warehouseId).get().timeout(const Duration(seconds: 2))).exists;
        } catch (e, st) { logQuiet(e, st, 'request#warehouse'); }
      }

      final barcode = (item['barcode'] ?? item['rollNo'] ?? '').toString().trim();
      final itemCode = (item['code'] ?? item['itemCode'] ?? '').toString().trim();
      final packBarcode = (item['packBarcode'] ?? '').toString().trim();

      final commonFields = <String, dynamic>{
        'name':           name,
        'name_lower':     nameLower,
        'formula':        formula,
        'formula_lower':  formulaLower,
        'classification': classification,
        'type':           type,
        'price':          price,
        'quantity':       qty,
        'expiryDate':     expiry,
        if (barcode.isNotEmpty) 'barcode': barcode,
        if (barcode.isNotEmpty) 'rollNo': barcode,
        if (itemCode.isNotEmpty) 'code': itemCode,
        if (itemCode.isNotEmpty) 'itemCode': itemCode,
        if (packBarcode.isNotEmpty) 'packBarcode': packBarcode,
        if (campId != null && campId.isNotEmpty) 'dispensaryId': campId,
        if (campId != null && campId.isNotEmpty) 'dispensaryTag': CampSessionService.getDispensaryKeyword(campId),
      };

      final Map<String, dynamic> fullWarehouseData = Map.from(commonFields);
      if (type == 'Nebulization') {
        fullWarehouseData['distilledWater'] = distilledWater ?? 0;
        fullWarehouseData['drops']          = drops ?? 0;
      } else {
        fullWarehouseData['dose'] = dose;
      }

      if (inWarehouse == null) {
        debugPrint('warehouse record not read; left out for $warehouseId');
      } else if (inWarehouse) {
        batch.update(warehouse.doc(warehouseId), {
          // Increment: "read, then write read+qty" lost any change made in between.
          'quantity':      FieldValue.increment(qty),
          'formula':       formula,
          'formula_lower': formulaLower,
        });
      } else {
        fullWarehouseData['addedAt'] = FieldValue.serverTimestamp();
        batch.set(warehouse.doc(warehouseId), fullWarehouseData);
      }

      // Stock book: the batch in this camp's pool gets "+qty" as ONE movement whose id comes
      // from the request, so approving it twice (or on two PCs) adds the stock once. The
      // record itself only gets details; a quantity is never written as a figure. (This used
      // to write into the branch-wide 'inventory' collection even for a branch with camps.)
      final addPool = StockPool.of(branch, campId,
          fallbackCamp: CampSessionService.getActiveCamp(branch));
      if (addPool == null) {
        debugPrint('Skipping item "$name" - no camp/pool for this branch');
        continue;
      }
      final details = Map<String, dynamic>.from(commonFields)..remove('quantity');
      if (type == 'Nebulization') {
        details['distilledWater'] = distilledWater ?? 0;
        details['drops']          = drops ?? 0;
      } else {
        details['dose'] = dose;
      }
      final newBatchId = RequestUtils.generateDocId(
        name, type, variantForId, expiry,
        distilledWater: distilledWater, drops: drops, campId: campId,
      );
      // An existing batch of the same medicine, strength and expiry in this pool, if any.
      var targetId = newBatchId;
      for (final b in StockLedger.items(pool: addPool.key)) {
        final sameName = (b['name'] ?? '').toString().toLowerCase().trim() == nameLower.trim();
        final sameType = (b['type'] ?? '').toString() == type;
        final sameDose = type == 'Nebulization' || dose.isEmpty || (b['dose'] ?? '').toString() == dose;
        // By expiry MONTH, however each side wrote it ("2027-08-01" = "08-2027" = "01-08-2027").
        final sameExpiry = expiry.isEmpty || ExpiryFormat.sameMonth(b['expiryDate'], expiry);
        if (sameName && sameType && sameDose && sameExpiry) {
          targetId = (b['medicineId'] ?? b['id']).toString();
          break;
        }
      }
      await StockActions.restock(
        addPool,
        targetId,
        qty.toDouble(),
        details: details,
        ref: 'approved request',
        opKey: 'req-${requestId ?? DateTime.now().microsecondsSinceEpoch}-$targetId',
      );

      operationCount++;
    }

    if (operationCount == 0) {
      debugPrint('No valid operations to commit');
      return;
    }

    debugPrint('Committing batch with $operationCount operations...');
    unawaited(_bestEffort(batch.commit(), 'add_stock commit'));
    debugPrint('add_stock applied locally; cloud commit queued');
  }

  /// Returns the names of items NOT applied because the batch they edit no longer exists
  /// here (already changed, removed, or the edit approved on another PC). Such an edit used
  /// to open a new EMPTY batch under the new details (e.g. "Multivitamin 300 mg 06-2029 · 0").
  Future<List<String>> _handleEditMedicine(
      List<Map<String, dynamic>> items, String reviewerUid, String? reviewerName,
      {required String branch, String? campId, String? requestId, Object? originalQty}) async {
    final skipped = <String>[];
    if (items.isEmpty) return skipped;

    for (final item in items) {
      final oldId = item['oldId']?.toString();
      if (oldId == null) continue;

      var name             = item['name']?.toString() ?? '';
      var type             = item['type']?.toString() ?? '';
      var formula          = (item['formula'] ?? item['name'] ?? '').toString().trim();
      var dose             = item['dose']?.toString() ?? '';
      final qty            = _safeInt(item['quantity']);
      final price          = _safeInt(item['price']);
      final expiry         = item['expiryDate']?.toString() ?? '';
      final classification = item['classification']?.toString() ?? '';
      final distilledWater = (item['distilledWater'] as num?)?.toInt();
      final drops          = (item['drops']          as num?)?.toInt();

      String? realCamp(Object? c) {
        final s = (c ?? '').toString().trim();
        final l = s.toLowerCase();
        return (s.isEmpty || l == 'null' || l == 'undefined') ? null : s;
      }
      final effCamp = realCamp(campId) ?? realCamp(item['campId'] ?? item['dispensaryId']);

      var barcode = (item['barcode'] ?? item['rollNo'] ?? '').toString().trim();
      var itemCode = (item['code'] ?? item['itemCode'] ?? '').toString().trim();
      var packBarcode = (item['packBarcode'] ?? '').toString().trim();

      String cleanDocId(dynamic raw) {
        final s = (raw ?? '').toString().trim();
        return s.startsWith('stock:') ? s.substring(6) : s;
      }
      var cleanOldId = cleanDocId(oldId);

      final editPool = StockPool.of(branch, effCamp,
          fallbackCamp: CampSessionService.getActiveCamp(branch));
      if (editPool == null) continue;

      // The batch being edited must still exist here. Old ids may carry a "null--" camp
      // prefix that the stored batch does not have. When this PC holds no batches of the
      // pool at all it cannot tell, and the edit goes ahead as before.
      if (cleanOldId.isNotEmpty) {
        final live = editBatchStillExists(
          cleanOldId,
          exists: (id) {
            final it = StockLedger.item(editPool.key, id);
            return it != null && it['deleted'] != true;
          },
          poolHasBatches: StockLedger.items(pool: editPool.key).isNotEmpty,
        );
        if (live == null) {
          skipped.add(name.isEmpty ? cleanOldId : name);
          continue;
        }
        cleanOldId = live;
      }

      // An edit request changes only quantity and expiry (user, 2026-11-21 / 2026-12-05):
      // name, formula, form, strength and codes always come from the batch itself, whatever
      // the request carries (it still carries them, so older builds can approve it).
      final liveItem = cleanOldId.isEmpty ? null : StockLedger.item(editPool.key, cleanOldId);
      if (liveItem != null) {
        String keep(Object? v, String fallback) {
          final s = (v ?? '').toString().trim();
          return s.isEmpty ? fallback : s;
        }
        name = keep(liveItem['name'], name);
        formula = keep(liveItem['formula'], name);
        type = keep(liveItem['type'], type);
        dose = (liveItem['dose'] ?? '').toString();
        itemCode = keep(liveItem['code'] ?? liveItem['itemCode'], itemCode);
        barcode = keep(liveItem['barcode'] ?? liveItem['rollNo'], barcode);
        packBarcode = keep(liveItem['packBarcode'], packBarcode);
      }

      final newData = <String, dynamic>{
        'name':           name,
        'name_lower':     name.toLowerCase(),
        'formula':        formula,
        'formula_lower':  formula.toLowerCase(),
        'type':           type,
        'dose':           type == 'Nebulization' ? '' : dose,
        'quantity':       qty,
        'price':          price,
        'expiryDate':     expiry,
        if (itemCode.isNotEmpty) 'code': itemCode,
        if (itemCode.isNotEmpty) 'itemCode': itemCode,
        if (barcode.isNotEmpty) 'barcode': barcode,
        if (barcode.isNotEmpty) 'rollNo': barcode,
        if (packBarcode.isNotEmpty) 'packBarcode': packBarcode,
        'classification': classification,
        'approvedBy':     reviewerUid,
        'approvedByName': reviewerName ?? 'Supervisor',
        'updatedAt':      FieldValue.serverTimestamp(),
        if (effCamp != null && effCamp.isNotEmpty) 'dispensaryId': effCamp,
        if (effCamp != null && effCamp.isNotEmpty) 'dispensaryTag': CampSessionService.getDispensaryKeyword(effCamp),
      };
      if (type == 'Nebulization') {
        newData['distilledWater'] = distilledWater ?? 0;
        newData['drops']          = drops ?? 0;
      }

      var newId = RequestUtils.generateDocId(
        name, type, type == 'Nebulization' ? '' : dose, expiry,
        distilledWater: distilledWater, drops: drops, campId: effCamp,
      );

      // Stock book: details are saved without quantity; a changed quantity is recorded as the
      // difference from what this PC shows (so dispenses made meanwhile on other PCs are kept).
      // Same medicine (name / form / strength): keep the batch id; quantity, expiry and
      // details are saved on it. The rebuilt id (camp, expiry in it) replaced the batch.
      if (cleanOldId.isNotEmpty &&
          RequestApprovalRules.editKeepsBatchId(liveItem,
              name: name, type: type, dose: type == 'Nebulization' ? '' : dose)) {
        newId = cleanOldId;
      }
      final details = Map<String, dynamic>.from(newData)
        ..remove('quantity')
        ..remove('updatedAt');
      // Approval adds / takes off the difference asked for (user, 2026-12-11: no overwrites), the same
      // as Med Inventory's own approve. Only when the request changed the quantity: an
      // expiry-only edit leaves the shelf figure alone. Once per request (two PCs approving
      // move stock once).
      final o = originalQty is num
          ? originalQty.toDouble()
          : double.tryParse(originalQty?.toString() ?? '');
      final qtyChanged = o == null || o != qty.toDouble();
      if (cleanOldId.isNotEmpty && cleanOldId == newId) {
        await StockActions.saveDetails(editPool, newId, details);
        if (qtyChanged) {
          await StockActions.setApprovedQuantity(editPool, newId, qty.toDouble(),
              requestId: requestId, name: name, reason: 'edit approved', askedFrom: o);
        }
      } else {
        // New batch id: approved figure, or the old batch's stock as it is now when the
        // request did not change the quantity.
        // No overwrite (2026-12-11): the old batch's stock now, plus / minus the difference
        // the requester asked for.
        double carry = qty.toDouble();
        final oldItem = cleanOldId.isEmpty ? null : StockLedger.item(editPool.key, cleanOldId);
        if (oldItem != null) {
          final nowQty = StockReader.qty(oldItem);
          carry = !qtyChanged ? nowQty : (o != null ? nowQty + (qty - o) : qty.toDouble());
          if (carry < 0) carry = 0;
        }
        if (cleanOldId.isNotEmpty) await StockActions.deleteBatch(editPool, cleanOldId);
        await StockActions.addBatch(editPool, newId, details,
            initialQty: carry, ref: 'edit approved',
            opKey: 'edit-${requestId ?? ''}-$cleanOldId-$newId');
      }

      // Add to log (local + LAN + cloud once by id)
      unawaited(StockLog.record({
        'id': 'log_edit_${requestId ?? DateTime.now().millisecondsSinceEpoch}_$newId',
        'action': 'medicine_edited',
        'medicineName': name,
        'medicineType': type,
        'dose': dose,
        'oldId': oldId,
        'newId': newId,
        'medicineId': newId,
        'pool': editPool.key,
        'approvedRequestId': requestId,
        'performedBy': reviewerUid,
        'performedByName': reviewerName ?? 'Supervisor',
        'branchId': branch,
        if (campId != null) 'dispensaryId': campId,
      }));
    }
    return skipped;
  }

  Future<void> _handleDeleteMedicine(
      List<Map<String, dynamic>> items,
      {required String branch, String? campId, String requestId = '', String reason = '',
      Map? request, String? approvedBy}) async {
    if (items.isEmpty) return;

    for (final item in items) {
      final name = item['name']?.toString();
      final type = item['type']?.toString();
      if (name == null || type == null) continue;
      final dose           = item['dose']?.toString() ?? '';
      final expiry         = item['expiryDate']?.toString() ?? '';
      final distilledWater = (item['distilledWater'] as num?)?.toInt();
      final drops          = (item['drops']          as num?)?.toInt();

      // The batch the requester picked. Rebuilding the id from name/expiry/camp missed it
      // whenever the stored id was made differently (camp, expiry format).
      final id = RequestApprovalRules.deleteBatchIdOf(item) ??
          RequestUtils.generateDocId(
            name, type, dose, expiry,
            distilledWater: distilledWater, drops: drops, campId: campId,
            expiryAsWritten: true, // an old request without the batch id: the id as it was built then
          );
      // Hidden everywhere (this PC, LAN, cloud) through the stock book; history is kept.
      final delPool = StockPool.of(branch, campId,
          fallbackCamp: CampSessionService.getActiveCamp(branch));
      if (delPool != null) {
        // Units still in the batch leave as "Batch deleted" first, so reports show where they
        // went. Only this pool's stock changes; the master proforma is never touched.
        // Archive delete (2026-12-12): what happened to the units left is the requester's answer.
        final fate = StockDeleteArchive.fateOf(request, item);
        await StockDeleteArchive.deleteBatch(delPool, id,
            requestId: requestId.isEmpty ? 'del_$id' : requestId,
            reason: (item['reason'] ?? reason).toString(),
            fate: fate?.fate, fateNote: fate?.note ?? '',
            askedBy: (request?['requestedByName'] ?? request?['requesterName'] ?? '').toString(),
            approvedBy: approvedBy);
        unawaited(StockLog.record({
          'id': 'log_del_${delPool.key.replaceAll('/', '_')}_$id',
          'action': 'remove_medicine',
          'medicineName': name,
          'medicineType': type,
          'dose': dose,
          'expiryDate': expiry,
          'medicineId': id,
          'pool': delPool.key,
          'reason': (item['reason'] ?? 'approved delete request').toString(),
          'branchId': branch,
          if (campId != null) 'dispensaryId': campId,
        }));
      }
    }
  }

  Future<void> _handleChangePrescription(Map<String, dynamic> data,
      List<Map<String, dynamic>> items, {required String branch}) async {
    final patientId = data['patientId']?.toString();
    if (patientId == null) return;

    // Never waited for: on a LAN desk the cloud link is off and this never answers.
    unawaited(_bestEffort(FirebaseFirestore.instance
        .collection('branches')
        .doc(branch)
        .collection('patients')
        .doc(patientId)
        .update({'prescription': items}), 'prescription update'));
  }

  Future<void> _showEditItemDialog(
      String requestId, int itemIndex, Map<String, dynamic> item) async {
    final status = ((await _requestForDraft(requestId))?['status'] ?? '').toString().toLowerCase().trim();
    if (!mounted) return;
    if (status != 'pending') {
      AppToast.showSnackBar(context, SnackBar(
          content: Text('Cannot edit — request is not pending'),
          backgroundColor: mounted ? context.comfort.warning : null));
      return;
    }

    final nameCtrl  = TextEditingController(text: item['name']?.toString() ?? '');
    final qtyCtrl   = TextEditingController(
        text: (item['quantity'] ?? 0).toString());
    final priceCtrl = TextEditingController(
        text: (item['price'] ?? 0).toString());
    DateTime? pickedDate =
        _tryParseDateString(item['expiryDate']?.toString() ?? '');
    String expiryStr = pickedDate != null
        ? DateFormat('dd-MM-yyyy').format(pickedDate)
        : (item['expiryDate']?.toString() ?? '');

    await showDialog(
      context: context,
      builder: (context) =>
          StatefulBuilder(builder: (context, setState) {
        Future<void> pickDate() async {
          final d = await showGmwfDatePicker(
            context: context,
            initialDate: pickedDate ?? DateTime.now(),
            firstDate: DateTime(2000),
            lastDate: DateTime(2100),
          );
          if (d != null) {
            setState(() {
              pickedDate  = d;
              expiryStr   = DateFormat('dd-MM-yyyy').format(d);
            });
          }
        }

        final c = context.comfort;
        return _erpDialog(
          context,
          icon: Icons.medication,
          tone: c.brand,
          title: 'Edit Item',
          maxWidth: 460,
          body: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: nameCtrl,
                style: GText.body2(c.textPrimary),
                decoration: InputDecoration(
                  labelText: 'Name',
                  prefixIcon: Icon(Icons.medication, size: 18, color: c.textMuted),
                ),
              ),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: qtyCtrl,
                    keyboardType: TextInputType.number,
                    style: GText.body2(c.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Quantity',
                      prefixIcon: Icon(Icons.inventory, size: 18, color: c.textMuted),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: priceCtrl,
                    keyboardType: TextInputType.number,
                    style: GText.body2(c.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Price (PKR)',
                      prefixIcon: Icon(Icons.attach_money, size: 18, color: c.textMuted),
                    ),
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: TextField(
                    readOnly: true,
                    controller:
                        TextEditingController(text: expiryStr),
                    style: GText.body2(c.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Expiry',
                      prefixIcon: Icon(Icons.calendar_month, size: 18, color: c.textMuted),
                    ),
                  ),
                ),
                IconButton(
                    tooltip: 'Pick date',
                    onPressed: pickDate,
                    icon: Icon(Icons.calendar_today, size: 18, color: c.brand)),
              ]),
            ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text("Cancel")),
            FilledButton(
              onPressed: () async {
                final newName  = nameCtrl.text.trim();
                final newQty   = int.tryParse(qtyCtrl.text.trim()) ?? 0;
                final newPrice =
                    int.tryParse(priceCtrl.text.trim()) ?? 0;

                if (newName.isEmpty || newQty <= 0) {
                  AppToast.showSnackBar(context, 
                      const SnackBar(content: Text('Invalid input')));
                  return;
                }

                final updatedItem = Map<String, dynamic>.from(item);
                updatedItem['name']       = newName;
                updatedItem['quantity']   = newQty;
                updatedItem['price']      = newPrice;
                updatedItem['expiryDate'] = ExpiryFormat.storedOrAsWritten(expiryStr);

                await _editItemInRequestAsDraft(
                    requestId, itemIndex, updatedItem);
                Navigator.pop(context);
                AppToast.showSnackBar(context, 
                    const SnackBar(
                        content: Text('Item updated in draft')));
              },
              child: Text("Save",
                  style: TextStyle(color: context.comfort.onBrand)),
            ),
          ],
        );
      }),
    );
  }

  DocumentReference<Map<String, dynamic>> _draftRef(String requestId) => FirebaseFirestore.instance
      .collection('branches')
      .doc(_cloudBranchOf[requestId] ?? widget.branchId)
      .collection('edit_requests')
      .doc(requestId);

  /// This PC's copy of a request; the cloud (3 s) only when it is not here. The cloud was
  /// waited for with no limit, and a LAN desk's cloud link is off, so the window never opened.
  Future<Map<String, dynamic>?> _requestForDraft(String requestId) async {
    if (Hive.isBoxOpen('local_edit_requests')) {
      final v = Hive.box('local_edit_requests').get(requestId);
      if (v is Map) return Map<String, dynamic>.from(v);
    }
    if (LanFirestoreGate.isLanDesk) return null;
    try {
      return (await _draftRef(requestId).get().timeout(const Duration(seconds: 3))).data();
    } catch (e, st) {
      logQuiet(e, st, 'request#draft');
      return null;
    }
  }

  Future<void> _editItemInRequestAsDraft(
      String requestId, int itemIndex, Map<String, dynamic> newItem) async {
    final data = await _requestForDraft(requestId);
    if (data == null) return;
    if ((data['status'] ?? '').toString().toLowerCase().trim() != 'pending') return;

    final originalItems = _safeItemList(data['items']);
    var draftItems      = _safeItemList(data['draftItems']).isNotEmpty
        ? _safeItemList(data['draftItems'])
        : originalItems
            .map((e) => Map<String, dynamic>.from(e))
            .toList();

    if (itemIndex >= 0 && itemIndex < draftItems.length) {
      draftItems[itemIndex] = newItem;
    }

    if (Hive.isBoxOpen('local_edit_requests')) {
      final box = Hive.box('local_edit_requests');
      final v = box.get(requestId);
      if (v is Map) await box.put(requestId, {...Map<String, dynamic>.from(v), 'draftItems': draftItems});
    }
    if (LanFirestoreGate.isLanDesk) return;
    unawaited(_bestEffort(_draftRef(requestId).update({
      'draftItems':   draftItems,
      'lastEditedAt': FieldValue.serverTimestamp(),
      'lastEditedBy': FirebaseAuth.instance.currentUser?.uid,
    }), 'draft items'));
  }
}
