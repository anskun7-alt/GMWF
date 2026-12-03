// lib/pages/donations/global_audit_trail.dart
//
// Global audit trail (Chairman / HQ Manager only).
// Rebuilt 2026-12-02 on the Office ERP kit (lib/widgets/erp/office_erp.dart):
// page header with action tabs · slim stat strip · dense sortable table ·
// record panel on the right (bottom sheet on narrow screens) with the
// description, reason and field changes. The query, the filters and the
// cached-data fallback are unchanged. Colours come from context.comfort only.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import '../../models/donation_models.dart';
import '../home/home_module_host.dart';
import 'donations_shared.dart';

class GlobalAuditTrailScreen extends StatefulWidget {
  final UserRole role;
  const GlobalAuditTrailScreen({super.key, required this.role});

  @override
  State<GlobalAuditTrailScreen> createState() => _GlobalAuditTrailScreenState();
}

/// One audit entry with its time parsed once.
class _AuditRow {
  _AuditRow(this.id, this.entry) : time = DateTime.tryParse(entry.timestamp);
  final String id;
  final AuditLogEntry entry;
  final DateTime? time;

  String get user => entry.username.trim().isNotEmpty ? entry.username : 'System User';
  String get userId => entry.userId.trim().isNotEmpty ? entry.userId : 'system';
}

class _GlobalAuditTrailScreenState extends State<GlobalAuditTrailScreen> {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  String _filterAction = 'all';
  Future<QuerySnapshot>? _logsFuture;
  List<QueryDocumentSnapshot> _cachedDocs = []; // PERSISTENCE CACHE
  String? _selectedId;

  // Rows are rebuilt only when the document list changes.
  List<QueryDocumentSnapshot>? _rowsFor;
  List<_AuditRow> _rows = const [];

  static const _filters = ['all', 'create', 'update', 'delete'];
  static const _filterLabels = ['All activity', 'Created', 'Edited', 'Deleted'];

  @override
  void initState() {
    super.initState();
    _loadLogs();
  }

  Future<void> _loadLogs() async {
    try {
      Query query = _db.collection('global_audit_logs').orderBy('timestamp', descending: true).limit(100);
      if (_filterAction != 'all') {
        if (_filterAction == 'delete') {
          query = query.where('action', whereIn: ['delete', 'delete_donation']);
        } else if (_filterAction == 'update') {
          query = query.where('action', whereIn: ['update', 'edit']);
        } else {
          query = query.where('action', isEqualTo: _filterAction);
        }
      }
      setState(() {
        _logsFuture = query.get();
      });
    } catch (e) {
      debugPrint('Error loading audit logs: $e');
      setState(() {
        _logsFuture = Future.error(e);
      });
    }
  }

  void _updateFilter(String action) {
    if (_filterAction == action) return;
    setState(() {
      _filterAction = action;
      _selectedId = null;
    });
    _loadLogs();
  }

  List<_AuditRow> _rowsOf(List<QueryDocumentSnapshot> docs) {
    if (identical(_rowsFor, docs)) return _rows;
    _rowsFor = docs;
    return _rows = [
      for (final d in docs) _AuditRow(d.id, AuditLogEntry.fromMap(d.data() as Map<String, dynamic>)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final isAuthorized = widget.role.isChairman || widget.role.isHqManager;

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(child: !isAuthorized ? _buildUnauthorizedView() : _buildPage(context)),
    );
  }

  Widget _buildPage(BuildContext context) {
    final hosted = HomeModuleHost.isModuleRoot(context);
    return OfficeErpPage(
      title: 'Global audit trail',
      subtitle: 'Authorized system access • latest 100 entries',
      icon: GIcons.audit,
      breadcrumbs: const ['Donations'],
      actions: [
        IconButton(tooltip: 'Refresh', onPressed: _loadLogs, icon: const Icon(GIcons.refresh)),
        if (!hosted && Navigator.of(context).canPop())
          OutlinedButton.icon(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(GIcons.close, size: 16),
            label: const Text('Close'),
          ),
      ],
      tabs: OfficeErpTabs(
        labels: _filterLabels,
        selected: _filters.indexOf(_filterAction),
        onChanged: (i) => _updateFilter(_filters[i]),
      ),
      child: _buildLogsList(),
    );
  }

  Widget _buildUnauthorizedView() {
    final c = context.comfort;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Gsp.sp5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: c.dangerBg, borderRadius: OfficeErp.radius),
              child: Icon(GIcons.noAccess, size: 28, color: c.danger),
            ),
            const SizedBox(height: Gsp.sp4),
            Text('Access Restricted', style: GText.h3(c.textPrimary)),
            const SizedBox(height: Gsp.sp2),
            Text('Only Chairman and HQ Manager can view global audit logs.',
                style: GText.body2(c.textSecondary), textAlign: TextAlign.center),
            const SizedBox(height: Gsp.sp5),
            if (Navigator.of(context).canPop())
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(GIcons.back, size: 16),
                label: const Text('Go Back'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLogsList() {
    final c = context.comfort;
    if (_logsFuture == null) {
      return Center(child: CircularProgressIndicator(color: c.brand));
    }

    return FutureBuilder<QuerySnapshot>(
      future: _logsFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          if (_cachedDocs.isNotEmpty) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildErrorBanner(snapshot.error.toString()),
                const SizedBox(height: Gsp.sp2),
                Expanded(child: _buildTableArea(_cachedDocs)),
              ],
            );
          }
          return _buildErrorState(snapshot.error.toString());
        }

        if (snapshot.connectionState == ConnectionState.waiting && _cachedDocs.isEmpty) {
          return Center(child: CircularProgressIndicator(color: c.brand));
        }

        final docs = snapshot.data?.docs ?? _cachedDocs;
        if (snapshot.hasData) {
          _cachedDocs = snapshot.data!.docs;
        }

        return _buildTableArea(docs);
      },
    );
  }

  Widget _buildTableArea(List<QueryDocumentSnapshot> docs) {
    final c = context.comfort;
    final rows = _rowsOf(docs);
    final wide = OfficeErp.wide(context);

    var created = 0, edited = 0, deleted = 0;
    for (final r in rows) {
      switch (r.entry.action) {
        case 'create':
          created++;
        case 'update':
          edited++;
        case 'delete':
        case 'delete_donation':
          deleted++;
      }
    }

    _AuditRow? selected;
    if (_selectedId != null) {
      for (final r in rows) {
        if (r.id == _selectedId) {
          selected = r;
          break;
        }
      }
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      OfficeErpStatStrip([
        OfficeErpStat(label: 'Entries', value: '${rows.length}', icon: GIcons.audit),
        OfficeErpStat(label: 'Created', value: '$created', icon: GIcons.add, color: c.success),
        OfficeErpStat(label: 'Edited', value: '$edited', icon: GIcons.edit, color: c.info),
        OfficeErpStat(label: 'Deleted', value: '$deleted', icon: GIcons.delete, color: c.danger),
      ]),
      const SizedBox(height: Gsp.sp3),
      Expanded(
        child: OfficeErpMasterDetail(
          master: OfficeErpCard(
            child: OfficeErpTable<_AuditRow>(
              rows: rows,
              rowKey: (r) => r.id,
              selectedKey: selected?.id,
              minWidth: 720,
              pageSizes: const [50, 100],
              empty: _buildEmptyState(),
              onRowTap: (r) {
                if (wide) {
                  setState(() => _selectedId = r.id == _selectedId ? null : r.id);
                } else {
                  OfficeErp.showDetail(context, (sheetCtx) => _detailPanel(r, onClose: () => Navigator.pop(sheetCtx)));
                }
              },
              columns: [
                OfficeErpColumn(
                  label: 'When',
                  width: 150,
                  sortValue: (r) => r.time?.millisecondsSinceEpoch ?? 0,
                  cell: (r) => OfficeErpCell.mono(
                    context,
                    r.time == null ? r.entry.timestamp : DateFormat('dd MMM yyyy, hh:mm a').format(r.time!),
                  ),
                ),
                OfficeErpColumn(
                  label: 'Action',
                  width: 110,
                  sortValue: (r) => _actionLabel(r.entry.action),
                  cell: (r) => _ActionChip(action: r.entry.action),
                ),
                OfficeErpColumn(
                  label: 'User',
                  flex: 3,
                  sortValue: (r) => r.user.toLowerCase(),
                  cell: (r) => OfficeErpCell.primary(context, r.user, sub: 'User ID: ${r.userId}'),
                ),
                OfficeErpColumn(
                  label: 'Branch',
                  flex: 2,
                  hideBelow: 860,
                  sortValue: (r) => r.entry.branchName.toLowerCase(),
                  cell: (r) => OfficeErpCell.text(context, r.entry.branchName.toUpperCase()),
                ),
                OfficeErpColumn(
                  label: 'Record',
                  flex: 6,
                  cell: (r) => Text(
                    _describePlain(r.entry),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GText.body2(c.textSecondary),
                  ),
                ),
              ],
            ),
          ),
          detail: (wide && selected != null) ? _detailPanel(selected, onClose: () => setState(() => _selectedId = null)) : null,
        ),
      ),
    ]);
  }

  Widget _detailPanel(_AuditRow r, {VoidCallback? onClose}) {
    final c = context.comfort;
    final dt = r.time ?? DateTime.now();
    final e = r.entry;
    return OfficeErpDetailPanel(
      title: r.user,
      subtitle: '${DateFormat('MMM dd, yyyy').format(dt)} • ${DateFormat('hh:mm a').format(dt)}',
      onClose: onClose,
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: c.brandSoft,
        child: Text(
          e.username.trim().isNotEmpty ? e.username.trim()[0].toUpperCase() : 'U',
          style: GText.body2Bold(c.brand),
        ),
      ),
      chips: [
        _ActionChip(action: e.action),
        if (e.branchName.isNotEmpty) OfficeErpChip(e.branchName.toUpperCase(), color: c.info),
      ],
      children: [
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
          child: Text('WHAT HAPPENED', style: GText.overline(c.textMuted)),
        ),
        _AuditDescription(entry: e),
        if (e.reason != null && e.reason!.isNotEmpty) ...[
          const SizedBox(height: Gsp.sp3),
          _ReasonPanel(reason: e.reason!),
        ],
        OfficeErpFacts(title: 'Record', facts: [
          ('User', r.user),
          ('User ID', r.userId),
          ('Branch', e.branchName),
          ('Collection', e.collection),
          ('Document', e.documentId),
        ]),
        if (e.action == 'update' && e.oldData != null && e.newData != null) _DiffView(entry: e),
      ],
    );
  }

  Widget _buildErrorBanner(String error) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: c.warningBg,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.warning.withValues(alpha: 0.35)),
      ),
      child: Row(children: [
        Icon(GIcons.warning, size: 16, color: c.warning),
        const SizedBox(width: Gsp.sp2),
        Expanded(child: Text('Live updates paused. Showing cached data.', style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600))),
      ]),
    );
  }

  Widget _buildErrorState(String error) {
    final c = context.comfort;
    final bool isIndexError = error.contains('index') || error.contains('failed-precondition');
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Gsp.sp5),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 560),
          padding: const EdgeInsets.all(Gsp.sp5),
          decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(GIcons.warning, size: 36, color: c.warning),
              const SizedBox(height: Gsp.sp3),
              Text('Database Index Required', style: GText.h3(c.textPrimary)),
              const SizedBox(height: Gsp.sp3),
              Text(
                isIndexError
                    ? 'This view requires a simple index for "global_audit_logs".\n\n1. Go to Firebase Console\n2. Firestore -> Indexes\n3. Add Index\n4. Collection: global_audit_logs\n5. Field: timestamp (Descending)'
                    : 'Error: $error',
                textAlign: TextAlign.center,
                style: GText.body2(c.textSecondary).copyWith(height: 1.5),
              ),
              const SizedBox(height: Gsp.sp4),
              Text('Data will appear here automatically once the index is ready.',
                  style: GText.caption(c.textMuted).copyWith(fontStyle: FontStyle.italic), textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    final c = context.comfort;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const GEmptyIllustration(
            GEmptyIllustrationKind.activity,
            size: 156,
            fallbackIcon: Icons.assignment_turned_in_rounded,
          ),
          const SizedBox(height: Gsp.sp4),
          Text('No activity logs found', style: GText.body1Bold(c.textSecondary)),
        ],
      ),
    );
  }
}

String _actionLabel(String action) {
  switch (action) {
    case 'create':
      return 'CREATED';
    case 'update':
      return 'EDITED';
    case 'delete':
    case 'delete_donation':
      return 'DELETED';
    default:
      return 'ACTIVITY';
  }
}

class _ActionChip extends StatelessWidget {
  final String action;
  const _ActionChip({required this.action});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    switch (action) {
      case 'create':
        return OfficeErpChip(_actionLabel(action), color: c.success, icon: Icons.add_circle_outline_rounded);
      case 'update':
        return OfficeErpChip(_actionLabel(action), color: c.info, icon: Icons.edit_note_rounded);
      case 'delete':
      case 'delete_donation':
        return OfficeErpChip(_actionLabel(action), color: c.danger, icon: Icons.delete_outline_rounded);
      default:
        return OfficeErpChip(_actionLabel(action), color: c.textSecondary, icon: Icons.info_outline_rounded);
    }
  }
}

String _actionText(AuditLogEntry entry) => entry.action == 'create'
    ? 'created'
    : entry.action == 'update'
        ? 'modified'
        : 'permanently deleted';

/// The description as one plain line (for the table). Same wording as
/// [_AuditDescription].
String _describePlain(AuditLogEntry entry) {
  final parts = _describe(entry);
  return parts.map((p) => p.$1).join();
}

/// The description split into (text, emphasis) parts. Emphasis:
/// 0 = normal, 1 = strong, 2 = brand mono (receipt / box no), 3 = money, 4 = brand.
List<(String, int)> _describe(AuditLogEntry entry) {
  final oldD = entry.oldData ?? {};
  final newD = entry.newData ?? {};
  final combined = {...oldD, ...newD};

  final collection = entry.collection.toLowerCase();
  final actionText = _actionText(entry);

  // 1. Donation Box
  if (collection.contains('box') || combined.containsKey('boxNumber')) {
    final boxNo = combined['boxNumber'] ?? entry.documentId;
    final holder = combined['holderName'] ?? '';
    final area = combined['area'] ?? '';
    return [
      ('Donation Box ', 0),
      ('#$boxNo', 2),
      if (holder.toString().isNotEmpty) ...[(' for ', 0), (holder.toString(), 1)],
      if (area.toString().isNotEmpty) (' (${area.toString()})', 0),
      (' was $actionText.', 0),
    ];
  }

  // 2. Donation Record
  if (collection.contains('donation') || combined.containsKey('receiptNo') || combined.containsKey('donorName') || combined.containsKey('amount')) {
    final donor = combined['donorName'] ?? 'Walk-in / Anonymous Donor';
    final receipt = cleanReceiptNumber(combined['receiptNo']?.toString() ?? '');
    final amount = (combined['amount'] as num?)?.toDouble() ?? 0.0;
    final category = combined['categoryId']?.toString().toUpperCase() ?? '';
    return [
      ('Donation record ', 0),
      if (receipt.isNotEmpty) ('($receipt) ', 2),
      ('for ', 0),
      (donor.toString(), 1),
      if (amount > 0) ...[(' with value of ', 0), ('PKR ${NumberFormat('#,###').format(amount)}', 3)],
      if (category.isNotEmpty) (' [$category]', 0),
      (' was $actionText.', 0),
    ];
  }

  // 3. Daily Log / Module Log (e.g. Madrassa / School / Dispensary daily log)
  if (collection.contains('daily_log') || entry.reason?.toLowerCase().contains('daily log') == true || combined.containsKey('dateKey') || combined.containsKey('totalPresent')) {
    final date = combined['date'] ?? combined['dateKey'] ?? entry.documentId;
    final branch = entry.branchName.isNotEmpty ? entry.branchName : (combined['branchName'] ?? combined['branchId'] ?? 'Branch');
    final logType = collection.contains('madrassa')
        ? 'Madrassa'
        : (collection.contains('school') ? 'School' : (collection.contains('dispensary') ? 'Dispensary' : 'Daily'));
    return [
      ('$logType Daily Log ', 1),
      ('for ', 0),
      (branch.toString(), 1),
      (' on ', 0),
      (date.toString(), 4),
      (' was $actionText.', 0),
    ];
  }

  // 4. Donor Profile
  if (collection.contains('donor') || combined.containsKey('phones') || combined.containsKey('cnic')) {
    final name = combined['name'] ?? combined['donorName'] ?? entry.documentId;
    final phone = (combined['phones'] is List && (combined['phones'] as List).isNotEmpty)
        ? (combined['phones'] as List).first
        : (combined['phone'] ?? '');
    return [
      ('Donor Profile for ', 0),
      (name.toString(), 1),
      if (phone.toString().isNotEmpty) (' (${phone.toString()})', 0),
      (' was $actionText.', 0),
    ];
  }

  // 5. Generic fallback with clean entity identification
  final identifier = combined['name'] ?? combined['title'] ?? combined['patientName'] ?? combined['serial'] ?? combined['id'] ?? entry.documentId;
  final collName = collection.isNotEmpty ? collection.replaceAll('_', ' ').toUpperCase() : 'RECORD';
  return [
    ('$collName record ', 0),
    ('#$identifier ', 1),
    ('was $actionText.', 0),
  ];
}

class _AuditDescription extends StatelessWidget {
  final AuditLogEntry entry;
  const _AuditDescription({required this.entry});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final base = GText.body2(c.textSecondary).copyWith(height: 1.5);
    TextStyle styleFor(int emphasis) {
      switch (emphasis) {
        case 1:
          return base.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary);
        case 2:
          return GText.label(c.brandStrong).copyWith(fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()]);
        case 3:
          return GText.label(c.success).copyWith(fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()]);
        case 4:
          return base.copyWith(fontWeight: FontWeight.w700, color: c.brandStrong);
        default:
          return base;
      }
    }

    return Container(
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      child: RichText(
        text: TextSpan(
          style: base,
          children: [for (final p in _describe(entry)) TextSpan(text: p.$1, style: styleFor(p.$2))],
        ),
      ),
    );
  }
}

class _ReasonPanel extends StatelessWidget {
  final String reason;
  const _ReasonPanel({required this.reason});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: c.warningBg,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(GIcons.info, size: 16, color: c.warning),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Text(reason, style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600, fontStyle: FontStyle.italic)),
          ),
        ],
      ),
    );
  }
}

class _DiffView extends StatelessWidget {
  final AuditLogEntry entry;
  const _DiffView({required this.entry});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final oldData = entry.oldData ?? {};
    final newData = entry.newData ?? {};

    // Ignore internal keys
    const ignoredKeys = {
      'timestamp', 'lastUpdatedAt', 'hiveKey', 'localId', 'id', 'firestoreId',
      'submissionId', 'syncStatus', 'editHistory', 'searchTokens', 'searchKeywords'
    };

    final allKeys = {...oldData.keys, ...newData.keys}.where((k) => !ignoredKeys.contains(k)).toList();

    final List<Widget> changes = [];
    for (var k in allKeys) {
      final oldVal = oldData[k]?.toString() ?? 'None';
      final newVal = newData[k]?.toString() ?? 'None';
      if (oldVal != newVal) {
        changes.add(_diffRow(context, changes.isEmpty, _formatFieldLabel(k), oldVal, newVal));
      }
    }

    if (changes.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
          child: Text('MODIFICATIONS', style: GText.overline(c.textMuted)),
        ),
        Container(
          decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
          child: Column(children: changes),
        ),
      ],
    );
  }

  String _formatFieldLabel(String key) {
    return key
        .replaceAll('_', ' ')
        .replaceAllMapped(RegExp(r'([A-Z])'), (m) => ' ${m.group(0)}')
        .trim()
        .toUpperCase();
  }

  Widget _diffRow(BuildContext context, bool first, String field, String oldVal, String newVal) {
    final c = context.comfort;
    return Container(
      decoration: BoxDecoration(border: first ? null : Border(top: BorderSide(color: c.border))),
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(field, style: GText.caption(c.textMuted).copyWith(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
          ),
          Expanded(
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: Gsp.sp2,
              children: [
                Text(oldVal, style: GText.caption(c.danger).copyWith(decoration: TextDecoration.lineThrough)),
                Icon(GIcons.forward, size: 12, color: c.textMuted),
                Text(newVal, style: GText.caption(c.success).copyWith(fontWeight: FontWeight.w700)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
