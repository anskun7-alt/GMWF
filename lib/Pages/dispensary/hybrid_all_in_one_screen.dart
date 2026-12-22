// lib/pages/dispensary/hybrid_all_in_one_screen.dart
//
// The Hybrid desk's "Pharmacy" tab: everything a Receptionist and a Dispenser do,
// on one screen.
//
//   [ Today's collection: Zakat · Non-Zakat · GMWF · Issued by me (PKR)  ⓦ ]
//   [ Today's Tokens        ][ Reception            ][ Dispense             ]
//   [ shift chips, my tokens][ Register | Token &   ][ next waiting patient ]
//   [ + status, reverse ↶   ][ Vitals               ][ (auto, smallest no.) ]
//
// Built from the real screens so behaviour stays identical:
//  • ReceptionistScreen (pharmacy layout) owns Reception, Today's Tokens (reverse
//    token, shift filter, refresh), the collection strip and all receptionist
//    realtime work (reversal approvals, patient edits, catch-up…).
//  • DispensarScreen runs headless for the dispenser's realtime work and the
//    "Prescription ready" popup.
//  • The dispense form (PatientForm) auto-loads the next waiting patient using
//    the dispenser's own queue rules (DispenseQueue), and advances after each
//    dispense. Tapping a "Waiting for Dispense" row loads that patient instead.

import 'dart:async';

import 'package:flutter/material.dart';

import 'package:gmwf/services/camp_session_service.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import '../../design/design_system.dart';
import 'package:gmwf/widgets/patient_audit_history_dialog.dart';
import 'dispensar/dispensar_screen.dart';
import 'dispensar/dispense_queue.dart';
import 'dispensar/patient_form.dart';
import 'receptionist/receptionist_screen.dart';
import 'widgets/pharmacy_pane.dart';

class HybridAllInOneScreen extends StatefulWidget {
  final String branchId;
  final String userId;
  final String userName;

  const HybridAllInOneScreen({
    super.key,
    required this.branchId,
    required this.userId,
    required this.userName,
  });

  @override
  State<HybridAllInOneScreen> createState() => _HybridAllInOneScreenState();
}

class _HybridAllInOneScreenState extends State<HybridAllInOneScreen> {
  /// Patient open in the dispense form.
  Map<String, dynamic>? _dispensing;

  /// Shift filter of Today's Tokens; the dispense queue follows it.
  String _sessionFilter = 'all';

  /// Just dispensed: skipped until the queue has caught up, so it is not reloaded.
  String? _justDispensed;

  /// True while the user has a dispense confirmation / save open in PatientForm,
  /// so we never swap out the open patient mid-dispense.
  bool _isDispenseBusy = false;

  final List<DebouncedBoxListenable> _boxes = [];
  Timer? _advanceDebounce;

  String? get _dispensingSerial => _dispensing?['serial']?.toString();

  @override
  void initState() {
    super.initState();
    CampSessionService.activeCampNotifier.addListener(_scheduleAdvance);
    // Another desk opened a patient (skip them) or won the same token (move on).
    DispenseQueue.listenForClaims();
    DispenseQueue.claimsChanged.addListener(_scheduleAdvance);
    // A prescription saved on its own (not yet copied onto the token) must also wake the pane.
    for (final name in [LocalStorageService.entriesBox, LocalStorageService.dispensaryBox, LocalStorageService.prescriptionsBox]) {
      LocalStorageService.ensureBoxOpen(name).then((box) {
        if (!mounted) return;
        _boxes.add(DebouncedBoxListenable.shared(box)..addListener(_scheduleAdvance));
        _advance();
      }).catchError((e) {
        debugPrint('[Pharmacy] Could not open $name: $e');
      });
    }
  }

  @override
  void dispose() {
    _advanceDebounce?.cancel();
    CampSessionService.activeCampNotifier.removeListener(_scheduleAdvance);
    DispenseQueue.claimsChanged.removeListener(_scheduleAdvance);
    for (final b in _boxes) {
      b.removeListener(_scheduleAdvance);
    }
    super.dispose();
  }

  // ── Auto-load the next patient to dispense ───────────────────────────────
  String get _campFilter {
    if (!CampSessionService.hasCampsForBranch(widget.branchId)) return 'all';
    final active = CampSessionService.getActiveCamp(widget.branchId);
    return (active == null || active.isEmpty) ? 'all' : active;
  }

  List<Map<String, dynamic>> _queue(String sessionFilter) => DispenseQueue.compute(
        branchId: widget.branchId,
        sessionFilter: sessionFilter,
        campFilter: _campFilter,
      );

  void _scheduleAdvance() {
    _advanceDebounce?.cancel();
    _advanceDebounce = Timer(const Duration(milliseconds: 250), _advance);
  }

  /// Always keeps the smallest unclaimed waiting token loaded, EXCEPT while
  /// the dispenser is actively inside a dispense confirmation/save flow
  /// (`_isDispenseBusy`) so we never yank a patient mid-dispense.
  DateTime? _openMissingSince;

  void _advance() {
    if (!mounted) return;
    // A dispense is being saved: its first write already marks the token dispensed, and the
    // rest (stock, day book, packaging) takes a moment more. Moving on in between closed the
    // form mid-save, and the patient loaded next was then taken for the one just dispensed
    // and skipped. The form calls back when it is done (onDispenseBusyChanged(false)).
    if (_isDispenseBusy) return;
    try {
      final queue = _queue(_sessionFilter);
      final skip = _justDispensed;
      if (skip != null &&
          !DispenseQueue.activePending(queue).any((p) => DispenseQueue.sameSerial(p['serial'], skip))) {
        _justDispensed = null; // the queue has caught up
      }

      final current = _dispensingSerial;
      // The open patient stays until finished (2026-12-18, user: "nothing breaks the queue").
      // Before, a newly prescribed token that sorted lower took the pane over while the open
      // one was still not dispensed. Checked in every shift so a filter change never moves it.
      if (current != null && current.isNotEmpty && !DispenseQueue.sameSerial(current, _justDispensed)) {
        final open = DispenseQueue.stillOpen(_queue('all'), current);
        if (open == true) {
          _openMissingSince = null;
          return;
        }
        if (open == null) {
          final since = _openMissingSince ??= DateTime.now();
          final left = DispenseQueue.openMissingGrace - DateTime.now().difference(since);
          if (left > Duration.zero) {
            _advanceDebounce?.cancel();
            _advanceDebounce = Timer(left + const Duration(milliseconds: 50), _advance);
            return;
          }
        }
      }
      _openMissingSince = null;

      // Nothing open (or it is finished): the smallest unclaimed waiting token.
      final smallest = DispenseQueue.pickNext(queue, skipSerial: _justDispensed);
      if (smallest != null) {
        if (!DispenseQueue.sameSerial(smallest['serial'], current) || _dispensing == null) {
          setState(() => _dispensing = smallest);
        }
        return;
      }

      if (_dispensing != null) {
        setState(() => _dispensing = null);
      }
    } catch (e) {
      debugPrint('[Pharmacy] Could not pick the next patient: $e');
    }
  }

  /// [serial] is the token the form was opened for, not whatever the pane shows now.
  void _onDispensed(String? serial) {
    if (!mounted) return;
    final stillShown = DispenseQueue.sameSerial(serial, _dispensingSerial);
    setState(() {
      _justDispensed = serial ?? _dispensingSerial;
      if (stillShown || serial == null) _dispensing = null;
    });
    _scheduleAdvance();
  }

  /// Allows selecting a waiting patient directly, with auto-selection defaulting to FIFO smallest token.
  void _onDispenseRequested(Map<String, dynamic> entry) {
    if (!mounted || entry.isEmpty) return;
    final serial = (entry['serial'] ?? entry['id'])?.toString();
    if (serial != null && serial.isNotEmpty) {
      setState(() {
        _dispensing = entry;
      });
    }
  }

  void _onSessionFilterChanged(String filter) {
    if (filter == _sessionFilter) return;
    _sessionFilter = filter;
    _advance();
  }

  /// From the headless dispenser engine: the open patient got a new prescription
  /// (refresh it) or was cleared/dispensed elsewhere (null -> load the next one).
  void _onEngineSelectedChanged(Map<String, dynamic>? updated) {
    if (!mounted) return;
    if (updated == null) {
      setState(() => _dispensing = null);
      _advance();
    } else {
      setState(() => _dispensing = updated);
    }
  }

  // ── Dispense pane ─────────────────────────────────────────────────────────
  Widget _dispensePane() {
    final c = context.comfort;
    final entry = _dispensing;
    final serial = _dispensingSerial;
    return PharmacyPane(
      icon: Icons.person_rounded,
      title: 'Active Patient',
      actions: [
        if (entry != null)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: InkWell(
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
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: c.brand),
                    ),
                    const SizedBox(width: 4),
                    Icon(Icons.arrow_forward_rounded, size: 13, color: c.brand),
                  ],
                ),
              ),
            ),
          ),
      ],
      child: entry == null
          // Scrolls and shrinks the picture when the pane is short (a 1280x720
          // desk stacks this pane under Reception), so it never overflows.
          ? LayoutBuilder(
              builder: (context, box) {
                final short = box.maxHeight.isFinite && box.maxHeight < 300;
                return SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: box.maxHeight.isFinite ? box.maxHeight : 0),
                    child: Center(
              child: Padding(
                padding: EdgeInsets.all(short ? 12 : 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GEmptyIllustration(
                      GEmptyIllustrationKind.inventory,
                      size: short ? 72 : 136,
                      fallbackIcon: Icons.medication_outlined,
                    ),
                    SizedBox(height: short ? 8 : 14),
                    Text(
                      'No patients waiting to dispense',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.textSecondary),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'The next prescription opens here automatically.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: c.textMuted),
                    ),
                  ],
                ),
              ),
                    ),
                  ),
                );
              },
            )
          : PatientForm(
              key: ValueKey(serial),
              branchId: widget.branchId,
              queueEntry: entry,
              dispenserName: widget.userName,
              onDispensed: () => _onDispensed(serial),
              onDispenseBusyChanged: (busy) {
                _isDispenseBusy = busy;
                if (!busy) _scheduleAdvance();
              },
              isCompactPreview: true,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final receptionist = ReceptionistScreen(
      branchId: widget.branchId,
      receptionistId: widget.userId,
      receptionistName: widget.userName,
      isEmbedded: true,
      // The dispenser engine below shows the "Prescription ready" popup once.
      suppressPrescriptionNotifications: true,
      pharmacy: ReceptionistPharmacySlots(
        dispensePane: _dispensePane(),
        dispensingSerial: _dispensingSerial,
        onDispenseRequested: _onDispenseRequested,
        onSessionFilterChanged: _onSessionFilterChanged,
      ),
    );

    return Column(
      children: [
        // No UI: dispenser realtime work for this tab.
        DispensarScreen(
          branchId: widget.branchId,
          dispenserId: widget.userId,
          dispenserName: widget.userName,
          isEmbedded: true,
          headless: true,
          selectedEntry: _dispensing,
          onSelectedEntryChanged: _onEngineSelectedChanged,
        ),
        Expanded(
          child: MediaQuery.sizeOf(context).width >= 900 ? _compactText(context, receptionist) : receptionist,
        ),
      ],
    );
  }

  /// Slightly smaller, uniform text so the three panes fit a 1366x768 desk
  /// (on top of the user's own text scale).
  static Widget _compactText(BuildContext context, Widget child) {
    final mq = MediaQuery.of(context);
    return MediaQuery(
      data: mq.copyWith(textScaler: TextScaler.linear(mq.textScaler.scale(1.0) * 0.92)),
      child: child,
    );
  }
}
