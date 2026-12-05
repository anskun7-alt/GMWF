import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../services/donations_local_storage.dart';
import '../../services/local_storage_service.dart';
import '../../models/donation_models.dart';
import 'package:flutter/foundation.dart'; // for kIsWeb
import 'dart:async';
import 'package:hive_flutter/hive_flutter.dart';




// ─────────────────────────────────────────────────────────────────────────────
// Config passed into the provider so it knows which branch/collection to load.
// ─────────────────────────────────────────────────────────────────────────────
class DonationFetchConfig {
  final String branchId; // 'all' → collectionGroup, otherwise branch sub-collection
  final int pageSize;
  DonationFetchConfig({required String branchId, this.pageSize = 50})
      : branchId = (branchId.toLowerCase().trim() == 'all' || branchId.trim().isEmpty)
            ? 'all'
            : LocalStorageService.sanitizeBranchId(branchId);

  @override
  bool operator ==(Object other) =>
      other is DonationFetchConfig && other.branchId == branchId && other.pageSize == pageSize;

  @override
  int get hashCode => Object.hash(branchId, pageSize);
}

// ─────────────────────────────────────────────────────────────────────────────
// Provider family — keyed by DonationFetchConfig
// ─────────────────────────────────────────────────────────────────────────────

  // Default: all branches. The dashboard overrides this by calling .family or
  // by calling reset() after mounting.
final donationPaginationProvider = StateNotifierProvider<DonationPaginationNotifier, AsyncValue<List<DonationRecord>>>((ref) {
  return DonationPaginationNotifier(branchId: 'all');
});

// Provider family for specific branch configurations
final donationPaginationFamily = StateNotifierProvider.family<DonationPaginationNotifier, AsyncValue<List<DonationRecord>>, DonationFetchConfig>((ref, config) => DonationPaginationNotifier(branchId: config.branchId));



// ─────────────────────────────────────────────────────────────────────────────
// Notifier
// ─────────────────────────────────────────────────────────────────────────────
class DonationPaginationNotifier
    extends StateNotifier<AsyncValue<List<DonationRecord>>> {
  final String branchId;
  final int _pageSize = kIsWeb ? 10000 : 50;

  DocumentSnapshot? _lastDocument;
  bool _hasMore = true;
  bool _loading = false;

  StreamSubscription? _hiveSubscription;
  Timer? _hiveDebounce;

  DonationPaginationNotifier({required this.branchId})
      : super(const AsyncValue.loading()) {
    // Load only the first page on init — local Hive cache shows immediately and
    // subsequent pages load on scroll. Loading all pages on every boot is a
    // major Firestore read quota burner.
    _loadFirstPage();
    _listenToHive();
  }

  void _listenToHive() {
    _hiveSubscription?.cancel();
    _hiveSubscription = Hive.box(DonationsLocalStorage.donationsBox).watch().listen((event) {
      // A download putAll fires one event per doc; rebuild once per burst.
      _hiveDebounce?.cancel();
      _hiveDebounce = Timer(const Duration(milliseconds: 300), () {
        if (!mounted) return;
        final local = DonationsLocalStorage.getAllDonations(branchId);
        final currentData = state.valueOrNull ?? [];
        final merged = _dedup(currentData, local);
        state = AsyncValue.data(merged);
      });
    });
  }

  @override
  void dispose() {
    _hiveDebounce?.cancel();
    _hiveSubscription?.cancel();
    super.dispose();
  }

  // ── Private helpers ────────────────────────────────────────────────────────

  Query<Map<String, dynamic>> _baseQuery() {
    final cleanBranch = (branchId == 'all' || branchId.isEmpty)
        ? 'all'
        : LocalStorageService.sanitizeBranchId(branchId);
    if (cleanBranch == 'all' || cleanBranch.isEmpty) {
      return FirebaseFirestore.instance
          .collectionGroup('donations')
          .orderBy('date', descending: true);
    }
    return FirebaseFirestore.instance
        .collection('branches')
        .doc(cleanBranch)
        .collection('donations')
        .orderBy('date', descending: true);
  }

  Future<void> _loadFirstPage() async {
    state = const AsyncValue.loading();
    _lastDocument = null;
    _hasMore = true;

    // Show local cached data immediately for a snappy feel
    final local = DonationsLocalStorage.getAllDonations(branchId);
    if (local.isNotEmpty && mounted) {
      state = AsyncValue.data(_dedup([], local));
    }

    // Load only the first page; caller can decide to load more.
    await _fetchPage(replace: true);
  }

  // Load all pages sequentially — call explicitly (e.g. from a force-refresh action)
  // but NOT from the constructor to avoid burning Firestore quota on every app start.
  Future<void> loadAllPages() async {
    debugPrint('[DonPagination] _loadAllPages START (branchId=$branchId, pageSize=$_pageSize)');
    await _loadFirstPage();
    int pageNum = 1;
    // Continue fetching while more pages exist.
    while (_hasMore && mounted) {
      pageNum++;
      debugPrint('[DonPagination] _loadAllPages fetching page $pageNum ...');
      await _fetchPage(replace: false);
    }
    final total = state.whenOrNull(data: (list) => list.length) ?? 0;
    debugPrint('[DonPagination] _loadAllPages DONE — total records: $total');
  }

  Future<void> _fetchPage({bool replace = false}) async {
    if (_loading || !_hasMore) return;
    _loading = true;

    try {
      // The 'all' view queries the 'donations' collection group, which returns each donation
      // twice (branches/{b}/donations and the top-level copy); _dedup merges them, so fetch a
      // double page to show as many donations per page as a branch view.
      final isAllView = branchId == 'all' || branchId.isEmpty;
      final pageLimit = isAllView ? _pageSize * 2 : _pageSize;
      var query = _baseQuery().limit(pageLimit);
      if (_lastDocument != null) {
        query = query.startAfterDocument(_lastDocument!);
      }

      final snapshot = await query.get();

      if (!mounted) return;

      if (snapshot.docs.isEmpty) {
        _hasMore = false;
        _loading = false;
        debugPrint('[DonPagination] Firestore returned empty (branchId=$branchId). Keeping local data.');
        // When Firestore is empty, keep showing local Hive data
        // This handles offline scenarios where donations are only in local cache
        if (state is AsyncLoading) {
          // Get the local data that was shown before
          final local = DonationsLocalStorage.getAllDonations(branchId);
          state = local.isEmpty ? const AsyncValue.data([]) : AsyncValue.data(local);
        }
        return;
      }

      _lastDocument = snapshot.docs.last;
      if (snapshot.docs.length < pageLimit) _hasMore = false;
      debugPrint('[DonPagination] _fetchPage got ${snapshot.docs.length} docs (hasMore=$_hasMore, replace=$replace)');

      final newDocs = snapshot.docs.map((doc) {
        final data = Map<String, dynamic>.from(doc.data());
        final cleanBranch = (branchId == 'all' || branchId.isEmpty)
            ? 'all'
            : LocalStorageService.sanitizeBranchId(branchId);
        // Ensure branchId is populated for collectionGroup queries
        if ((data['branchId'] == null || data['branchId'].toString().isEmpty) &&
            cleanBranch != 'all') {
          data['branchId'] = cleanBranch;
        } else if (data['branchId'] == null || data['branchId'].toString().isEmpty) {
          data['branchId'] = doc.reference.parent.parent?.id ?? '';
        }
        return DonationRecord.fromMap(data, doc.id);
      }).toList();

      final existing = state.whenOrNull(data: (list) => list) ?? [];
      final merged = replace ? _dedup([], newDocs) : _dedup(existing, newDocs);

      state = AsyncValue.data(merged);
    } catch (e, st) {
      debugPrint('[DonPagination] _fetchPage error (branchId=$branchId): $e');
      if (mounted) {
        // If Firestore query fails (e.g. missing collectionGroup index, network disconnect, or timeout),
        // fallback to local Hive storage so the user always has a functional screen with their data.
        final local = DonationsLocalStorage.getAllDonations(branchId);
        final existing = state.valueOrNull ?? [];
        final fallbackData = _dedup(existing, local);
        if (fallbackData.isNotEmpty) {
          state = AsyncValue.data(fallbackData);
        } else {
          state = AsyncValue.error(e, st);
        }
      }
    } finally {
      _loading = false;
    }
  }

  /// Merge [existing] with [incoming], cloud wins on conflict, then sort by date desc.
  List<DonationRecord> _dedup(
      List<DonationRecord> existing, List<DonationRecord> incoming) {
    // Collect all local tombstones from Hive to prevent any resurrection
    final tombstoneLocalIds = <String>{};
    final tombstoneFsIds = <String>{};
    // Matched by id only: receipt numbers repeat (imported book numbers, two
    // offline PCs, other branches), so a receipt match hid unrelated donations.

    if (Hive.isBoxOpen(DonationsLocalStorage.donationsBox)) {
      final box = Hive.box(DonationsLocalStorage.donationsBox);
      for (final v in box.values) {
        if (v is Map && (v['syncStatus'] == 'deleted' || v['isDeleted'] == true || v['status'] == 'deleted')) {
          final lId = v['localId']?.toString();
          if (lId != null && lId.isNotEmpty) tombstoneLocalIds.add(lId);
          final fsId = v['firestoreId']?.toString();
          if (fsId != null && fsId.isNotEmpty) tombstoneFsIds.add(fsId);
        }
      }
    }

    bool isRecordTombstoned(DonationRecord d) {
      if (d.syncStatus == 'deleted' || d.status == 'deleted') return true;
      if (d.localId.isNotEmpty && tombstoneLocalIds.contains(d.localId)) return true;
      if (d.firestoreId != null && d.firestoreId!.isNotEmpty && tombstoneFsIds.contains(d.firestoreId)) return true;
      // A record listed from the cloud has the cloud document id as its key.
      if (tombstoneFsIds.contains(d.hiveKey)) return true;
      return false;
    }

    final map = <String, DonationRecord>{};
    for (final d in existing) {
      if (isRecordTombstoned(d)) continue;
      final key = d.localId.isNotEmpty ? '${d.branchId}_${d.localId}' : (d.firestoreId ?? '${d.branchId}_${d.hiveKey}');
      map[key] = d;
    }
    for (final d in incoming) {
      if (isRecordTombstoned(d)) continue;
      final key = d.localId.isNotEmpty ? '${d.branchId}_${d.localId}' : (d.firestoreId ?? '${d.branchId}_${d.hiveKey}');
      final current = map[key];
      if (current == null) {
        map[key] = d;
      } else {
        // Prefer whichever has the newer lastUpdatedAt timestamp
        final tNew = _ts(d);
        final tExisting = _ts(current);
        if (!tNew.isBefore(tExisting)) map[key] = d;
      }
    }
    final result = map.values.where((d) => !isRecordTombstoned(d)).toList();
    result.sort((a, b) {
      final c = b.date.compareTo(a.date);
      return c != 0 ? c : b.localId.compareTo(a.localId);
    });
    return result;
  }

  DateTime _ts(DonationRecord r) {
    final raw = r.lastUpdatedAt ?? r.timestamp;
    if (raw != null) {
      final parsed = DateTime.tryParse(raw);
      if (parsed != null) return parsed;
    }
    final ms = int.tryParse(r.localId);
    if (ms != null && ms > 1000000000000) {
      return DateTime.fromMillisecondsSinceEpoch(ms);
    }
    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  // ── Public API ─────────────────────────────────────────────────────────────

  /// Load the next page (called on scroll-near-bottom).
  Future<void> fetchNextPage() => _fetchPage();

  /// Full reset — re-fetch from scratch (used when filters change).
  Future<void> reset() => _loadFirstPage();

  bool get hasMore => _hasMore;
}
