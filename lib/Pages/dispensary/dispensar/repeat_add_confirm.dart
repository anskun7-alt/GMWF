// lib/pages/dispensary/dispensar/repeat_add_confirm.dart
//
// "This was already added" — asked before stock is added a second time with the same
// medicine, quantity and expiry month in the same place within the last hours (user,
// 2026-12-03: deliveries typed twice doubled the stock). Used by Add Medicine and Update Stock.

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/stock/inventory_entry_checks.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;

/// One addition about to be written.
typedef PendingAdd = ({String name, String type, String dose, num qty, String expiry});

class RepeatAddConfirm {
  RepeatAddConfirm._();

  /// The additions in [adds] that repeat one already written (see
  /// [InventoryEntryChecks.recentSameAdd]), each with the earlier entry.
  static List<(PendingAdd, Map<String, dynamic>)> find(
    List<PendingAdd> adds, {
    required String branchId,
    String camp = '',
  }) {
    if (adds.every((a) => a.qty <= 0)) return const [];
    final logs = LocalStorageService.getLocalInventoryLogs(branchId: branchId);
    final out = <(PendingAdd, Map<String, dynamic>)>[];
    for (final a in adds) {
      final hit = InventoryEntryChecks.recentSameAdd(
        logs,
        name: a.name,
        type: a.type,
        dose: a.dose,
        qty: a.qty,
        expiry: a.expiry,
        camp: camp,
      );
      if (hit != null) out.add((a, hit));
    }
    return out;
  }

  /// True = go ahead (nothing repeats, or the user chose to add again).
  /// [shownName] = what the screen shows for a medicine (its barcode while the branch /
  /// camp hides names from the dispenser); matching always uses the real name.
  static Future<bool> check(
    BuildContext context,
    List<PendingAdd> adds, {
    required String branchId,
    String camp = '',
    String Function(PendingAdd add)? shownName,
  }) async {
    final hits = find(adds, branchId: branchId, camp: camp);
    if (hits.isEmpty) return true;
    if (!context.mounted) return false;
    final again = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final c = ctx.comfort;
        return GmwfDialog(
          icon: GIcons.warning,
          tone: c.warning,
          title: hits.length == 1 ? 'This was already added' : '${hits.length} of these were already added',
          maxWidth: 480,
          body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  'The same medicine, quantity and expiry month is already in the stock book. '
                  'Adding it again doubles the stock.',
                  style: TextStyle(color: c.textSecondary, fontSize: 13, height: 1.35),
                ),
                const SizedBox(height: 12),
                for (final (a, earlier) in hits)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: c.warningBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.warning.withValues(alpha: 0.35)),
                    ),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(
                        [shownName?.call(a) ?? a.name, a.type, a.dose].where((s) => s.trim().isNotEmpty).join(' · '),
                        style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w700, fontSize: 13),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '+${a.qty} was added ${_when(earlier)} by ${_who(earlier)}',
                        style: TextStyle(color: c.textSecondary, fontSize: 12.5),
                      ),
                    ]),
                  ),
              ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add again')),
            GmwfPrimaryButton(label: 'Do not add', onPressed: () => Navigator.pop(ctx, false)),
          ],
        );
      },
    );
    return again == true;
  }

  static String _who(Map e) {
    final n = (e['performedByName'] ?? e['createdByName'] ?? '').toString().trim();
    return n.isEmpty ? 'someone' : n;
  }

  static String _when(Map e) {
    final t = DateTime.tryParse((e['createdAt'] ?? e['timestamp'] ?? '').toString())?.toLocal();
    if (t == null) return 'earlier';
    final now = DateTime.now();
    final sameDay = t.year == now.year && t.month == now.month && t.day == now.day;
    return sameDay ? 'today at ${DateFormat('h:mm a').format(t)}' : 'on ${DateFormat('d MMM, h:mm a').format(t)}';
  }
}
