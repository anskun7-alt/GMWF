// lib/services/ramadan_welfare_service.dart

import 'dart:io' show Platform;
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../utils/quiet_log.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:uuid/uuid.dart';
import '../utils/cnic_parser_util.dart';
import 'local_storage_service.dart';
import 'ramadan_year.dart';

class RamadanWelfareService {
  static const String boxName = 'ramadan_registrations';

  /// Card pictures of older entries (face blurred; no longer made since
  /// 2026-12-10, only read where they exist), one per
  /// entry id; the hand-over picture under `<id>#given`. A lazy box: pictures
  /// are read one at a time, never all held in memory (9,000 × ~40 KB).
  static const String pictureBoxName = 'ramadan_card_pictures';

  /// Fields of the cloud entry document that hold the pictures. They are
  /// never stored in the entries box (only in [pictureBoxName]).
  static const cloudPictureField = 'cardPicture';
  static const cloudGivenPictureField = 'givenPicture';

  static Future<void> init() async {
    await LocalStorageService.openBoxSafe(boxName);
    try {
      if (!Hive.isBoxOpen(pictureBoxName)) await Hive.openLazyBox(pictureBoxName);
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_welfare_service#picture_box');
    }
    debugPrint('[RamadanWelfareService] Storage initialized');
  }

  static Box get _box => Hive.box(boxName);

  static Future<LazyBox?> _picturesBox() async {
    try {
      if (Hive.isBoxOpen(pictureBoxName)) return Hive.lazyBox(pictureBoxName);
      // The uploader may run before the Ramadan screen was opened.
      return await Hive.openLazyBox(pictureBoxName);
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_welfare_service#picture_box_open');
      return null;
    }
  }

  static String givenPictureKey(String id) => '$id#given';

  /// The stored picture record (`jpeg` = base64, `side`, `faces`, …) of an
  /// entry ([given] = the one taken at hand-over), or null.
  static Future<Map<String, dynamic>?> pictureOf(String id, {bool given = false}) async {
    if (id.isEmpty) return null;
    final box = await _picturesBox();
    if (box == null) return null;
    try {
      final v = await box.get(given ? givenPictureKey(id) : id);
      return v is Map ? Map<String, dynamic>.from(v) : null;
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_welfare_service#picture_read');
      return null;
    }
  }

  static Future<void> _putPicture(String key, Map<String, dynamic> record) async {
    final box = await _picturesBox();
    if (box == null) throw StateError('The card picture could not be stored on this PC');
    await box.put(key, record);
  }

  /// Called by the uploader: the entry's picture goes into the same cloud
  /// document (no extra write). Null when there is none.
  static Future<Map<String, dynamic>?> pictureForUpload(String id, {bool given = false}) => pictureOf(id, given: given);

  /// Check if CNIC or Phone Number is already registered for the target campaign.
  /// (Names can be duplicated, but CNIC or Phone numbers cannot be duplicated).
  ///
  /// With [ramadanYear] only entries of that Ramadan count: the same person may
  /// register again next year (user, 2026-12-03).
  static Map<String, dynamic>? checkBeneficiaryDuplicate({
    String? cnic,
    String? phone,
    required String campaign,
    int? ramadanYear,
  }) {
    final normCnic = (cnic != null && cnic.trim().isNotEmpty) ? CnicParserUtil.normalizeCnic(cnic) : '';
    final normPhone = (phone != null && phone.trim().isNotEmpty) ? phone.replaceAll(RegExp(r'[^0-9]'), '').trim() : '';
    final targetCampaign = campaign.toLowerCase().trim();

    if (normCnic.isEmpty && normPhone.isEmpty) return null;

    for (final val in _box.values) {
      if (val is Map) {
        if (ramadanYear != null && RamadanYear.ofEntry(val) != ramadanYear) continue;
        final Map<String, dynamic> reg = Map<String, dynamic>.from(val);
        final regNormCnic = CnicParserUtil.normalizeCnic((reg['cnic'] ?? '').toString());
        final regNormPhone = (reg['phone'] ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '').trim();
        final regCampaign = (reg['campaign'] ?? '').toString().toLowerCase().trim();

        if (regCampaign == targetCampaign || regCampaign == 'both' || targetCampaign == 'both') {
          if (normCnic.length >= 13 && regNormCnic.length >= 13 && regNormCnic == normCnic) {
            final res = Map<String, dynamic>.from(reg);
            res['dupReason'] = 'CNIC ($regNormCnic)';
            return res;
          }
          if (normPhone.length >= 10 && regNormPhone.length >= 10 && regNormPhone == normPhone) {
            final res = Map<String, dynamic>.from(reg);
            res['dupReason'] = 'Phone Number ($regNormPhone)';
            return res;
          }
        }
      }
    }
    return null;
  }

  /// Backward-compatible wrapper
  static Map<String, dynamic>? checkCnicDuplicate({
    required String cnic,
    required String campaign,
    String? phone,
    int? ramadanYear,
  }) {
    return checkBeneficiaryDuplicate(cnic: cnic, phone: phone, campaign: campaign, ramadanYear: ramadanYear);
  }

  /// Save a new beneficiary registration
  static Future<Map<String, dynamic>> registerBeneficiary({
    required String cnic,
    required String name,
    required String phone,
    required String campaign, // 'rations', 'libaas', 'both'
    required String branchId,
    required String operatorName,
    int familyMembers = 1,
    String libaasSize = 'Adult Medium',
    String notes = '',
    int? ramadanYear, // Hijri year (1448); default = the coming / current Ramadan
    String fatherName = '', // from the card (scan / photo), confirmed by the user
    String nameUrdu = '',
    String dateOfBirth = '', // dd-mm-yyyy
    Map<String, dynamic>? cardPicture, // CardPictureResult.toRecord(), face already blurred
  }) async {
    final normCnic = CnicParserUtil.normalizeCnic(cnic);
    final formattedCnic = CnicParserUtil.formatCnic(normCnic);
    final timestamp = DateTime.now();
    final year = ramadanYear ?? RamadanYear.current(timestamp);
    final id = 'ram_${const Uuid().v4()}';
    final serialNo = 'RMD-${timestamp.year}-${(_box.length + 1).toString().padLeft(5, '0')}';

    final data = <String, dynamic>{
      'id': id,
      'serialNo': serialNo,
      'cnic': formattedCnic,
      'normCnic': normCnic,
      'name': name.trim().toUpperCase(),
      if (fatherName.trim().isNotEmpty) 'fatherName': fatherName.trim(),
      if (nameUrdu.trim().isNotEmpty) 'nameUrdu': nameUrdu.trim(),
      if (dateOfBirth.trim().isNotEmpty) 'dateOfBirth': dateOfBirth.trim(),
      'phone': phone.trim(),
      'campaign': campaign.toLowerCase().trim(),
      'branchId': branchId,
      'operatorName': operatorName,
      'familyMembers': familyMembers,
      'libaasSize': libaasSize,
      'notes': notes.trim(),
      'registeredAt': timestamp.toIso8601String(),
      RamadanYear.field: year,
      'isWinner': false,
      'winTimestamp': null,
      'winPassNo': null,
      'syncStatus': 'pending',
      if (cardPicture != null) 'hasCardPicture': true,
      if (cardPicture != null) 'cardPictureSide': cardPicture['side'],
    };

    // 1. Save to local Hive (the picture in its own lazy box, first).
    if (cardPicture != null) await _putPicture(id, cardPicture);
    await _box.put(id, data);

    // 2. Queue for Firestore & LAN server sync
    await LocalStorageService.enqueueSync({
      'type': 'ramadan_registration',
      'branchId': branchId,
      'hiveKey': id,
      'data': data,
    });

    // The queued item uploads it (within seconds when online). The extra direct write was
    // a second write of the same document that sat in the SDK's hidden queue when offline.

    return data;
  }

  /// Get all registered beneficiaries with filters
  static List<Map<String, dynamic>> getRegistrations({
    String? campaign,
    String? branchId,
    String? searchQuery,
    bool? winnersOnly,
    int? ramadanYear, // Hijri year; null = every year
  }) {
    var list = _box.values
        .whereType<Map>()
        .where((v) => ramadanYear == null || RamadanYear.ofEntry(v) == ramadanYear)
        .map((v) => Map<String, dynamic>.from(v))
        .toList();

    if (branchId != null && branchId.isNotEmpty && branchId != 'all' && branchId != 'global') {
      list = list.where((r) => (r['branchId'] ?? '').toString() == branchId).toList();
    }

    if (campaign != null && campaign.isNotEmpty && campaign != 'all') {
      final target = campaign.toLowerCase().trim();
      list = list.where((r) {
        final c = (r['campaign'] ?? '').toString().toLowerCase().trim();
        return c == target || c == 'both' || target == 'both';
      }).toList();
    }

    if (winnersOnly == true) {
      list = list.where((r) => r['isWinner'] == true).toList();
    }

    if (searchQuery != null && searchQuery.trim().isNotEmpty) {
      final q = searchQuery.trim().toLowerCase();
      list = list.where((r) {
        final name = (r['name'] ?? '').toString().toLowerCase();
        final cnic = (r['cnic'] ?? '').toString().toLowerCase();
        final phone = (r['phone'] ?? '').toString().toLowerCase();
        final serial = (r['serialNo'] ?? '').toString().toLowerCase();
        return name.contains(q) || cnic.contains(q) || phone.contains(q) || serial.contains(q);
      }).toList();
    }

    list.sort((a, b) => ((b['registeredAt'] as String?) ?? '').compareTo((a['registeredAt'] as String?) ?? ''));
    return list;
  }

  /// Execute Provably Fair 1,000 Winner Lucky Draw
  static Future<List<Map<String, dynamic>>> executeLuckyDraw({
    required String campaign, // 'rations', 'libaas', 'both'
    required int winnerCount,
    String? branchId,
    int? ramadanYear, // only entries of this Ramadan take part
  }) async {
    final eligiblePool = getRegistrations(
      campaign: campaign,
      branchId: branchId,
      ramadanYear: ramadanYear,
    ).where((r) => r['isWinner'] != true).toList();

    if (eligiblePool.isEmpty) return [];

    // Shuffle pool using Random.secure()
    final secureRandom = Random.secure();
    eligiblePool.shuffle(secureRandom);

    final selectCount = min(winnerCount, eligiblePool.length);
    final winners = <Map<String, dynamic>>[];
    final now = DateTime.now();

    for (int i = 0; i < selectCount; i++) {
      final winner = eligiblePool[i];
      final passNo = 'PASS-${now.year}-${(i + 1).toString().padLeft(4, '0')}';
      winner['isWinner'] = true;
      winner['winTimestamp'] = now.toIso8601String();
      winner['winPassNo'] = passNo;

      // Update Hive
      await _box.put(winner['id'], winner);

      // Queue Sync
      await LocalStorageService.enqueueSync({
        'type': 'ramadan_lucky_draw_winner',
        'branchId': winner['branchId'],
        'hiveKey': winner['id'],
        'data': winner,
      });

      // The queued item uploads the winner fields (merged into the registration document).

      winners.add(winner);
    }

    return winners;
  }

  // ── Hand over (user, 2026-12-09): the ration / libaas was given ──

  /// Entries of [cnic] for that Ramadan on this PC (rations and / or libaas).
  static List<Map<String, dynamic>> localEntriesFor(String cnic, {required int ramadanYear, String? branchId}) {
    final n = CnicParserUtil.normalizeCnic(cnic);
    if (n.length != 13) return [];
    return getRegistrations(branchId: branchId, ramadanYear: ramadanYear)
        .where((r) => CnicParserUtil.normalizeCnic((r['normCnic'] ?? r['cnic'] ?? '').toString()) == n)
        .toList();
  }

  /// Looks the CNIC up in the cloud too (entries made on other PCs, and
  /// hand-overs marked there). Found entries are stored on this PC (their
  /// pictures in the picture box, never in the entry). Returns null when the
  /// cloud could not be asked (no internet, daily limit…), else the
  /// entries of that Ramadan.
  static Future<List<Map<String, dynamic>>?> cloudEntriesFor(String cnic,
      {required int ramadanYear, required String branchId}) async {
    final n = CnicParserUtil.normalizeCnic(cnic);
    if (n.length != 13) return [];
    final b = branchId.toLowerCase().trim().isEmpty ? 'global' : branchId.toLowerCase().trim();
    try {
      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(b)
          .collection('ramadan_registrations')
          .where('normCnic', isEqualTo: n)
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
      final out = <Map<String, dynamic>>[];
      for (final d in snap.docs) {
        final cloud = Map<String, dynamic>.from(d.data());
        if (RamadanYear.ofEntry(cloud) != ramadanYear) continue;
        out.add(await mergeCloudEntry(d.id, cloud));
      }
      return out;
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_welfare_service#cloud_lookup');
      return null;
    }
  }

  /// Stores a cloud copy of an entry on this PC: pictures go to the picture
  /// box; an entry already here only takes the hand-over from the cloud
  /// (when it has none itself). Returns the entry as now stored.
  @visibleForTesting
  static Future<Map<String, dynamic>> mergeCloudEntry(String id, Map<String, dynamic> cloud) async {
    final pic = cloud.remove(cloudPictureField);
    final givenPic = cloud.remove(cloudGivenPictureField);
    cloud.updateAll((k, v) => v is Timestamp ? v.toDate().toIso8601String() : v);
    cloud['id'] = (cloud['id'] ?? id).toString();
    final key = cloud['id'] as String;
    if (pic is Map && await pictureOf(key) == null) await _putPicture(key, Map<String, dynamic>.from(pic));
    if (givenPic is Map && await pictureOf(key, given: true) == null) {
      await _putPicture(givenPictureKey(key), Map<String, dynamic>.from(givenPic));
    }
    final localRaw = _box.get(key);
    Map<String, dynamic> stored;
    if (localRaw is Map) {
      stored = Map<String, dynamic>.from(localRaw);
      if (!isGiven(stored) && isGiven(cloud)) {
        for (final f in handoverFields) {
          if (cloud.containsKey(f)) stored[f] = cloud[f];
        }
        await _box.put(key, stored);
      }
    } else {
      stored = {...cloud, 'syncStatus': 'synced', 'fromCloud': true};
      await _box.put(key, stored);
    }
    return stored;
  }

  static const handoverFields = ['given', 'givenAt', 'givenBy', 'givenOnPc', 'givenNote', 'hasGivenPicture'];

  static bool isGiven(Map r) => r['given'] == true || (r['givenAt'] ?? '').toString().isNotEmpty;

  /// Marks the entry as given (ration / libaas collected). Refused (returns
  /// the entry as it is, with `alreadyGiven: true`) when it was given already.
  /// [picture] = optional picture taken at hand-over (face blurred).
  static Future<Map<String, dynamic>> markGiven({
    required String id,
    required String givenBy,
    String note = '',
    Map<String, dynamic>? picture,
  }) async {
    final raw = _box.get(id);
    if (raw is! Map) throw StateError('Entry $id is not on this PC');
    final entry = Map<String, dynamic>.from(raw);
    if (isGiven(entry)) return {...entry, 'alreadyGiven': true};
    String pc = '';
    try {
      pc = kIsWeb ? 'web' : Platform.localHostname;
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_welfare_service#pc_name');
    }
    final now = DateTime.now().toIso8601String();
    entry
      ..['given'] = true
      ..['givenAt'] = now
      ..['givenBy'] = givenBy
      ..['givenOnPc'] = pc
      ..['givenNote'] = note.trim();
    if (picture != null) {
      entry['hasGivenPicture'] = true;
      await _putPicture(givenPictureKey(id), picture);
    }
    await _box.put(id, entry);
    await LocalStorageService.enqueueSync({
      'type': 'ramadan_handover',
      'branchId': entry['branchId'],
      'hiveKey': id,
      // Only the hand-over fields (merged into the entry's cloud document).
      'data': {
        'id': id,
        'branchId': entry['branchId'],
        for (final f in handoverFields)
          if (entry.containsKey(f)) f: entry[f],
      },
    });
    return entry;
  }
}
