// lib/widgets/patient_audit_history_dialog.dart

import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:intl/intl.dart';
import '../services/local_storage_service.dart';

class PatientAuditHistoryDialog extends StatelessWidget {
  final String patientId;
  final String? serial;
  final String? patientName;
  final String? branchId;

  const PatientAuditHistoryDialog({
    super.key,
    required this.patientId,
    this.serial,
    this.patientName,
    this.branchId,
  });

  static Future<void> show(
    BuildContext context, {
    required String patientId,
    String? serial,
    String? patientName,
    String? branchId,
  }) {
    return showDialog(
      context: context,
      builder: (_) => PatientAuditHistoryDialog(
        patientId: patientId,
        serial: serial,
        patientName: patientName,
        branchId: branchId,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final logs = foldRepeats(LocalStorageService.getPatientAuditLogs(
      branchId: branchId,
      patientId: patientId,
      serial: serial,
    ));

    final borderCol = c.border;
    final textPrimary = c.textPrimary;
    final textSecondary = c.textSecondary;

    final displayName = patientName ??
        (logs.isNotEmpty ? logs.first['patientName']?.toString() : null) ??
        'Patient Details';
    final displaySerial = serial ??
        (logs.isNotEmpty ? logs.first['serial']?.toString() : null) ??
        '';

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 720),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header
            Container(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: borderCol)),
              ),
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
                    child: Icon(Icons.history_rounded, color: c.brand, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                displayName,
                                style: TextStyle(
                                  color: textPrimary,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (displaySerial.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: c.info.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  displaySerial,
                                  style: TextStyle(
                                    color: c.info,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Audit trail, edit approvals & deletion history',
                          style: TextStyle(color: textSecondary, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, color: textSecondary, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            // Content Body
            Expanded(
              child: logs.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.shield_outlined, size: 48, color: textSecondary.withValues(alpha: 0.4)),
                            const SizedBox(height: 12),
                            Text(
                              'No audit changes recorded yet.',
                              style: TextStyle(color: textSecondary, fontSize: 14, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'All modifications, supervisor approvals, and deletions will appear here.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: textSecondary.withValues(alpha: 0.8), fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                      itemCount: logs.length,
                      itemBuilder: (ctx, idx) {
                        final log = logs[idx];
                        return _timelineRow(c, last: idx == logs.length - 1, tone: _toneOf(log, c),
                            child: _buildAuditItem(log, c, textPrimary, textSecondary, borderCol));
                      },
                    ),
            ),

            // Footer
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: borderCol)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '${logs.length} audit event${logs.length == 1 ? '' : 's'} logged',
                    style: TextStyle(color: textSecondary, fontSize: 11, fontWeight: FontWeight.w600),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: TextButton.styleFrom(
                      foregroundColor: c.brand,
                      textStyle: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Folds back-to-back identical entries (same action, person, reason and changes, within
  /// two minutes) into one with `repeat` = how many (the same save ran 3 times, 2026-12-11).
  static List<Map<String, dynamic>> foldRepeats(List<Map<String, dynamic>> logs) {
    final out = <Map<String, dynamic>>[];
    String sig(Map l) => '${l['action']}|${l['performedBy']}|${l['reason']}|${l['fieldChanges']}';
    DateTime? at(Map l) => DateTime.tryParse((l['timestamp'] ?? l['createdAt'] ?? '').toString());
    for (final l in logs) {
      if (out.isNotEmpty) {
        final prev = out.last;
        final a = at(prev), b = at(l);
        if (sig(prev) == sig(l) && a != null && b != null && a.difference(b).inSeconds.abs() <= 120) {
          prev['repeat'] = ((prev['repeat'] as int?) ?? 1) + 1;
          continue;
        }
      }
      out.add(Map<String, dynamic>.from(l));
    }
    return out;
  }

  static Color _toneOf(Map<String, dynamic> log, GComfortColors c) {
    final act = (log['action'] ?? '').toString().toUpperCase();
    if (act == 'CREATE' || act == 'APPROVE_EDIT' || act.startsWith('RESTORE')) return c.success;
    if (act.startsWith('DELETE') || act == 'REJECT_EDIT') return c.danger;
    if (act == 'REQUEST_EDIT') return c.warning;
    if (act == 'MERGE' || act == 'TOKEN_EXCEPTION_APPROVED') return c.brand;
    return c.info;
  }

  /// A dot on a vertical line beside each entry (newest at the top).
  Widget _timelineRow(GComfortColors c, {required bool last, required Color tone, required Widget child}) =>
      IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(
            width: 22,
            child: Column(children: [
              const SizedBox(height: 16),
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: tone,
                  shape: BoxShape.circle,
                  border: Border.all(color: c.surface, width: 2),
                  boxShadow: [BoxShadow(color: tone.withValues(alpha: 0.35), blurRadius: 4)],
                ),
              ),
              if (!last) Expanded(child: Container(width: 2, color: c.border)),
            ]),
          ),
          const SizedBox(width: 8),
          Expanded(child: child),
        ]),
      );

  Widget _buildAuditItem(
    Map<String, dynamic> log,
    GComfortColors c,
    Color textPrimary,
    Color textSecondary,
    Color borderCol,
  ) {
    final act = (log['action'] ?? '').toString().toUpperCase();
    final performedBy = log['performedBy'] ?? 'Staff';
    final performedRole = (log['performedByRole'] ?? '').toString();
    final approvedBy = log['approvedBy']?.toString();
    final rejectedBy = log['rejectedBy']?.toString();
    final requestedBy = log['requestedBy']?.toString();
    final reason = (log['reason'] ?? '').toString();
    final tsStr = log['timestamp'] ?? log['createdAt'] ?? '';

    DateTime? dt;
    if (tsStr.isNotEmpty) {
      dt = DateTime.tryParse(tsStr)?.toLocal();
    }
    final timeFormatted = dt != null ? DateFormat('dd-MM-yyyy, hh:mm a').format(dt) : 'Recent';

    Color actColor = c.info;
    IconData actIcon = Icons.edit_rounded;
    String actLabel = 'EDITED';

    if (act == 'CREATE') {
      actColor = c.success;
      actIcon = Icons.person_add_alt_1_rounded;
      actLabel = 'REGISTERED';
    } else if (act == 'DELETE' || act == 'DELETE_TOKEN') {
      actColor = c.danger;
      actIcon = Icons.delete_forever_rounded;
      actLabel = 'DELETED';
    } else if (act == 'REQUEST_EDIT') {
      actColor = c.warning;
      actIcon = Icons.pending_actions_rounded;
      actLabel = 'EDIT REQUESTED';
    } else if (act == 'APPROVE_EDIT') {
      actColor = c.success;
      actIcon = Icons.check_circle_outline_rounded;
      actLabel = 'EDIT APPROVED';
    } else if (act == 'REJECT_EDIT') {
      actColor = c.danger;
      actIcon = Icons.cancel_outlined;
      actLabel = 'EDIT REJECTED';
    } else if (act == 'TOKEN_EXCEPTION_APPROVED') {
      actColor = c.brand;
      actIcon = Icons.verified_user_rounded;
      actLabel = 'RESTRICTION OVERRIDDEN';
    } else if (act == 'MERGE') {
      actColor = c.brand;
      actIcon = Icons.merge_rounded;
      actLabel = 'MERGED';
    } else if (act.startsWith('RESTORE')) {
      actColor = c.success;
      actIcon = Icons.restore_rounded;
      actLabel = 'RESTORED';
    } else if (act == 'DELETE_REGISTRATION_KEEP_HISTORY') {
      actColor = c.danger;
      actIcon = Icons.delete_outline_rounded;
      actLabel = 'DELETED (VISITS KEPT)';
    }
    final repeat = (log['repeat'] as int?) ?? 1;

    // Parse changes
    final fieldChanges = <Map<String, dynamic>>[];
    if (log['fieldChanges'] is List) {
      for (final item in (log['fieldChanges'] as List)) {
        if (item is Map) fieldChanges.add(Map<String, dynamic>.from(item));
      }
    } else if (log['fieldChanges'] is Map) {
      final map = log['fieldChanges'] as Map;
      map.forEach((k, v) {
        if (v is Map) {
          fieldChanges.add({
            'field': k,
            'oldValue': v['old'],
            'newValue': v['new'],
          });
        }
      });
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderCol),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header row: action badge, date
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: actColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(actIcon, size: 13, color: actColor),
                    const SizedBox(width: 4),
                    Text(
                      actLabel,
                      style: TextStyle(
                        color: actColor,
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                ),
              ),
              if (repeat > 1) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(6)),
                  child: Text('saved $repeat times', style: TextStyle(color: textSecondary, fontSize: 10.5, fontWeight: FontWeight.w600)),
                ),
              ],
              const Spacer(),
              Text(
                timeFormatted,
                style: TextStyle(color: textSecondary, fontSize: 11),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // User & Approval Context
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text(
                'By: $performedBy${performedRole.isNotEmpty ? " ($performedRole)" : ""}',
                style: TextStyle(color: textPrimary, fontSize: 12, fontWeight: FontWeight.w600),
              ),
              if (approvedBy != null && approvedBy.isNotEmpty)
                Text(
                  'Approved by: $approvedBy',
                  style: TextStyle(color: c.success, fontSize: 12, fontWeight: FontWeight.bold),
                ),
              if (rejectedBy != null && rejectedBy.isNotEmpty)
                Text(
                  'Rejected by: $rejectedBy',
                  style: TextStyle(color: c.danger, fontSize: 12, fontWeight: FontWeight.bold),
                ),
              if (requestedBy != null && requestedBy.isNotEmpty)
                Text(
                  'Requested by: $requestedBy',
                  style: TextStyle(color: textSecondary, fontSize: 12),
                ),
            ],
          ),

          if (fieldChanges.isEmpty && act == 'EDIT') ...[
            const SizedBox(height: 6),
            Text(
              'What changed was not recorded for this older entry.',
              style: TextStyle(color: c.textMuted, fontSize: 11.5),
            ),
          ],
          if (reason.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Reason: $reason',
              style: TextStyle(color: textSecondary, fontSize: 12, fontStyle: FontStyle.italic),
            ),
          ],

          // Field differences diff view
          if (fieldChanges.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.surfaceSunken,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: fieldChanges.map((ch) {
                  final field = ch['field'] ?? 'Field';
                  final oldVal = (ch['oldValue'] ?? '-').toString();
                  final newVal = (ch['newValue'] ?? '-').toString();
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '• $field: ',
                          style: TextStyle(color: textPrimary, fontSize: 11, fontWeight: FontWeight.bold),
                        ),
                        Expanded(
                          child: RichText(
                            text: TextSpan(
                              style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
                              children: [
                                TextSpan(
                                  text: oldVal,
                                  style: TextStyle(color: c.danger, decoration: TextDecoration.lineThrough),
                                ),
                                TextSpan(text: '  ➔  ', style: TextStyle(color: c.textMuted)),
                                TextSpan(
                                  text: newVal,
                                  style: TextStyle(color: c.success, fontWeight: FontWeight.bold),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
