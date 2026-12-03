// lib/pages/office/audit_trail_tab.dart
//
// Audit trail on the Office ERP kit (2026-12-02): tabs Audit Logs / Conflicts
// Review, a toolbar (search + show / hide filters), a dense table and a record
// panel on the right (bottom sheet on narrow screens). Colours come only from
// the user's app theme (`context.comfort`). Data, search and conflict
// resolution are unchanged.

import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../services/finance_local_storage.dart';
import '../../services/local_storage_service.dart';
import '../../services/sync_service.dart';
import '../../widgets/erp/office_erp.dart';
import 'shared_widgets.dart';

class AuditTrailTab extends StatefulWidget {
  final String branchId;
  final String searchQuery;
  final ValueChanged<String> onSearchChanged;

  const AuditTrailTab({
    super.key,
    required this.branchId,
    required this.searchQuery,
    required this.onSearchChanged,
  });

  @override
  State<AuditTrailTab> createState() => _AuditTrailTabState();
}

class _AuditTrailTabState extends State<AuditTrailTab> {
  final TextEditingController _searchCtrl = TextEditingController();
  bool _showConflicts = false;
  String? _selectedLogKey;
  Set<String>? _hiddenEntities;
  Set<String>? _hiddenActions;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _resolveConflict(Map<String, dynamic> conflict, bool useLocal) async {
    final String entityId = conflict['entityId']?.toString() ?? '';
    final String entityType = conflict['entityType']?.toString() ?? '';
    final String branchId = conflict['branchId']?.toString() ?? widget.branchId;
    final Map<String, dynamic> localData = Map<String, dynamic>.from(conflict['local'] as Map);
    final Map<String, dynamic> remoteData = Map<String, dynamic>.from(conflict['remote'] as Map);

    try {
      if (useLocal) {
        localData['syncStatus'] = 'pending';
        localData['updatedAt'] = DateTime.now().toUtc().toIso8601String();
        localData['sync_version'] = (localData['sync_version'] as int? ?? 0) + 1;

        if (entityType == 'employee') {
          await Hive.box(LocalStorageService.employeesBox).put(entityId, localData);
        } else if (entityType == 'loan') {
          await Hive.box(LocalStorageService.financeLoansBox).put(entityId, localData);
        } else if (entityType == 'expense') {
          await Hive.box(LocalStorageService.expensesBox).put(entityId, localData);
        } else if (entityType == 'ledger') {
          await Hive.box(LocalStorageService.salaryLedgerBox).put(entityId, localData);
        }
      } else {
        remoteData['syncStatus'] = 'synced';

        if (entityType == 'employee') {
          await Hive.box(LocalStorageService.employeesBox).put(entityId, remoteData);
        } else if (entityType == 'loan') {
          await Hive.box(LocalStorageService.financeLoansBox).put(entityId, remoteData);
        } else if (entityType == 'expense') {
          await Hive.box(LocalStorageService.expensesBox).put(entityId, remoteData);
        } else if (entityType == 'ledger') {
          await Hive.box(LocalStorageService.salaryLedgerBox).put(entityId, remoteData);
        }
      }

      final settingsBox = Hive.box(LocalStorageService.financeSettingsBox);
      final conflicts = List<Map<String, dynamic>>.from(
        (settingsBox.get('sync_conflicts') as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)),
      );
      conflicts.removeWhere((c) => c['entityId'] == entityId && c['entityType'] == entityType);
      await settingsBox.put('sync_conflicts', conflicts);
      await settingsBox.flush();

      await FirebaseFirestore.instance
          .collection('branches')
          .doc(branchId)
          .collection('sync_conflicts')
          .doc(entityId)
          .update({'status': 'resolved', 'resolvedWith': useLocal ? 'local' : 'remote'});

      if (mounted) {
        showCustomSnackBar(context, 'Conflict resolved using ${useLocal ? "local" : "cloud"} version.');
        setState(() {});
      }
      SyncService().triggerUpload();
    } catch (e) {
      if (mounted) {
        showCustomSnackBar(context, 'Failed to resolve: $e', error: true);
      }
    }
  }

  // ── Helpers (display only) ────────────────────────────────────────────────

  static String _logKey(Map<String, dynamic> log) =>
      (log['id'] ?? log['logId'] ?? '${log['timestamp']}|${log['entityType']}|${log['entityId']}|${log['action']}').toString();

  static String _entityOf(Map<String, dynamic> log) => log['entityType']?.toString().toUpperCase() ?? '';
  static String _actionOf(Map<String, dynamic> log) => log['action']?.toString().toUpperCase() ?? '';

  static String _dateOf(Map<String, dynamic> log) {
    final dt = DateTime.tryParse(log['timestamp']?.toString() ?? '');
    return dt == null ? (log['timestamp']?.toString() ?? '') : DateFormat('yyyy-MM-dd HH:mm').format(dt);
  }

  static bool _has(Map<String, dynamic> log, String k) => log[k] != null && log[k].toString().isNotEmpty;

  (Color, IconData) _actionTone(GComfortColors c, String act) {
    if (act == 'CREATE') return (c.success, GIcons.add);
    if (act == 'DELETE' || act == 'VOID') return (c.danger, GIcons.cancel);
    if (act == 'TRANSFER') return (c.info, GIcons.flow);
    return (c.textSecondary, GIcons.edit);
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final pad = MediaQuery.sizeOf(context).width < 700 ? Gsp.sp4 : OfficeErp.pagePad;

    return Scaffold(
      backgroundColor: c.background,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Tabs: Audit Logs / Conflicts Review (count of open conflicts).
          ValueListenableBuilder(
            valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.financeSettingsBox)),
            builder: (ctx, Box settingsBox, _) {
              final conflictsList = List<Map<String, dynamic>>.from(
                (settingsBox.get('sync_conflicts') as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)),
              );
              final conflictCount = conflictsList.length;

              return Container(
                decoration: BoxDecoration(color: c.surface, border: Border(bottom: BorderSide(color: c.border))),
                padding: EdgeInsetsDirectional.fromSTEB(pad - Gsp.sp3, 0, pad, 0),
                child: OfficeErpTabs(
                  labels: const ['Audit Logs', 'Conflicts Review'],
                  icons: const [GIcons.audit, GIcons.syncProblem],
                  counts: [null, conflictCount > 0 ? conflictCount : null],
                  selected: _showConflicts ? 1 : 0,
                  onChanged: (i) => setState(() => _showConflicts = i == 1),
                ),
              );
            },
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(pad, Gsp.sp3, pad, Gsp.sp3),
              child: _showConflicts ? _buildConflicts(c) : _buildLogs(c),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLogs(GComfortColors c) {
    return ValueListenableBuilder(
      valueListenable: DebouncedBoxListenable.shared(FinanceLocalStorage.auditLogsBox),
      builder: (ctx, Box box, _) {
        final logs = FinanceLocalStorage.getAuditLogs(widget.branchId, searchQuery: _searchCtrl.text);

        // Show / hide filters (remembered on this PC).
        final hiddenEntities = _hiddenEntities ??= OfficeErpPickFilter.loadHidden('audit_trail_entities');
        final hiddenActions = _hiddenActions ??= OfficeErpPickFilter.loadHidden('audit_trail_actions');
        final entityCounts = <String, int>{};
        final actionCounts = <String, int>{};
        for (final l in logs) {
          final e = _entityOf(l);
          final a = _actionOf(l);
          entityCounts[e] = (entityCounts[e] ?? 0) + 1;
          actionCounts[a] = (actionCounts[a] ?? 0) + 1;
        }
        final rows = logs
            .where((l) => !hiddenEntities.contains(_entityOf(l)) && !hiddenActions.contains(_actionOf(l)))
            .toList();

        final selected = _selectedLogKey == null ? null : rows.where((l) => _logKey(l) == _selectedLogKey).firstOrNull;
        final wide = OfficeErp.wide(context);

        String label(String v) => v.isEmpty ? '—' : v;

        final toolbar = OfficeErpToolbar(
          search: _searchCtrl,
          searchHint: 'Filter logs by employee name, CNIC, or action...',
          onSearch: (val) {
            widget.onSearchChanged(val);
            setState(() {});
          },
          filters: [
            if (entityCounts.length > 1)
              OfficeErpPickFilter(
                label: 'Records',
                storageKey: 'audit_trail_entities',
                options: {for (final e in (entityCounts.keys.toList()..sort())) e: label(e)},
                counts: entityCounts,
                hidden: hiddenEntities,
                onChanged: (h) => setState(() => _hiddenEntities = h),
              ),
            if (actionCounts.length > 1)
              OfficeErpPickFilter(
                label: 'Actions',
                storageKey: 'audit_trail_actions',
                options: {for (final a in (actionCounts.keys.toList()..sort())) a: label(a)},
                counts: actionCounts,
                hidden: hiddenActions,
                onChanged: (h) => setState(() => _hiddenActions = h),
              ),
          ],
        );

        final table = OfficeErpTable<Map<String, dynamic>>(
          rows: rows,
          rowKey: _logKey,
          selectedKey: selected == null ? null : _logKey(selected),
          minWidth: 760,
          pageSizes: const [50, 100, 200],
          onRowTap: (l) {
            if (wide) {
              setState(() => _selectedLogKey = _logKey(l) == _selectedLogKey ? null : _logKey(l));
            } else {
              OfficeErp.showDetail(context, (sheetCtx) => _logPanel(c, l, onClose: () => Navigator.pop(sheetCtx)));
            }
          },
          empty: AppEmptyState(icon: GIcons.audit, title: 'No audit logs recorded for this branch.', compact: true),
          columns: [
            OfficeErpColumn(
              label: 'When',
              width: 130,
              sortValue: (l) => l['timestamp']?.toString() ?? '',
              cell: (l) => OfficeErpCell.mono(context, _dateOf(l)),
            ),
            OfficeErpColumn(
              label: 'Action',
              flex: 2,
              sortValue: (l) => '${_entityOf(l)} ${_actionOf(l)}',
              cell: (l) {
                final (tone, icon) = _actionTone(c, _actionOf(l));
                return OfficeErpChip('${_entityOf(l)} • ${_actionOf(l)}', color: tone, icon: icon);
              },
            ),
            OfficeErpColumn(
              label: 'Details',
              flex: 5,
              sortValue: (l) => (l['reason'] ?? '').toString().toLowerCase(),
              cell: (l) {
                final reason = (l['reason'] ?? '').toString();
                final patient = _has(l, 'patientName') ? 'Patient: ${l['patientName']}' : null;
                final changes = (l['fieldChanges'] as List?)?.length ?? 0;
                final sub = [
                  if (patient != null && reason.isNotEmpty) patient,
                  if (changes > 0) '$changes field change${changes == 1 ? '' : 's'}',
                ].join(' · ');
                return OfficeErpCell.primary(context, reason.isNotEmpty ? reason : (patient ?? '—'), sub: sub);
              },
            ),
            OfficeErpColumn(
              label: 'Serial',
              flex: 1,
              hideBelow: 1000,
              sortValue: (l) => (l['serial'] ?? '').toString(),
              cell: (l) => OfficeErpCell.mono(context, (l['serial'] ?? '').toString()),
            ),
            OfficeErpColumn(
              label: 'User',
              flex: 2,
              sortValue: (l) => (l['performedBy'] ?? '').toString().toLowerCase(),
              cell: (l) {
                final sub = _has(l, 'approvedBy')
                    ? 'Approved: ${l['approvedBy']}'
                    : _has(l, 'rejectedBy')
                        ? 'Rejected: ${l['rejectedBy']}'
                        : _has(l, 'requestedBy')
                            ? 'Requested: ${l['requestedBy']}'
                            : null;
                return OfficeErpCell.primary(context, 'User: ${l['performedBy'] ?? "Staff"}', sub: sub);
              },
            ),
          ],
        );

        return OfficeErpMasterDetail(
          master: OfficeErpCard(toolbar: toolbar, child: table),
          detail: selected == null ? null : _logPanel(c, selected, onClose: () => setState(() => _selectedLogKey = null)),
        );
      },
    );
  }

  Widget _logPanel(GComfortColors c, Map<String, dynamic> log, {required VoidCallback onClose}) {
    final entity = _entityOf(log);
    final act = _actionOf(log);
    final (tone, icon) = _actionTone(c, act);
    final changes = (log['fieldChanges'] as List?) ?? const [];
    return OfficeErpDetailPanel(
      title: '$entity • $act',
      subtitle: _dateOf(log),
      onClose: onClose,
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
        child: Icon(icon, color: tone, size: 18),
      ),
      chips: [
        if (_has(log, 'serial')) OfficeErpChip(log['serial'].toString(), color: c.info),
        if (_has(log, 'approvedBy')) OfficeErpChip('Approved: ${log['approvedBy']}', color: c.success),
        if (_has(log, 'rejectedBy')) OfficeErpChip('Rejected: ${log['rejectedBy']}', color: c.danger),
      ],
      children: [
        OfficeErpFacts(title: 'Record', facts: [
          if (_has(log, 'patientName')) ('Patient', log['patientName'].toString()),
          ('Reason', (log['reason'] ?? '').toString()),
          ('User', (log['performedBy'] ?? 'Staff').toString()),
          if (_has(log, 'requestedBy')) ('Requested', log['requestedBy'].toString()),
          if (_has(log, 'approvedBy')) ('Approved', log['approvedBy'].toString()),
          if (_has(log, 'rejectedBy')) ('Rejected', log['rejectedBy'].toString()),
          if (_has(log, 'entityId')) ('Record id', log['entityId'].toString()),
        ]),
        if (changes.isNotEmpty)
          OfficeErpFacts(title: 'Field changes', facts: [
            for (final ch in changes)
              () {
                final m = Map<String, dynamic>.from(ch as Map);
                return ('${m['field']}', '"${m['oldValue'] ?? ""}" ➔ "${m['newValue'] ?? ""}"');
              }(),
          ]),
      ],
    );
  }

  Widget _buildConflicts(GComfortColors c) {
    return ValueListenableBuilder(
      valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.financeSettingsBox)),
      builder: (ctx, Box settingsBox, _) {
        final conflicts = List<Map<String, dynamic>>.from(
          (settingsBox.get('sync_conflicts') as List? ?? []).map((e) => Map<String, dynamic>.from(e as Map)),
        );

        if (conflicts.isEmpty) {
          return const AppEmptyState(
            icon: GIcons.checkCircle,
            title: 'No sync conflicts detected. Clean sync state.',
            compact: true,
          );
        }

        return ListView.separated(
          itemCount: conflicts.length,
          separatorBuilder: (_, _) => const SizedBox(height: Gsp.sp3),
          itemBuilder: (ctx, idx) {
            final conflict = conflicts[idx];
            final entityId = conflict['entityId'] as String;
            final entityType = conflict['entityType'] as String;
            final local = Map<String, dynamic>.from(conflict['local'] as Map);
            final remote = Map<String, dynamic>.from(conflict['remote'] as Map);

            final diffs = <Map<String, dynamic>>[];
            final allKeys = {...local.keys, ...remote.keys};
            for (final k in allKeys) {
              if (['syncStatus', 'updatedAt', 'sync_version', 'lastSyncedAt', 'markedAt', 'createdAt'].contains(k)) {
                continue;
              }
              final lv = local[k];
              final rv = remote[k];
              if (lv != rv) {
                diffs.add({
                  'field': k,
                  'local': lv,
                  'remote': rv,
                });
              }
            }

            Widget diffRow(String f, String l, String r, {bool head = false}) => Container(
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                  decoration: BoxDecoration(
                    color: head ? c.surfaceSunken : null,
                    border: Border(bottom: BorderSide(color: c.border)),
                  ),
                  child: Row(children: [
                    Expanded(flex: 2, child: Text(f, style: head ? GText.overline(c.textMuted) : GText.body2Bold(c.textPrimary))),
                    Expanded(flex: 3, child: Text(l, style: head ? GText.overline(c.success) : GText.body2(c.success))),
                    Expanded(flex: 3, child: Text(r, style: head ? GText.overline(c.info) : GText.body2(c.info))),
                  ]),
                );

            return OfficeErpCard(
              expand: false,
              title: '${entityType.toUpperCase()} Conflict',
              subtitle: 'A concurrent edit was detected. Resolve the differences below by selecting which version is correct:',
              actions: [
                Text('ID: $entityId', style: GText.caption(c.textMuted).copyWith(fontFamily: 'monospace')),
              ],
              footer: Padding(
                padding: const EdgeInsets.all(Gsp.sp3),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: Gsp.sp2,
                  runSpacing: Gsp.sp2,
                  children: [
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(foregroundColor: c.success, side: BorderSide(color: c.success)),
                      onPressed: () => _resolveConflict(conflict, true),
                      child: const Text('Keep Local (Cloud Overwrite)'),
                    ),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(foregroundColor: c.info, side: BorderSide(color: c.info)),
                      onPressed: () => _resolveConflict(conflict, false),
                      child: const Text('Accept Cloud (Discard Local)'),
                    ),
                  ],
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  diffRow('Field', 'Local Client Value', 'Cloud Server Value', head: true),
                  for (final d in diffs)
                    diffRow(d['field'].toString(), d['local']?.toString() ?? 'null', d['remote']?.toString() ?? 'null'),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
