// lib/services/finance_expenses_storage.dart

import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/branch_scope.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import 'local_storage_service.dart';
import 'finance_ledger_storage.dart';


class FinanceExpensesStorage {
  static const Uuid _uuid = Uuid();

  // ── Box Accessors ─────────────────────────────────────────────────────────
  static Box get expensesBox => Hive.box(LocalStorageService.expensesBox);
  static Box get settingsBox => Hive.box(LocalStorageService.financeSettingsBox);

  // ── Serialization Helpers ──────────────────────────────────────────────────
  static Map<String, dynamic> _sanitize(Map<String, dynamic> input) {
    final out = <String, dynamic>{};
    input.forEach((k, v) => out[k] = _val(v));
    return out;
  }

  static dynamic _val(dynamic v) {
    if (v == null) return null;
    if (v is String) return v;
    if (v is int) return v;
    if (v is double) return v;
    if (v is bool) return v;
    if (v is DateTime) return v.toIso8601String();
    if (v is Timestamp) return v.toDate().toIso8601String();
    if (v is Map) return _sanitize(Map<String, dynamic>.from(v));
    if (v is List) return v.map(_val).toList();
    debugPrint('[ExpensesStorage] _sanitize WARNING: dropping ${v.runtimeType} for value $v');
    return null;
  }

  static String _newLocalId() => _uuid.v4();
  static String _nowIso() => DateTime.now().toUtc().toIso8601String();

  // ── Quota-Guard: TTL-based refresh throttle ────────────────────────────────
  static bool _shouldRefresh(String branchId, {Duration ttl = const Duration(minutes: 5)}) {
    try {
      final key = 'expenses_$branchId';
      final raw = settingsBox.get('__sync_ts_$key') as String?;
      if (raw == null) return true;
      final last = DateTime.tryParse(raw);
      if (last == null) return true;
      return DateTime.now().difference(last) > ttl;
    } catch (_) {
      return true;
    }
  }

  static Future<void> _markRefreshed(String branchId) async {
    try {
      final key = 'expenses_$branchId';
      await settingsBox.put('__sync_ts_$key', DateTime.now().toUtc().toIso8601String());
    } catch (e, st) { logQuiet(e, st, 'finance_expenses_storage#1'); }
  }

  // ── CRUD Operations ────────────────────────────────────────────────────────


  static String _getExpenseCoaCode(String category) {
    final cat = category.toLowerCase();
    if (cat.contains('utility') || cat.contains('electricity') || cat.contains('gas')) return '5020';
    if (cat.contains('food') || cat.contains('kitchen') || cat.contains('dasterkhwaan')) return '5030';
    if (cat.contains('medical') || cat.contains('dispensary') || cat.contains('medicine')) return '5040';
    if (cat.contains('madrassa') || cat.contains('school') || cat.contains('education')) return '5050';
    if (cat.contains('maintenance') || cat.contains('repair')) return '5060';
    if (cat.contains('fuel') || cat.contains('transport')) return '5070';
    return '5080'; // Miscellaneous
  }

  static String _getExpenseDeptId(String category) {
    final cat = category.toLowerCase();
    if (cat.contains('dispensary') || cat.contains('medical')) return 'DISPENSARY';
    if (cat.contains('madrassa')) return 'MADRASSA';
    if (cat.contains('school')) return 'SCHOOL';
    if (cat.contains('food') || cat.contains('dasterkhwaan')) return 'DASTERKHWAAN';
    if (cat.contains('office')) return 'OFFICE';
    return 'ADMIN';
  }

  static Future<void> saveExpense({
    required String branchId,
    required double amount,
    required String category,
    String? customCategory,
    required String description,
    required String performedBy,
    required String performedByName,
    DateTime? date,
    String? accountCode,    // Bank/Cash COA Code e.g. "1010", "1030"
    String? departmentId,   // Canonical department ID
    /// Fixed id (salary payout copy: `payout_exp_<paymentToken>`); random when null.
    String? id,
    /// What made this expense (e.g. 'PAYROLL_PAYOUT') and its record id, so
    /// reversing that record can find and reverse this expense too.
    String? sourceType,
    String? sourceRefId,
    String? paymentToken,
  }) async {
    final transactionDate = date ?? DateTime.now();
    final dateKey = DateFormat('yyyy-MM-dd').format(transactionDate);

    // Month Lock Check
    final monthKey = DateFormat('yyyy-MM').format(transactionDate);
    final isLocked = settingsBox.get('month_lock_$monthKey') == true;
    if (isLocked) {
      throw Exception('Expenses cannot be recorded in a closed and locked month: $monthKey');
    }

    final fixedId = (id ?? '').trim();
    if (fixedId.isNotEmpty && expensesBox.get(fixedId) is Map) {
      // The same source already wrote its expense (fixed id): never a second copy.
      debugPrint('[ExpensesStorage] Expense $fixedId already recorded; skipped.');
      return;
    }
    final expenseId = fixedId.isNotEmpty ? fixedId : _newLocalId();
    final now = _nowIso();
    final amountMinor = (amount * 100).round();
    final bankCoaCode = accountCode ?? '1030'; // Default Cash
    final expenseCoaCode = _getExpenseCoaCode(category);
    final dept = departmentId ?? _getExpenseDeptId(category);

    final expenseMap = {
      'id': expenseId,
      'branchId': branchId,
      'amount': amount,
      'amountMinor': amountMinor,
      'currency': 'PKR',
      'periodLocked': false,
      'eventVersion': 1,
      'correctsId': null,
      'category': category,
      'customCategory': customCategory,
      'description': description,
      'accountCode': bankCoaCode,
      'departmentId': dept,
      'date': transactionDate.toIso8601String(),
      'dateKey': dateKey,
      'performedBy': performedBy,
      'performedByName': performedByName,
      'createdAt': now,
      'updatedAt': now,
      'lastModifiedBy': performedBy,
      'isVoided': false,
      'syncStatus': 'pending',
      if (sourceType != null) 'sourceType': sourceType,
      if (sourceRefId != null) 'sourceRefId': sourceRefId,
      if (paymentToken != null) 'paymentToken': paymentToken,
    };

    final sanitized = _sanitize(expenseMap);
    await expensesBox.put(expenseId, sanitized);

    // ── ERP Double-Entry Journal Posting ────────────────────────────────────
    try {
      final entry = JournalEntry(
        id: 'je_exp_$expenseId',
        date: dateKey,
        postedAt: now,
        sourceType: JournalSourceType.expense.toCode(),
        sourceRefId: expenseId,
        branchId: branchId,
        departmentId: dept,
        description: 'Expense [$category]: $description',
        createdBy: performedByName,
        lines: [
          JournalLine(accountCode: expenseCoaCode, debit: amountMinor, credit: 0, memo: 'Expense $category'),
          JournalLine(accountCode: bankCoaCode, debit: 0, credit: amountMinor, memo: 'Paid from Org Account $bankCoaCode'),
        ],
      );
      await FinanceLedgerStorage.postJournalEntry(entry);
    } catch (e) {
      debugPrint('[Expense Ledger Posting Warning] $e');
    }

    // Enqueue for background upload
    await LocalStorageService.enqueueSync({
      'type': 'save_expense',
      'branchId': branchId,
      'expenseId': expenseId,
      'data': sanitized,
      'createdAt': now,
    });

    debugPrint('[ExpensesStorage] Expense saved locally & sync enqueued: $expenseId');
  }

  static Future<void> voidExpense({
    required String branchId,
    required String expenseId,
    required String voidedBy,
    required String voidReason,
  }) async {
    final localRecord = expensesBox.get(expenseId);
    if (localRecord == null || localRecord is! Map) {
      throw Exception('Expense record not found locally: $expenseId');
    }

    final dateStr = localRecord['date']?.toString() ?? '';
    if (dateStr.isNotEmpty) {
      final monthKey = dateStr.substring(0, 7);
      final isLocked = settingsBox.get('month_lock_$monthKey') == true;
      if (isLocked) {
        throw Exception('Expenses in a closed and locked month ($monthKey) cannot be voided.');
      }
    }

    final amountMinor = (localRecord['amountMinor'] as num?)?.toInt() ?? (((localRecord['amount'] as num?)?.toDouble() ?? 0.0) * 100).round();
    final bankCoaCode = localRecord['accountCode']?.toString() ?? '1030';
    final category = localRecord['category']?.toString() ?? 'General';
    final expenseCoaCode = _getExpenseCoaCode(category);
    final dept = localRecord['departmentId']?.toString() ?? 'ADMIN';

    final updatedMap = Map<String, dynamic>.from(localRecord)
      ..['isVoided'] = true
      ..['voidedBy'] = voidedBy
      ..['voidedAt'] = _nowIso()
      ..['voidReason'] = voidReason
      ..['updatedAt'] = _nowIso()
      ..['lastModifiedBy'] = voidedBy
      ..['syncStatus'] = 'pending';

    final sanitized = _sanitize(updatedMap);
    await expensesBox.put(expenseId, sanitized);

    // ── ERP Double-Entry Journal Reversal ───────────────────────────────────
    try {
      final dateKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
      final reversalEntry = JournalEntry(
        id: 'je_rev_exp_$expenseId',
        date: dateKey,
        postedAt: _nowIso(),
        sourceType: JournalSourceType.adjustment.toCode(),
        sourceRefId: expenseId,
        reversalOf: 'je_exp_$expenseId',
        branchId: branchId,
        departmentId: dept,
        description: 'REVERSAL of Expense #$expenseId ($voidReason)',
        createdBy: voidedBy,
        lines: [
          JournalLine(accountCode: bankCoaCode, debit: amountMinor, credit: 0, memo: 'Restore Bank/Cash Balance'),
          JournalLine(accountCode: expenseCoaCode, debit: 0, credit: amountMinor, memo: 'Reverse Expense $category'),
        ],
      );
      await FinanceLedgerStorage.postJournalEntry(reversalEntry);
    } catch (e) {
      debugPrint('[Expense Reversal Posting Warning] $e');
    }

    // Enqueue for background void upload
    await LocalStorageService.enqueueSync({
      'type': 'void_expense',
      'branchId': branchId,
      'expenseId': expenseId,
      'data': sanitized,
      'createdAt': _nowIso(),
    });

    debugPrint('[ExpensesStorage] Expense voided locally & sync enqueued: $expenseId');
  }


  /// The expense copy a salary payout wrote ("Salaries & Payroll"), so reversing
  /// the payout reverses it too (2026-12-05). New payouts link it by payment token
  /// / payout id; older ones only by the same text, amount and branch, written
  /// within a day of the payout (the closest one wins). Null when this PC does
  /// not hold it.
  static String? findPayoutExpenseId({
    required String payoutId,
    String? paymentToken,
    required String branchId,
    required String employeeName,
    required String monthKey,
    required int amountMinor,
    DateTime? payoutCreatedAt,
  }) {
    if (!Hive.isBoxOpen(LocalStorageService.expensesBox)) return null;
    final tok = (paymentToken ?? '').trim();
    if (tok.isNotEmpty && expensesBox.get('payout_exp_$tok') is Map) return 'payout_exp_$tok';
    String? best;
    Duration? bestGap;
    final undated = <String>[];
    final legacyText = 'Salary Payout – $employeeName ($monthKey)';
    for (final key in expensesBox.keys) {
      final v = expensesBox.get(key);
      if (v is! Map) continue;
      if (tok.isNotEmpty && (v['paymentToken'] ?? '').toString() == tok) return key.toString();
      if ((v['sourceRefId'] ?? '').toString() == payoutId && (v['sourceType'] ?? '').toString() == 'PAYROLL_PAYOUT') {
        // Linked to this payout id; with a token it must be this payment's copy.
        final vt = (v['paymentToken'] ?? '').toString();
        if (tok.isEmpty || vt.isEmpty || vt == tok) return key.toString();
        continue;
      }
      // Older payouts: no link was stored.
      if (v['isVoided'] == true) continue;
      if ((v['sourceRefId'] ?? '').toString().isNotEmpty) continue;
      if ((v['category'] ?? '').toString() != 'Salaries & Payroll') continue;
      if ((v['description'] ?? '').toString() != legacyText) continue;
      if ((v['branchId'] ?? '').toString() != branchId) continue;
      final vMinor = (v['amountMinor'] as num?)?.toInt() ?? (((v['amount'] as num?)?.toDouble() ?? 0.0) * 100).round();
      if (vMinor != amountMinor) continue;
      final created = DateTime.tryParse((v['createdAt'] ?? '').toString());
      if (payoutCreatedAt == null || created == null) {
        undated.add(key.toString());
        continue;
      }
      final gap = created.difference(payoutCreatedAt).abs();
      if (gap > const Duration(days: 1)) continue;
      if (bestGap == null || gap < bestGap) {
        best = key.toString();
        bestGap = gap;
      }
    }
    // Without dates only a single unmistakable match is taken.
    return best ?? (undated.length == 1 ? undated.first : null);
  }

  // ── Queries and Summaries ──────────────────────────────────────────────────

  static List<Map<String, dynamic>> getExpensesForDate(String branchId, String dateKey) {
    try {
      final list = expensesBox.values
          .where((v) {
            if (v is! Map) return false;
            final recordBranch = v['branchId']?.toString();
            final recordDateKey = v['dateKey']?.toString();
            
            // Filters based on branch context
            final branchMatch = (branchId == 'all' || recordBranch == branchId);
            final dateMatch = (recordDateKey == dateKey);
            
            return branchMatch && dateMatch;
          });

      // Sort by date ascending
      final sorted = list.map((e) => Map<String, dynamic>.from(e as Map)).toList()
        ..sort((a, b) {
          final da = DateTime.tryParse(a['date']?.toString() ?? '') ?? DateTime(2000);
          final db = DateTime.tryParse(b['date']?.toString() ?? '') ?? DateTime(2000);
          return da.compareTo(db);
        });

      return sorted;
    } catch (e) {
      debugPrint('[ExpensesStorage] getExpensesForDate error: $e');
      return [];
    }
  }

  static List<Map<String, dynamic>> getExpensesForRange(String branchId, DateTime start, DateTime end) {
    try {
      final list = expensesBox.values
          .where((v) {
            if (v is! Map) return false;
            final recordBranch = v['branchId']?.toString();
            final dateStr = v['date']?.toString();
            if (dateStr == null) return false;
            
            final dt = DateTime.tryParse(dateStr);
            if (dt == null) return false;

            final branchMatch = (branchId == 'all' || recordBranch == branchId);
            final rangeMatch = dt.isAfter(start.subtract(const Duration(seconds: 1))) && 
                               dt.isBefore(end.add(const Duration(seconds: 1)));
            
            return branchMatch && rangeMatch;
          });

      final sorted = list.map((e) => Map<String, dynamic>.from(e as Map)).toList()
        ..sort((a, b) {
          final da = DateTime.tryParse(a['date']?.toString() ?? '') ?? DateTime(2000);
          final db = DateTime.tryParse(b['date']?.toString() ?? '') ?? DateTime(2000);
          return da.compareTo(db);
        });

      return sorted;
    } catch (e) {
      debugPrint('[ExpensesStorage] getExpensesForRange error: $e');
      return [];
    }
  }

  static Map<String, double> getCategoryBreakdown(List<Map<String, dynamic>> expenses) {
    final breakdown = <String, double>{};
    for (final exp in expenses) {
      if (exp['isVoided'] == true) continue;
      
      final amt = (exp['amount'] as num?)?.toDouble() ?? 0.0;
      var cat = exp['category']?.toString() ?? 'Other';
      if (cat == 'Other' && exp['customCategory'] != null && exp['customCategory'].toString().isNotEmpty) {
        cat = exp['customCategory'].toString();
      }

      breakdown[cat] = (breakdown[cat] ?? 0.0) + amt;
    }
    return breakdown;
  }

  // ── Sync Logic ─────────────────────────────────────────────────────────────

  static Future<void> mergeRemoteExpenses(String branchId, List<Map<String, dynamic>> remoteList) async {
    for (final remote in remoteList) {
      final id = remote['id']?.toString();
      if (id == null) continue;

      final local = expensesBox.get(id);
      if (local == null) {
        // Safe to put directly
        final record = Map<String, dynamic>.from(remote)..['syncStatus'] = 'synced';
        await expensesBox.put(id, _sanitize(record));
      } else if (local is Map) {
        final localSync = local['syncStatus']?.toString() ?? 'synced';
        final remoteUpdatedStr = remote['updatedAt']?.toString() ?? '';
        final localUpdatedStr = local['updatedAt']?.toString() ?? '';

        final remoteUpdated = DateTime.tryParse(remoteUpdatedStr) ?? DateTime(2000);
        final localUpdated = DateTime.tryParse(localUpdatedStr) ?? DateTime(2000);

        if (localSync == 'synced') {
          // If remote is newer, replace local
          if (remoteUpdated.isAfter(localUpdated)) {
            final record = Map<String, dynamic>.from(remote)..['syncStatus'] = 'synced';
            await expensesBox.put(id, _sanitize(record));
          }
        } else {
          // Local is pending upload. Apply Last-Write-Wins conflict resolution:
          // If remote is strictly newer than our local edit time, overwrite local.
          if (remoteUpdated.isAfter(localUpdated)) {
            final record = Map<String, dynamic>.from(remote)..['syncStatus'] = 'synced';
            await expensesBox.put(id, _sanitize(record));
          }
        }
      }
    }
  }

  static Future<void> downloadExpenses(String branchId, {bool force = false}) async {
    if (!BranchScope.mayDownload(branchId)) return; // branch scope (user, 2026-12-04)
    if (branchId == 'all' || branchId.isEmpty) return;

    if (!force && !_shouldRefresh(branchId)) {
      debugPrint('[ExpensesStorage] Skipping downloadExpenses for $branchId — cache is fresh');
      return;
    }

    try {
      debugPrint('[ExpensesStorage] Downloading expenses for $branchId...');
      
      // Sync window: rolling 60 days (current month + previous month)
      final cutoffDate = DateTime.now().subtract(const Duration(days: 60));
      
      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(branchId)
          .collection('expenses')
          .where('date', isGreaterThanOrEqualTo: Timestamp.fromDate(cutoffDate))
          .get();

      final remoteList = snap.docs.map((doc) {
        final data = doc.data();
        // Ensure date fields are correctly formatted
        if (data['date'] is Timestamp) {
          data['date'] = (data['date'] as Timestamp).toDate().toIso8601String();
        }
        if (data['createdAt'] is Timestamp) {
          data['createdAt'] = (data['createdAt'] as Timestamp).toDate().toIso8601String();
        }
        if (data['updatedAt'] is Timestamp) {
          data['updatedAt'] = (data['updatedAt'] as Timestamp).toDate().toIso8601String();
        }
        if (data['voidedAt'] is Timestamp) {
          data['voidedAt'] = (data['voidedAt'] as Timestamp).toDate().toIso8601String();
        }
        return data;
      }).toList();

      await mergeRemoteExpenses(branchId, remoteList);
      await _markRefreshed(branchId);
      debugPrint('[ExpensesStorage] Successfully synced ${remoteList.length} expenses for $branchId');
    } catch (e) {
      debugPrint('[ExpensesStorage] downloadExpenses error: $e');
    }
  }
}
