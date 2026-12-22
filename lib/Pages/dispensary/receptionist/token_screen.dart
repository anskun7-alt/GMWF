// lib/pages/dispensary/receptionist/token_screen.dart

import 'package:gmwf/utils/dispose_after_close.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/widgets/gmwf_notify.dart';
import 'package:gmwf/services/cloud/cloud_db.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/services/cloud/lan_firestore_gate.dart';
import 'package:gmwf/services/quota_service.dart';
import 'package:gmwf/utils/perf_trace.dart';
import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/design/components/flushbar_compat.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/today_tokens_cache.dart';
import 'package:gmwf/services/patient_record_rules.dart';
import 'package:gmwf/services/family_name_rules.dart';
import 'package:gmwf/services/branch_desk_settings.dart';
import 'package:gmwf/services/vitals_temp_unit.dart';
import 'package:gmwf/services/vitals/sugar_rules.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf/services/camp_session_service.dart';
import 'package:gmwf/services/network_health_service.dart';
import 'package:gmwf/services/sync_service.dart';
import 'package:gmwf/realtime/realtime_manager.dart';
import 'package:gmwf/realtime/realtime_events.dart';
import 'package:gmwf/widgets/patient_audit_history_dialog.dart';
import 'package:gmwf/utils/formatters.dart';
import 'package:gmwf/services/staff_patient_link_service.dart';
import 'package:gmwf/services/cloud_messaging_service.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/utils/branch_labels.dart';
import 'package:gmwf/services/injection_visit.dart';
import 'package:gmwf/services/token_exception_rules.dart';
import 'package:gmwf/pages/dispensary/widgets/injection_visit_note.dart';
import 'package:gmwf/pages/dispensary/widgets/emergency_visit_dialog.dart';
import 'package:gmwf/services/family_fix.dart';
import 'package:gmwf/services/family_spouse.dart';
import 'package:gmwf/services/family_tree.dart';
import 'package:gmwf/pages/dispensary/receptionist/family_tree_view.dart';
import 'package:gmwf/widgets/gmwf_menu_button.dart';
import 'package:gmwf/services/spouse_child_match.dart';
import 'package:gmwf/pages/dispensary/widgets/family_fix_dialog.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';

class TokenScreen extends StatefulWidget {
  final String branchId;
  final String receptionistId;
  final String receptionistName;
  final String? dispensaryId;
  final Function(String cnic)? onPatientNotFound;
  final String? initialCnic;
  final String? targetPatientId;
  final bool isCompactHybrid;

  const TokenScreen({
    super.key,
    required this.branchId,
    required this.receptionistId,
    required this.receptionistName,
    this.dispensaryId,
    this.onPatientNotFound,
    this.initialCnic,
    this.targetPatientId,
    this.isCompactHybrid = false,
  });

  @override
  State<TokenScreen> createState() => TokenScreenState(); // PUBLIC
}

// FIX: PUBLIC (was _TokenScreenState)
class TokenScreenState extends State<TokenScreen> with WidgetsBindingObserver {
  final TextEditingController cnicController = TextEditingController();
  final FocusNode _cnicFocusNode = FocusNode();
  bool _isLoading    = false;
  bool _isRefreshing = false;
  String? _nextSerial;
  Map<String, dynamic>? _patientData;
  List<Map<String, dynamic>> _patientsList = [];
  bool _hasTokenToday    = false;
  // ignore: unused_field
  String? _guardianCnic;
  // ignore: unused_field
  Map<String, dynamic>? _guardianPatient;
  String? _errorMessage;
  Map<String, dynamic>? _medicineRestriction;
  bool _isExceptionPending = false;
  /// The token exception asked for the patient on screen, until it is decided.
  String? _exceptionRequestId;
  Timer? _relistTimer;
  bool _isVitalsDialogOpen = false;

  StreamSubscription<Map<String, dynamic>>? _realtimeSub;
  
  // ─── HANG FIX: Debounce setState ──────────────────────────────────────
  Timer? _debounceListenerTimer;
  Timer? _searchDebounceTimer;

  bool get _isVitalsTokenAllowed => BranchDeskSettings.isVitalsTokenAllowed(widget.branchId);

  void _onBranchSettingsChanged() {
    if (mounted) setState(() {});
  }

  String? _capturedDispensaryId;

  /// Computes the active dispensary/camp ID from current session state.
  /// Called explicitly at well-defined moments (screen init, patient
  /// selection, in-tab camp switch) and cached into [_capturedDispensaryId]
  /// — NOT called fresh on every rebuild/save, so a camp switch in another
  /// tab of the hybrid screen can't retroactively change the camp an
  /// in-progress token issuance is attributed to.
  String? _computeInitialDispensaryId() {
    if (!CampSessionService.hasCampsForBranch(widget.branchId)) return null;
    final active = CampSessionService.getActiveCamp(widget.branchId);
    if (active != null && active.isNotEmpty) return active;
    if (widget.dispensaryId != null && widget.dispensaryId!.trim().isNotEmpty) {
      return widget.dispensaryId!.trim().toLowerCase();
    }
    return null;
  }

  void _onActiveCampChanged() {
    if (!mounted) return;
    final active = CampSessionService.getActiveCamp(widget.branchId);
    if (active != null && active.isNotEmpty && active != _capturedDispensaryId) {
      setState(() {
        _capturedDispensaryId = active;
      });
      _estimateNextSerial();
    }
  }

  void updateDispensaryId(String campId) {
    if (_capturedDispensaryId != campId) {
      if (mounted) {
        setState(() {
          _capturedDispensaryId = campId;
        });
        _estimateNextSerial();
      }
    }
  }

  bool get _isKarachi => BranchLabels.isKarachiBranch(widget.branchId);

  @override
  void initState() {
    super.initState();
    debugPrint("[Lifecycle] TokenScreen initState");
    WidgetsBinding.instance.addObserver(this);
    LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    LocalStorageService.ensureBoxOpen(LocalStorageService.entriesBox);
    _capturedDispensaryId = PerfTrace.measure('TokenScreen.initState: _computeInitialDispensaryId', _computeInitialDispensaryId);
    CampSessionService.activeCampNotifier.addListener(_onActiveCampChanged);
    // Dual-token switch changed (HQ Manager screen): show / hide the vitals token button now.
    BranchDeskSettings.revision.addListener(_onBranchSettingsChanged);
    PerfTrace.measureAsync('TokenScreen.initState: _estimateNextSerial', _estimateNextSerial);

    // Background CNIC standardization & deduplication check for active branch
    Future.microtask(() {
      LocalStorageService.standardizeAndDeduplicateAllPatients(
        branchId: widget.branchId,
        processRemote: false,
      );
    });

    if (widget.targetPatientId != null && widget.targetPatientId!.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        selectPatientDirectly(widget.targetPatientId!, cnicFallback: widget.initialCnic);
      });
    } else if (widget.initialCnic != null && widget.initialCnic!.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        focusAndFillCnic(widget.initialCnic!);
      });
    }

    // ── Pure Hive & LAN Realtime Architecture (Zero Firestore Snapshot Listeners) ──
    _realtimeSub = RealtimeManager().messageStream.listen((event) async {
      final type = event['event_type'] as String?;
      final rawData = event['data'];
      final data = (rawData is Map) ? Map<String, dynamic>.from(rawData) : <String, dynamic>{};
      if (!mounted) return;
      final eventBranch = data['branchId']?.toString().toLowerCase().trim();
      final myBranch    = widget.branchId.toLowerCase().trim();
      if (eventBranch != null && eventBranch.isNotEmpty && eventBranch != myBranch &&
          !CampSessionService.areBranchesMatching(eventBranch, myBranch)) return;
      if (type == RealtimeEvents.saveEntry ||
          type == 'token_created' ||
          type == RealtimeEvents.savePrescription) {
        _instantRefresh();
      } else if (type == 'token_reversal_approved') {
        final tokenSerial = (data['tokenSerial'] ?? data['serial'] ?? data['tokenId'])?.toString();
        if (tokenSerial != null && tokenSerial.isNotEmpty) {
          await LocalStorageService.deleteLocalEntry(widget.branchId, tokenSerial);
        }
        _issuedTokenKeysThisSession.clear();
        if (_patientData != null) {
          final pId = _patientData!['patientId']?.toString();
          if (pId != null && pId.isNotEmpty) {
            _checkIfTokenStillExists(pId);
          }
          setState(() {
            _hasTokenToday = false;
          });
        }
        _instantRefresh();
      } else if (type == 'patient_edit_approved' ||
          type == RealtimeEvents.savePatient ||
          type == 'save_patient' ||
          type == 'delete_patient' ||
          type == 'migrate_patient_key') {
        final eventPid = (data['patientId'] ?? data['oldPatientId'] ?? '').toString().trim();
        final newPid = (data['newPatientId'] ?? data['changes']?['patientId'] ?? eventPid).toString().trim();
        // Already stored here: by the LAN router, or by the approval itself on this PC.
        if (mounted) {
          setState(() {
            if (_patientData != null) {
              final curPid = (_patientData!['patientId'] ?? _patientData!['id'] ?? '').toString().trim();
              if (curPid.isNotEmpty && (curPid == eventPid || curPid == newPid || eventPid.isEmpty)) {
                final fresh = (newPid.isNotEmpty ? LocalStorageService.getLocalPatient(newPid) : null) ??
                    LocalStorageService.getLocalPatient(curPid);
                if (fresh != null) {
                  _patientData = fresh;
                }
              }
            }
            for (int i = 0; i < _patientsList.length; i++) {
              final itemPid = (_patientsList[i]['patientId'] ?? _patientsList[i]['id'] ?? '').toString().trim();
              if (itemPid.isNotEmpty && (itemPid == eventPid || itemPid == newPid)) {
                final fresh = (newPid.isNotEmpty ? LocalStorageService.getLocalPatient(newPid) : null) ??
                    LocalStorageService.getLocalPatient(itemPid);
                if (fresh != null) {
                  _patientsList[i] = fresh;
                }
              }
            }
          });
          if (type == 'patient_edit_approved') {
            AppToast.showSnackBar(
              context,
              SnackBar(
                content: Text('✅ Patient edit request approved & applied!'),
                backgroundColor: context.comfort.success,
                duration: Duration(seconds: 3),
              ),
            );
          }
        }
        _relistShownFamily();
        _instantRefresh();
      } else if (type == 'request_approved' || type == 'request_rejected') {
        // A decision on something this desk asked for (family fix, token exception, edit...).
        final id = (data['requestId'] ?? event['requestId'] ?? '').toString();
        if (type == 'request_rejected' && id.isNotEmpty && id == _exceptionRequestId) {
          final reason = (data['rejectionReason'] ?? event['rejectionReason'] ?? '').toString().trim();
          setState(() {
            _exceptionRequestId = null;
            _isExceptionPending = false;
          });
          GmwfNotify.warn(context, reason.isEmpty
              ? 'The doctor rejected the token exception.'
              : 'The doctor rejected the token exception: $reason');
        }
        _relistShownFamily();
        _instantRefresh();
      } else if (type == RealtimeEvents.tokenExceptionApproved || type == 'restriction_removed') {
        final patientId = (data['patientId'] ?? data['id'])?.toString();
        final reason    = data['reason']?.toString() ?? 'Approved by Doctor';
        final approvedBy = (data['approvedBy'] ?? 'Doctor').toString();
        final requestId = data['requestId']?.toString();

        // Granted already (LAN router, or the approver on this PC), for its own day only: granting
        // again here turned a re-sent approval of an earlier day into one for today.

        // Match against current patient (either patientId or cleaned CNIC)
        final myPId       = _patientData?['patientId']?.toString();
        final myCleanCnic = _getRestrictionId(_patientData ?? {});

        final normPid = patientId?.replaceAll(LocalStorageService.nonIdChars, '').toLowerCase() ?? '';
        final normMyPid = myPId?.replaceAll(LocalStorageService.nonIdChars, '').toLowerCase() ?? '';
        final normMyClean = myCleanCnic.replaceAll(LocalStorageService.nonIdChars, '').toLowerCase();

        // The request this desk sent counts too: the block can sit on a relative's record, so the
        // approval names that record and not the patient on screen (it was ignored here).
        final isMyRequest = requestId != null && requestId.isNotEmpty && requestId == _exceptionRequestId;
        if (isMyRequest || (normPid.isNotEmpty && (normMyPid == normPid || normMyClean == normPid))) {
          _issuedTokenKeysThisSession.clear();
          setState(() {
            _exceptionRequestId = null;
            _hasTokenToday = false;
            _medicineRestriction = null;
            _isExceptionPending = false;
          });
          _instantRefresh();

          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              Flushbar(
                title: '✅ Token Exception Approved',
                message: 'Reason: $reason (Doctor: $approvedBy)',
                backgroundColor: context.comfort.success,
                duration: const Duration(seconds: 4),
                flushbarPosition: FlushbarPosition.TOP,
                margin: const EdgeInsets.all(12),
                borderRadius: BorderRadius.circular(12),
                icon: Icon(Icons.check_circle, color: context.comfort.onBrand),
              ).show(context);
            }
          });
        }
      }
    });
  }

  DateTime? _lastActiveTime;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _lastActiveTime = DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      _instantRefresh();
      final now = DateTime.now();
      if (_lastActiveTime == null || now.difference(_lastActiveTime!).inMinutes >= 10) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _showDispensarySafetyConfirmation();
          }
        });
      }
      _lastActiveTime = now;
    }
  }

  void _showDispensarySafetyConfirmation() {
    if (!CampSessionService.hasCampsForBranch(widget.branchId)) return;
    if (CampSessionService.isSingleContextUser(branchId: widget.branchId)) return;

    final activeCamp = _capturedDispensaryId;
    final label = activeCamp != null && activeCamp.isNotEmpty
        ? CampSessionService.getCampLabel(activeCamp)
        : 'General Branch';

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final c = ctx.comfort;
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header
                Container(
                  padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 20, 14),
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: c.brand.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(Icons.shield_outlined, color: c.brand, size: 18),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Dispensary Safety Check',
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1,
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary),
                        ),
                      ),
                    ],
                  ),
                ),
                // Body
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                  child: Text(
                    'You are issuing tokens for $label.\n\nIs this the correct active dispensary desk?',
                    style: TextStyle(fontSize: 15, color: c.textPrimary),
                  ),
                ),
                // Footer
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      OutlinedButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) _showCampSelector();
                          });
                        },
                        child: const Text('Switch Dispensary'),
                      ),
                      FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: c.brand, foregroundColor: c.onBrand),
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Confirm'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showCampSelector() {
    final options = CampSessionService.getAvailableCampOptions();
    if (options.length <= 1) return;

    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: ctx.comfort.border)),
                ),
                child: Text(
                  'Select Active Dispensary Desk',
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: ctx.comfort.textPrimary),
                ),
              ),
              ...options.map((c) => ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                    title: Text(c['label']!),
                    onTap: () async {
                      Navigator.pop(ctx);
                      await CampSessionService.setActiveCamp(c['id']!);
                      // Deliberate switch from this tab's own selector takes
                      // effect immediately in this tab.
                      _capturedDispensaryId = c['id'];
                      if (mounted) {
                        setState(() {});
                        _estimateNextSerial();
                      }
                    },
                  )),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    CampSessionService.activeCampNotifier.removeListener(_onActiveCampChanged);
    BranchDeskSettings.revision.removeListener(_onBranchSettingsChanged);
    _debounceListenerTimer?.cancel();  // ← HANG FIX: Clean up debounce timer
    _searchDebounceTimer?.cancel();
    _relistTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _realtimeSub?.cancel();
    cnicController.dispose();
    _cnicFocusNode.dispose();
    debugPrint("[Lifecycle] TokenScreen dispose");
    super.dispose();
  }
  
  // ─── HANG FIX: Debounce listener setState calls ────────────────────────
  void _debounceListenerSetState() {
    _debounceListenerTimer?.cancel();
    _debounceListenerTimer = Timer(const Duration(milliseconds: 50), () {
      if (mounted) {
        setState(() {
          _hasTokenToday = false;
          _medicineRestriction = null;
          _isExceptionPending = false;
        });
      }
    });
  }

  @override
  void didUpdateWidget(TokenScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Only react to a NEW target. Re-selecting whenever _patientData is null re-opened the
    // last registered patient on every parent rebuild (connection/sync status changes).
    if (widget.targetPatientId != null &&
        widget.targetPatientId!.isNotEmpty &&
        (widget.targetPatientId != oldWidget.targetPatientId ||
         widget.initialCnic != oldWidget.initialCnic)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _closeVitalsDialogForNewPatient();
        selectPatientDirectly(widget.targetPatientId!, cnicFallback: widget.initialCnic);
      });
    } else if (widget.initialCnic != null &&
        widget.initialCnic!.isNotEmpty &&
        widget.initialCnic != oldWidget.initialCnic) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _closeVitalsDialogForNewPatient();
        focusAndFillCnic(widget.initialCnic!);
      });
    }
  }

  // ── Queue-type resolver ────────────────────────────────────────────────────
  /// Canonical resolver — mirrors SyncService.resolveQueueType exactly.
  /// Input can be patient status ('Zakat', 'Non-Zakat', 'GMWF') or any variant.
  /// Strictly enforces Karachi policy: Non-Zakat / PKR 100 tokens are never allowed.
  String _resolveQueueType(String? rawStatus) {
    final s = (rawStatus ?? '').toLowerCase().trim();
    if (s.isEmpty) return 'zakat';
    if (s == 'non-zakat' || s == 'non zakat' || s == 'nonzakat' ||
        s == 'non_zakat' || s.startsWith('non')) {
      if (_isKarachi) {
        debugPrint('[TokenScreen] 🛡️ Blocked Non-Zakat for Karachi branch (${widget.branchId}) — forcing to zakat');
        return 'zakat';
      }
      return 'non-zakat';
    }
    if (s == 'gmwf' || s == 'gm wf' || s == 'gm-wf' || s == 'gm_wf') return 'gmwf';
    if (s == 'zakat') return 'zakat';
    debugPrint('[TokenScreen] ⚠️ Unknown patient status "$rawStatus" — defaulting to zakat');
    return 'zakat';
  }

  // ── Refresh ────────────────────────────────────────────────────────────────
  Future<void> _instantRefresh() async {
    // What this PC already holds, at once. It used to wait for two cloud reads first (up to
    // 3 s each), and every change that came in meanwhile was skipped.
    await _showStoredState();
    // On the LAN everything arrives through the server: no cloud read (both would return anyway).
    if (_isRefreshing || !mounted || RealtimeManager().hasServerLink) return;
    _isRefreshing = true;
    try {
      await LocalStorageService.downloadTodayTokens(widget.branchId).timeout(
        const Duration(seconds: 3),
        onTimeout: () => {},
      );
      // ── FIRESTORE FIX: always refresh restrictions on every update ────────
      await LocalStorageService.downloadMedicineRestrictions(widget.branchId).timeout(
        const Duration(seconds: 3),
        onTimeout: () => {},
      );
      await _showStoredState();
    } catch (e) {
      debugPrint('[TokenScreen] Instant refresh failed: $e');
    } finally {
      _isRefreshing = false;
    }
  }

  /// Token / medicine state of the patient on screen from this PC's own data.
  Future<void> _showStoredState() async {
    try {
      _estimateNextSerial();
      final patientId = _patientData?['patientId']?.toString();
      if (patientId != null) {
        final stillHas = await _tokenExistsToday(patientId);
        if (mounted && _patientData != null) {
          setState(() => _hasTokenToday = stillHas);
          _checkMedicineRestriction(_patientData!);
        }
      }
      if (mounted) setState(() {});
    } catch (e, st) { logQuiet(e, st, 'token_screen#stored-state'); }
  }

  /// The family on screen again after an approved change (a person added, moved or removed):
  /// one re-list per burst of messages. Nothing is picked or cleared.
  void _relistShownFamily() {
    if (_patientsList.isEmpty || (_relistTimer?.isActive ?? false)) return;
    _relistTimer = Timer(const Duration(milliseconds: 250), () {
      final query = cnicController.text.trim();
      if (!mounted || _isLoading || _patientsList.isEmpty || query.isEmpty) return;
      final fresh = _deduplicateAndHealPatientList(
          LocalStorageService.searchPatientsByCnicOrGuardian(query, branchId: widget.branchId));
      if (fresh.isNotEmpty) setState(() => _patientsList = fresh);
    });
  }

  Future<void> _checkIfTokenStillExists(String patientId) async {
    final stillHas = await _tokenExistsToday(patientId);
    if (mounted) setState(() => _hasTokenToday = stillHas);
    if (_patientData != null) _checkMedicineRestriction(_patientData!);
  }

  /// Checks restriction from local Hive (already refreshed from Firestore
  /// by the caller — _selectPatient or _instantRefresh).
  void _checkMedicineRestriction(Map<String, dynamic> patient) {
    if (!mounted) return;
    final rId = _getRestrictionId(patient);
    final pId = patient['patientId']?.toString() ?? patient['id']?.toString() ?? '';

    final shiftInfo = CampSessionService.resolveShiftAndDateKey(null, widget.branchId);
    if (LocalStorageService.hasApprovedTokenException(widget.branchId, rId, dateKey: shiftInfo.dateKey) ||
        LocalStorageService.hasApprovedTokenException(widget.branchId, pId, dateKey: shiftInfo.dateKey)) {
      setState(() {
        _medicineRestriction = null;
      });
      return;
    }

    // Individual-based check: uses patientId (CNIC for adults, CNIC_child_Name for kids, cross-linked with guardian/phone)
    final restriction = LocalStorageService.isPatientBlockedByMedicine(widget.branchId, rId, patient);

    setState(() {
      _medicineRestriction = restriction;
    });
  }

  String _getRestrictionId(Map<String, dynamic> p) {
    return LocalStorageService.resolveIndividualPatientId(p);
  }

  bool _isEntryFromToday(Map<dynamic, dynamic> e, {String? targetDateKey}) {
    final now = CampSessionService.getAuthoritativeTime();
    final todayDdMmYy = DateFormat('ddMMyy').format(now);
    final todayYmd = DateFormat('yyyy-MM-dd').format(now);
    final shiftDateKey = targetDateKey ?? CampSessionService.resolveShiftAndDateKey(now, widget.branchId).dateKey;

    final validDates = <String>{
      if (shiftDateKey.isNotEmpty) shiftDateKey.toLowerCase().trim(),
      todayDdMmYy.toLowerCase().trim(),
      todayYmd.toLowerCase().trim(),
    };

    final dk = (e['dateKey'] ?? e['date'] ?? '').toString().toLowerCase().trim();
    if (dk.isNotEmpty && validDates.contains(dk)) return true;

    final serial = (e['serial'] ?? '').toString().toLowerCase().trim();
    if (serial.isNotEmpty) {
      for (final vd in validDates) {
        if (vd.isNotEmpty && serial.startsWith(vd)) return true;
      }
    }

    final createdAt = (e['createdAt'] ?? e['timestamp'] ?? '').toString().trim();
    if (createdAt.isNotEmpty && createdAt.startsWith(todayYmd)) return true;

    return false;
  }

  /// [all] takes every unskipped token of this patient today (more than one after an exception).
  Map<String, dynamic>? _getPatientTodayToken(Map<String, dynamic> patient,
      {bool? isVitalsOnly, List<Map<String, dynamic>>? all}) {
    String norm(dynamic v) => (v ?? '').toString().toLowerCase().replaceAll(LocalStorageService.nonNameChars, '').trim();

    final pId = (patient['patientId'] ?? patient['id'] ?? '').toString().trim();
    final cleanId = pId.replaceAll(LocalStorageService.nonIdChars, '').toLowerCase();
    final resolvedPId = LocalStorageService.resolveIndividualPatientId(patient).trim();
    final cleanResolvedPId = resolvedPId.replaceAll(LocalStorageService.nonIdChars, '').toLowerCase();

    final pNameNorm = norm(LocalStorageService.resolveCanonicalPatientName(patient));
    final pCnicNorm = norm(patient['cnic'] ?? patient['patientCnic']);
    final pGuardNorm = norm(patient['guardianCnic']);
    final pPhoneNorm = norm(patient['phone'] ?? patient['contactPhone']);

    final isChild = LocalStorageService.isChildPatientRecord(patient);

    final shiftInfo = CampSessionService.resolveShiftAndDateKey(null, widget.branchId);
    final targetDate = shiftInfo.dateKey;

    final rId = _getRestrictionId(patient);
    final cleanRId = rId.replaceAll(LocalStorageService.nonIdChars, '').toLowerCase();

    // EXCEPTION PASS: If Doctor approved a token exception today, consider patient available
    if (LocalStorageService.hasApprovedTokenException(widget.branchId, pId, dateKey: targetDate) ||
        (cleanId.isNotEmpty && LocalStorageService.hasApprovedTokenException(widget.branchId, cleanId, dateKey: targetDate)) ||
        (cleanResolvedPId.isNotEmpty && LocalStorageService.hasApprovedTokenException(widget.branchId, cleanResolvedPId, dateKey: targetDate)) ||
        (resolvedPId.isNotEmpty && LocalStorageService.hasApprovedTokenException(widget.branchId, resolvedPId, dateKey: targetDate)) ||
        (cleanRId.isNotEmpty && LocalStorageService.hasApprovedTokenException(widget.branchId, cleanRId, dateKey: targetDate)) ||
        (rId.isNotEmpty && LocalStorageService.hasApprovedTokenException(widget.branchId, rId, dateKey: targetDate))) {
      return null;
    }

    // Tokens near today only (shared cache; the exact today check below is unchanged).
    // Was the whole history, up to 4× per patient check while building the buttons.
    final entries = TodayTokensCache.forBranch(widget.branchId);
    final matchingActive = <Map<String, dynamic>>[];
    final matchingSkipped = <Map<String, dynamic>>[];

    for (final e in entries) {
      if (!_isEntryFromToday(e, targetDateKey: targetDate)) continue;

      final status = (e['status'] ?? '').toString().toLowerCase().trim();
      if (status == 'deleted' || status == 'cancelled' || status == 'expired' || status == 'void') {
        continue;
      }

      final eIsVitals = e['isVitalsOnly'] == true ||
          e['vitalsOnly'] == true ||
          (e['visitReason']?.toString().toLowerCase().contains('vitals') == true);
      if (isVitalsOnly != null && eIsVitals != isVitalsOnly) {
        continue;
      }

      final eId = (e['patientId'] ?? e['id'] ?? '').toString().trim();
      final cleanEId = eId.replaceAll(LocalStorageService.nonIdChars, '').toLowerCase();
      final resolvedEId = LocalStorageService.resolveIndividualPatientId(e).trim();
      final cleanResolvedEId = resolvedEId.replaceAll(LocalStorageService.nonIdChars, '').toLowerCase();

      final eNameNorm = norm(e['patientName'] ?? e['name'] ?? e['fullName']);
      final eCnicNorm = norm(e['patientCnic'] ?? e['cnic']);
      final eGuardNorm = norm(e['guardianCnic']);
      final ePhoneNorm = norm(e['phone'] ?? e['contactPhone']);

      final eAge = (e['age'] is num) ? (e['age'] as num).toInt() : (int.tryParse(e['age']?.toString() ?? '') ?? 0);
      final eExplicitAdult = e['isAdult'] is bool ? e['isAdult'] as bool : null;
      final eIsChild = eId.contains('_child_') ||
          resolvedEId.contains('_child_') ||
          (eExplicitAdult != null
              ? !eExplicitAdult
              : (eGuardNorm.isNotEmpty || (eAge > 0 && eAge < 18)));

      // Rule 0: Adult and Child are strictly distinct entities. Never cross-match!
      if (isChild != eIsChild) {
        continue;
      }

      bool isDummy(String c) =>
          c.isEmpty ||
          c == '0000000000000' ||
          c == '1234567890123' ||
          RegExp(r'^0+$').hasMatch(c) ||
          RegExp(r'^1+$').hasMatch(c) ||
          c == 'na' ||
          c == 'none';

      bool isMatch = false;

      // Rule 1: Canonical resolved individual patientId match (non-dummy)
      if (cleanResolvedPId.isNotEmpty && !isDummy(cleanResolvedPId) && (cleanResolvedPId == cleanResolvedEId || cleanResolvedPId == cleanEId)) {
        isMatch = true;
      } else if (cleanId.isNotEmpty && !isDummy(cleanId) && cleanId.contains('_child_') && (cleanId == cleanEId || cleanId == cleanResolvedEId)) {
        isMatch = true;
      } else if (!isChild && !eIsChild) {
        // Rule 2: Adult match by adult CNIC (non-dummy) + exact name match
        if (pCnicNorm.isNotEmpty && !isDummy(pCnicNorm) && eCnicNorm.isNotEmpty && pCnicNorm == eCnicNorm) {
          if (pNameNorm.isNotEmpty && eNameNorm.isNotEmpty) {
            if (pNameNorm == eNameNorm) isMatch = true;
          } else {
            isMatch = true;
          }
        }
      } else if (isChild && eIsChild) {
        // Rule 3: Child match under same guardian CNIC (requires non-dummy CNIC AND EXACT name match)
        final pGuard = pGuardNorm.isNotEmpty ? pGuardNorm : pCnicNorm;
        final eGuard = eGuardNorm.isNotEmpty ? eGuardNorm : eCnicNorm;
        if (pGuard.isNotEmpty && !isDummy(pGuard) && eGuard.isNotEmpty && pGuard == eGuard) {
          if (pNameNorm.isNotEmpty && eNameNorm.isNotEmpty && pNameNorm == eNameNorm) {
            isMatch = true;
          }
        }
      }

      // Rule 1b: placeholder CNIC (00000-…, 11111-…: patient without a card). The CNIC rules
      // skip it, so the same person could get token after token (user, 2026-12-14). Same
      // record id AND the exact same name = the same person; two people sharing a placeholder
      // CNIC have different names, so they still each get their own token.
      if (!isMatch && pNameNorm.isNotEmpty && pNameNorm == eNameNorm) {
        final ids = {cleanId, cleanResolvedPId}..removeWhere((s) => s.isEmpty);
        final eIds = {cleanEId, cleanResolvedEId}..removeWhere((s) => s.isEmpty);
        if (ids.any(eIds.contains)) isMatch = true;
      }

      // Rule 4: Phone matching (non-dummy) + EXACT name match — only when the two do not
      // carry different CNICs (same name + same phone on two CNICs = two people; one
      // token used to show on every one of them).
      if (!isMatch && pPhoneNorm.length >= 7 && !isDummy(pPhoneNorm) && pPhoneNorm == ePhoneNorm &&
          !FamilyNameRules.familiesDiffer(patient, e)) {
        if (pNameNorm.isNotEmpty && eNameNorm.isNotEmpty && pNameNorm == eNameNorm) {
          isMatch = true;
        }
      }

      if (isMatch) {
        if (status == 'skipped') {
          matchingSkipped.add(e);
        } else {
          matchingActive.add(e);
        }
      }
    }

    all?.addAll(matchingActive);

    // Rule: 1 token per day.
    // If patient already has an active/completed token -> blocked
    if (matchingActive.isNotEmpty) {
      return matchingActive.first;
    }
    // If patient was skipped 2 or more times -> blocked (doctor exception required to issue another)
    if (matchingSkipped.length >= 2) {
      return matchingSkipped.first;
    }
    // If patient was skipped 1 time (and no active token) -> allow 1 retry token!
    // If patient was never issued (0 active, 0 skipped) -> allowed!
    return null;
  }

  bool _hasVitalsTokenToday(Map<String, dynamic>? patient) {
    if (patient == null) return false;
    return _getPatientTodayToken(patient, isVitalsOnly: true) != null;
  }

  bool _hasRegularTokenToday(Map<String, dynamic>? patient) {
    if (patient == null) return false;
    return _getPatientTodayToken(patient, isVitalsOnly: false) != null;
  }

  bool _hasBothTokensToday(Map<String, dynamic>? patient) {
    if (patient == null) return false;
    return _hasVitalsTokenToday(patient) && _hasRegularTokenToday(patient);
  }

  Future<bool> _tokenExistsToday(String patientId, {Map<String, dynamic>? patient, bool? isVitalsOnly}) async {
    final targetPatient = patient ?? _patientData;
    if (targetPatient != null) {
      return _getPatientTodayToken(targetPatient, isVitalsOnly: isVitalsOnly) != null;
    }
    final shiftInfo  = CampSessionService.resolveShiftAndDateKey(null, widget.branchId);
    final targetDate = shiftInfo.dateKey;
    final cleanId    = patientId.replaceAll(LocalStorageService.nonIdChars, '').toLowerCase();

    if (LocalStorageService.hasApprovedTokenException(widget.branchId, patientId, dateKey: targetDate) ||
        LocalStorageService.hasApprovedTokenException(widget.branchId, cleanId, dateKey: targetDate)) {
      return false;
    }

    // Check local patient registry first for individual disambiguation
    final pMap = LocalStorageService.getLocalPatient(patientId);
    if (pMap != null) {
      return _getPatientTodayToken(pMap, isVitalsOnly: isVitalsOnly) != null;
    }

    final entries = TodayTokensCache.forBranch(widget.branchId);
    int activeCount = 0;
    int skippedCount = 0;
    for (final e in entries) {
      // The list holds the whole token history in key order; an older token is skipped. (It
      // used to end the check, so the first old token made every patient look token-free.)
      if (!_isEntryFromToday(e, targetDateKey: targetDate)) continue;

      final status = (e['status'] ?? '').toString().toLowerCase();
      if (status == 'deleted' || status == 'cancelled' || status == 'expired' || status == 'void') {
        continue;
      }

      final eIsVitals = e['isVitalsOnly'] == true ||
          e['vitalsOnly'] == true ||
          (e['visitReason']?.toString().toLowerCase().contains('vitals') == true);
      if (isVitalsOnly != null && eIsVitals != isVitalsOnly) {
        continue;
      }

      final resolvedEPid = LocalStorageService.resolveIndividualPatientId(e).replaceAll(LocalStorageService.nonIdChars, '').toLowerCase();
      final ePid   = (e['patientId'] ?? '').toString().replaceAll(LocalStorageService.nonIdChars, '').toLowerCase();
      if (cleanId.isNotEmpty && (resolvedEPid == cleanId || ePid == cleanId)) {
        if (status == 'skipped') {
          skippedCount++;
        } else {
          activeCount++;
        }
      }
    }
    if (activeCount > 0) return true;
    if (skippedCount >= 2) return true;
    return false;
  }

  Future<void> _estimateNextSerial() async {
    final now = CampSessionService.getAuthoritativeTime();
    final shiftInfo = CampSessionService.resolveShiftAndDateKey(now, widget.branchId);
    final datePart = shiftInfo.dateKey;
    final session = shiftInfo.session;
    final activeCamp = _capturedDispensaryId ?? CampSessionService.getActiveCamp(widget.branchId);
    final nextSeq = await LocalStorageService.getNextLocalSerialSequence(
      widget.branchId,
      datePart,
      dispensaryId: activeCamp,
      session: session,
      increment: false,
    );
    final sessionLetter = CampSessionService.getSessionLetter(session);
    final dispTag = CampSessionService.getDispensaryKeyword(activeCamp, branchId: widget.branchId);
    final serialStr = '$datePart$sessionLetter-$dispTag-${nextSeq.toString().padLeft(3, '0')}';
    if (mounted) {
      setState(() {
        _nextSerial = serialStr;
      });
    }
  }

  Future<void> focusAndSelectPatient(String patientId, {String? cnicToFill}) async {
    _searchDebounceTimer?.cancel();
    final cnic = (cnicToFill != null && cnicToFill.isNotEmpty)
        ? cnicToFill
        : (patientId.contains('_child_') ? patientId.split('_child_').first : patientId);
    final d = cnic.replaceAll(RegExp(r'[^0-9]'), '');
    String formatted;
    if (d.startsWith('03')) {
      formatted = d.length > 11 ? d.substring(0, 11) : d;
    } else {
      final cnicDigits = d.length > 13 ? d.substring(0, 13) : d;
      formatted = _formatCnic(cnicDigits);
    }
    cnicController.text = formatted;
    cnicController.selection =
        TextSelection.fromPosition(TextPosition(offset: formatted.length));
    _cnicFocusNode.requestFocus();

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
      await LocalStorageService.ensureBoxOpen(LocalStorageService.entriesBox);

      var localResults = LocalStorageService.searchPatientsByCnicOrGuardian(
          formatted, branchId: widget.branchId);
      if (localResults.isEmpty && d.isNotEmpty && d != formatted) {
        localResults = LocalStorageService.searchPatientsByCnicOrGuardian(
            d, branchId: widget.branchId);
      }
      if (localResults.isEmpty) {
        localResults = LocalStorageService.searchPatientsByCnicOrGuardian(
            patientId, branchId: widget.branchId);
      }

      final normPid = patientId.replaceAll('-', '').trim().toLowerCase();
      final hasTarget = localResults.any((p) {
        final pid = (p['patientId'] ?? p['id'] ?? '').toString().replaceAll('-', '').trim().toLowerCase();
        return pid == normPid || pid == patientId.toLowerCase();
      });

      if (!hasTarget) {
        final direct = LocalStorageService.getLocalPatient(patientId) ??
            LocalStorageService.getLocalPatient(normPid) ??
            LocalStorageService.getLocalPatientByCnic(formatted) ??
            LocalStorageService.getLocalPatientByCnic(d);
        if (direct != null) {
          localResults.insert(0, direct);
        }
      }

      localResults = _deduplicateAndHealPatientList(localResults);
      if (mounted) {
        setState(() => _patientsList = localResults);
      }

      // Auto-open only when the CNIC has a single account; for a family the list is shown
      // and the receptionist selects the patient.
      if (localResults.length == 1) {
        await _selectPatient(localResults.first);
      }
    } catch (e) {
      debugPrint('[TokenScreen] focusAndSelectPatient error: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// Directly selects a newly registered patient (child or adult),
  /// populates the UI, and automatically opens the vitals/token dialog.
  Future<void> selectPatientDirectly(String patientIdOrCnic, {String? cnicFallback}) async {
    _searchDebounceTimer?.cancel();
    final searchInput = (cnicFallback != null && cnicFallback.isNotEmpty)
        ? cnicFallback
        : (patientIdOrCnic.contains('_child_') ? patientIdOrCnic.split('_child_').first : patientIdOrCnic);
    focusAndFillCnic(searchInput, autoSearch: false);
    _searchDebounceTimer?.cancel();

    await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    final box = Hive.box(LocalStorageService.patientsBox);
    dynamic match = box.get(patientIdOrCnic);
    if (match == null && patientIdOrCnic.contains('-')) {
      match = box.get(patientIdOrCnic.replaceAll('-', ''));
    }
    if (match == null && !patientIdOrCnic.contains('-') && patientIdOrCnic.length == 13) {
      final formatted = '${patientIdOrCnic.substring(0, 5)}-${patientIdOrCnic.substring(5, 12)}-${patientIdOrCnic.substring(12)}';
      match = box.get(formatted);
    }
    // Found under its own record id = this exact person was asked for (just registered, or
    // "Use this patient" on the register form).
    var exactPerson = match != null;
    if (match == null) {
      final wantPlain = patientIdOrCnic.replaceAll('-', '');
      for (final v in box.values) {
        if (v is Map) {
          final pid = (v['patientId'] ?? v['id'])?.toString();
          final pCnic = (v['cnic'] ?? v['patientCnic'])?.toString();
          final idHit = pid != null && (pid == patientIdOrCnic || pid.replaceAll('-', '') == wantPlain);
          if (idHit || pCnic == patientIdOrCnic || (pCnic != null && pCnic.replaceAll('-', '') == wantPlain)) {
            match = v;
            exactPerson = idHit;
            break;
          }
        }
      }
    }
    final familyResults = LocalStorageService.searchPatientsByCnicOrGuardian(
        searchInput, branchId: widget.branchId);
    // The exact person on a shared CNIC: open them for vitals straight away, with the
    // family still listed (user, 2026-12-07: "Use this patient" must select the patient).
    if (exactPerson && match is Map && familyResults.length > 1) {
      if (!mounted) return;
      final pMap = Map<String, dynamic>.from(match);
      setState(() {
        _patientsList = _deduplicateAndHealPatientList(familyResults);
        _errorMessage = null;
      });
      await _selectPatient(pMap);
      _searchDebounceTimer?.cancel();
      return;
    }
    // A family (shared CNIC) with more than one account and no exact person asked for:
    // list them and let the receptionist pick — never auto-select one of them.
    if (familyResults.length > 1) {
      if (mounted) {
        setState(() {
          _patientsList = _deduplicateAndHealPatientList(familyResults);
          _patientData = null;
          _errorMessage = null;
        });
      }
      _searchDebounceTimer?.cancel();
      return;
    }
    if (match == null && familyResults.length == 1) {
      match = familyResults.first;
    }

    if (match is Map && mounted) {
      final pMap = Map<String, dynamic>.from(match);
      setState(() {
        _patientsList = [pMap];
      });
      await _selectPatient(pMap);
    } else if (mounted) {
      _searchPatient();
    }
    _searchDebounceTimer?.cancel();
  }

  void focusAndFillCnic(String input, {bool autoSearch = true}) {
    _searchDebounceTimer?.cancel();
    final d = input.replaceAll(RegExp(r'[^0-9]'), '');
    String formatted;
    if (d.startsWith('03')) {
      formatted = d.length > 11 ? d.substring(0, 11) : d;
    } else {
      final cnicDigits = d.length > 13 ? d.substring(0, 13) : d;
      formatted = _formatCnic(cnicDigits);
    }
    cnicController.text = formatted;
    cnicController.selection =
        TextSelection.fromPosition(TextPosition(offset: formatted.length));
    _cnicFocusNode.requestFocus();
    if (autoSearch) {
      _searchDebounceTimer = Timer(const Duration(milliseconds: 300), () {
        if (mounted) triggerSearch();
      });
    }
  }

  void triggerSearch() {
    _searchDebounceTimer?.cancel();
    _searchPatient();
  }

  String _formatCnic(String input) {
    final d = input.replaceAll(RegExp(r'[^0-9]'), '');
    final clean = d.length > 13 ? d.substring(0, 13) : d;
    final b = StringBuffer();
    for (int i = 0; i < clean.length; i++) {
      b.write(clean[i]);
      if ((i == 4 || i == 11) && i != clean.length - 1) b.write('-');
    }
    return b.toString();
  }

  // ── Search ─────────────────────────────────────────────────────────────────
  String _getPatientDisplayName(Map<String, dynamic> p) {
    final canonical = LocalStorageService.resolveCanonicalPatientName(p);
    if (canonical.isNotEmpty) {
      return canonical;
    }
    final cnicInfo = _getDisplayCnicInfo(p);
    if (cnicInfo.cnic.isNotEmpty && cnicInfo.cnic != '-') {
      return 'Patient (${cnicInfo.cnic})';
    }
    return 'Patient';
  }

  /// Resolves the guardian's display name for a child patient (used ONLY for a
  /// secondary "Guardian: …" subtitle/label — never as the child's own name).
  String? _resolveChildGuardianName(Map<String, dynamic> child) {
    if (!LocalStorageService.isChildPatientRecord(child)) return null;
    final raw = child['guardianName']?.toString().trim() ?? '';
    if (raw.isNotEmpty && raw != '0' && raw.toLowerCase() != 'null' && raw != '-') {
      return raw;
    }
    final gDigits = (child['guardianCnic'] ?? child['guardian_cnic'] ?? '')
        .toString()
        .replaceAll(RegExp(r'\D'), '');
    if (gDigits.isEmpty) return null;
    for (final other in _patientsList) {
      if (LocalStorageService.isChildPatientRecord(other)) continue;
      final oDigits = (other['cnic'] ?? other['patientCnic'] ?? '')
          .toString()
          .replaceAll(RegExp(r'\D'), '');
      if (oDigits == gDigits) {
        final adultName = LocalStorageService.resolveCanonicalPatientName(other);
        if (adultName.isNotEmpty) return adultName;
      }
    }
    return null;
  }

  String _getPatientDisplayPhone(Map<String, dynamic> p) {
    final ph = (p['phone'] ?? p['contactPhone'] ?? p['patientPhone'] ?? p['phoneNumber'] ?? p['mobile'] ?? p['guardianPhone'] ?? '')
        .toString().trim();
    return (ph.isNotEmpty && ph != '0' && ph.toLowerCase() != 'null') ? ph : '-';
  }

  /// Merges duplicate patient records (e.g. dashed and un-dashed stubs for same CNIC)
  /// and applies field healing across all records in the list while strictly isolating
  /// adults from children sharing the same guardian CNIC.
  List<Map<String, dynamic>> _deduplicateAndHealPatientList(List<Map<String, dynamic>> list) {
    if (list.isEmpty) return [];
    final grouped = <String, Map<String, dynamic>>{};
    for (final raw in list) {
      final healed = _healPatient(raw);
      final isChild = LocalStorageService.isChildPatientRecord(healed);
      final cleanCnic = (healed['cnic'] ?? healed['patientCnic'])?.toString().replaceAll(RegExp(r'\D'), '').trim() ?? '';
      final cleanGuard = (healed['guardianCnic'] ?? healed['guardian_cnic'])?.toString().replaceAll(RegExp(r'\D'), '').trim() ?? '';
      final pid = (healed['patientId'] ?? healed['id'] ?? '').toString().trim();

      String effectiveKey;
      if (pid.contains('_child_')) {
        final parts = pid.split('_child_');
        final g = parts[0].replaceAll(RegExp(r'\D'), '');
        final child = parts.sublist(1).join('_child_').replaceAll(LocalStorageService.nonNameChars, '').toLowerCase().trim();
        final gDash = g.length == 13 ? '${g.substring(0, 5)}-${g.substring(5, 12)}-${g.substring(12, 13)}' : g;
        effectiveKey = '${gDash}_child_$child';
      } else if (isChild) {
        final g = cleanGuard.isNotEmpty ? cleanGuard : cleanCnic;
        final gDash = g.length == 13 ? '${g.substring(0, 5)}-${g.substring(5, 12)}-${g.substring(12, 13)}' : g;
        final childName = LocalStorageService.resolveCanonicalPatientName(healed)
            .replaceAll(LocalStorageService.nonNameChars, '')
            .toLowerCase();
        effectiveKey = '${gDash}_child_${childName.isNotEmpty ? childName : 'child'}';
      } else if (cleanCnic.length == 13) {
        effectiveKey = '${cleanCnic.substring(0, 5)}-${cleanCnic.substring(5, 12)}-${cleanCnic.substring(12, 13)}';
      } else {
        effectiveKey = pid;
      }

      if (!grouped.containsKey(effectiveKey)) {
        grouped[effectiveKey] = healed;
      } else {
        // Merge for display only. This used to delete the "duplicate" from the patients
        // box, and since Urdu-named siblings all got the same effective key, a simple
        // search permanently erased all but one child of a family. Never delete here.
        final merged = LocalStorageService.mergePatientMaps(grouped[effectiveKey]!, healed);
        grouped[effectiveKey] = merged;
      }
    }
    final result = grouped.values.toList();
    // Deterministic ordering: adult guardian first, then children alphabetically.
    result.sort((a, b) {
      final aChild = LocalStorageService.isChildPatientRecord(a);
      final bChild = LocalStorageService.isChildPatientRecord(b);
      if (aChild != bChild) return aChild ? 1 : -1;
      return _getPatientDisplayName(a).toLowerCase().compareTo(_getPatientDisplayName(b).toLowerCase());
    });
    // The whole family shows, whoever was searched: both parents and all children
    // (user, 2026-12-12 / 2026-12-16): shown, never saved.
    try {
      return FamilyTree.expand(result);
    } catch (e, st) {
      logQuiet(e, st, 'token_screen#spouse');
      return result;
    }
  }

  // ── Reception family list (redesigned 2026-12-12) ──────────────────────────

  /// One row's state for the list: label, colour and icon of today's token / limit.
  ({String label, Color tone, IconData icon, bool blocked}) _rowStatus(Map<String, dynamic> p, GComfortColors c) {
    final vitals = _getPatientTodayToken(p, isVitalsOnly: true);
    final regular = _getPatientTodayToken(p, isVitalsOnly: false);
    String no(Map? t) => '#${LocalStorageService.formatCanonicalSerialForDisplay(t?['serial']?.toString())}';
    final both = _isVitalsTokenAllowed ? (vitals != null && regular != null) : regular != null;
    if (both) {
      return (
        label: regular != null ? 'Token ${no(regular)} · ${(regular['status'] ?? 'waiting').toString()}' : 'Tokens done',
        tone: c.danger,
        icon: Icons.confirmation_number_rounded,
        blocked: true,
      );
    }
    if (regular != null) return (label: 'Token ${no(regular)}', tone: c.brand, icon: Icons.confirmation_number_rounded, blocked: false);
    if (vitals != null && _isVitalsTokenAllowed) {
      return (label: 'Vitals ${no(vitals)}', tone: c.info, icon: Icons.monitor_heart_rounded, blocked: false);
    }
    final restriction = LocalStorageService.isPatientBlockedByMedicine(widget.branchId, _getRestrictionId(p), p);
    if (restriction != null) {
      return (
        label: LocalStorageService.hasApprovedTokenException(widget.branchId, _getRestrictionId(p),
                dateKey: CampSessionService.resolveShiftAndDateKey(null, widget.branchId).dateKey)
            ? 'Injection only · doctor approved'
            : 'Has medicine · ${restriction['remainingDays']} days left',
        tone: c.warning,
        icon: Icons.medication_rounded,
        blocked: false,
      );
    }
    if (_childNeedsAdult(p) != null) {
      return (label: 'Add the adult first', tone: c.warning, icon: Icons.person_add_alt_1_rounded, blocked: false);
    }
    return (label: 'Can get a token', tone: c.success, icon: Icons.check_circle_rounded, blocked: false);
  }

  Widget _familyListView(BuildContext context, bool isMobile) {
    final c = context.comfort;
    // One tree per family: the father, the mother and the children of both, the same from
    // whichever side it was searched (user, 2026-12-16). Families are never mixed into one tree.
    final families = FamilyTree.groupsOf(_patientsList);

    FamilyTreePerson person(FamilyTree f, FamilyPerson p, Map<String, String> sameAs) {
      final status = _rowStatus(p.record, c);
      return FamilyTreePerson(
        name: _getPatientDisplayName(p.record),
        isChild: p.isChild,
        role: f.roleOf(p),
        age: p.age,
        gender: p.gender,
        blood: (p.record['bloodGroup'] ?? '').toString().trim().toUpperCase(),
        holdsCnic: !p.isChild && f.parents.contains(p) && p.cnic.isNotEmpty
            ? PatientRecordRules.dashedCnic(p.cnic)
            : '',
        maybeSameAs: sameAs[SpouseChildMatch.idOf(p.record)],
        statusLabel: status.label,
        statusIcon: status.icon,
        statusTone: status.tone,
        blocked: status.blocked,
        data: p.record,
      );
    }

    Widget tree(FamilyTree f) {
      // A child that looks the same on both parents' CNICs is flagged (asked in Fix family).
      final sameAs = <String, String>{};
      if (f.cnics.length > 1) {
        List<Map<String, dynamic>> kidsOn(String cnic) =>
            [for (final k in f.children) if (k.cnic == cnic) k.record];
        for (final pr in SpouseChildMatch.pairs(kidsOn(f.cnics.first), kidsOn(f.cnics.last))) {
          sameAs[pr.aId] = _getPatientDisplayName(pr.b);
          sameAs[pr.bId] = _getPatientDisplayName(pr.a);
        }
      }
      return FamilyTreeView(
        parents: [for (final p in f.parents) person(f, p, sameAs)],
        children: [for (final p in f.children) person(f, p, sameAs)],
        others: [for (final p in f.others) person(f, p, sameAs)],
        missing: [
          for (final s in f.missing)
            (role: f.missingRole(), text: '${s.name.isEmpty ? 'CNIC' : s.name} · ${s.cnic} · record not on this PC'),
        ],
        compact: isMobile,
        onSelect: (p) async => await _selectPatient(p.data),
      );
    }

    final n = families.fold<int>(0, (sum, f) => sum + f.everyone.length);
    final one = families.length == 1 ? families.first : null;
    final phones = <String>{for (final p in one?.everyone ?? const <FamilyPerson>[]) _getPatientDisplayPhone(p.record)}
      ..removeWhere((x) => x.trim().isEmpty || x.trim() == '-');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 8),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
        child: Wrap(spacing: 10, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(
            '${n == 1 ? '1 person' : '$n people'}${families.length > 1 ? ' in ${families.length} families' : ' found'}',
            style: TextStyle(color: c.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w800),
          ),
          if (phones.isNotEmpty) _listFact(c, Icons.phone_outlined, phones.first),
          if (one != null && one.couple) _listFact(c, Icons.link_rounded, 'Husband and wife linked', tone: c.brand),
          if (one != null && one.cnics.isNotEmpty) _editFamilyButton(one),
        ]),
      ),
      for (final f in families) ...[
        if (one == null && f.cnics.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Align(alignment: AlignmentDirectional.centerEnd, child: _editFamilyButton(f)),
          ),
        Padding(padding: const EdgeInsets.only(bottom: 10), child: tree(f)),
      ],
    ]);
  }

  /// "Edit family" on each family of the list (user, 2026-12-16): the same Fix family window.
  /// A couple has two CNICs, each with its own window: the button asks whose.
  Widget _editFamilyButton(FamilyTree f) {
    Future<void> open(String cnic) async {
      final sent = await showFamilyFixDialog(context,
          cnic: cnic, branchId: widget.branchId, seed: [for (final p in f.everyone) p.record]);
      if (sent && mounted) setState(() {});
    }

    // Father first, as in the tree.
    final cnics = <String>{
      for (final p in f.parents) if (f.cnics.contains(p.cnic)) p.cnic,
      ...f.cnics,
    }.toList();
    if (cnics.length == 1) {
      return OutlinedButton.icon(
        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
        onPressed: () => open(cnics.first),
        icon: const Icon(Icons.family_restroom_rounded, size: 17),
        label: const Text('Edit family'),
      );
    }
    String who(String cnic) {
      final h = f.parents.where((p) => p.cnic == cnic).firstOrNull;
      final link = f.missing.where((s) => s.cnic.replaceAll(RegExp(r'\D'), '') == cnic).firstOrNull;
      final name = h != null ? _getPatientDisplayName(h.record) : (link?.name ?? '');
      return [if (name.isNotEmpty) name, PatientRecordRules.dashedCnic(cnic)].join(' · ');
    }

    return GmwfMenuButton<String>(
      label: 'Edit family',
      icon: Icons.family_restroom_rounded,
      onSelected: open,
      items: [for (final d in cnics) GmwfMenuItem(d, who(d), icon: Icons.badge_outlined)],
    );
  }

  Widget _listFact(GComfortColors c, IconData icon, String text, {Color? tone}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: c.surfaceSunken,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: c.border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 13, color: tone ?? c.textSecondary),
          const SizedBox(width: 4),
          Text(text, style: TextStyle(color: tone ?? c.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w600)),
        ]),
      );

  /// Rebuilds a wiped patient record (blank name/CNIC/phone) from tokens and prescriptions,
  /// strictly isolating adults from children so family members sharing a CNIC never
  /// cross-contaminate each other's name, guardianCnic, or demographics.
  Map<String, dynamic> _healPatient(Map<String, dynamic> p) {
    bool blank(dynamic v) {
      final s = (v ?? '').toString().trim();
      final lower = s.toLowerCase();
      return s.isEmpty || s == '0' || lower == 'null' || s == '-' || lower == 'unknown' || lower == 'unknown patient';
    }
    String normAlnum(dynamic v) => (v ?? '').toString().toLowerCase().replaceAll(LocalStorageService.nonNameChars, '');

    final healed = Map<String, dynamic>.from(p);
    bool changed = LocalStorageService.normalizePatientRecordIdentity(healed);

    final pid = (healed['patientId'] ?? healed['id'] ?? '').toString().trim();
    final isChild = LocalStorageService.isChildPatientRecord(healed);

    String normPidForMatch(String raw) {
      final s = raw.trim().toLowerCase();
      if (s.contains('_child_')) {
        final parts = s.split('_child_');
        final g = parts[0].replaceAll(RegExp(r'\D'), '');
        final c = parts.sublist(1).join('_child_').replaceAll(LocalStorageService.nonNameChars, '');
        return '${g}_child_$c';
      }
      return s.replaceAll(RegExp(r'[-\s]'), '');
    }
    final normPid = normPidForMatch(pid);

    // 1. Resolve CNIC from own fields or patientId (strictly respecting adult vs child)
    String pCnic = isChild ? '' : (healed['cnic'] ?? healed['patientCnic'] ?? '').toString().trim();
    String pGuard = isChild ? (healed['guardianCnic'] ?? healed['guardian_cnic'] ?? '').toString().trim() : '';
    if (isChild && blank(pGuard) && pid.contains('_child_')) {
      final gDigits = pid.split('_child_').first.replaceAll(RegExp(r'\D'), '');
      if (gDigits.length == 13) {
        pGuard = _formatCnic(gDigits);
        healed['guardianCnic'] = pGuard;
        changed = true;
      }
    } else if (!isChild && blank(pCnic) && pid.isNotEmpty && !pid.contains('_child_') && RegExp(r'^[\d\-\s]+$').hasMatch(pid)) {
      final clean = pid.replaceAll(RegExp(r'\D'), '');
      if (clean.length == 13) {
        pCnic = _formatCnic(clean);
        healed['cnic'] = pCnic;
        changed = true;
      }
    }
    final normCnic = pCnic.replaceAll(RegExp(r'\D'), '');
    final normGuard = pGuard.replaceAll(RegExp(r'\D'), '');

    // 2. Resolve canonical name from patientId if child record has no valid name
    final existingCanonicalName = LocalStorageService.resolveCanonicalPatientName(healed);
    if (existingCanonicalName.isEmpty && pid.contains('_child_')) {
      final childPart = pid.split('_child_').sublist(1).join('_child_').replaceAll('_', ' ').trim();
      if (childPart.isNotEmpty) {
        healed['name'] = childPart;
        healed['patientName'] = childPart;
        changed = true;
      }
    }
    final currentNameNorm = normAlnum(LocalStorageService.resolveCanonicalPatientName(healed));

    // 3. Heal missing fields from entriesBox ONLY from entries belonging to THIS exact individual
    final needsName = blank(healed['name']) || blank(healed['patientName']);
    final needsPhone = blank(healed['phone']);
    final needsCnic = isChild ? blank(healed['guardianCnic']) : blank(healed['cnic']);
    if ((needsName || needsPhone || needsCnic) && Hive.isBoxOpen(LocalStorageService.entriesBox)) {
      try {
        final eBox = Hive.box(LocalStorageService.entriesBox);
        for (final raw in eBox.values) {
          if (raw is! Map) continue;
          final entryPid = (raw['patientId'] ?? raw['id'] ?? '').toString().trim();
          final entryNormPid = normPidForMatch(entryPid);
          final entryCnic = (raw['patientCnic'] ?? raw['cnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
          final entryGuard = (raw['guardianCnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
          final entryNameRaw = (raw['patientName'] ?? raw['name'] ?? raw['fullName'])?.toString().trim() ?? '';
          final entryNameNorm = normAlnum(entryNameRaw);

          // Strict adult/child isolation: NEVER heal an adult from a child's token or vice versa!
          final entryIsChild = raw['isAdult'] == false ||
              entryPid.contains('_child_') ||
              (raw['isAdult'] != true && entryGuard.isNotEmpty);
          if (isChild != entryIsChild) continue;

          final idMatches = normPid.isNotEmpty &&
              !normPid.startsWith('unknown') &&
              entryNormPid.isNotEmpty &&
              normPid == entryNormPid;

          bool individualCnicMatch = false;
          if (!idMatches) {
            if (isChild) {
              // Child match requires guardian CNIC match AND exact child name match
              final effEntryGuard = entryGuard.isNotEmpty ? entryGuard : entryCnic;
              if (normGuard.length == 13 &&
                  effEntryGuard == normGuard &&
                  currentNameNorm.isNotEmpty &&
                  entryNameNorm.isNotEmpty &&
                  currentNameNorm == entryNameNorm) {
                individualCnicMatch = true;
              }
            } else {
              // Adult match requires adult CNIC match AND (missing name OR same adult name)
              if (normCnic.length == 13 && entryCnic == normCnic) {
                if (currentNameNorm.isEmpty || entryNameNorm.isEmpty || currentNameNorm == entryNameNorm) {
                  individualCnicMatch = true;
                }
              }
            }
          }

          if (!idMatches && !individualCnicMatch) continue;

          // Only fill name if BOTH name and patientName are blank (never stamp another person's name)
          if (blank(healed['name']) && blank(healed['patientName']) && !blank(entryNameRaw)) {
            healed['name'] = entryNameRaw;
            healed['patientName'] = entryNameRaw;
            changed = true;
          }
          final ph = raw['phone'] ?? raw['contactPhone'] ?? raw['patientPhone'] ?? raw['phoneNumber'];
          if (blank(healed['phone']) && !blank(ph)) {
            healed['phone'] = ph.toString().trim();
            changed = true;
          }
          if (!isChild && blank(healed['cnic']) && entryCnic.length == 13) {
            healed['cnic'] = _formatCnic(entryCnic);
            changed = true;
          }
          if (isChild && blank(healed['guardianCnic'])) {
            final g = entryGuard.length == 13 ? entryGuard : (entryCnic.length == 13 ? entryCnic : '');
            if (g.length == 13) {
              healed['guardianCnic'] = _formatCnic(g);
              changed = true;
            }
          }
          for (final k in ['gender', 'age', 'dob', 'address', 'bloodGroup', 'status']) {
            // A token's `status` is its state (waiting / completed …), not the patient's
            // category: only a real category is taken over (Step A.3).
            if (k == 'status' && !PatientRecordRules.isPatientCategory(raw[k])) continue;
            if (blank(healed[k]) && !blank(raw[k])) {
              healed[k] = raw[k];
              changed = true;
            }
          }

          if (!blank(healed['name']) && !blank(healed['phone'])) break;
        }
      } catch (e) {
        debugPrint('[TokenScreen] heal from entriesBox failed: $e');
      }
    }

    // 4. Also check prescriptionsBox if still missing name (strictly matching patientId or adult CNIC)
    if (blank(healed['name']) && blank(healed['patientName']) && Hive.isBoxOpen(LocalStorageService.prescriptionsBox)) {
      try {
        final rxBox = Hive.box(LocalStorageService.prescriptionsBox);
        for (final raw in rxBox.values) {
          if (raw is! Map) continue;
          final rxPid = (raw['patientId'] ?? '').toString().trim();
          final rxNormPid = normPidForMatch(rxPid);
          final rxCnic = (raw['patientCnic'] ?? raw['cnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
          final rxGuard = (raw['guardianCnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
          final rxIsChild = raw['isAdult'] == false ||
              rxPid.contains('_child_') ||
              (raw['isAdult'] != true && rxGuard.isNotEmpty);
          if (isChild != rxIsChild) continue;

          final idMatches = normPid.isNotEmpty &&
              !normPid.startsWith('unknown') &&
              rxNormPid.isNotEmpty &&
              rxNormPid == normPid;
          final adultCnicMatches = !isChild && normCnic.length == 13 && rxCnic == normCnic;
          if (idMatches || adultCnicMatches) {
            final n = raw['patientName'] ?? raw['name'];
            if (!blank(n)) {
              healed['name'] = n.toString().trim();
              healed['patientName'] = n.toString().trim();
              changed = true;
              break;
            }
          }
        }
      } catch (_) {}
    }

    // 5. Persist healed patient ONLY when a field was actually repaired
    if (changed && !blank(healed['name'])) {
      unawaited(LocalStorageService.saveLocalPatient(
          Map.of(healed)..remove(FamilySpouse.sharedViaField), isFromSync: true));
    }
    return healed;
  }

  Future<void> _searchPatient() async {
    final input = cnicController.text.trim();
    if (input.isEmpty) return;
    final digitsOnly = input.replaceAll(RegExp(r'[^0-9]'), '');
    final hasLetters = RegExp(r'[a-zA-Z]').hasMatch(input);
    final isPhonePrefix = digitsOnly.startsWith('03') || digitsOnly.startsWith('923');
    final looksLikeCnic  = !hasLetters && !isPhonePrefix &&
        (RegExp(r'^\d{5}-\d{7}-\d{1}$').hasMatch(input) || digitsOnly.length == 13);
    final looksLikePhone = !hasLetters &&
        ((digitsOnly.startsWith('03') && digitsOnly.length == 11) ||
         (digitsOnly.startsWith('92') && digitsOnly.length == 12));
    final looksLikeName  = hasLetters && !input.contains('_child_') && input.length >= 3;
    final looksLikeId    = input.contains('_child_');

    if (!looksLikeCnic && !looksLikePhone && !looksLikeName && !looksLikeId) {
      AppToast.showSnackBar(context, SnackBar(
        content: Text('Please enter complete 13-digit CNIC or 11-digit Phone (03XXXXXXXXX)'),
        backgroundColor: context.comfort.warning,
      ));
      return;
    }

    final formattedCnic = digitsOnly.length == 13
        ? '${digitsOnly.substring(0, 5)}-${digitsOnly.substring(5, 12)}-${digitsOnly.substring(12)}'
        : input;
    final unformattedCnic = digitsOnly.length == 13 ? digitsOnly : input;

    setState(() {
      _isLoading = true; _errorMessage = null; _patientData = null;
      _patientsList.clear(); _hasTokenToday = false;
      _guardianCnic = null; _guardianPatient = null;
    });
    try {
      await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
      await LocalStorageService.ensureBoxOpen(LocalStorageService.entriesBox);
      var localResults = LocalStorageService.searchPatientsByCnicOrGuardian(
          input, branchId: widget.branchId);
      if (localResults.isEmpty && formattedCnic != input) {
        localResults = LocalStorageService.searchPatientsByCnicOrGuardian(
            formattedCnic, branchId: widget.branchId);
      }
      if (localResults.isEmpty && unformattedCnic != input) {
        localResults = LocalStorageService.searchPatientsByCnicOrGuardian(
            unformattedCnic, branchId: widget.branchId);
      }
      if (localResults.isEmpty && digitsOnly.isNotEmpty) {
        localResults = LocalStorageService.searchPatientsByCnicOrGuardian(
            digitsOnly, branchId: widget.branchId);
      }

      final bool hasValidLocalMatch = localResults.any((p) {
        final n = (p['name'] ?? p['patientName'] ?? p['fullName'] ?? '').toString().trim();
        return n.isNotEmpty && n != '0' && n.toLowerCase() != 'null';
      });

      if (localResults.isEmpty || !hasValidLocalMatch) {
        // Fast targeted lookup with Karachi family / sub-branch cross-search
        try {
          final branchCandidates = <String>{
            widget.branchId,
            if (CampSessionService.isKarachiFamily(widget.branchId))
              ...const ['karachi', 'karachi_saddar', 'saddar', 'karachi_haji']
          };

          final found = <Map<String, dynamic>>[];
          final seenIds = <String>{};

          for (final bId in branchCandidates) {
            final branchRef = FirebaseFirestore.instance
                .collection('branches')
                .doc(bId)
                .collection('patients');

            final queries = <Future<QuerySnapshot?>>[];
            if (looksLikeCnic) {
              queries.add(branchRef.where('cnic', isEqualTo: formattedCnic).limit(10).get().timeout(const Duration(seconds: 3)));
              if (formattedCnic != unformattedCnic) {
                queries.add(branchRef.where('cnic', isEqualTo: unformattedCnic).limit(10).get().timeout(const Duration(seconds: 3)));
              }
              queries.add(branchRef.where('guardianCnic', isEqualTo: formattedCnic).limit(20).get().timeout(const Duration(seconds: 3)));
              if (formattedCnic != unformattedCnic) {
                queries.add(branchRef.where('guardianCnic', isEqualTo: unformattedCnic).limit(20).get().timeout(const Duration(seconds: 3)));
              }
            }
            if (looksLikePhone) {
              queries.add(branchRef.where('phone', isEqualTo: digitsOnly).limit(5).get().timeout(const Duration(seconds: 3)));
              if (digitsOnly.startsWith('92') && digitsOnly.length == 12) {
                queries.add(branchRef.where('phone', isEqualTo: '0${digitsOnly.substring(2)}').limit(5).get().timeout(const Duration(seconds: 3)));
              } else if (digitsOnly.startsWith('03') && digitsOnly.length == 11) {
                queries.add(branchRef.where('phone', isEqualTo: digitsOnly.substring(1)).limit(5).get().timeout(const Duration(seconds: 3)));
              }
            }
            if (looksLikeName) {
              queries.add(branchRef.where('name', isGreaterThanOrEqualTo: input).where('name', isLessThanOrEqualTo: '$input\uf8ff').limit(10).get().timeout(const Duration(seconds: 3)));
            }

            final results = await Future.wait(queries, eagerError: false);
            for (final snapshot in results) {
              if (snapshot == null) continue;
              for (final doc in snapshot.docs) {
                if (!seenIds.add(doc.id)) continue;
                final data = Map<String, dynamic>.from(doc.data() as Map);
                data['patientId'] = doc.id;
                data['branchId'] = bId;
                found.add(data);
              }
            }
            if (found.isNotEmpty) break;
          }

          if (found.isNotEmpty) {
            await LocalStorageService.saveAllLocalPatients(found);
            localResults = LocalStorageService.searchPatientsByCnicOrGuardian(
                formattedCnic, branchId: widget.branchId);
            if (localResults.isEmpty) {
              localResults = LocalStorageService.searchPatientsByCnicOrGuardian(
                  input, branchId: widget.branchId);
            }
            if (localResults.isEmpty) {
              localResults = found;
            }
          }
        } catch (e) {
          debugPrint('[TokenScreen] Direct branch patient query failed: $e');
        }
      }
        localResults = _deduplicateAndHealPatientList(localResults);
      if (mounted) {
        setState(() => _patientsList = localResults);
      }
      if (localResults.isNotEmpty) {
        // Auto-open only a single match. With several family accounts the receptionist
        // selects the patient manually (no auto-pick of the last registered patient).
        if (localResults.length == 1) {
          await _selectPatient(localResults.first);
        } else {
          if (mounted) {
            setState(() {
              _patientData = null;
              _errorMessage = null;
            });
          }
        }
      } else {
        Map<String, dynamic>? directHiveMatch;
        final targetId = widget.targetPatientId?.trim();
        if (targetId != null && targetId.isNotEmpty && Hive.isBoxOpen(LocalStorageService.patientsBox)) {
          final box = Hive.box(LocalStorageService.patientsBox);
          dynamic raw = box.get(targetId);
          if (raw == null && targetId.contains('-')) {
            raw = box.get(targetId.replaceAll('-', ''));
          }
          if (raw is Map) {
            // Only fall back to the last registered patient if it IS what was searched.
            // Otherwise a search for an unknown CNIC opened that unrelated patient.
            final searched = digitsOnly;
            String digits(dynamic v) => (v ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
            final pid = digits(raw['patientId'] ?? raw['id']);
            final matchesSearch = searched.isNotEmpty &&
                (digits(raw['cnic']) == searched ||
                    digits(raw['guardianCnic']) == searched ||
                    digits(raw['phone']) == searched ||
                    pid == searched ||
                    pid.startsWith(searched));
            if (matchesSearch) directHiveMatch = Map<String, dynamic>.from(raw);
          }
        }

        if (directHiveMatch != null) {
          if (mounted) {
            setState(() => _patientsList = [directHiveMatch!]);
          }
          await _selectPatient(directHiveMatch);
        } else if (looksLikeCnic && widget.onPatientNotFound != null && _patientData == null) {
          widget.onPatientNotFound!(formattedCnic);
        } else {
          if (mounted) {
            setState(() {
              _patientData = null;
              _errorMessage = 'No patient found with CNIC/phone: $formattedCnic';
            });
          }
        }
      }
    } catch (e) {
      if (mounted) setState(() => _errorMessage = 'Search failed: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// Selects a patient and checks medicine restriction.
  /// Downloads restrictions from Firestore first so internet-only terminals
  /// always have the latest data before the block check.
  Future<void> _selectPatient(Map<String, dynamic> patient) async {
    final effectivePatient = _healPatient(patient);
    // FIX 5b: capture the camp once here, when this patient's workflow
    // starts. A camp switch from another tab in the hybrid screen after
    // this point won't retroactively change which camp this in-progress
    // token gets attributed to. (A switch from THIS tab's own selector
    // still updates it immediately — see _showCampSelector.)
    _capturedDispensaryId = _computeInitialDispensaryId();

    // ── Run restriction refresh in background without blocking UI ────────────
    LocalStorageService.downloadMedicineRestrictions(widget.branchId).catchError((e) {
      debugPrint('[TokenScreen] downloadMedicineRestrictions failed: $e');
    });

    final hasBoth = _hasBothTokensToday(effectivePatient);
    final cannotIssueMore = _isVitalsTokenAllowed ? hasBoth : _hasRegularTokenToday(effectivePatient);
    if (mounted) {
      setState(() {
        _patientData   = effectivePatient;
        _hasTokenToday = cannotIssueMore;
        _errorMessage  = null;
        _exceptionRequestId = TokenExceptionRules.openRequest(
            {_getRestrictionId(effectivePatient), '${effectivePatient['patientId'] ?? effectivePatient['id'] ?? ''}'});
        _isExceptionPending = _exceptionRequestId != null;
      });
      _checkMedicineRestriction(effectivePatient);
      if (!cannotIssueMore) {
        _showVitalsDialog();
      }
    }
  }

  final Set<String> _issuedTokenKeysThisSession = {};

  // ── Generate token ─────────────────────────────────────────────────────────
  Future<void> _generateToken({
    required String bp,
    required String temp,
    String tempUnit = VitalsTempUnit.celsius,
    required String sugar,
    /// Sugar test type (SugarRules: fbs / rbs / pp2 / hba1c); null where not asked.
    String? sugarType,
    /// Known diabetic; null where not asked (the care-details switch is off).
    bool? diabetic,
    required String weight,
    int suggestedDays = 1,
    bool isVitalsOnly = false,
    /// The patient the vitals were typed for (the one the dialog showed). The token
    /// is pinned to this record, so a CNIC picked meanwhile (Hybrid: the other panes
    /// stay usable while the dialog is open) can never receive these vitals.
    Map<String, dynamic>? forPatient,
  }) async {
    if (_isLoading) {
      debugPrint('[TokenScreen] Guard triggered: _isLoading is true, returning immediately.');
      return;
    }
    final Map<String, dynamic>? pinned = forPatient ?? _patientData;
    if (pinned == null || _nextSerial == null) return;
    final Map<String, dynamic> patient = pinned;

    // No token for a child until an adult is saved on the CNIC.
    final needsAdult = _childNeedsAdult(patient);
    if (needsAdult != null) {
      await _askToAddAdult(patient, needsAdult);
      return;
    }

    final patientId = patient['patientId'] as String?;
    if (patientId == null || patientId.isEmpty) {
      throw Exception('Missing patientId');
    }

    final resolvedPid = LocalStorageService.resolveIndividualPatientId(patient);
    final effectivePid = resolvedPid.isNotEmpty ? resolvedPid : patientId;
    final cleanPid = effectivePid.replaceAll(LocalStorageService.nonIdChars, '').toLowerCase();

    final now = CampSessionService.getAuthoritativeTime();
    final shiftInfo = CampSessionService.resolveShiftAndDateKey(now, widget.branchId);
    final dateKey = shiftInfo.dateKey;
    final tokenTypeTag = isVitalsOnly ? 'vitals' : 'regular';
    final idempotencyKey = '${widget.branchId}_${cleanPid}_${tokenTypeTag}_$dateKey';

    final hasException = LocalStorageService.hasApprovedTokenException(widget.branchId, patientId, dateKey: dateKey) ||
        LocalStorageService.hasApprovedTokenException(widget.branchId, cleanPid, dateKey: dateKey) ||
        LocalStorageService.hasApprovedTokenException(widget.branchId, effectivePid, dateKey: dateKey);

    if (hasException) {
      debugPrint('[TokenScreen] 🟢 Authorized token exception active for $patientId ($dateKey)');
      _issuedTokenKeysThisSession.remove(idempotencyKey);
    } else {
      bool isAlreadyIssued = _issuedTokenKeysThisSession.contains(idempotencyKey);
      if (!isAlreadyIssued) {
        final exists = await _tokenExistsToday(effectivePid, patient: patient, isVitalsOnly: isVitalsOnly);
        if (exists) {
          isAlreadyIssued = true;
        }
      }

      if (isAlreadyIssued) {
        debugPrint('[TokenScreen] 🛑 Duplicate token issuance blocked for: $effectivePid');
        AppToast.showSnackBar(context, SnackBar(
          content: Text('⚠️ A ${isVitalsOnly ? "Vitals Inspection" : "Regular"} token has already been issued for this patient today!'),
          backgroundColor: mounted ? context.comfort.warning : null,
          duration: const Duration(seconds: 4),
        ));
        return;
      }
    }

    _issuedTokenKeysThisSession.add(idempotencyKey);
    // Until the token is really stored, a stopped or failed try must not leave the patient
    // marked "already has a token today" for the rest of the session.
    var tokenStored = false;

    if (mounted) setState(() => _isLoading = true);
    try {
      final rawName = LocalStorageService.resolveCanonicalPatientName(patient);
      final patientName = rawName.isNotEmpty ? rawName : 'Unknown Patient';

      if (!hasException && await _tokenExistsToday(patientId, isVitalsOnly: isVitalsOnly)) {
        AppToast.showSnackBar(context, SnackBar(
          content: Text('❌ This patient already has a ${isVitalsOnly ? "Vitals Inspection" : "Regular"} token today!'),
          backgroundColor: mounted ? context.comfort.danger : null,
          duration: const Duration(seconds: 4),
        ));
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      _issuedTokenKeysThisSession.add(idempotencyKey);

      // Background restriction refresh (non-blocking)
      LocalStorageService.downloadMedicineRestrictions(widget.branchId).catchError((e) {
        debugPrint('[TokenScreen] Background restriction refresh failed: $e');
      });

      // Medicine restriction only blocks Regular tokens (prescribing medicines), not vitals-only checkups
      if (!isVitalsOnly && !hasException) {
        _checkMedicineRestriction(patient);
        final restriction = _medicineRestriction;
        if (restriction != null) {
          if (mounted) {
            AppToast.showSnackBar(context, SnackBar(
              content: Text('${InjectionVisit.takenText(restriction)} Ask the doctor to approve an injection only visit.'),
              backgroundColor: context.comfort.danger,
              duration: const Duration(seconds: 4),
            ));
          }
          _issuedTokenKeysThisSession.remove(idempotencyKey);
          if (mounted) setState(() => _isLoading = false);
          return;
        }
      }

      final now = CampSessionService.getAuthoritativeTime();
      final shiftInfo = CampSessionService.resolveShiftAndDateKey(now, widget.branchId);
      final dateKey = shiftInfo.dateKey;
      final session = shiftInfo.session;
      final activeCamp = _capturedDispensaryId ?? CampSessionService.getActiveCamp(widget.branchId);
      final dispTag = CampSessionService.getDispensaryKeyword(activeCamp, branchId: widget.branchId);

      final rawStatus = patient['status']?.toString();
      var queueType = _resolveQueueType(rawStatus);
      if (_isKarachi && queueType == 'non-zakat') {
        queueType = 'zakat';
      }

      // Records from the cloud often carry only a date of birth; `age ?? 0` then put age 0
      // on the token and the age vanished on the doctor / dispenser screens.
      final rawTokenAge = patient['age'] ?? patient['patientAge'];
      var tokenAge = rawTokenAge is num
          ? rawTokenAge.toInt()
          : (int.tryParse(rawTokenAge?.toString() ?? '') ?? 0);
      final tokenDob = patient['dob'] ?? patient['dateOfBirth'];
      if (tokenAge <= 0 && tokenDob != null) {
        final fromDob = LocalStorageService.calculateAgeFromDob(tokenDob);
        if (fromDob > 0) tokenAge = fromDob;
      }

      final hasVitals = bp.isNotEmpty || temp.isNotEmpty || weight.isNotEmpty || sugar.isNotEmpty;
      final sugarTypeNorm = sugar.isNotEmpty ? SugarRules.normalize(sugarType) : null;
      final Map<String, dynamic>? vitals = hasVitals
          ? <String, dynamic>{
              'bp': bp.isNotEmpty ? bp : 'N/A',
              'temp': temp.isNotEmpty ? temp : 'N/A',
              'tempUnit': tempUnit,
              'weight': weight.isNotEmpty ? weight : 'N/A',
              'sugar': sugar.isNotEmpty ? sugar : 'N/A',
              if (sugarTypeNorm != null) 'sugarType': sugarTypeNorm,
              if (sugarTypeNorm != null) 'sugarUnit': SugarRules.unitFor(sugarTypeNorm),
              if (diabetic == true) 'diabetic': true,
              'age':        tokenAge,
              'gender':     patient['gender']     ?? 'Unknown',
              'bloodGroup': patient['bloodGroup'] ?? 'N/A',
              'receptionistVitals': {
                'bp': bp.isNotEmpty ? bp : 'N/A',
                'temp': temp.isNotEmpty ? temp : 'N/A',
                'tempUnit': tempUnit,
                'weight': weight.isNotEmpty ? weight : 'N/A',
                'sugar': sugar.isNotEmpty ? sugar : 'N/A',
                if (sugarTypeNorm != null) 'sugarType': sugarTypeNorm,
                'addedBy': widget.receptionistName,
                'addedById': widget.receptionistId,
                'addedAt': now.toIso8601String(),
              },
              'auditTrail': [
                {
                  'role': 'receptionist',
                  'action': 'Added initial vitals',
                  'by': widget.receptionistName,
                  'byId': widget.receptionistId,
                  'at': now.toIso8601String(),
                  'bp': bp.isNotEmpty ? bp : 'N/A',
                  'temp': temp.isNotEmpty ? temp : 'N/A',
                  'tempUnit': tempUnit,
                  'weight': weight.isNotEmpty ? weight : 'N/A',
                  if (sugar.isNotEmpty) 'sugar': sugar,
                  if (sugarTypeNorm != null) 'sugarType': sugarTypeNorm,
                }
              ],
            }
          : null;
      // "Known diabetic" is pre-ticked at the next visit (this PC).
      if (diabetic != null) unawaited(DiabeticMemory.remember(effectivePid, diabetic));

      String? resolvedGuardianName = patient['guardianName']?.toString().trim();
      if ((resolvedGuardianName == null || resolvedGuardianName.isEmpty) &&
          patient['guardianCnic'] != null &&
          patient['guardianCnic'].toString().trim().isNotEmpty) {
        try {
          final gList = LocalStorageService.searchPatientsByCnicOrGuardian(
              patient['guardianCnic'].toString().trim(),
              branchId: widget.branchId);
          for (final gp in gList) {
            final isAdult = gp['isAdult'] == true ||
                (gp['guardianCnic'] == null || (gp['guardianCnic'] as String).trim().isEmpty);
            if (isAdult) {
              final gn = (gp['patientName'] ?? gp['name'] ?? gp['fullName'])?.toString().trim();
              if (gn != null && gn.isNotEmpty) {
                resolvedGuardianName = gn;
                break;
              }
            }
          }
        } catch (_) {}
      }

      final resolvedPidForEntry = LocalStorageService.resolveIndividualPatientId(patient);
      final effectivePidForEntry = resolvedPidForEntry.isNotEmpty ? resolvedPidForEntry : patientId;
      final isChildPatient = patient['isAdult'] == false ||
          (patient['guardianCnic']?.toString().trim().isNotEmpty == true) ||
          effectivePidForEntry.contains('_child_');

      final injection = isVitalsOnly
          ? const <String, dynamic>{}
          : InjectionVisit.tokenFields(_medicineTaken(patient));

      final baseData = <String, dynamic>{
        'queueType':     queueType,
        'dateKey':       dateKey,
        'session':       session,
        'patientId':     effectivePidForEntry,
        'patientName':   patientName,
        'name':          patientName,
        'fullName':      patientName,
        'isAdult':       !isChildPatient,
        'age':           tokenAge,
        'patientAge':    tokenAge,
        'gender':        patient['gender'] ?? 'Unknown',
        'patientGender': patient['gender'] ?? 'Unknown',
        'bloodGroup':    patient['bloodGroup'] ?? 'N/A',
        if (patient['dob'] != null) 'dob': patient['dob'],
        if (patient['dob'] != null || patient['dateOfBirth'] != null)
          'dateOfBirth': patient['dob'] ?? patient['dateOfBirth'],
        if (patient['phone']?.toString().trim().isNotEmpty == true)
          'phone': patient['phone'].toString().trim(),
        'isVitalsOnly':  isVitalsOnly,
        'vitalsOnly':    isVitalsOnly,
        'visitReason':   isVitalsOnly
            ? 'Vitals Inspection Only'
            : (injection.isNotEmpty ? 'Injection Only' : 'Regular Visit'),
        ...injection,
        'patientCnic': (patient['cnic']?.toString().trim().isNotEmpty == true
            ? patient['cnic'].toString().trim()
            : patient['guardianCnic']?.toString().trim() ?? ''),
        'createdAt':     now.toIso8601String(),
        'status':        'waiting',
        if (vitals != null) 'vitals': vitals,
        'branchId':      widget.branchId,
        'dispensaryTag': dispTag,
        if (_capturedDispensaryId != null && _capturedDispensaryId!.isNotEmpty)
          'dispensaryId': _capturedDispensaryId,
        'createdBy':     widget.receptionistId,
        'createdByName': widget.receptionistName,
        'performedBy':   widget.receptionistName,
        'suggestedDays': injection.isNotEmpty ? 1 : suggestedDays,
        if (patient['cnic']?.toString().trim().isNotEmpty == true)
          'cnic': patient['cnic'].toString().trim(),
        if (patient['guardianCnic']?.toString().trim().isNotEmpty == true)
          'guardianCnic': patient['guardianCnic'].toString().trim(),
        if (resolvedGuardianName != null && resolvedGuardianName.isNotEmpty)
          'guardianName': resolvedGuardianName,
      };

      // ── Instant Local Monotonic Serial Generation (0 ms offline latency) ──
      final normDispTag = dispTag.trim().toUpperCase();
      final hasCamps = CampSessionService.hasCampsForBranch(widget.branchId);
      final effectiveCampId = (_capturedDispensaryId != null && _capturedDispensaryId!.isNotEmpty)
          ? _capturedDispensaryId!
          : (activeCamp ?? (hasCamps ? (normDispTag == 'HAJI' ? 'haji_camp' : 'saddar') : widget.branchId));
      final effectiveCampName = hasCamps
          ? CampSessionService.getCampLabel(effectiveCampId)
          : LocalStorageService.getBranchName(widget.branchId);

      final localSeq = await LocalStorageService.getNextLocalSerialSequence(
        widget.branchId,
        dateKey,
        dispensaryId: effectiveCampId,
        session: session,
      );
      final sessionLetter = CampSessionService.getSessionLetter(session);
      // Strictly single canonical numbering sequence (001 to 999) for both online and offline.
      final serverSeq = await RealtimeManager().reserveSerial('$dateKey$sessionLetter-$normDispTag', localSeq);
      final int nextSeq;
      if (serverSeq != null) {
        nextSeq = serverSeq;
        await LocalStorageService.getNextLocalSerialSequence(
          widget.branchId,
          dateKey,
          dispensaryId: effectiveCampId,
          session: session,
          increment: true,
          atLeast: nextSeq,
        );
      } else {
        // Offline: continue directly in the single shared 001..999 sequence
        nextSeq = await LocalStorageService.getNextLocalSerialSequence(
          widget.branchId,
          dateKey,
          dispensaryId: effectiveCampId,
          session: session,
          increment: true,
          atLeast: localSeq,
        );
      }
      final seqPadded = nextSeq.toString().padLeft(3, '0');
      final serial = '$dateKey$sessionLetter-$normDispTag-$seqPadded';
      final entryData = <String, dynamic>{
        ...baseData,
        'serial': serial,
        'dateKey': dateKey,
        'session': session,
        'sessionLetter': sessionLetter,
        'dispensaryTag': normDispTag,
        'dispensaryId': effectiveCampId,
        'campId': effectiveCampId,
        'campName': effectiveCampName,
        'dispensaryName': effectiveCampName,
        'pendingSync': true,
        // Fair queue order: online tokens are in server order by number; a token numbered
        // offline is placed among them by this (server-corrected) issue time.
        'issuedAtMs': CampSessionService.getAuthoritativeTime().millisecondsSinceEpoch,
        if (serverSeq == null) 'issuedOffline': true,
        if (hasException) ...{
          'isExceptionToken': true,
          'exceptionAuthorized': true,
        },
      };

      // STEP 1 — Hive (instant, offline-safe & case-normalized)
      // Only clear an orphaned prescription when this serial is free. If another token
      // already holds it (serial issued on another desk), that prescription is theirs;
      // saveEntryLocal's collision guard keeps both records.
      if (LocalStorageService.getLocalEntry(widget.branchId, serial) == null) {
        await LocalStorageService.deleteLocalPrescription(serial);
      }
      final storedAsSerial = await LocalStorageService.saveEntryLocal(widget.branchId, serial, entryData);
      tokenStored = true;

      if (hasException) {
        await LocalStorageService.consumeTokenException(widget.branchId, patientId, dateKey: dateKey);
        await LocalStorageService.consumeTokenException(widget.branchId, cleanPid, dateKey: dateKey);
      }

      if (weight.isNotEmpty && weight != 'N/A') {
        patient['lastWeight'] = weight;
        patient['weight'] = weight;
        try {
          if (Hive.isBoxOpen(LocalStorageService.patientsBox)) {
            final pBox = Hive.box(LocalStorageService.patientsBox);
            final cachedP = pBox.get(patientId);
            if (cachedP is Map) {
              final updated = Map<String, dynamic>.from(cachedP)
                ..['lastWeight'] = weight
                ..['weight'] = weight;
              await pBox.put(patientId, updated);
            }
          }
        } catch (_) {}
      }

      // STEP 2 — LAN broadcast (unbreakable sequence order)
      String? tokenMessageId;
      try {
        if (nextSeq > 1) {
          final prefix = '$dateKey$sessionLetter-$normDispTag';
          final from = (nextSeq - 20) > 1 ? nextSeq - 20 : 1;
          for (int i = from; i < nextSeq; i++) {
            final priorSer = '$prefix-${i.toString().padLeft(3, '0')}';
            final priorLogical = 'save_entry|$priorSer';
            if (RealtimeManager().isRecordPendingOrUnacked(priorLogical)) {
              unawaited(RealtimeManager().flushOutboxNow());
              break;
            }
          }
        }

        tokenMessageId = RealtimeManager().sendMessageTracked({
          ...RealtimeEvents.payload(
            type: RealtimeEvents.saveEntry,
            branchId: widget.branchId,
            data: entryData,
          ),
          'queueType': queueType,
          'dateKey':   dateKey,
          'serial':    serial,
        });
      } catch (e) {
        debugPrint('[TokenScreen] LAN broadcast failed: $e');
      }

      // The patient is told their number only once the server has saved the token and sent
      // it to the doctor/dispenser desks (normally a few ms on a wired LAN). Before, the number
      // was shown first and delivered afterwards, so a patient could sit down while the
      // doctor's screen did not have them yet. The token stays in the outbox and is re-sent
      // until the server confirms, so a timeout here never loses it.
      bool serverConfirmed = false;
      if (serverSeq != null) {
        serverConfirmed = await RealtimeManager()
            .waitForServerAck(tokenMessageId, timeout: const Duration(seconds: 5));
      }

      _estimateNextSerial();

      if (mounted) {
        final currentQuery = cnicController.text.trim();
        final refreshedPatients = currentQuery.isNotEmpty
            ? _deduplicateAndHealPatientList(
                LocalStorageService.searchPatientsByCnicOrGuardian(currentQuery, branchId: widget.branchId),
              )
            : <Map<String, dynamic>>[];
        setState(() {
          _hasTokenToday = true;
          _guardianCnic = null;
          _guardianPatient = null;
          _errorMessage = null;
          _isLoading = false;
          if (refreshedPatients.isNotEmpty) {
            _patientsList = refreshedPatients;
          }
          if (_patientData != null) {
            final selPid = LocalStorageService.resolveIndividualPatientId(_patientData);
            _patientData = _patientsList.firstWhere(
              (p) => LocalStorageService.resolveIndividualPatientId(p) == selPid ||
                     p['patientId'] == _patientData!['patientId'] ||
                     (p['id'] != null && p['id'] == _patientData!['id']),
              orElse: () => _patientData!,
            );
          }
        });

        if (serverSeq == null) {
          AppToast.showSnackBar(context, SnackBar(
            content: Text('📴 OFFLINE: Token $serial issued to $patientName on this desk only. '
                'It will be sent to the doctor/dispenser screens as soon as the server is reachable.'),
            backgroundColor: context.comfort.warning,
            duration: const Duration(seconds: 6),
          ));
        } else if (!serverConfirmed) {
          AppToast.showSnackBar(context, SnackBar(
            content: Text('⚠️ Token $serial issued to $patientName, but the server has not confirmed it yet. '
                'It is being re-sent automatically — check the doctor screen shows it.'),
            backgroundColor: context.comfort.warning,
            duration: const Duration(seconds: 6),
          ));
        } else {
          AppToast.showSnackBar(context, SnackBar(
            content: Text(
                '✅ Token $serial issued to $patientName! [${BranchLabels.text(queueType, widget.branchId)}]'),
            backgroundColor: context.comfort.success,
            duration: const Duration(seconds: 3),
          ));
        }
      }

      // STEP 3 — Firestore in background (never for a collided serial: it would merge
      // this patient into the other patient's cloud record)
      if (storedAsSerial) {
        _syncToFirestoreInBackground(dateKey, queueType, serial, entryData);
      } else if (mounted) {
        AppToast.hideCurrent();
        AppToast.showSnackBar(context, SnackBar(
          content: Text('⚠️ Token $serial was already used by another patient (issued on another desk). '
              'Both records were kept and flagged for supervisor review.'),
          backgroundColor: context.comfort.warning,
          duration: const Duration(seconds: 6),
        ));
      }
    } catch (e, stack) {
      debugPrint('[TokenScreen] Token generation failed: $e\n$stack');
      if (!tokenStored) _issuedTokenKeysThisSession.remove(idempotencyKey);
      AppToast.showSnackBar(context, SnackBar(
          content: Text('Failed to issue token: $e'),
          backgroundColor: mounted ? context.comfort.danger : null));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ── Firestore sync — writes via CloudDb REST or enqueues for SyncService ───
  Future<void> _syncToFirestoreInBackground(
    String dateKey,
    String queueType,
    String serial,
    Map<String, dynamic> entryData,
  ) async {
    // [DEDUP] If connected to LAN server, the token already traveled via
    // WebSocket → Server SSM → Firestore. Skip direct write to avoid
    // double/triple quota consumption.
    final lanConnected = RealtimeManager().isConnected;
    if (lanConnected) {
      debugPrint('[TokenScreen] LAN connected — server will sync $serial to Firestore');
      return;
    }

    bool written = false;
    try {
      final online = NetworkHealthService().isStableOnline;
      if (online && !QuotaService.isPausedForDailyReset) {
        final campDocKey = CampSessionService.getCampDateDocId(
          branchId: widget.branchId,
          dateKey: dateKey,
          campId: entryData['campId']?.toString() ?? entryData['dispensaryId']?.toString(),
          dispensaryTag: entryData['dispensaryTag']?.toString(),
          serial: serial,
        );
        final dayRef = CloudDb.instance
            .collection('branches')
            .doc(widget.branchId.toLowerCase().trim())
            .collection('serials')
            .doc(campDocKey);
        await dayRef
            .collection(queueType)
            .doc(serial)
            .set(LocalStorageService.sanitizeForCloudUpload(entryData), SetOptions(merge: true))
            .timeout(const Duration(seconds: 8));
        await dayRef.set(
          {'lastSerialNumber': int.tryParse(serial.split('-').last) ?? 0},
          SetOptions(merge: true),
        );
        debugPrint(
            '[TokenScreen] ✅ Firestore confirmed: serials/$campDocKey/$queueType/$serial');
        written = true;

        // Update local entry ONLY after confirmed CloudDb write
        try {
          if (Hive.isBoxOpen(LocalStorageService.entriesBox)) {
            final eBox = Hive.box(LocalStorageService.entriesBox);
            final normBranch = widget.branchId.toLowerCase().trim();
            final canonicalKey = '$normBranch-${serial.toUpperCase()}';
            final existing = eBox.get(canonicalKey) ?? eBox.get(serial);
            if (existing is Map) {
              final upd = Map<String, dynamic>.from(existing);
              upd['pendingSync'] = false;
              upd['synced'] = true;
              upd['syncStatus'] = 'synced';
              await eBox.put(canonicalKey, upd);
            }
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[TokenScreen] CloudDb direct write refused/failed: $e');
    }

    if (!written) {
      if (RealtimeManager().isConnected) {
        debugPrint('[TokenScreen] LAN connected — skipping cloud enqueue for $serial');
        return;
      }
      try {
        await LocalStorageService.enqueueSync({
          'type':      'save_entry',
          'branchId':  widget.branchId.toLowerCase().trim(),
          'dateKey':   dateKey,
          'queueType': queueType,
          'serial':    serial,
          'data':      entryData,
        });
        debugPrint('[TokenScreen] 📥 Queued for sync: $queueType/$serial');
        SyncService().triggerUpload(urgent: true);
      } catch (e) {
        debugPrint('[TokenScreen] Enqueue failed: $e');
      }
    }
  }

  // ── Request patient details edit on token screen (requires approval) ───────
  Future<void> _requestEditPatient() async {
    if (_patientData == null) return;

    try {
      bool isChild = LocalStorageService.isChildPatientRecord(_patientData!);
      final familyCnic = cnicLockedInEdit(_patientData!);
      final cnicCtrl = TextEditingController(
          text: isChild
              ? (_patientData!['guardianCnic']?.toString() ?? '')
              : (_patientData!['cnic']?.toString() ?? ''));
      final nameCtrl = TextEditingController(
          text: LocalStorageService.resolveCanonicalPatientName(_patientData));
      final phoneCtrl = TextEditingController(
          text: _patientData!['phone']?.toString() ?? '');
      final dobCtrl = TextEditingController();
      final reasonCtrl = TextEditingController();
      const validBloodGroups = ['N/A', 'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'];
      final rawBgInit = (_patientData!['bloodGroup']?.toString() ?? 'N/A').trim().toUpperCase();
      String selectedBloodGroup = validBloodGroups.contains(rawBgInit) ? rawBgInit : 'N/A';
      String selectedStatus = _patientData!['status']?.toString() ?? 'Zakat';
      if (_isKarachi && selectedStatus.toLowerCase().contains('non')) {
        selectedStatus = 'Zakat';
      }
      String selectedGender = _patientData!['gender']?.toString() ?? 'Male';
      if (!const ['Male', 'Female', 'Other'].contains(selectedGender)) {
        final g = selectedGender.toLowerCase();
        selectedGender = g.startsWith('f') ? 'Female' : (g.startsWith('m') ? 'Male' : 'Other');
      }

      final dobValue = _patientData!['dob'] ?? _patientData!['dateOfBirth'];
      if (dobValue != null) {
        final birthDate = LocalStorageService.tryParseDob(dobValue);
        if (birthDate != null) {
          dobCtrl.text = DateFormat('dd-MM-yyyy').format(birthDate);
        }
      }
      // Age, like Register (user, 2026-12-14: "the age is not in edit, it should be there").
      final rawAgeInit = _patientData!['age'] ?? _patientData!['patientAge'];
      final ageInit = rawAgeInit is num ? rawAgeInit.toInt() : int.tryParse(rawAgeInit?.toString() ?? '');
      final ageCtrl = TextEditingController(text: ageInit != null && ageInit > 0 ? '$ageInit' : '');
      void ageFromDob(String v) {
        final d = LocalStorageService.tryParseDob(v.trim());
        if (d == null || !RegExp(r'^\d{2}-\d{2}-\d{4}$').hasMatch(v.trim())) return;
        final a = LocalStorageService.calculateAgeFromDob(d.toIso8601String());
        if (a >= 0) ageCtrl.text = '$a';
      }

      await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => StatefulBuilder(
          builder: (ctx, setStateDialog) => Dialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            clipBehavior: Clip.antiAlias,
            child: Container(
              width: 520,
              constraints: const BoxConstraints(maxHeight: 740),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Header
                  Container(
                    padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 14),
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: ctx.comfort.border)),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: ctx.comfort.brand.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.edit_note_rounded, color: ctx.comfort.brand, size: 20),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text('Request Patient Details Edit',
                              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                                  color: ctx.comfort.textPrimary,
                                  fontWeight: FontWeight.w700)),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(ctx),
                          icon: Icon(Icons.close_rounded, color: ctx.comfort.textSecondary, size: 22),
                        ),
                      ],
                    ),
                  ),

                  // Form Body
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Same fields, same order and same look as Register (user, 2026-12-14:
                          // "edit and register should have the exact same view and data").
                          _editChoice(
                            ctx,
                            'Registration Type',
                            Icons.person_add_alt_1_rounded,
                            const ['Adult', 'Child'],
                            isChild ? 'Child' : 'Adult',
                            null,
                            note: 'To change adult / child, use Fix family.',
                          ),
                          _editField(
                            cnicCtrl,
                            isChild ? 'Guardian CNIC (XXXXX-XXXXXXX-X)' : 'CNIC (XXXXX-XXXXXXX-X)',
                            Icons.credit_card,
                            // One place changes a CNIC: the family and the spouse go with it
                            // (user, 2026-12-16). Only a patient with no CNIC gets one here.
                            readOnly: familyCnic.length == 13,
                            formatters: [CNICInputFormatter()],
                            maxLen: 15,
                          ),
                          if (familyCnic.length == 13)
                            ChangeCnicButton(onPressed: () async {
                              Navigator.pop(ctx);
                              final sent = await showFamilyFixDialog(context,
                                  cnic: familyCnic,
                                  branchId: widget.branchId,
                                  seed: [_patientData!, ..._patientsList],
                                  changeCnic: true);
                              if (sent && mounted) setState(() {});
                            }),
                          const SizedBox(height: 4),
                          _editField(
                            phoneCtrl,
                            'Phone Number (optional)',
                            Icons.phone,
                            keyboardType: TextInputType.phone,
                            formatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(11),
                            ],
                            maxLen: 11,
                          ),
                          const SizedBox(height: 4),
                          _editField(nameCtrl, 'Full Name${isChild ? ' (Child)' : ''}', Icons.person),
                          const SizedBox(height: 4),
                          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            SizedBox(
                              width: 135,
                              child: _editField(
                                ageCtrl,
                                'Age (Yrs)',
                                Icons.hourglass_bottom_rounded,
                                keyboardType: TextInputType.number,
                                formatters: [
                                  FilteringTextInputFormatter.digitsOnly,
                                  LengthLimitingTextInputFormatter(3),
                                ],
                                maxLen: 3,
                                // A typed age that disagrees with the date of birth clears the date.
                                onChanged: (v) {
                                  final a = int.tryParse(v.trim());
                                  final d = LocalStorageService.tryParseDob(dobCtrl.text.trim());
                                  if (a != null && d != null &&
                                      LocalStorageService.calculateAgeFromDob(d.toIso8601String()) != a) {
                                    setStateDialog(() => dobCtrl.clear());
                                  }
                                },
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: _editField(
                                dobCtrl,
                                '${isChild ? 'Child ' : ''}Date of Birth (dd-MM-yyyy)',
                                Icons.cake,
                                keyboardType: TextInputType.datetime,
                                formatters: [
                                  FilteringTextInputFormatter.allow(RegExp(r'[0-9-]')),
                                  LengthLimitingTextInputFormatter(10),
                                  DobInputFormatter(),
                                ],
                                maxLen: 10,
                                onChanged: (v) => setStateDialog(() => ageFromDob(v)),
                                suffixIcon: IconButton(
                                  tooltip: 'Pick Date of Birth from Calendar',
                                  icon: Icon(Icons.calendar_month_rounded, color: ctx.comfort.brand, size: 20),
                                  onPressed: () async {
                                    final now = DateTime.now();
                                    final currentDob = LocalStorageService.tryParseDob(dobCtrl.text.trim()) ??
                                        (isChild
                                            ? now.subtract(const Duration(days: 365 * 5))
                                            : now.subtract(const Duration(days: 365 * 25)));
                                    final picked = await showGmwfDatePicker(
                                      context: ctx,
                                      initialDate: currentDob.isAfter(now)
                                          ? now
                                          : (currentDob.year < 1900 ? DateTime(1900) : currentDob),
                                      firstDate: DateTime(1900),
                                      lastDate: now,
                                    );
                                    if (picked != null) {
                                      setStateDialog(() {
                                        dobCtrl.text =
                                            '${picked.day.toString().padLeft(2, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.year}';
                                        ageFromDob(dobCtrl.text);
                                      });
                                    }
                                  },
                                ),
                              ),
                            ),
                          ]),
                          const SizedBox(height: 4),
                          _editDropdown(
                            label: '${isChild ? 'Child ' : ''}Gender',
                            icon: Icons.person_outline,
                            value: selectedGender,
                            items: const ['Male', 'Female', 'Other'],
                            onChanged: (v) {
                              if (v != null) setStateDialog(() => selectedGender = v);
                            },
                          ),
                          const SizedBox(height: 4),
                          _editDropdown(
                            label: '${isChild ? 'Child ' : ''}Blood Group',
                            icon: Icons.bloodtype_outlined,
                            value: selectedBloodGroup,
                            items: validBloodGroups,
                            onChanged: (v) {
                              if (v != null) setStateDialog(() => selectedBloodGroup = v);
                            },
                          ),
                          const SizedBox(height: 8),
                          _editChoice(
                            ctx,
                            'Visit Type',
                            Icons.local_hospital_outlined,
                            _isKarachi ? [BranchLabels.karachiZakatLabel, 'GMWF'] : ['Zakat', 'Non-Zakat', 'GMWF'],
                            (_isKarachi && (selectedStatus == 'Zakat' || selectedStatus == '20')) ? BranchLabels.karachiZakatLabel : selectedStatus,
                            (v) => setStateDialog(() => selectedStatus = (v == BranchLabels.karachiZakatLabel) ? 'Zakat' : v),
                          ),
                          const SizedBox(height: 14),
                          _editField(
                            reasonCtrl,
                            'Reason for Edit Request (Required)',
                            Icons.notes_rounded,
                          ),
                        ],
                      ),
                    ),
                  ),

                  // Actions
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: ctx.comfort.border)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: Text('Cancel',
                                style: TextStyle(
                                    color: ctx.comfort.textSecondary,
                                    fontWeight: FontWeight.w600)),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: () async {
                              final pId = _patientData!['patientId']?.toString() ??
                                  _patientData!['id']?.toString() ?? '';
                              if (pId.isEmpty) return;

                              final trimmedName = nameCtrl.text.trim();
                              if (trimmedName.isEmpty) {
                                AppToast.showSnackBar(
                                  context,
                                  SnackBar(
                                    content: Text('Please enter the patient name.'),
                                    backgroundColor: ctx.comfort.warning,
                                  ),
                                );
                                return;
                              }

                              final reasonText = reasonCtrl.text.trim();
                              if (reasonText.isEmpty) {
                                AppToast.showSnackBar(
                                  context,
                                  SnackBar(
                                    content: Text('Please enter a reason for the edit request.'),
                                    backgroundColor: ctx.comfort.warning,
                                  ),
                                );
                                return;
                              }

                              final newCnic = cnicCtrl.text.trim();
                              // Rule: 1 adult per CNIC — prevent changing an adult's CNIC onto
                              // a CNIC that already belongs to another registered adult.
                              if (!isChild) {
                                final newDigits = newCnic.replaceAll(RegExp(r'\D'), '');
                                final oldDigits = (_patientData!['cnic'] ?? _patientData!['patientCnic'] ?? pId)
                                    .toString()
                                    .replaceAll(RegExp(r'\D'), '');
                                if (newDigits.length == 13 && newDigits != oldDigits) {
                                  final conflictingAdult = LocalStorageService.getLocalAdultByCnic(newCnic);
                                  if (conflictingAdult != null) {
                                    final conflictPid = (conflictingAdult['patientId'] ?? conflictingAdult['id'] ?? '')
                                        .toString()
                                        .replaceAll('-', '')
                                        .toLowerCase();
                                    if (conflictPid != pId.replaceAll('-', '').toLowerCase()) {
                                      final conflictName = LocalStorageService.resolveCanonicalPatientName(conflictingAdult);
                                      AppToast.showSnackBar(
                                        context,
                                        SnackBar(
                                          content: Text(
                                            'Only 1 adult is allowed per CNIC. This CNIC already belongs to '
                                            '${conflictName.isNotEmpty ? conflictName : 'another adult'}.',
                                          ),
                                          backgroundColor: ctx.comfort.warning,
                                          duration: const Duration(seconds: 4),
                                        ),
                                      );
                                      return;
                                    }
                                  }
                                }
                              }

                              final rawDobInput = dobCtrl.text.trim();
                              DateTime? parsedDob;
                              if (rawDobInput.isNotEmpty) {
                                parsedDob = LocalStorageService.tryParseDob(rawDobInput) ??
                                    parseDobDateTime(rawDobInput);
                                if (parsedDob == null) {
                                  AppToast.showSnackBar(
                                    context,
                                    SnackBar(
                                      content: Text('Invalid Date of Birth. Please use dd-MM-yyyy (e.g. 15-08-1990).'),
                                      backgroundColor: ctx.comfort.warning,
                                    ),
                                  );
                                  return;
                                }
                              }

                              final updatedStatus = (_isKarachi && selectedStatus.toLowerCase().contains('non'))
                                  ? 'Zakat'
                                  : selectedStatus;
                              final isoDob = parsedDob?.toIso8601String();
                              final typedAge = int.tryParse(ageCtrl.text.trim());
                              if (isoDob == null && typedAge != null && typedAge > 130) {
                                AppToast.showSnackBar(
                                  context,
                                  SnackBar(
                                    content: const Text('Age can be at most 130.'),
                                    backgroundColor: ctx.comfort.warning,
                                  ),
                                );
                                return;
                              }
                              final calcAge = isoDob != null
                                  ? LocalStorageService.calculateAgeFromDob(isoDob)
                                  : (typedAge != null && typedAge > 0)
                                      ? typedAge
                                      : (_patientData!['age'] is num
                                      ? (_patientData!['age'] as num).toInt()
                                      : int.tryParse(_patientData!['age']?.toString() ?? ''));

                              final proposedData = <String, dynamic>{
                                'name': trimmedName,
                                'patientName': trimmedName,
                                'fullName': trimmedName,
                                'isAdult': !isChild,
                                if (isChild) 'guardianCnic': newCnic,
                                if (!isChild) 'cnic': newCnic,
                                if (!isChild) 'patientCnic': newCnic,
                                'phone': phoneCtrl.text.trim().isNotEmpty
                                    ? phoneCtrl.text.trim()
                                    : null,
                                'status': updatedStatus,
                                'gender': selectedGender,
                                'patientGender': selectedGender,
                                'bloodGroup': selectedBloodGroup.isNotEmpty
                                    ? selectedBloodGroup
                                    : 'N/A',
                                if (isoDob != null) 'dob': isoDob,
                                if (isoDob != null) 'dateOfBirth': isoDob,
                                if (calcAge != null && calcAge >= 0) 'age': calcAge,
                                if (calcAge != null && calcAge >= 0) 'patientAge': calcAge,
                                'branchId': widget.branchId,
                                'reason': reasonText,
                              };

                              final reqId = 'req_patient_edit_${widget.receptionistId}_${DateTime.now().millisecondsSinceEpoch}';
                              final currentDisplayName = LocalStorageService.resolveCanonicalPatientName(_patientData);
                              final reqPayload = <String, dynamic>{
                                'id': reqId,
                                'requestId': reqId,
                                'type': 'patient_edit',
                                'requestType': 'patient_edit',
                                'collection': 'edit_requests',
                                'status': 'pending',
                                'branchId': widget.branchId,
                                if (_capturedDispensaryId != null && _capturedDispensaryId!.isNotEmpty)
                                  'dispensaryId': _capturedDispensaryId,
                                if (_capturedDispensaryId != null && _capturedDispensaryId!.isNotEmpty)
                                  'campId': _capturedDispensaryId,
                                'patientId': pId,
                                'patientName': currentDisplayName.isNotEmpty ? currentDisplayName : trimmedName,
                                'cnic': _patientData!['cnic'],
                                'guardianCnic': _patientData!['guardianCnic'],
                                'originalData': LocalStorageService.sanitize(Map<String, dynamic>.from(_patientData!)),
                                'proposedData': LocalStorageService.sanitize(proposedData),
                                'reason': reasonText,
                                'requestedBy': widget.receptionistId,
                                'requestedByName': widget.receptionistName,
                                'requesterName': widget.receptionistName,
                                'requestedAt': DateTime.now().toIso8601String(),
                                'targetRole': 'supervisor',
                              };

                              // 1. Save locally to local_edit_requests so it shows up immediately in Requests
                              await LocalStorageService.saveLocalEditRequest(reqPayload);

                              // 2. Cloud upload & durable sync queue (when not on a LAN client desk)
                              final uploadsHere = !LanFirestoreGate.isLanDesk;
                              if (uploadsHere) {
                                // Only the queue uploads it (a direct 'pending' write could
                                // undo a decision made meanwhile).
                                await LocalStorageService.enqueueSync({
                                  'type': 'save_edit_request',
                                  'branchId': widget.branchId,
                                  'requestId': reqId,
                                  'collection': 'edit_requests',
                                  'data': reqPayload,
                                });
                                unawaited(SyncService().triggerUpload(urgent: true).catchError((_) {}));
                              }

                              // 3. Broadcast over LAN to Server, Supervisor, and Doctor screens
                              try {
                                RealtimeManager().sendMessage({
                                  ...RealtimeEvents.payload(
                                    type: RealtimeEvents.requestCreated,
                                    branchId: widget.branchId,
                                    data: reqPayload,
                                  ),
                                });
                              } catch (_) {}

                              // 4. Push notification to Supervisor
                              try {
                                CloudMessagingService().notifySupervisorPendingRequests(
                                  branchId: widget.branchId,
                                  requestType: 'Patient Edit',
                                  requesterName: widget.receptionistName,
                                  details: 'Patient edit requested for ${reqPayload['patientName']} ($reasonText)',
                                );
                              } catch (_) {}

                              if (ctx.mounted) Navigator.pop(ctx);

                              if (mounted) {
                                AppToast.showSnackBar(
                                  context,
                                  SnackBar(
                                    content: const Text('✅ Patient edit request sent for approval!'),
                                    backgroundColor: context.comfort.info,
                                    duration: const Duration(seconds: 3),
                                  ),
                                );
                              }
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: ctx.comfort.brand,
                              foregroundColor: ctx.comfort.onBrand,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              elevation: 0,
                            ),
                            child: const Text('Send Edit Request',
                                style: TextStyle(fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      disposeAfterClose([cnicCtrl, nameCtrl, phoneCtrl, dobCtrl, reasonCtrl, ageCtrl]);
    } catch (e, stack) {
      debugPrint('Edit dialog error: $e\n$stack');
    }
  }

  Widget _radioGroup(
    String title,
    List<String> options,
    String current,
    void Function(String) onChanged,
  ) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 12,
          color: context.comfort.textSecondary,
        )),
        const SizedBox(height: 8),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: options
              .map((o) => SizedBox(
                    width: 110,
                    child: RadioListTile<String>(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      title: Text(o, style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: context.comfort.textPrimary,
                      )),
                      value: o,
                      groupValue: current,
                      activeColor: context.comfort.brand,
                      onChanged: (v) => onChanged(v!),
                    ),
                  ))
              .toList(),
        ),
      ]),
    );
  }

  /// A child gets a token only once an adult is saved on the CNIC (user, 2026-12-14:
  /// "children without CNIC can only be given token after an adult is added"). An 18+ member
  /// saved as a child counts as the adult. Returns the guardian CNIC when blocked, else null.
  String? _childNeedsAdult(Map<String, dynamic> patient) {
    if (!LocalStorageService.isChildPatientRecord(patient)) return null;
    if (FamilyNameRules.isGrownChildRecord(patient)) return null;
    final fam = FamilyFix.familyOf(patient, patient['patientId'] ?? patient['id']);
    if (fam.length != 13) return null;
    if (LocalStorageService.getLocalAdultByCnic(fam) != null) return null;
    if (Hive.isBoxOpen(LocalStorageService.patientsBox)) {
      for (final m in FamilyFix.membersOf(Hive.box(LocalStorageService.patientsBox).toMap().entries, fam).values) {
        if (!LocalStorageService.isChildPatientRecord(m) || FamilyNameRules.ageInYears(m) >= 18) return null;
      }
    }
    return fam;
  }

  /// Says why no token, with one button to add the adult (Fix family, sent for approval).
  Future<void> _askToAddAdult(Map<String, dynamic> patient, String fam) async {
    final name = LocalStorageService.resolveCanonicalPatientName(patient);
    final add = await confirmGmwf(
      context,
      title: 'Add the adult first',
      message: '${name.isEmpty ? 'This child' : name} is saved as a child of CNIC '
          '${PatientRecordRules.dashedCnic(fam)}, but no adult is saved on that CNIC.\n\n'
          'A child gets a token only after the adult (the CNIC holder) is added. '
          'Add the adult in Fix family; then issue the token.',
      confirmLabel: 'Add the adult',
    );
    if (!add || !mounted) return;
    final sent = await showFamilyFixDialog(context, cnic: fam, branchId: widget.branchId, seed: [patient, ..._patientsList]);
    if (sent && mounted) setState(() {});
  }

  // ── Vitals dialog ──────────────────────────────────────────────────────────
  /// The medicine block of [patient]: a token made while it stands is for an injection only,
  /// also after the doctor's approval. Null after an emergency approval (a full new visit).
  Map<String, dynamic>? _medicineTaken(Map<String, dynamic> patient) {
    final id = _getRestrictionId(patient);
    final day = CampSessionService.resolveShiftAndDateKey(null, widget.branchId).dateKey;
    for (final k in {id, '${patient['patientId'] ?? id}'}) {
      if (InjectionVisit.isEmergency(LocalStorageService.getTokenException(widget.branchId, k, dateKey: day))) {
        return null;
      }
    }
    return LocalStorageService.isPatientBlockedByMedicine(widget.branchId, id, patient);
  }

  void _showVitalsDialog() async {
    if (_isVitalsDialogOpen || !mounted) return;
    final dialogPatient = _patientData;
    if (dialogPatient == null) return;
    final needsAdult = _childNeedsAdult(dialogPatient);
    if (needsAdult != null) {
      await _askToAddAdult(dialogPatient, needsAdult);
      return;
    }
    final hasVitalsToday = _hasVitalsTokenToday(dialogPatient);
    final hasRegularToday = _hasRegularTokenToday(dialogPatient);
    // Sugar test type is asked only where the branch switch is on for this camp + session
    // (default: Karachi › Haji Camp › evening). Same camp / session the token will get.
    final shiftNow = CampSessionService.resolveShiftAndDateKey(CampSessionService.getAuthoritativeTime(), widget.branchId);
    final campNow = _capturedDispensaryId ?? CampSessionService.getActiveCamp(widget.branchId);
    final careOn = BranchDeskSettings.careDetailsOn(widget.branchId, camp: campNow, session: shiftNow.session);
    if (careOn) await DiabeticMemory.ensureOpen();
    if (!mounted) return;
    final knownDiabetic = careOn &&
        DiabeticMemory.isKnown(LocalStorageService.resolveIndividualPatientId(dialogPatient), dialogPatient);

    // Hybrid: open inside the token pane's own Navigator (receptionist_screen
    // `_tokenPane`), so the other panes stay visible (user, 2026-12-09).
    final navigator = Navigator.of(context, rootNavigator: !widget.isCompactHybrid);
    _isVitalsDialogOpen = true;
    try {
      final route = DialogRoute<void>(
        context: context,
        barrierDismissible: true,
        barrierColor: widget.isCompactHybrid ? Colors.transparent : Colors.black54,
        barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
        themes: InheritedTheme.capture(from: context, to: navigator.context),
        builder: (_) => _VitalsInputDialog(
          inPane: widget.isCompactHybrid,
          patientData: dialogPatient,
          medicineTaken: _medicineTaken(dialogPatient),
          needsDoctor: _medicineRestriction != null,
          hasVitalsToday: hasVitalsToday,
          hasRegularToday: hasRegularToday,
          liveTokens: () => (vitals: _hasVitalsTokenToday(dialogPatient), regular: _hasRegularTokenToday(dialogPatient)),
          allowVitalsToken: _isVitalsTokenAllowed,
          userId: widget.receptionistId,
          careDetails: careOn,
          knownDiabetic: knownDiabetic,
          onSubmitted: ({
            required String bp,
            required String temp,
            required String tempUnit,
            required String sugar,
            required String? sugarType,
            required bool? diabetic,
            required String weight,
            required int suggestedDays,
            required bool isVitalsOnly,
          }) {
            _generateToken(
              bp: bp,
              temp: temp,
              tempUnit: tempUnit,
              sugar: sugar,
              sugarType: sugarType,
              diabetic: diabetic,
              weight: weight,
              suggestedDays: suggestedDays,
              isVitalsOnly: isVitalsOnly,
              forPatient: dialogPatient,
            );
          },
        ),
      );
      _vitalsRoute = route;
      _vitalsNavigator = navigator;
      await navigator.push(route);
    } finally {
      _isVitalsDialogOpen = false;
      _vitalsRoute = null;
      _vitalsNavigator = null;
    }
  }

  DialogRoute<void>? _vitalsRoute;
  NavigatorState? _vitalsNavigator;

  /// A different patient is being loaded while Enter Vitals is open (Hybrid: the
  /// other panes stay usable). Close the dialog so its vitals are never taken for
  /// the new patient; the receptionist opens it again for the new one.
  void _closeVitalsDialogForNewPatient() {
    final route = _vitalsRoute;
    final nav = _vitalsNavigator;
    if (route == null || nav == null || !route.isActive) return;
    if (route.isCurrent) {
      nav.pop();
    } else {
      nav.removeRoute(route);
      _isVitalsDialogOpen = false;
      _vitalsRoute = null;
      _vitalsNavigator = null;
    }
    AppToast.showSnackBar(context, const SnackBar(
      content: Text('Enter Vitals was closed because another patient was opened. Nothing was issued.'),
      duration: Duration(seconds: 4),
    ));
  }

  /// [emergency]: a full new visit for a patient who already has medicine or a token today;
  /// otherwise a patient with medicine is asked for an injection-only visit.
  Future<void> _requestTokenException({bool emergency = false}) async {
    if (_patientData == null) return;
    final rule = _exceptionRuleFor(emergency: emergency);
    final waiting = _waitingTokenText();
    if (rule == BranchDeskSettings.exceptionOff || waiting != null) {
      unawaited(GmwfNotify.warn(context, waiting ?? 'This branch does not give this kind of visit.'));
      return;
    }
    final auto = rule == BranchDeskSettings.exceptionAuto;
    String? why;
    if (emergency) {
      why = await askEmergencyReason(context,
          patient: LocalStorageService.resolveCanonicalPatientName(_patientData), noApproval: auto);
      if (why == null || !mounted || _patientData == null) return;
    }
    setState(() => _isLoading = true);

    try {
      final rId = _getRestrictionId(_patientData!);
      final pId = _patientData!['patientId']?.toString() ?? '';

      // Pass the patient so the same lookup as the block itself runs. An emergency approval
      // ends the record that blocks, so it names that one; an injection approval keeps it and
      // names the patient.
      final blocking = LocalStorageService.isPatientBlockedByMedicine(widget.branchId, rId, _patientData);
      final blockingId = blocking?['patientId']?.toString() ?? '';
      final matchedId = blocking == null ? pId : (emergency && blockingId.isNotEmpty ? blockingId : rId);
      final extra = <String, dynamic>{
        if (emergency) InjectionVisit.emergencyField: true,
        if (emergency) InjectionVisit.emergencyReasonField: why,
      };

      final patientName = LocalStorageService.resolveCanonicalPatientName(_patientData).isNotEmpty
          ? LocalStorageService.resolveCanonicalPatientName(_patientData)
          : 'Unknown';

      final requestData = <String, dynamic>{
        'requestType':     'token_exception',
        if (blocking != null && !emergency) InjectionVisit.field: true,
        ...extra,
        'status':          'pending',
        'patientId':       matchedId,
        'patientName':     patientName,
        'cnic':            _patientData!['cnic'],
        'guardianCnic':    _patientData!['guardianCnic'],
        'restriction':     {
          ...?blocking,
          if (blocking == null) ...{
            'reason': 'Token already issued today for this patient',
            'remainingDays': 0,
          },
          ...extra,
        },
        'requestedBy':     widget.receptionistId,
        'requestedByName': widget.receptionistName,
        'requestedAt':     DateTime.now().toIso8601String(),
        'targetRole':      'doctor',
        'branchId':        widget.branchId,
      };

      final docId = 'req_exception_${widget.receptionistId}_${DateTime.now().millisecondsSinceEpoch}';

      if (auto) {
        await _giveExceptionAtOnce(docId, requestData, emergency: emergency, why: why);
        return;
      }

      // Local copy and the LAN message come first: the cloud write used to be awaited before
      // them (up to 15–30 s without internet), so the doctor got the request late. A desk
      // linked to the LAN does not upload at all — the server uploads it once.
      final uploadsHere = !LanFirestoreGate.isLanDesk;
      if (uploadsHere) {
        unawaited(CloudDb.instance
            .collection('branches')
            .doc(widget.branchId)
            .collection('edit_requests')
            .doc(docId)
            .set({
          ...requestData,
          'requestedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true)).then<void>((_) {}, onError: (Object e) {
          debugPrint('[TokenScreen] Firestore offline — queued: $docId ($e)');
        }));
      }

      await LocalStorageService.saveLocalEditRequest({
        ...requestData,
        'id': docId,
        'requestId': docId,
        'branchId': widget.branchId,
        'status': 'pending',
        'requestedAt': DateTime.now().toIso8601String(),
      });

      if (uploadsHere) await LocalStorageService.enqueueSync({
        'type':      'save_token_exception_request',
        'branchId':  widget.branchId,
        'requestId': docId,
        'data':      requestData,
      });

      RealtimeManager().sendMessage({
        ...RealtimeEvents.payload(
          type:     RealtimeEvents.tokenExceptionRequest,
          branchId: widget.branchId,
          data: {
            'requestId':   docId,
            'patientId':   matchedId,
            'patientName': patientName,
            if (blocking != null && !emergency) InjectionVisit.field: true,
            ...extra,
            'restriction': requestData['restriction'],
            'branchId':    widget.branchId,
          },
        ),
      });

      try {
        CloudMessagingService().notifySupervisorPendingRequests(
          branchId: widget.branchId,
          requestType: 'Token Exception',
          requesterName: widget.receptionistName,
          details: 'Token exception requested for $patientName',
        );
      } catch (e) {
        debugPrint('[TokenScreen] Supervisor notification error: $e');
      }

      setState(() {
        _isExceptionPending = true;
        _exceptionRequestId = docId;
        _isLoading = false;
      });

      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(
          content: Text('✅ Exception request sent to Doctor!'),
          backgroundColor: context.comfort.info,
        ));
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(
          content: Text('❌ Failed to send request: $e'),
          backgroundColor: context.comfort.danger,
        ));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// What this branch does with the exception the button asks for.
  String _exceptionRuleFor({required bool emergency}) => BranchDeskSettings.exceptionRule(
      widget.branchId,
      (!emergency && _medicineRestriction != null ? TokenException.injection : TokenException.newVisit).setting);

  Widget _exceptionNote(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: context.comfort.textPrimary)),
      );

  /// "Token #006 … is still waiting", or null.
  String? _waitingTokenText() {
    final all = <Map<String, dynamic>>[];
    _getPatientTodayToken(_patientData!, isVitalsOnly: false, all: all);
    return TokenExceptionRules.cannotAsk(all, LocalStorageService.formatCanonicalSerialForDisplay);
  }

  /// No doctor needed in this branch (Branches management): the exception is given here and
  /// travels as an approval, with the whole request so it is kept like any other.
  Future<void> _giveExceptionAtOnce(String docId, Map<String, dynamic> request,
      {required bool emergency, String? why}) async {
    final day = CampSessionService.resolveShiftAndDateKey(null, widget.branchId).dateKey;
    final now = DateTime.now().toIso8601String();
    final reason = why ?? 'No approval needed in this branch';
    final data = <String, dynamic>{
      ...request,
      'id': docId,
      'requestId': docId,
      'status': 'approved',
      'noApprovalNeeded': true,
      'reason': reason,
      'doctorReason': reason,
      'approvedBy': widget.receptionistName,
      'approvedAt': now,
      'reviewedAt': now,
      'dateKey': day,
    };
    await LocalStorageService.saveLocalEditRequest(data);
    await LocalStorageService.grantTokenException(widget.branchId, '${request['patientId']}',
        dateKey: day, reason: reason, approvedBy: widget.receptionistName, requestId: docId, emergency: emergency);
    if (!LanFirestoreGate.isLanDesk) {
      await LocalStorageService.enqueueSync({
        'type': 'approve_token_exception',
        'branchId': widget.branchId,
        'requestId': docId,
        'patientId': request['patientId'],
        'data': data,
      });
    }
    RealtimeManager().sendMessage(RealtimeEvents.payload(
        type: RealtimeEvents.tokenExceptionApproved, branchId: widget.branchId, data: data));
    _issuedTokenKeysThisSession.clear();
    if (!mounted) return;
    setState(() {
      _hasTokenToday = false;
      _medicineRestriction = null;
      _isExceptionPending = false;
      _exceptionRequestId = null;
    });
    unawaited(GmwfNotify.done(context, 'The token can be issued now', detail: 'No approval is needed in this branch.'));
  }

  /// One labelled choice row for the edit window, as wide as the fields (user, 2026-12-14:
  /// "fix view": the visit type sat in a half-width box with "Non-Zakat" broken over two lines).
  /// [onChanged] null = shown only.
  Widget _editChoice(BuildContext ctx, String label, IconData icon, List<String> options, String? selected,
      ValueChanged<String>? onChanged, {String? note}) {
    final c = ctx.comfort;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Icon(icon, size: 18, color: c.brand),
          const SizedBox(width: 8),
          Text(label, style: TextStyle(color: c.textSecondary, fontWeight: FontWeight.w700, fontSize: 13)),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          for (final (i, o) in options.indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: InkWell(
                onTap: onChanged == null ? null : () => onChanged(o),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  height: 40,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    color: o == selected ? c.brand : c.surface,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: o == selected ? c.brand : c.border),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (o == selected) ...[
                      Icon(Icons.check_rounded, size: 16, color: c.surface),
                      const SizedBox(width: 4),
                    ],
                    Flexible(
                      child: Text(o,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                            color: o == selected ? c.surface : (onChanged == null ? c.textMuted : c.textPrimary),
                          )),
                    ),
                  ]),
                ),
              ),
            ),
          ],
        ]),
        if (note != null) ...[
          const SizedBox(height: 6),
          Text(note, style: TextStyle(color: c.textMuted, fontSize: 11.5)),
        ],
      ]),
    );
  }

  Widget _editField(
    TextEditingController ctrl,
    String label,
    IconData icon, {
    bool readOnly = false,
    List<TextInputFormatter>? formatters,
    int? maxLen,
    TextInputType? keyboardType,
    Widget? suffixIcon,
    ValueChanged<String>? onChanged,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: ctrl,
        readOnly: readOnly,
        onChanged: onChanged,
        keyboardType: keyboardType,
        inputFormatters: formatters,
        maxLength: maxLen,
        buildCounter: maxLen != null ? (_, {required currentLength, required isFocused, maxLength}) => null : null,
        style: TextStyle(
          fontSize: 14,
          color: context.comfort.textPrimary,
          fontWeight: FontWeight.w500,
        ),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: TextStyle(
            color: context.comfort.textSecondary,
            fontWeight: FontWeight.w500,
            fontSize: 12,
          ),
          isDense: true,
          prefixIcon: Icon(icon, color: context.comfort.textSecondary, size: 20),
          suffixIcon: suffixIcon,
          filled: true,
          fillColor: readOnly ? context.comfort.surfaceSunken : context.comfort.surface,
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: context.comfort.border)),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: context.comfort.border)),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: context.comfort.brand, width: 2)),
          contentPadding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
        ),
      ),
    );
  }

  Widget _editDropdown({
    required String label,
    required IconData icon,
    required String value,
    required List<String> items,
    required ValueChanged<String?> onChanged,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      child: DropdownButtonFormField<String>(
        initialValue: items.contains(value) ? value : items.first,
        isExpanded: true,
        dropdownColor: context.comfort.surface,
        icon: Icon(Icons.keyboard_arrow_down_rounded, color: context.comfort.textSecondary),
        style: TextStyle(
          fontSize: 14,
          color: context.comfort.textPrimary,
          fontWeight: FontWeight.w500,
        ),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: TextStyle(
            color: context.comfort.textSecondary,
            fontWeight: FontWeight.w500,
            fontSize: 12,
          ),
          isDense: true,
          prefixIcon: Icon(icon, color: context.comfort.textSecondary, size: 20),
          filled: true,
          fillColor: context.comfort.surface,
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: context.comfort.border)),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: context.comfort.border)),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: context.comfort.brand, width: 2)),
          contentPadding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
        ),
        items: items
            .map((e) => DropdownMenuItem<String>(
                  value: e,
                  child: Text(
                    e,
                    style: TextStyle(
                      fontSize: 14,
                      color: context.comfort.textPrimary,
                    ),
                  ),
                ))
            .toList(),
        onChanged: onChanged,
      ),
    );
  }

  // ── Build ──────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final isMobile       = GBreakpoint.isMobile(context);
    final containerWidth = isMobile ? double.infinity : 560.0;
    final c = context.comfort;

    // Hybrid desk: when the Reception pane is short, shrink (or drop) the logo
    // so the CNIC field and patient card stay in view without scrolling.
    return LayoutBuilder(builder: (context, paneBox) {
    final paneHeight = paneBox.maxHeight;
    final shortPane = widget.isCompactHybrid && paneHeight.isFinite && paneHeight < 460;
    // Compact header (logo beside the token number, smaller search) only on smaller
    // screens or a short panel; bigger screens keep the original centred style
    // (user, 2026-12-03).
    final compact = isMobile || shortPane || MediaQuery.sizeOf(context).width < 1440;
    final logoHeight = compact
        ? (isMobile ? 56.0 : (shortPane ? 52.0 : 72.0))
        : (widget.isCompactHybrid ? 108.0 : 140.0);

    Widget flankLine(bool toLogo) => Expanded(
          child: Container(
            height: 1.5,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: toLogo
                    ? [c.brand.withValues(alpha: 0.04), c.brand.withValues(alpha: 0.55)]
                    : [c.brand.withValues(alpha: 0.55), c.brand.withValues(alpha: 0.04)],
              ),
            ),
          ),
        );
    Widget diamond() => Transform.rotate(
          angle: 0.785398,
          child: Container(width: 5.5, height: 5.5, color: c.brand.withValues(alpha: 0.65)),
        );

    // Original big-screen header: status pill, large token number, logo between two
    // fading lines, "Issue Token" title.
    final bigHeader = Column(mainAxisSize: MainAxisSize.min, children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
        decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(20)),
        child: Text('Next Token • Ready',
            style: TextStyle(color: c.brand, fontWeight: FontWeight.w700, fontSize: 12.5)),
      ),
      const SizedBox(height: 8),
      Text(
        _nextSerial ?? 'Loading...',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900, color: c.textPrimary, letterSpacing: 0.4),
      ),
      const SizedBox(height: 12),
      Row(children: [
        flankLine(true),
        diamond(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Image.asset('assets/logo/gmwf-1.webp', height: logoHeight),
        ),
        diamond(),
        flankLine(false),
      ]),
      const SizedBox(height: 8),
      Text('Issue Token', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: c.textPrimary)),
    ]);
    return Container(
      color: Colors.transparent,
      child: Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
              horizontal: isMobile ? 8 : 12,
              vertical:   8),
          child: Container(
            width: containerWidth,
            padding: EdgeInsets.symmetric(horizontal: isMobile ? 4 : 8, vertical: 8),
            child: Stack(children: [
              Column(mainAxisSize: MainAxisSize.min, children: [
                // Compact header on smaller screens (user, 2026-12-03): GMWF logo on the
                // start side, the status, next token number and "Issue Token" beside it.
                if (!compact) bigHeader else Row(
                  children: [
                    Image.asset('assets/logo/gmwf-1.webp', height: logoHeight),
                    SizedBox(width: isMobile ? 12 : 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                            decoration: BoxDecoration(
                              color: c.brandSoft,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              'Next Token • Ready',
                              style: TextStyle(color: c.brand, fontWeight: FontWeight.w700, fontSize: 11.5),
                            ),
                          ),
                          const SizedBox(height: 4),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              _nextSerial ?? 'Loading...',
                              style: TextStyle(
                                fontSize: isMobile ? 20 : 24,
                                fontWeight: FontWeight.w900,
                                color: c.textPrimary,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                          Text(
                            'Issue Token',
                            style: TextStyle(fontSize: isMobile ? 13.5 : 14.5, fontWeight: FontWeight.w700, color: c.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                SizedBox(height: isMobile ? 12 : (shortPane ? 10 : (compact ? 14 : 16))),
                // CNIC field
                TextField(
                  controller:   cnicController,
                  focusNode:    _cnicFocusNode,
                  maxLength:    15,
                  keyboardType: TextInputType.number,
                  cursorColor:  c.brand,
                  onChanged: (v) {
                    final d = v.replaceAll(RegExp(r'[^0-9]'), '');
                    if (d.startsWith('03')) {
                      final phoneDigits = d.length > 11 ? d.substring(0, 11) : d;
                      cnicController.value = TextEditingValue(
                          text: phoneDigits,
                          selection: TextSelection.collapsed(offset: phoneDigits.length));
                    } else {
                      final cnicDigits = d.length > 13 ? d.substring(0, 13) : d;
                      final f = _formatCnic(cnicDigits);
                      cnicController.value = TextEditingValue(
                          text: f,
                          selection: TextSelection.collapsed(offset: f.length));
                    }

                    _searchDebounceTimer?.cancel();
                    if (d.isEmpty) {
                      if (_patientData != null || _patientsList.isNotEmpty || _errorMessage != null) {
                        setState(() {
                          _patientData = null;
                          _patientsList.clear();
                          _errorMessage = null;
                          _hasTokenToday = false;
                        });
                      }
                      return;
                    }

                    final hasLetters = RegExp(r'[a-zA-Z]').hasMatch(v);
                    final isPhonePrefix = d.startsWith('03') || d.startsWith('923');
                    final isFullCnic = !hasLetters && !isPhonePrefix && d.length == 13;
                    final isFullPhone = !hasLetters &&
                        ((d.startsWith('03') && d.length == 11) ||
                         (d.startsWith('92') && d.length == 12));
                    final isNameSearch = hasLetters && !v.contains('_child_') && v.trim().length >= 3;
                    final isIdSearch = v.contains('_child_');

                    if (isFullCnic || isFullPhone || isNameSearch || isIdSearch) {
                      _searchDebounceTimer = Timer(const Duration(milliseconds: 300), () {
                        if (mounted) _searchPatient();
                      });
                    } else {
                      if (_patientData != null || _patientsList.isNotEmpty || _errorMessage != null) {
                        setState(() {
                          _patientData = null;
                          _patientsList.clear();
                          _errorMessage = null;
                          _hasTokenToday = false;
                        });
                      }
                    }
                  },
                  onSubmitted: (_) => triggerSearch(),
                  style: TextStyle(color: c.textPrimary),
                  decoration: InputDecoration(
                    hintText:    'Guardian CNIC or Phone',
                    hintStyle:   TextStyle(color: c.textMuted, fontSize: compact ? 13 : 13.5),
                    counterText: '',
                    isDense: compact,
                    prefixIcon:  Icon(Icons.search_rounded, color: c.textSecondary, size: compact ? 18 : 20),
                    suffixIcon:  cnicController.text.isNotEmpty
                        ? IconButton(
                            icon: Icon(Icons.arrow_forward_rounded, color: c.brand, size: 20),
                            tooltip: 'Search',
                            onPressed: triggerSearch,
                          )
                        : null,
                    filled: true,
                    fillColor: c.surface,
                    contentPadding: compact
                        ? const EdgeInsets.symmetric(horizontal: 14, vertical: 11)
                        : const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                    enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(compact ? 12 : 24),
                        borderSide: BorderSide(color: c.borderStrong)),
                    focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(compact ? 12 : 24),
                        borderSide: BorderSide(color: c.brand, width: compact ? 1.6 : 1.8)),
                  ),
                ),
                SizedBox(height: compact ? 10 : 12),

                if (_patientData == null && _patientsList.isEmpty)
                  SizedBox(
                    width: double.infinity,
                    height: compact ? 40 : 46,
                    child: ElevatedButton(
                      onPressed: () {
                        if (cnicController.text.trim().isNotEmpty) {
                          triggerSearch();
                        } else if (widget.onPatientNotFound != null) {
                          widget.onPatientNotFound!('');
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: c.brand,
                        foregroundColor: c.onBrand,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.medical_services_outlined, size: 17),
                          SizedBox(width: 8),
                          Text(
                            'Register Patient / Issue Token',
                            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                          ),
                          SizedBox(width: 8),
                          Icon(Icons.arrow_forward_rounded, size: 16),
                        ],
                      ),
                    ),
                  ),

                if (_errorMessage != null)
                  Container(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                        color: c.dangerBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.danger.withValues(alpha: 0.45))),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Icon(Icons.error_outline,
                              color: c.danger, size: 18),
                          const SizedBox(width: 8),
                          Expanded(child: Text(_errorMessage!,
                              style: TextStyle(
                                  color: c.danger,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600))),
                        ]),
                        if (widget.onPatientNotFound != null && cnicController.text.trim().isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: c.brand,
                                foregroundColor: c.onBrand,
                                elevation: 0,
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                              ),
                              icon: const Icon(Icons.person_add, size: 16),
                              label: const Text('Register Patient Now', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                              onPressed: () {
                                final d = cnicController.text.replaceAll(RegExp(r'[^0-9]'), '');
                                final formatted = d.length == 13 ? _formatCnic(d) : cnicController.text.trim();
                                widget.onPatientNotFound!(formatted);
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),

                if (_patientData == null && _patientsList.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  _familyListView(context, isMobile),
                  const SizedBox(height: 16),
                ] else if (_patientData != null) ...[
                  const SizedBox(height: 8),
                  if (_patientsList.length > 1) ...[
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        onPressed: () => setState(() => _patientData = null),
                        icon: Icon(Icons.close_rounded, size: 16, color: c.textSecondary),
                        label: Text('Deselect Patient',
                            style: TextStyle(
                                color: c.textSecondary,
                                fontWeight: FontWeight.w700,
                                fontSize: 12.5)),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          backgroundColor: c.surfaceSunken,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                              side: BorderSide(color: c.border)),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  () {
                    final vitalsTodayToken = _getPatientTodayToken(_patientData!, isVitalsOnly: true);
                    final regularTodayToken = _getPatientTodayToken(_patientData!, isVitalsOnly: false);
                    final hasVitalsToday = _isVitalsTokenAllowed && vitalsTodayToken != null;
                    final hasRegularToday = regularTodayToken != null;
                    final hasBothToday = hasVitalsToday && hasRegularToday;
                    final selectedIsChild = LocalStorageService.isChildPatientRecord(_patientData!);
                    final selectedGuardianName = selectedIsChild ? _resolveChildGuardianName(_patientData!) : null;

                    return Container(
                      padding: EdgeInsets.all(isMobile ? 12 : 16),
                      decoration: BoxDecoration(
                        color: c.surfaceSunken,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.borderStrong),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                child: Wrap(
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    Text(
                                      _getPatientDisplayName(_patientData!),
                                      style: TextStyle(
                                          fontSize:   isMobile ? 16.5 : 18,
                                          color:      c.textPrimary,
                                          fontWeight: FontWeight.w800),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: selectedIsChild ? c.infoBg : c.brandSoft,
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: (selectedIsChild ? c.info : c.brand).withValues(alpha: 0.35),
                                        ),
                                      ),
                                      child: Text(
                                        selectedIsChild ? 'Child' : 'Adult',
                                        style: TextStyle(
                                          color: selectedIsChild ? c.info : c.brand,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    _buildCategoryBadge(),
                                    Builder(builder: (context) {
                                      final staffInfo = StaffPatientLinkService.getStaffInfoFromPatientMap(_patientData);
                                      if (staffInfo != null) {
                                        return StaffPatientLinkService.buildStaffBadge(staffInfo, isDark: Theme.of(context).brightness == Brightness.dark);
                                      }
                                      return const SizedBox.shrink();
                                    }),
                                  ],
                                ),
                              ),
                              IconButton(
                                icon: Icon(Icons.history_rounded,
                                    color: c.brand, size: 22),
                                tooltip: 'Audit History',
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                onPressed: () {
                                  final pId = _patientData!['patientId']?.toString() ?? _patientData!['id']?.toString() ?? '';
                                  PatientAuditHistoryDialog.show(
                                    context,
                                    patientId: pId,
                                    patientName: _getPatientDisplayName(_patientData!),
                                    branchId: widget.branchId,
                                  );
                                },
                              ),
                              const SizedBox(width: 12),
                              IconButton(
                                icon: Icon(Icons.edit_rounded,
                                    color: c.warning, size: 22),
                                tooltip: 'Edit Details',
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                onPressed: _requestEditPatient,
                              ),
                              const SizedBox(width: 8),
                              // Fix the whole family (user, 2026-12-09): who holds the CNIC,
                              // children, names / dates, remove a person — sent for approval.
                              Builder(builder: (_) {
                                final fam = FamilyFix.familyOf(_patientData!, _patientData!['patientId']);
                                if (fam.length != 13) return const SizedBox.shrink();
                                final issues = familyFixProblems(fam);
                                return TextButton.icon(
                                  style: TextButton.styleFrom(
                                    foregroundColor: issues.isEmpty ? c.textSecondary : c.warning,
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  onPressed: () async {
                                    final sent = await showFamilyFixDialog(context,
                                        cnic: fam,
                                        branchId: widget.branchId,
                                        seed: [_patientData!, ..._patientsList]);
                                    if (sent && mounted) setState(() {});
                                  },
                                  icon: Icon(issues.isEmpty ? Icons.family_restroom_rounded : Icons.report_problem_rounded, size: 18),
                                  label: Text(issues.isEmpty ? 'Fix family' : 'Fix family (${issues.length})'),
                                );
                              }),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (selectedIsChild && selectedGuardianName != null && selectedGuardianName.isNotEmpty)
                                _infoBadge(Icons.family_restroom_rounded, 'Guardian: $selectedGuardianName'),
                              _infoBadge(Icons.badge_outlined, () {
                                final i = _getDisplayCnicInfo(_patientData!);
                                return '${i.label}: ${i.cnic}';
                              }()),
                              _infoBadge(Icons.phone_outlined,
                                  'Phone: ${_getPatientDisplayPhone(_patientData!)}'),
                              if ((_patientData!['age'] ?? _patientData!['patientAge']) != null &&
                                  ((_patientData!['age'] ?? _patientData!['patientAge']).toString().trim() != '0'))
                                _infoBadge(Icons.calendar_today_outlined,
                                    'Age: ${_patientData!['age'] ?? _patientData!['patientAge']} yrs'),
                              if ((_patientData!['gender'] ?? _patientData!['patientGender']) != null &&
                                  (_patientData!['gender'] ?? _patientData!['patientGender']).toString().trim().isNotEmpty &&
                                  (_patientData!['gender'] ?? _patientData!['patientGender']).toString().trim().toLowerCase() != 'unknown')
                                _infoBadge(Icons.wc_rounded,
                                    'Gender: ${_patientData!['gender'] ?? _patientData!['patientGender']}'),
                              if (LocalStorageService.tryParseDob(_patientData!['dob'] ?? _patientData!['dateOfBirth']) != null)
                                _infoBadge(
                                  Icons.cake_outlined,
                                  'DOB: ${DateFormat('dd-MM-yyyy').format(LocalStorageService.tryParseDob(_patientData!['dob'] ?? _patientData!['dateOfBirth'])!)}',
                                ),
                              if (_patientData!['bloodGroup'] != null &&
                                  _patientData!['bloodGroup'].toString().trim().isNotEmpty &&
                                  _patientData!['bloodGroup'].toString().trim().toUpperCase() != 'N/A')
                                _infoBadge(Icons.bloodtype_outlined,
                                    'Blood: ${_patientData!['bloodGroup'].toString().trim().toUpperCase()}'),
                            ],
                          ),
                          if ((hasBothToday && _isVitalsTokenAllowed) || ((hasRegularToday || hasVitalsToday) && !_isVitalsTokenAllowed)) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                  color: c.dangerBg,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                      color: c.danger.withValues(alpha: 0.6))),
                              child: Column(
                                children: [
                                  Row(children: [
                                    Icon(Icons.warning_amber_rounded,
                                        color: c.danger, size: 22),
                                    const SizedBox(width: 8),
                                    Expanded(child: Text(
                                      (regularTodayToken?['status'] == 'skipped' || vitalsTodayToken?['status'] == 'skipped')
                                          ? 'Patient skipped twice today. Doctor exception required'
                                          : (_isVitalsTokenAllowed
                                              ? 'Both tokens (Vitals Inspection & Regular Visit) issued today'
                                              : 'Token (#${LocalStorageService.formatCanonicalSerialForDisplay(regularTodayToken?['serial']?.toString() ?? vitalsTodayToken?['serial']?.toString())}) already issued today'),
                                      style: TextStyle(
                                          color:      c.danger,
                                          fontWeight: FontWeight.bold,
                                          fontSize:   13),
                                    )),
                                  ]),
                                  const SizedBox(height: 10),
                                  if (_waitingTokenText() case final String text)
                                    _exceptionNote(text)
                                  else if (_exceptionRuleFor(emergency: true) == BranchDeskSettings.exceptionOff)
                                    _exceptionNote('A second visit on one day is switched off for this branch.')
                                  else ElevatedButton.icon(
                                    onPressed: (_isLoading || _isExceptionPending)
                                        ? null
                                        : () => _requestTokenException(emergency: !(regularTodayToken?['status'] == 'skipped' || vitalsTodayToken?['status'] == 'skipped')),
                                    icon: Icon(
                                      _isExceptionPending ? Icons.hourglass_top : Icons.emergency_share_outlined,
                                      size: 18),
                                    label: Text(_isExceptionPending ? 'Waiting for the doctor…' : _exceptionRuleFor(emergency: true) == BranchDeskSettings.exceptionAuto ? 'New visit today' : (regularTodayToken?['status'] == 'skipped' || vitalsTodayToken?['status'] == 'skipped') ? 'Request Exception from Doctor' : 'Emergency: ask doctor for a new visit'),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: _isExceptionPending ? c.warning.withValues(alpha: 0.75) : c.warning,
                                      foregroundColor: c.onBrand,
                                      minimumSize: const Size(double.infinity, 40),
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ] else if (hasVitalsToday && !hasRegularToday && _isVitalsTokenAllowed) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: c.infoBg,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: c.info.withValues(alpha: 0.45)),
                              ),
                              child: Row(children: [
                                Icon(Icons.info_outline, color: c.info, size: 20),
                                const SizedBox(width: 8),
                                Expanded(child: Text(
                                  '🩺 Vitals token (#${LocalStorageService.formatCanonicalSerialForDisplay(vitalsTodayToken['serial']?.toString())}) taken. 🟢 Regular visit token still available today.',
                                  style: TextStyle(
                                    color: c.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                )),
                              ]),
                            ),
                          ] else if (hasRegularToday && !hasVitalsToday && _isVitalsTokenAllowed) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: c.brandSoft,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: c.brand.withValues(alpha: 0.45)),
                              ),
                              child: Row(children: [
                                Icon(Icons.info_outline, color: c.brand, size: 20),
                                const SizedBox(width: 8),
                                Expanded(child: Text(
                                  '🎟️ Regular visit token (#${LocalStorageService.formatCanonicalSerialForDisplay(regularTodayToken['serial']?.toString())}) taken. 🩺 Vitals inspection token still available today.',
                                  style: TextStyle(
                                    color: c.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                )),
                              ]),
                            ),
                          ],
                          if (_medicineRestriction != null && !hasBothToday) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                  color: c.warningBg,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: c.warning.withValues(alpha: 0.5))),
                              child: Column(
                                children: [
                                  Row(children: [
                                    Icon(Icons.medication_liquid_outlined,
                                        color: c.warning, size: 22),
                                    const SizedBox(width: 8),
                                    Expanded(child: Text(
                                      '${InjectionVisit.takenText(_medicineRestriction)} '
                                      'No medicine again. ${_exceptionRuleFor(emergency: false) == BranchDeskSettings.exceptionAsk ? 'If an injection is needed, the doctor has to approve it.' : ''}${_isVitalsTokenAllowed ? ' A vitals check is still allowed.' : ''}',
                                      style: TextStyle(
                                          color:      c.warning,
                                          fontWeight: FontWeight.bold,
                                          fontSize:   13),
                                    )),
                                  ]),
                                  const SizedBox(height: 10),
                                  if (_waitingTokenText() case final String text) _exceptionNote(text),
                                  if (_exceptionRuleFor(emergency: false) == BranchDeskSettings.exceptionOff)
                                    _exceptionNote('Injection-only visits are switched off for this branch.')
                                  else ElevatedButton.icon(
                                    onPressed: (_isLoading || _isExceptionPending) ? null : _requestTokenException,
                                    icon: Icon(
                                      _isExceptionPending ? Icons.hourglass_top : Icons.emergency_share_outlined,
                                      size: 18),
                                    label: Text(_isExceptionPending ? 'Waiting for the doctor…' : _exceptionRuleFor(emergency: false) == BranchDeskSettings.exceptionAuto ? 'Injection-only visit' : 'Ask doctor: injection only'),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: _isExceptionPending ? c.warning.withValues(alpha: 0.75) : c.warning,
                                      foregroundColor: c.onBrand,
                                      minimumSize: const Size(double.infinity, 40),
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                    ),
                                  ),
                                  if (!_isExceptionPending &&
                                      _exceptionRuleFor(emergency: true) != BranchDeskSettings.exceptionOff) ...[
                                    const SizedBox(height: 6),
                                    OutlinedButton.icon(
                                      onPressed: _isLoading ? null : () => _requestTokenException(emergency: true),
                                      icon: const Icon(Icons.emergency_rounded, size: 18),
                                      label: const Text('Emergency: new visit'),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: c.danger,
                                        side: BorderSide(color: c.danger.withValues(alpha: 0.6)),
                                        minimumSize: const Size(double.infinity, 40),
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                          if (_medicineRestriction == null && !hasRegularToday && _medicineTaken(_patientData!) != null) ...[
                            const SizedBox(height: 10),
                            InjectionVisitNote(_medicineTaken(_patientData!)!),
                          ],
                          const SizedBox(height: 12),
                          () {
                            final cannotIssueToken = _isVitalsTokenAllowed ? hasBothToday : (hasRegularToday || hasVitalsToday);
                            return SizedBox(
                              width: double.infinity,
                              height: 46,
                              child: ElevatedButton.icon(
                                onPressed: cannotIssueToken ? null : _showVitalsDialog,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: c.brand,
                                  disabledBackgroundColor: c.surface,
                                  foregroundColor: c.onBrand,
                                  disabledForegroundColor: c.textMuted,
                                  elevation: 0,
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10)),
                                ),
                                icon: const Icon(Icons.inventory_2_rounded, size: 19),
                                label: Text(
                                  cannotIssueToken
                                      ? ((regularTodayToken?['status'] == 'skipped' || vitalsTodayToken?['status'] == 'skipped')
                                          ? 'Skipped Twice - Exception Required'
                                          : (_isVitalsTokenAllowed ? 'Both Tokens Already Issued' : 'Token Already Issued Today'))
                                      : (hasVitalsToday
                                          ? 'Issue Regular Token'
                                          : (hasRegularToday
                                              ? (_isVitalsTokenAllowed ? 'Issue Vitals Only Token' : 'Token Already Issued Today')
                                              : 'Enter Vitals & Issue Token')),
                                  style: TextStyle(
                                      fontSize: isMobile ? 13.5 : 14.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.2),
                                ),
                              ),
                            );
                          }(),
                        ],
                      ),
                    );
                  }(),
                ],

                SizedBox(height: isMobile ? 16 : 24),
                if (_isLoading)
                  Center(
                      child: CircularProgressIndicator(
                          color: c.brand)),
              ]),
            ]),
          ),
        ),
      ),
    );
    });
  }

  Widget _infoBadge(
    IconData icon,
    String text, {
    String? imageAsset,
    Color? backgroundColor,
    Color? borderColor,
    Color? textColor,
    Color? iconColor,
  }) {
    final c = context.comfort;
    final bg = backgroundColor ?? c.surface;
    final bd = borderColor ?? c.borderStrong;
    final tc = textColor ?? c.textPrimary;
    final ic = iconColor ?? c.brand;

    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: bd, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (imageAsset != null)
            Image.asset(
              imageAsset,
              width: 14,
              height: 14,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => Icon(icon, size: 14, color: ic),
            )
          else
            Icon(icon, size: 14, color: ic),
          const SizedBox(width: 6),
          Text(
            text,
            style: TextStyle(
              color: tc,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.1,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryBadge() {
    final q = _resolveQueueType(_patientData!['status'] as String?);
    final isGmwf = q.toLowerCase() == 'gmwf';
    final rawLabel = _isKarachi
        ? (isGmwf ? 'GMWF' : BranchLabels.karachiZakatLabel)
        : (isGmwf ? 'GMWF' : q);

    String displayLabel;
    final lLower = rawLabel.trim().toLowerCase();
    if (lLower == 'non-zakat' || lLower == 'non_zakat') {
      displayLabel = 'Non-Zakat';
    } else if (lLower == 'zakat') {
      displayLabel = 'Zakat';
    } else if (lLower == 'gmwf') {
      displayLabel = 'GMWF';
    } else if (rawLabel.trim().isEmpty) {
      displayLabel = 'General';
    } else {
      displayLabel = rawLabel.trim().split(RegExp(r'[\s_-]+')).map((w) {
        if (w.isEmpty) return '';
        return '${w[0].toUpperCase()}${w.substring(1).toLowerCase()}';
      }).join(' ');
    }

    final c = context.comfort;
    Color bg;
    Color border;
    Color textCol;
    IconData iconData;

    if (isGmwf) {
      bg = c.warningBg;
      border = c.warning.withValues(alpha: 0.5);
      textCol = c.warning;
      iconData = Icons.stars_rounded;
    } else if (lLower == 'zakat') {
      bg = c.successBg;
      border = c.success.withValues(alpha: 0.5);
      textCol = c.success;
      iconData = Icons.volunteer_activism_rounded;
    } else {
      bg = c.infoBg;
      border = c.info.withValues(alpha: 0.45);
      textCol = c.info;
      iconData = Icons.shield_outlined;
    }

    return _infoBadge(
      iconData,
      displayLabel,
      imageAsset: isGmwf ? 'assets/logo/gmwf-1.webp' : null,
      backgroundColor: bg,
      borderColor: border,
      textColor: textCol,
      iconColor: textCol,
    );
  }

  ({String cnic, String label}) _getDisplayCnicInfo(
      Map<String, dynamic> patient) {
    final isChild = LocalStorageService.isChildPatientRecord(patient);
    final ownCnic = (patient['cnic'] ?? patient['patientCnic'] ?? patient['cNic'])?.toString().trim();
    final guardianCnic = (patient['guardianCnic'] ?? patient['guardian_cnic'])?.toString().trim();
    final pid = (patient['patientId'] ?? patient['id'] ?? '').toString().trim();

    String? formatValid(String? raw) {
      if (raw == null || raw.isEmpty || raw == '-' || raw.startsWith('unknown_')) return null;
      final clean = raw.replaceAll(RegExp(r'\D'), '');
      return clean.length == 13 ? _formatCnic(clean) : raw;
    }

    if (isChild) {
      final fromGuard = formatValid(guardianCnic);
      if (fromGuard != null) return (cnic: fromGuard, label: 'Guardian CNIC');
      if (pid.contains('_child_')) {
        final fromPid = formatValid(pid.split('_child_').first);
        if (fromPid != null) return (cnic: fromPid, label: 'Guardian CNIC');
      }
      final fromOwn = formatValid(ownCnic);
      if (fromOwn != null) return (cnic: fromOwn, label: 'Guardian CNIC');
      final searchDigits = cnicController.text.replaceAll(RegExp(r'\D'), '');
      if (searchDigits.length == 13) {
        return (cnic: _formatCnic(searchDigits), label: 'Guardian CNIC');
      }
      return (cnic: '-', label: 'Guardian CNIC');
    }

    final fromOwn = formatValid(ownCnic);
    if (fromOwn != null) return (cnic: fromOwn, label: 'CNIC');
    if (pid.isNotEmpty && !pid.contains('_child_') && RegExp(r'^[\d\-\s]+$').hasMatch(pid)) {
      final clean = pid.replaceAll(RegExp(r'\D'), '');
      if (clean.length == 13) return (cnic: _formatCnic(clean), label: 'CNIC');
    }
    final fromGuard = formatValid(guardianCnic);
    if (fromGuard != null) return (cnic: fromGuard, label: 'Guardian CNIC');
    final searchDigits = cnicController.text.replaceAll(RegExp(r'\D'), '');
    if (searchDigits.length == 13) {
      return (cnic: _formatCnic(searchDigits), label: 'CNIC');
    }
    return (cnic: '-', label: 'CNIC');
  }

  InputDecoration _vitalsDecoration(String label, IconData? icon, bool isDark,
          {String? hint}) {
    final c = context.comfort;
    return InputDecoration(
        labelText: label,
        labelStyle: TextStyle(color: c.textSecondary),
        hintText: hint,
        hintStyle: TextStyle(color: c.textMuted),
        counterText: '',
        isDense: true,
        prefixIcon: icon != null
            ? Icon(icon, color: c.brand, size: 20)
            : null,
        filled: true,
        fillColor: c.surfaceSunken,
        border: OutlineInputBorder(
            borderRadius: const BorderRadius.all(Radius.circular(10)),
            borderSide: BorderSide(color: c.border)),
        enabledBorder: OutlineInputBorder(
            borderRadius: const BorderRadius.all(Radius.circular(10)),
            borderSide: BorderSide(color: c.border)),
        focusedBorder: OutlineInputBorder(
            borderRadius: const BorderRadius.all(Radius.circular(10)),
            borderSide: BorderSide(color: c.brand, width: 2)),
      );
  }

  void _formatTemperatureAutoDot(TextEditingController controller) {
    final text    = controller.text;
    if (text.isEmpty || (text.contains('.') && text.endsWith('.'))) return;
    final cleaned = text.replaceAll(RegExp(r'[^0-9]'), '');
    if (cleaned.isEmpty) { controller.clear(); return; }
    String formatted;
    if (cleaned.startsWith('10')) {
      formatted = cleaned.length <= 3
          ? cleaned
          : '${cleaned.substring(0, 3)}.${cleaned.substring(3, cleaned.length.clamp(3, 4))}';
    } else {
      formatted = cleaned.length <= 2
          ? cleaned
          : '${cleaned.substring(0, 2)}.${cleaned.substring(2, cleaned.length.clamp(2, 3))}';
    }
    if (formatted != text) {
      controller.value = TextEditingValue(
          text: formatted,
          selection: TextSelection.collapsed(offset: formatted.length));
    }
  }
}

/// For layout tests only: the Enter Vitals window as the token screen builds it.
@visibleForTesting
Widget vitalsDialogForTest({
  required Map<String, dynamic> patient,
  bool inPane = false,
  bool careDetails = false,
}) =>
    _VitalsInputDialog(
      patientData: patient,
      hasVitalsToday: false,
      hasRegularToday: false,
      inPane: inPane,
      careDetails: careDetails,
      onSubmitted: ({
        required String bp,
        required String temp,
        required String tempUnit,
        required String sugar,
        required String? sugarType,
        required bool? diabetic,
        required String weight,
        required int suggestedDays,
        required bool isVitalsOnly,
      }) {},
    );

class _VitalsInputDialog extends StatefulWidget {
  final Map<String, dynamic>? patientData;
  final bool hasVitalsToday;
  final bool hasRegularToday;
  final bool allowVitalsToken;

  /// Re-checks the patient's tokens while the window is open (user, 2026-12-14: a token
  /// already given keeps its button off until the patient can get one again).
  final ({bool vitals, bool regular}) Function()? liveTokens;
  /// The patient still has medicine of an earlier visit: the token is for an injection only.
  final Map<String, dynamic>? medicineTaken;
  /// [medicineTaken] and the doctor has not approved the injection visit (only vitals, then).
  final bool needsDoctor;
  /// The receptionist: their °C / °F choice is remembered for them.
  final String? userId;
  /// Shown inside the Hybrid Reception pane: fills the pane, patient in the header.
  final bool inPane;
  /// Branch switch for this camp + session: ask the sugar test type and "Known diabetic".
  final bool careDetails;
  /// Pre-tick "Known diabetic" (remembered from an earlier visit on this PC).
  final bool knownDiabetic;
  final void Function({
    required String bp,
    required String temp,
    required String tempUnit,
    required String sugar,
    required String? sugarType,
    required bool? diabetic,
    required String weight,
    required int suggestedDays,
    required bool isVitalsOnly,
  }) onSubmitted;

  const _VitalsInputDialog({
    required this.patientData,
    required this.hasVitalsToday,
    required this.hasRegularToday,
    this.liveTokens,
    this.allowVitalsToken = true,
    this.medicineTaken,
    this.needsDoctor = false,
    this.userId,
    this.inPane = false,
    this.careDetails = false,
    this.knownDiabetic = false,
    required this.onSubmitted,
  });

  @override
  State<_VitalsInputDialog> createState() => _VitalsInputDialogState();
}

class _VitalsInputDialogState extends State<_VitalsInputDialog> {
  final systolicCtrl = TextEditingController();
  final diastolicCtrl = TextEditingController();
  final tempCtrl = TextEditingController();
  final sugarCtrl = TextEditingController();
  final weightCtrl = TextEditingController();

  final systolicFocus = FocusNode();
  final diastolicFocus = FocusNode();
  final tempFocus = FocusNode();
  final sugarFocus = FocusNode();
  final weightFocus = FocusNode();

  int suggestedDays = 1;
  bool isIssuingInDialog = false;
  String? _vitalsError; // shown inside the dialog (a SnackBar would appear behind it)
  /// 'C' / 'F'; starts at this receptionist's last choice (user, 2026-12-09).
  late String _tempUnit;
  /// Sugar test type (SugarRules), shown only when [widget.careDetails]; default Random.
  String _sugarType = SugarRules.rbs;
  late bool _diabetic = widget.knownDiabetic;

  /// Typing R / F / P (or H for HbA1c) in the sugar box picks the test instead of a letter.
  TextInputFormatter get _sugarKeys => TextInputFormatter.withFunction((oldV, newV) {
        final letters = newV.text.replaceAll(RegExp(r'[0-9.]'), '');
        if (letters.isEmpty) return newV;
        if (widget.careDetails) {
          final t = SugarRules.typeForKey(letters[letters.length - 1]);
          if (t != null && t != _sugarType) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() => _sugarType = t);
            });
          }
        }
        return oldV;
      });

  void _setTempUnit(String unit) {
    if (unit == _tempUnit) return;
    setState(() => _tempUnit = unit);
    VitalsTempUnit.saveDefault(unit, userId: widget.userId);
  }

  /// Enter / Numpad Enter. The dialog-wide shortcut sees the key BEFORE the text
  /// fields do, so the fields' own onSubmitted never ran and Enter issued the token
  /// from the first box. Here Enter moves to the next box; from the last box (or
  /// from outside the boxes) it presses the main issue button.
  void _onEnter() {
    if (systolicFocus.hasFocus) {
      diastolicFocus.requestFocus();
    } else if (diastolicFocus.hasFocus) {
      tempFocus.requestFocus();
    } else if (tempFocus.hasFocus) {
      sugarFocus.requestFocus();
    } else if (sugarFocus.hasFocus) {
      weightFocus.requestFocus();
    } else {
      _submitPrimary();
    }
  }

  @override
  void initState() {
    super.initState();
    _tempUnit = VitalsTempUnit.savedDefault(userId: widget.userId);
    final lastWeight = LocalStorageService.getLastRecordedWeight(widget.patientData);
    if (lastWeight != null && lastWeight.isNotEmpty && lastWeight != 'N/A') {
      weightCtrl.text = lastWeight;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) systolicFocus.requestFocus();
    });
    // A token given (or freed) on any desk while this window is open turns its button off / on.
    if (widget.liveTokens != null && Hive.isBoxOpen(LocalStorageService.entriesBox)) {
      _tokensWatch = Hive.box(LocalStorageService.entriesBox).watch().listen((_) {
        _tokensTimer?.cancel();
        _tokensTimer = Timer(const Duration(milliseconds: 400), () {
          if (mounted) setState(() {});
        });
      });
    }
  }

  StreamSubscription? _tokensWatch;
  Timer? _tokensTimer;

  @override
  void dispose() {
    _tokensWatch?.cancel();
    _tokensTimer?.cancel();
    systolicCtrl.dispose();
    diastolicCtrl.dispose();
    tempCtrl.dispose();
    sugarCtrl.dispose();
    weightCtrl.dispose();

    systolicFocus.dispose();
    diastolicFocus.dispose();
    tempFocus.dispose();
    sugarFocus.dispose();
    weightFocus.dispose();
    super.dispose();
  }

  void _formatTemperatureAutoDot(TextEditingController ctrl) {
    final text = ctrl.text;
    if (text.isEmpty || (text.contains('.') && text.endsWith('.'))) return;
    final cleaned = text.replaceAll(RegExp(r'[^0-9]'), '');
    if (cleaned.isEmpty) { ctrl.clear(); return; }
    String formatted;
    if (cleaned.startsWith('10')) {
      formatted = cleaned.length <= 3
          ? cleaned
          : '${cleaned.substring(0, 3)}.${cleaned.substring(3, cleaned.length.clamp(3, 4))}';
    } else {
      formatted = cleaned.length <= 2
          ? cleaned
          : '${cleaned.substring(0, 2)}.${cleaned.substring(2, cleaned.length.clamp(2, 3))}';
    }
    if (formatted != text) {
      ctrl.value = TextEditingValue(
          text: formatted,
          selection: TextSelection.collapsed(offset: formatted.length));
    }
  }

  InputDecoration _vitalsDecoration(String label, IconData? icon, bool isDark, {String? hint}) {
    final c = context.comfort;
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: icon != null
          ? Icon(icon, color: context.comfort.brand, size: 20)
          : null,
      labelStyle: TextStyle(color: c.textSecondary, fontSize: 13),
      hintStyle: TextStyle(color: c.textMuted, fontSize: 12),
      filled: true,
      fillColor: c.surfaceSunken,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: context.comfort.brand, width: 1.8)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      isDense: true,
      // maxLength stays on the fields; the "0/3" counter under them was noise.
      counterText: '',
    );
  }

  /// Hybrid pane header: "Enter vitals" small, the patient's name + Adult / Child below
  /// (the separate patient card is left out there to save height).
  Widget _paneTitle(String name, bool isChild, String? guardian, Color textColor, Color labelColor) {
    final c = context.comfort;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Enter vitals', style: TextStyle(fontSize: 11.5, color: labelColor, fontWeight: FontWeight.w600)),
        Row(children: [
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: textColor),
            ),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
            decoration: BoxDecoration(
              color: isChild ? c.infoBg : c.brandSoft,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: (isChild ? c.info : c.brand).withValues(alpha: 0.35)),
            ),
            child: Text(
              isChild ? 'Child' : 'Adult',
              style: TextStyle(color: isChild ? c.info : c.brand, fontSize: 10, fontWeight: FontWeight.w700),
            ),
          ),
          if (guardian != null) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                'Guardian: $guardian',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: labelColor),
              ),
            ),
          ],
        ]),
      ],
    );
  }

  /// Sugar box with the test type beside it (like °C / °F beside temperature), a live
  /// "High for fasting" line and one "Known diabetic" chip. Only where the switch is on.
  Widget _sugarWithTest(Color textColor, bool isDark) {
    final c = context.comfort;
    final isA1c = _sugarType == SugarRules.hba1c;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(
          child: TextField(
            controller: sugarCtrl,
            focusNode: sugarFocus,
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => weightFocus.requestFocus(),
            keyboardType: TextInputType.numberWithOptions(decimal: isA1c),
            inputFormatters: [
              _sugarKeys,
              FilteringTextInputFormatter.allow(RegExp(isA1c ? r'[0-9.]' : r'[0-9]')),
              LengthLimitingTextInputFormatter(isA1c ? 4 : 3),
            ],
            onChanged: (_) => setState(() {}),
            style: TextStyle(color: textColor, fontSize: 14, fontWeight: FontWeight.w600),
            decoration: _vitalsDecoration(
              'Blood Sugar (${SugarRules.unitFor(_sugarType)})',
              Icons.bloodtype,
              isDark,
              hint: 'Type R / F / P to pick the test',
            ),
          ),
        ),
        const SizedBox(width: 8),
        GmwfSelect<String>(
          label: 'Test',
          showLabel: false,
          height: 46,
          menuWidth: 230,
          icon: Icons.science_outlined,
          value: _sugarType,
          items: [
            for (final t in SugarRules.types)
              GmwfSelectItem(t, SugarRules.short(t), subtitle: SugarRules.plain(t)),
          ],
          onChanged: (t) {
            setState(() => _sugarType = t);
            sugarFocus.requestFocus();
          },
        ),
      ]),
      const SizedBox(height: 4),
      Row(children: [
        Builder(builder: (_) {
          final text = sugarCtrl.text.trim();
          final level = SugarRules.levelOf(text, _sugarType);
          final color = switch (level) {
            SugarLevel.high || SugarLevel.low => c.danger,
            SugarLevel.watch => c.warning,
            SugarLevel.normal => c.success,
            SugarLevel.unknown => c.textMuted,
          };
          return Expanded(
            child: Row(children: [
              Icon(level == SugarLevel.unknown ? Icons.info_outline_rounded : Icons.circle, size: 10, color: color),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  level == SugarLevel.unknown ? SugarRules.plain(_sugarType) : SugarRules.hint(text, _sugarType),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: color, fontWeight: FontWeight.w600),
                ),
              ),
            ]),
          );
        }),
        FilterChip(
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          selected: _diabetic,
          showCheckmark: true,
          label: Text('Known diabetic', style: TextStyle(fontSize: 11.5, color: textColor)),
          onSelected: (v) => setState(() => _diabetic = v),
        ),
      ]),
    ]);
  }

  /// Enter outside a text field: the main issue button (regular token, else vitals token).
  void _submitPrimary() {
    if (!widget.hasRegularToday && !widget.needsDoctor) {
      submitToken(isVitalsOnly: false);
    } else if (!widget.hasVitalsToday && widget.allowVitalsToken) {
      submitToken(isVitalsOnly: true);
    }
  }

  void submitToken({required bool isVitalsOnly}) {
    if (isIssuingInDialog) return;
    if (isVitalsOnly && !widget.allowVitalsToken) return;
    if (isVitalsOnly && widget.hasVitalsToday) return;
    if (!isVitalsOnly && (widget.hasRegularToday || widget.needsDoctor)) return;

    final systolic  = systolicCtrl.text.trim();
    final diastolic = diastolicCtrl.text.trim();
    final temp      = tempCtrl.text.trim();
    final sugar     = sugarCtrl.text.trim();
    final weight    = weightCtrl.text.trim();

    if (systolic.isEmpty || diastolic.isEmpty || temp.isEmpty) {
      setState(() => _vitalsError = 'Please enter BP and Temperature.');
      return;
    }

    if (temp.isNotEmpty) {
      final tempVal = double.tryParse(temp);
      if (tempVal == null || !VitalsTempUnit.isPlausible(tempVal, _tempUnit)) {
        final other = _tempUnit == VitalsTempUnit.celsius ? VitalsTempUnit.fahrenheit : VitalsTempUnit.celsius;
        final hint = (tempVal != null && VitalsTempUnit.isPlausible(tempVal, other))
            ? ' $temp looks like ${VitalsTempUnit.symbol(other)}: change the unit next to the box.'
            : (_tempUnit == VitalsTempUnit.fahrenheit ? ' (86–113 °F)' : ' (30–45 °C)');
        setState(() => _vitalsError =
            'Please enter a valid Temperature in ${VitalsTempUnit.symbol(_tempUnit)}.$hint');
        return;
      }
    }

    if (widget.careDetails && sugar.isNotEmpty && !SugarRules.isPlausible(sugar, _sugarType)) {
      setState(() => _vitalsError = _sugarType == SugarRules.hba1c
          ? 'HbA1c is a percentage (for example 6.5). Please check the figure.'
          : 'Sugar $sugar mg/dL looks wrong (20–900). Please check the figure.');
      return;
    }

    final bpString = (systolic.isNotEmpty && diastolic.isNotEmpty)
        ? '$systolic/$diastolic'
        : (systolic.isNotEmpty ? systolic : '');

    setState(() {
      _vitalsError = null;
      isIssuingInDialog = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    });

    widget.onSubmitted(
      bp: bpString,
      temp: temp,
      tempUnit: _tempUnit,
      sugar: sugar,
      sugarType: widget.careDetails ? _sugarType : null,
      diabetic: widget.careDetails ? _diabetic : null,
      weight: weight,
      suggestedDays: suggestedDays,
      isVitalsOnly: isVitalsOnly,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = context.comfort;
    final dialogBg = c.surface;
    final sectionBg = c.surfaceSunken;
    final sectionBorder = c.border;
    final textColor = c.textPrimary;
    final labelColor = c.textSecondary;
    final pane = widget.inPane;

    final canonicalName = LocalStorageService.resolveCanonicalPatientName(widget.patientData);
    final patientName = canonicalName.isNotEmpty ? canonicalName : 'Name not recorded';
    final isChildPatient = widget.patientData != null && LocalStorageService.isChildPatientRecord(widget.patientData!);
    final rawGuardianName = widget.patientData?['guardianName']?.toString().trim() ?? '';
    final guardianLabel = (isChildPatient &&
            rawGuardianName.isNotEmpty &&
            rawGuardianName != '0' &&
            rawGuardianName.toLowerCase() != 'null' &&
            rawGuardianName != '-')
        ? rawGuardianName
        : null;

    // Enter = next box (BP → BP → Temp → Sugar → Weight), then the main issue button;
    // Esc closes (Dialog default).
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): _onEnter,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _onEnter,
      },
      // Hybrid desk (user, 2026-12-12): inside the Reception pane the vitals form IS the pane:
      // no grey backdrop, no card inside the pane, patient in the header, close button there.
      child: Dialog(
      backgroundColor: dialogBg,
      elevation: pane ? 0 : null,
      shape: pane ? const RoundedRectangleBorder() : null,
      insetPadding: pane
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        // 560 wide so Cancel + both issue buttons fit on one line on a desk.
        constraints: pane
            ? const BoxConstraints.expand()
            : const BoxConstraints(maxWidth: 560, maxHeight: 860),
        child: Column(
          mainAxisSize: pane ? MainAxisSize.max : MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header
            Container(
              padding: pane
                  ? const EdgeInsetsDirectional.fromSTEB(14, 8, 6, 8)
                  : const EdgeInsetsDirectional.fromSTEB(20, 16, 20, 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: sectionBorder)),
              ),
              child: Row(children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: c.brand.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Icons.monitor_heart, color: c.brand, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: pane
                      ? _paneTitle(patientName, isChildPatient, guardianLabel, textColor, labelColor)
                      : Text(
                          'Enter Vitals',
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: textColor,
                          ),
                        ),
                ),
                if (pane)
                  TextButton.icon(
                    onPressed: () {
                      if (Navigator.of(context).canPop()) Navigator.of(context).pop();
                    },
                    icon: const Icon(Icons.close_rounded, size: 18),
                    label: const Text('Close'),
                    style: TextButton.styleFrom(foregroundColor: labelColor),
                  ),
              ]),
            ),
            // Body
            Flexible(
              fit: pane ? FlexFit.tight : FlexFit.loose,
              child: SingleChildScrollView(
                padding: pane
                    ? const EdgeInsets.fromLTRB(14, 12, 14, 12)
                    : const EdgeInsets.fromLTRB(20, 16, 20, 16),
                child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!pane) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: sectionBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: sectionBorder),
                ),
                child: Row(
                  children: [
                    Icon(Icons.person_outline, size: 20, color: context.comfort.brand),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  patientName,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14,
                                    color: textColor,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: isChildPatient ? c.infoBg : c.brandSoft,
                                  borderRadius: BorderRadius.circular(5),
                                  border: Border.all(
                                    color: (isChildPatient ? c.info : c.brand).withValues(alpha: 0.35),
                                  ),
                                ),
                                child: Text(
                                  isChildPatient ? 'Child' : 'Adult',
                                  style: TextStyle(
                                    color: isChildPatient ? c.info : c.brand,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (guardianLabel != null) ...[
                            const SizedBox(height: 2),
                            Text(
                              'Guardian: $guardianLabel',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: labelColor,
                                fontWeight: FontWeight.w500,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              ],
              Text(
                'Blood Pressure (mmHg) *',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: labelColor,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: systolicCtrl,
                      focusNode: systolicFocus,
                      maxLength: 3,
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => diastolicFocus.requestFocus(),
                      onChanged: (val) {
                        if (val.length == 3) diastolicFocus.requestFocus();
                      },
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: TextStyle(color: textColor, fontSize: 14, fontWeight: FontWeight.w600),
                      decoration: _vitalsDecoration('Systolic', Icons.favorite, isDark, hint: '120'),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      '/',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        color: context.comfort.textMuted,
                      ),
                    ),
                  ),
                  Expanded(
                    child: TextField(
                      controller: diastolicCtrl,
                      focusNode: diastolicFocus,
                      maxLength: 3,
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => tempFocus.requestFocus(),
                      onChanged: (val) {
                        if (val.length == 3) tempFocus.requestFocus();
                      },
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: TextStyle(color: textColor, fontSize: 14, fontWeight: FontWeight.w600),
                      decoration: _vitalsDecoration('Diastolic', Icons.favorite_border, isDark, hint: '80'),
                    ),
                  ),
                ],
              ),
              SizedBox(height: pane ? 8 : 12),
              // °C / °F beside the box; the choice is this receptionist's default
              // from now on, and the doctor sees the value in this unit.
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: TextField(
                      controller: tempCtrl,
                      focusNode: tempFocus,
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => sugarFocus.requestFocus(),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                        LengthLimitingTextInputFormatter(5),
                      ],
                      onChanged: (_) => _formatTemperatureAutoDot(tempCtrl),
                      style: TextStyle(color: textColor, fontSize: 14, fontWeight: FontWeight.w600),
                      decoration: _vitalsDecoration(
                          'Temperature (${VitalsTempUnit.symbol(_tempUnit)}) *',
                          Icons.thermostat,
                          isDark,
                          hint: _tempUnit == VitalsTempUnit.fahrenheit ? 'e.g. 98.6' : 'e.g. 37.0'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  GmwfSelect<String>(
                    label: 'Unit',
                    showLabel: false,
                    height: 46,
                    menuWidth: 180,
                    icon: Icons.straighten_rounded,
                    value: _tempUnit,
                    items: const [
                      GmwfSelectItem(VitalsTempUnit.celsius, '°C', subtitle: 'Celsius'),
                      GmwfSelectItem(VitalsTempUnit.fahrenheit, '°F', subtitle: 'Fahrenheit'),
                    ],
                    onChanged: (u) {
                      _setTempUnit(u);
                      tempFocus.requestFocus();
                    },
                  ),
                ],
              ),
              SizedBox(height: pane ? 8 : 12),
              if (!widget.careDetails)
                TextField(
                  controller: sugarCtrl,
                  focusNode: sugarFocus,
                  maxLength: 3,
                  textInputAction: TextInputAction.next,
                  onSubmitted: (_) => weightFocus.requestFocus(),
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: TextStyle(color: textColor, fontSize: 14, fontWeight: FontWeight.w600),
                  decoration: _vitalsDecoration('Blood Sugar (mg/dL)', Icons.bloodtype, isDark),
                )
              else
                _sugarWithTest(textColor, isDark),
              SizedBox(height: pane ? 8 : 12),
              // Weight and the days asked for share one line when there is room.
              LayoutBuilder(builder: (context, box) {
                final weightField = TextField(
                  controller: weightCtrl,
                  focusNode: weightFocus,
                  maxLength: 3,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submitPrimary(),
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: TextStyle(color: textColor, fontSize: 14, fontWeight: FontWeight.w600),
                  decoration: _vitalsDecoration('Weight (kg) (Optional)', Icons.monitor_weight, isDark),
                );
                final days = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Days the patient asks for',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: labelColor),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [1, 2, 3].map((d) {
                        final isSelected = suggestedDays == d;
                        return Expanded(
                          child: Padding(
                            padding: EdgeInsetsDirectional.only(end: d < 3 ? 8 : 0),
                            child: InkWell(
                              onTap: () => setState(() => suggestedDays = d),
                              borderRadius: BorderRadius.circular(10),
                              child: Container(
                                height: 40,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: isSelected ? c.brand : sectionBg,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: isSelected ? c.brand : sectionBorder, width: 1.5),
                                ),
                                child: Text(
                                  '$d Day${d > 1 ? 's' : ''}',
                                  style: TextStyle(
                                    color: isSelected ? c.onBrand : textColor,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                );
                final taken = widget.medicineTaken;
                if (taken != null) {
                  // No days to choose: an injection is for one day.
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [weightField, SizedBox(height: pane ? 8 : 12), InjectionVisitNote(taken)],
                  );
                }
                if (box.maxWidth < 460) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [weightField, SizedBox(height: pane ? 8 : 12), days],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(child: weightField),
                    const SizedBox(width: 12),
                    Expanded(child: days),
                  ],
                );
              }),
            ],
          ),
              ),
            ),
            // Footer
            Container(
              padding: EdgeInsets.all(pane ? 12 : 16),
              decoration: BoxDecoration(
                color: sectionBg,
                border: Border(top: BorderSide(color: sectionBorder)),
              ),
              child: Column(
           mainAxisSize: MainAxisSize.min,
           crossAxisAlignment: CrossAxisAlignment.stretch,
           children: [
            if (_vitalsError != null)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: context.comfort.dangerBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: context.comfort.danger.withValues(alpha: 0.35)),
                ),
                child: Row(children: [
                  Icon(Icons.error_outline_rounded, size: 18, color: context.comfort.danger),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(_vitalsError!,
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: context.comfort.danger)),
                  ),
                ]),
              ),
            // Footer (user, 2026-12-04): Cancel is a quiet outlined button, the issue button(s)
            // fill the rest at the same 46 px height. With the vitals token on, both issue
            // buttons are always exactly the same width (user, 2026-12-03).
            LayoutBuilder(builder: (context, footerBox) {
            const btnH = 46.0, gap = 10.0;
            final btnShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));
            final cancelButton = SizedBox(
              height: btnH,
              child: OutlinedButton(
                onPressed: () {
                  if (Navigator.of(context).canPop()) Navigator.of(context).pop();
                },
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.textSecondary,
                  side: BorderSide(color: c.border),
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  shape: btnShape,
                ),
                child: const Text('Cancel', style: TextStyle(fontWeight: FontWeight.w600)),
              ),
            );
            Widget issueButton({
              required bool done,
              required VoidCallback onPressed,
              required IconData icon,
              required String label,
              required Color color,
            }) =>
                SizedBox(
                  height: btnH,
                  child: ElevatedButton.icon(
                    onPressed: (isIssuingInDialog || done) ? null : onPressed,
                    icon: Icon(done ? Icons.check_circle_outline : icon, size: 18),
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(label, maxLines: 1, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: color,
                      foregroundColor: c.onBrand,
                      disabledBackgroundColor: c.surfaceSunken,
                      disabledForegroundColor: c.textMuted,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      shape: btnShape,
                      elevation: 0,
                    ),
                  ),
                );
            final live = widget.liveTokens?.call();
            final hasVitalsNow = live?.vitals ?? widget.hasVitalsToday;
            final hasRegularNow = live?.regular ?? widget.hasRegularToday;
            final issueButtons = <Widget>[
              if (widget.allowVitalsToken)
                issueButton(
                  done: hasVitalsNow,
                  onPressed: () => submitToken(isVitalsOnly: true),
                  icon: Icons.monitor_heart,
                  label: hasVitalsNow ? 'Vitals token already given' : 'Issue Vitals Only Token',
                  color: c.info,
                ),
              issueButton(
                done: hasRegularNow || widget.needsDoctor,
                onPressed: () => submitToken(isVitalsOnly: false),
                icon: Icons.local_hospital,
                label: hasRegularNow
                    ? 'Token already given'
                    : widget.needsDoctor
                    ? 'Ask the doctor first'
                    : widget.medicineTaken != null
                        ? 'Issue Injection Only Token'
                        : (widget.allowVitalsToken ? 'Issue Regular Token' : 'Issue Token'),
                color: c.brand,
              ),
            ];
            final narrow = footerBox.maxWidth < 440;
            if (issueButtons.length == 1) {
              // Vitals token off: Cancel one third, "Issue Token" two thirds.
              if (narrow) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [issueButtons.single, const SizedBox(height: gap), cancelButton],
                );
              }
              return Row(children: [
                Expanded(child: cancelButton),
                const SizedBox(width: gap),
                Expanded(flex: 2, child: issueButtons.single),
              ]);
            }
            // Side by side down to 150 px per button; else stacked at full width.
            const cancelW = 110.0, minButton = 150.0;
            final sideBySide = footerBox.maxWidth - cancelW - gap >= minButton * 2 + gap;
            final buttons = sideBySide
                ? Row(children: [
                    Expanded(child: issueButtons[0]),
                    const SizedBox(width: gap),
                    Expanded(child: issueButtons[1]),
                  ])
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [issueButtons[0], const SizedBox(height: gap), issueButtons[1]],
                  );
            if (narrow || !sideBySide) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [buttons, const SizedBox(height: gap), cancelButton],
              );
            }
            return Row(children: [
              SizedBox(width: cancelW, child: cancelButton),
              const SizedBox(width: gap),
              Expanded(child: buttons),
            ]);
          }),
          ],
          ),
            ),
          ],
        ),
      ),
    ),
    );
  }
}