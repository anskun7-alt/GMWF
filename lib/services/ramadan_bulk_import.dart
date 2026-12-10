// lib/services/ramadan_bulk_import.dart
//
// Many card photos at once (user, 2026-12-09: "bulk images … mark unreadable
// ones to ask for a reupload, with better decision options"). Photos (or a
// whole folder of scans) are read one after another in the background with
// the same readers as the single photo (barcode / QR + card text + the phone
// written on the copy), then sorted:
//
//   Ready         CNIC, name and an 11-digit phone: can be saved as is.
//   Needs details something is missing or doubtful (name, phone, a phone
//                 guessed / written over the card): staff complete it.
//   Duplicate     already registered in this project and Ramadan (or twice
//                 in this batch).
//   Unreadable    no CNIC found: ask for a new photo, with the reason.
//
// Each photo then gets a decision: saved, new photo asked (with a reason),
// or skipped. The batch is kept on this PC (`ramadan_bulk_items`: file paths,
// what was read, decisions; never the photos), so a long batch survives a
// restart. Saving goes through RamadanWelfareService.registerBeneficiary
// (text only: no card picture is kept, user 2026-12-10); the photos
// themselves are never changed or deleted.

import 'dart:io';

import 'package:hive_flutter/hive_flutter.dart';

import '../utils/cnic_parser_util.dart';
import '../utils/quiet_log.dart';
import 'card_photo_reader.dart';
import 'ramadan_welfare_service.dart';

typedef BulkRegisteredIndex = ({Map<String, Map<String, dynamic>> byCnic, Map<String, Map<String, dynamic>> byPhone});

/// Project ('rations' / 'libaas') → who is registered in it.
typedef BulkIndexes = Map<String, BulkRegisteredIndex>;

enum BulkStatus { waiting, reading, ready, needsDetails, duplicate, unreadable }

enum BulkDecision { open, saved, newPhoto, skipped }

/// Why a new photo is asked for (shown to staff and in the list for the
/// people who collect the copies).
enum ReuploadReason {
  blurry('Blurry: hold the camera still, closer to the card'),
  cutOff('Card cut off: the whole card must be in the photo'),
  glare('Glare / too dark: photo in even light, no flash on the card'),
  backOnly('Only the back: the front (name side) is needed too'),
  faded('Copy too faded or damaged: a clearer copy or the card itself'),
  notCard('Not a CNIC / wrong document'),
  other('Other');

  const ReuploadReason(this.text);
  final String text;
}

class BulkCardItem {
  BulkCardItem({
    required this.path,
    this.status = BulkStatus.waiting,
    this.decision = BulkDecision.open,
    this.cnic = '',
    this.name = '',
    this.nameUrdu = '',
    this.fatherName = '',
    this.dob = '',
    this.phone = '',
    this.problem = '',
    this.phoneNote = '',
    this.front = false,
    this.blurry = false,
    this.codeWithoutCnic = false,
    this.reason,
    this.reasonNote = '',
    this.savedId = '',
    this.savedSerial = '',
    this.duplicateOf = '',
    this.edited = false,
    this.alreadyIn = '',
  });

  final String path;
  BulkStatus status;
  BulkDecision decision;
  String cnic, name, nameUrdu, fatherName, dob, phone;

  /// Plain words: what is wrong / missing (empty when ready).
  String problem;

  /// The phone came from the copy and needs a check (guessed / written over).
  String phoneNote;
  bool front, blurry, codeWithoutCnic, edited;
  ReuploadReason? reason;
  String reasonNote;
  String savedId, savedSerial, duplicateOf;

  /// Projects the person is already in (when saving into both): shown only.
  String alreadyIn;

  String get fileName => path.split(RegExp(r'[\\/]')).last;
  bool get open => decision == BulkDecision.open;

  /// The reason suggested for a new photo, from what the readers saw.
  ReuploadReason get suggestedReason => blurry
      ? ReuploadReason.blurry
      : codeWithoutCnic || (!front && cnic.isNotEmpty)
          ? ReuploadReason.backOnly
          : ReuploadReason.faded;

  Map<String, dynamic> toMap() => {
        'path': path,
        'status': status.name,
        'decision': decision.name,
        'cnic': cnic,
        'name': name,
        'nameUrdu': nameUrdu,
        'fatherName': fatherName,
        'dob': dob,
        'phone': phone,
        'problem': problem,
        'phoneNote': phoneNote,
        'front': front,
        'blurry': blurry,
        'codeWithoutCnic': codeWithoutCnic,
        'reason': reason?.name,
        'reasonNote': reasonNote,
        'savedId': savedId,
        'savedSerial': savedSerial,
        'duplicateOf': duplicateOf,
        'edited': edited,
        'alreadyIn': alreadyIn,
      };

  factory BulkCardItem.fromMap(Map m) {
    T pick<T extends Enum>(List<T> values, Object? v, T fallback) =>
        values.where((e) => e.name == v).firstOrNull ?? fallback;
    String s(String k) => (m[k] ?? '').toString();
    final status = pick(BulkStatus.values, m['status'], BulkStatus.waiting);
    return BulkCardItem(
      path: s('path'),
      // A photo being read when the app closed is read again.
      status: status == BulkStatus.reading ? BulkStatus.waiting : status,
      decision: pick(BulkDecision.values, m['decision'], BulkDecision.open),
      cnic: s('cnic'),
      name: s('name'),
      nameUrdu: s('nameUrdu'),
      fatherName: s('fatherName'),
      dob: s('dob'),
      phone: s('phone'),
      problem: s('problem'),
      phoneNote: s('phoneNote'),
      front: m['front'] == true,
      blurry: m['blurry'] == true,
      codeWithoutCnic: m['codeWithoutCnic'] == true,
      reason: m['reason'] == null ? null : pick(ReuploadReason.values, m['reason'], ReuploadReason.other),
      reasonNote: s('reasonNote'),
      savedId: s('savedId'),
      savedSerial: s('savedSerial'),
      duplicateOf: s('duplicateOf'),
      edited: m['edited'] == true,
      alreadyIn: s('alreadyIn'),
    );
  }
}

class RamadanBulkImport {
  RamadanBulkImport._();

  static const boxName = 'ramadan_bulk_items';

  static Future<Box> _box() async =>
      Hive.isBoxOpen(boxName) ? Hive.box(boxName) : await Hive.openBox(boxName);

  /// The batch kept on this PC, in the order the photos were added.
  static Future<List<BulkCardItem>> load() async {
    final box = await _box();
    final rows = [
      for (final v in box.values)
        if (v is Map) (at: (v['addedAt'] ?? '').toString(), item: BulkCardItem.fromMap(v)),
    ]..sort((a, b) => a.at.compareTo(b.at));
    return [for (final r in rows) r.item];
  }

  static Future<void> store(BulkCardItem item) async {
    final box = await _box();
    final old = box.get(item.path);
    await box.put(item.path, {
      ...item.toMap(),
      'addedAt': old is Map ? old['addedAt'] : DateTime.now().toIso8601String(),
    });
  }

  /// Adds photos not in the batch yet; returns the new items.
  static Future<List<BulkCardItem>> add(List<String> paths) async {
    final box = await _box();
    final out = <BulkCardItem>[];
    var n = 0;
    final base = DateTime.now();
    for (final p in paths) {
      if (box.containsKey(p)) continue;
      final item = BulkCardItem(path: p);
      // Spread the time so the order stays the order chosen.
      await box.put(p, {...item.toMap(), 'addedAt': base.add(Duration(microseconds: n++)).toIso8601String()});
      out.add(item);
    }
    return out;
  }

  /// Removes finished photos (saved / skipped / new photo asked) from the
  /// batch list on this PC. The photo files are not touched.
  static Future<int> clearFinished() async {
    final box = await _box();
    final done = [
      for (final e in box.toMap().entries)
        if (e.value is Map && (e.value as Map)['decision'] != BulkDecision.open.name) e.key,
    ];
    await box.deleteAll(done);
    return done.length;
  }

  static Future<void> clearAll() async => (await _box()).clear();

  /// Card photos in [folder] (not its sub-folders), sorted by name.
  static List<String> photosInFolder(String folder) {
    final exts = CardPhotoReader.imageExtensions.map((e) => '.$e').toSet();
    final files = Directory(folder)
        .listSync()
        .whereType<File>()
        .map((f) => f.path)
        .where((p) => exts.any((e) => p.toLowerCase().endsWith(e)))
        .toList()
      ..sort();
    return files;
  }

  // ── Reading ──

  /// Reads one photo with the same readers as the single photo, and fills
  /// [item]. Never throws.
  static Future<void> read(BulkCardItem item) async {
    item.status = BulkStatus.reading;
    try {
      if (!File(item.path).existsSync()) {
        _unreadable(item, 'The photo file is not there any more (moved or deleted).');
        return;
      }
      // Printed text first (fast); the barcode / QR only when it gives no CNIC.
      final front = await CardPhotoReader.readCardFront(item.path);
      final textHasCnic = front.res.ok && CnicParserUtil.parseCardFrontText(front.res.text).cnic.isNotEmpty;
      final code = textHasCnic
          ? (codeFound: false, read: CnicParsedResult.empty())
          : await CardPhotoReader.readCode(item.path);
      final prepared = front.preparedPath;
      if (prepared != null) {
        try {
          File(prepared).deleteSync();
        } catch (e, st) {
          logQuiet(e, st, 'ramadan_bulk#prepared');
        }
      }
      var parsed = code.read.isSuccess ? code.read : CnicParsedResult.empty();
      final text = front.res.ok ? front.res.text : '';
      final printed = text.isEmpty ? CnicParsedResult.empty() : CnicParserUtil.parseCardFrontText(text);
      if (text.isNotEmpty) parsed = CardPhotoReader.mergeReads(parsed, printed);
      final cnic = CnicParserUtil.normalizeCnic(CnicParserUtil.toAsciiDigits(parsed.cnic));
      var name = parsed.name.trim();
      var urdu = parsed.nameUrdu.trim();
      if (name.isEmpty && urdu.isNotEmpty) {
        name = urdu;
        urdu = '';
      }
      item
        ..cnic = cnic.length == 13 ? CnicParserUtil.formatCnic(cnic) : ''
        ..name = CnicParserUtil.hasUrdu(name) ? name : name.toUpperCase()
        ..nameUrdu = urdu
        ..fatherName = parsed.fatherName.trim()
        ..dob = RegExp(r'^\d{2}-\d{2}-\d{4}$').hasMatch(parsed.dob.trim()) ? parsed.dob.trim() : ''
        ..front = printed.cnic.isNotEmpty || printed.name.isNotEmpty
        ..blurry = front.blurry
        ..codeWithoutCnic = code.codeFound && !code.read.isSuccess;
      final mobile = CnicParserUtil.readMobile(text);
      item.phone = mobile.phone;
      item.phoneNote = switch (mobile.problem) {
        MobileProblem.none => '',
        MobileProblem.doubtful => 'Phone hard to read: some digits guessed',
        MobileProblem.overlap => 'Phone written over the card: check name and date of birth too',
        MobileProblem.unclear => 'A phone (03…) is written but not readable',
        MobileProblem.several => 'More than one phone written',
      };
      if (item.cnic.isEmpty) {
        _unreadable(
          item,
          item.codeWithoutCnic
              ? 'A code was found but holds no readable CNIC; the front is needed.'
              : front.blurry
                  ? 'Too blurry to read.'
                  : front.res.ok
                      ? 'Text was read but no CNIC number in it (cut off, faded or not a CNIC).'
                      : (front.res.error.isEmpty ? 'Nothing could be read.' : front.res.error),
        );
        return;
      }
      item.status = BulkStatus.needsDetails; // classify() decides
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_bulk#read');
      _unreadable(item, 'The photo could not be read ($e).');
    }
  }

  static void _unreadable(BulkCardItem item, String why) {
    item
      ..status = BulkStatus.unreadable
      ..problem = why;
  }

  /// The two projects. They are separate events that work the same way:
  /// a person has one entry PER project (own serial, own draw, own hand-over).
  static const projects = ['rations', 'libaas'];
  static String projectName(String p) => p == 'libaas' ? 'Libaas' : 'Rations';

  /// Who is already registered in [campaign] for [ramadanYear]: normalized
  /// CNIC and 11-digit phone → the entry. All branches count, as in the
  /// single entry form. An old entry saved as 'both' counts for each project.
  static BulkRegisteredIndex registeredIndex({required String campaign, required int ramadanYear}) {
    final byCnic = <String, Map<String, dynamic>>{};
    final byPhone = <String, Map<String, dynamic>>{};
    for (final r in RamadanWelfareService.getRegistrations(campaign: campaign, ramadanYear: ramadanYear)) {
      final c = CnicParserUtil.normalizeCnic((r['normCnic'] ?? r['cnic'] ?? '').toString());
      final p = (r['phone'] ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
      if (c.length == 13) byCnic.putIfAbsent(c, () => r);
      if (p.length >= 10) byPhone.putIfAbsent(p, () => r);
    }
    return (byCnic: byCnic, byPhone: byPhone);
  }

  /// One index per chosen project.
  static BulkIndexes indexes({required List<String> into, required int ramadanYear}) =>
      {for (final p in into) p: registeredIndex(campaign: p, ramadanYear: ramadanYear)};

  /// Sorts every photo of the batch, in order: ready / needs details /
  /// duplicate. [into] = the projects the batch is saved into (one or both).
  /// Linear time.
  static void classifyAll(List<BulkCardItem> items, {required List<String> into, required int ramadanYear}) {
    final reg = indexes(into: into, ramadanYear: ramadanYear);
    final seenCnic = <String, String>{};
    final seenPhone = <String, String>{};
    for (final item in items) {
      classify(item, registered: reg, earlierCnic: seenCnic, earlierPhone: seenPhone);
      if (item.decision == BulkDecision.skipped || item.decision == BulkDecision.newPhoto) continue;
      if (item.status == BulkStatus.unreadable || item.status == BulkStatus.waiting) continue;
      final c = CnicParserUtil.normalizeCnic(item.cnic);
      final p = item.phone.replaceAll(RegExp(r'[^0-9]'), '');
      if (c.length == 13) seenCnic.putIfAbsent(c, () => item.fileName);
      if (p.length == 11) seenPhone.putIfAbsent(p, () => item.fileName);
    }
  }

  /// The chosen projects this person is NOT in yet (what a save adds).
  static List<String> missingIn(BulkCardItem item, BulkIndexes registered) {
    final cnic = CnicParserUtil.normalizeCnic(item.cnic);
    final phone = item.phone.replaceAll(RegExp(r'[^0-9]'), '');
    return [
      for (final e in registered.entries)
        if (e.value.byCnic[cnic] == null && (phone.length != 11 || e.value.byPhone[phone] == null)) e.key,
    ];
  }

  /// Sorts one read (or edited) photo. [earlierCnic] / [earlierPhone] = the
  /// photos before it in the batch (value = file name). A person already in
  /// ONE of two chosen projects is still ready: the save adds the other one.
  static void classify(
    BulkCardItem item, {
    required BulkIndexes registered,
    Map<String, String> earlierCnic = const {},
    Map<String, String> earlierPhone = const {},
  }) {
    if (item.status == BulkStatus.waiting || item.status == BulkStatus.reading) return;
    if (item.decision == BulkDecision.saved) return;
    final cnic = CnicParserUtil.normalizeCnic(item.cnic);
    if (cnic.length != 13) {
      if (item.edited) {
        item
          ..status = BulkStatus.needsDetails
          ..problem = 'CNIC must have 13 digits.';
      } else {
        item.status = BulkStatus.unreadable;
      }
      return;
    }
    final phone = item.phone.replaceAll(RegExp(r'[^0-9]'), '');
    final missing = missingIn(item, registered);
    final already = [for (final p in registered.keys) if (!missing.contains(p)) p];
    String found(String p) {
      final ix = registered[p]!;
      final r = ix.byCnic[cnic] ?? ix.byPhone[phone];
      final how = ix.byCnic[cnic] != null ? 'CNIC' : 'phone';
      return '${projectName(p)}: ${r?['name'] ?? '?'}, ${r?['serialNo'] ?? '?'} (same $how)';
    }

    item.alreadyIn = already.map(projectName).join(', ');
    if (missing.isEmpty) {
      item
        ..status = BulkStatus.duplicate
        ..duplicateOf = already.map(found).join('; ')
        ..problem = 'Already registered: ${already.map(found).join('; ')}.';
      return;
    }
    final other = earlierCnic[cnic] ?? (phone.length == 11 ? earlierPhone[phone] : null);
    if (other != null && other != item.fileName) {
      item
        ..status = BulkStatus.duplicate
        ..duplicateOf = other
        ..problem = 'Same ${earlierCnic[cnic] != null ? 'CNIC' : 'phone'} as photo $other in this batch.';
      return;
    }
    item.duplicateOf = '';
    final checks = <String>[
      if (item.name.trim().isEmpty) 'name (Urdu only or not readable: type it)',
      if (phone.length != 11) phone.isEmpty ? 'phone' : 'phone (must be 11 digits)',
      if (item.phoneNote.isNotEmpty && !item.edited) item.phoneNote.toLowerCase(),
    ];
    final note = already.isEmpty
        ? ''
        : 'Already in ${already.map(found).join('; ')}. Saving adds ${missing.map(projectName).join(' + ')} only.';
    if (checks.isEmpty) {
      item
        ..status = BulkStatus.ready
        ..problem = note;
    } else {
      item
        ..status = BulkStatus.needsDetails
        ..problem = 'Check: ${checks.join('; ')}.${note.isEmpty ? '' : ' $note'}';
    }
  }

  // ── Saving ──

  /// Saves a ready photo: one entry in EACH chosen project the person is not
  /// in yet. Returns
  /// null when saved, else why not.
  static Future<String?> save(
    BulkCardItem item, {
    required List<String> into,
    required int ramadanYear,
    required String branchId,
    required String operatorName,
    BulkIndexes? registered,
  }) async {
    // A last check against what is registered NOW (another desk may have
    // saved the same person meanwhile). "Save all" passes one set of
    // indexes and it is kept up to date below.
    final reg = registered ?? indexes(into: into, ramadanYear: ramadanYear);
    classify(item, registered: reg);
    if (item.status != BulkStatus.ready) return item.problem.isEmpty ? 'Not ready.' : item.problem;
    final targets = missingIn(item, reg);
    final serials = <String>[];
    final ids = <String>[];
    for (final project in targets) {
      final saved = await RamadanWelfareService.registerBeneficiary(
        cnic: item.cnic,
        name: item.name,
        phone: item.phone.replaceAll(RegExp(r'[^0-9]'), ''),
        campaign: project,
        branchId: branchId,
        operatorName: operatorName,
        ramadanYear: ramadanYear,
        fatherName: item.fatherName,
        nameUrdu: item.nameUrdu,
        dateOfBirth: item.dob,
        notes: 'Bulk photo: ${item.fileName}',
      );
      serials.add('${projectName(project)} ${saved['serialNo'] ?? ''}');
      ids.add((saved['id'] ?? '').toString());
      final ix = reg[project]!;
      ix.byCnic[CnicParserUtil.normalizeCnic(item.cnic)] = saved;
      final p = item.phone.replaceAll(RegExp(r'[^0-9]'), '');
      if (p.length >= 10) ix.byPhone[p] = saved;
    }
    item
      ..decision = BulkDecision.saved
      ..savedId = ids.join(',')
      ..savedSerial = serials.join(' · ');
    await store(item);
    return null;
  }
  /// A new photo for [old] (re-upload): it takes the old one's place in the
  /// batch and is read again. The old photo file is not touched.
  static Future<BulkCardItem> replace(BulkCardItem old, String newPath) async {
    final box = await _box();
    final prev = box.get(old.path);
    final addedAt = prev is Map ? prev['addedAt'] : DateTime.now().toIso8601String();
    await box.delete(old.path);
    final item = BulkCardItem(path: newPath);
    await box.put(newPath, {...item.toMap(), 'addedAt': addedAt, 'replaces': old.fileName});
    return item;
  }

  // ── New photo list ──

  /// The "new photo needed" list as CSV text (file, reason, CNIC if read).
  static String reuploadCsv(List<BulkCardItem> items) {
    String q(String s) => '"${s.replaceAll('"', '""')}"';
    final rows = [
      'File,Reason,Note,CNIC (if read),Name (if read)',
      for (final i in items.where((i) => i.decision == BulkDecision.newPhoto))
        [i.fileName, (i.reason ?? ReuploadReason.other).text, i.reasonNote, i.cnic, i.name].map(q).join(','),
    ];
    return rows.join('\r\n');
  }

  /// Copies the photos that need a new one into [folder] (with the list as
  /// `new_photos_needed.csv`). Returns how many were copied.
  static int exportReuploads(List<BulkCardItem> items, String folder) {
    var n = 0;
    for (final i in items.where((i) => i.decision == BulkDecision.newPhoto)) {
      try {
        final src = File(i.path);
        if (!src.existsSync()) continue;
        var dest = '$folder${Platform.pathSeparator}${i.fileName}';
        if (File(dest).existsSync() && File(dest).absolute.path != src.absolute.path) {
          dest = '$folder${Platform.pathSeparator}${DateTime.now().millisecondsSinceEpoch}_${i.fileName}';
        }
        if (File(dest).absolute.path != src.absolute.path) src.copySync(dest);
        n++;
      } catch (e, st) {
        logQuiet(e, st, 'ramadan_bulk#export');
      }
    }
    File('$folder${Platform.pathSeparator}new_photos_needed.csv').writeAsStringSync('﻿${reuploadCsv(items)}');
    return n;
  }
}
