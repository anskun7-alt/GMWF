// lib/services/donation_box_storage.dart
//
// Hive-based local storage + Firestore sync for donation boxes and openings.

import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/branch_scope.dart';
import 'dart:async';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:excel/excel.dart' hide Border;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import 'local_storage_service.dart';
import 'sync_service.dart';
import '../models/donation_box_models.dart';
import '../realtime/realtime_manager.dart';
import '../realtime/realtime_events.dart';

class DonationBoxStorage {
  static const String boxesBoxName   = 'local_donation_boxes';
  static const String openingsBoxName = 'local_box_openings';

  // ══════════════════════════════════════════════════════════════════════════
  // INIT
  // ══════════════════════════════════════════════════════════════════════════

  static Future<void> init() async {
    await LocalStorageService.openBoxSafe(boxesBoxName);
    await LocalStorageService.openBoxSafe(openingsBoxName);
    debugPrint('[DonationBoxStorage] Boxes opened safely.');
  }

  // ══════════════════════════════════════════════════════════════════════════
  // BOX CRUD (HIVE)
  // ══════════════════════════════════════════════════════════════════════════

  static Future<DonationBox> saveBox(DonationBox box) async {
    final hiveBox = Hive.box(boxesBoxName);
    await hiveBox.put(box.id, box.toMap());
    await hiveBox.flush();
    await _enqueueBoxSync(box);
    debugPrint('[DonationBoxStorage] Saved box ${box.boxNumber} locally');
    return box;
  }

  static Future<void> updateBox(DonationBox box) async {
    await saveBox(box);
  }

  static DonationBox? getBox(String id) {
    if (id.isEmpty || !Hive.isBoxOpen(boxesBoxName)) return null;
    final hiveBox = Hive.box(boxesBoxName);
    final raw = hiveBox.get(id);
    if (raw is Map) {
      return DonationBox.fromMap(raw, id);
    }
    return null;
  }

  /// Get all boxes across the entire system regardless of branch or status
  static List<DonationBox> getAllBoxes() => getBoxes('all');

  /// Checks if a box number has ever been assigned anywhere in the system.
  /// An assigned box number can NEVER be reused again under any circumstances.
  static bool isBoxNumberTaken(String boxNumber, {String? excludeBoxId}) {
    final clean = boxNumber.trim().toUpperCase();
    if (clean.isEmpty) return false;
    final allBoxes = getAllBoxes();
    return allBoxes.any((b) =>
        b.boxNumber.trim().toUpperCase() == clean &&
        (excludeBoxId == null || b.id != excludeBoxId));
  }

  /// Get the next sequentially unique box number for a branch.
  /// An assigned box number to a box will NEVER be used again.
  static String suggestNextBoxNumber([String? branchId, String? baseBoxNumber]) {
    final allBoxes = getAllBoxes();
    int maxNum = 0;
    for (var box in allBoxes) {
      final match = RegExp(r'BOX-(\d+)', caseSensitive: false).firstMatch(box.boxNumber);
      if (match != null) {
        final num = int.tryParse(match.group(1)!) ?? 0;
        if (num > maxNum) maxNum = num;
      }
    }
    String candidate = 'BOX-${(maxNum + 1).toString().padLeft(3, '0')}';
    while (isBoxNumberTaken(candidate)) {
      maxNum++;
      candidate = 'BOX-${(maxNum + 1).toString().padLeft(3, '0')}';
    }
    return candidate;
  }

  static List<DonationBox> getBoxes(String branchId) {
    if (!Hive.isBoxOpen(boxesBoxName)) return [];
    final hiveBox = Hive.box(boxesBoxName);
    final List<DonationBox> results = [];
    for (var key in hiveBox.keys) {
      final raw = hiveBox.get(key);
      if (raw is Map) {
        final box = DonationBox.fromMap(raw, key.toString());
        // Folded on both sides: boxes are uploaded under 'gujrat' while a user's id may be 'grt'.
        if (branchId == 'all' ||
            LocalStorageService.sanitizeBranchId(box.branchId) == LocalStorageService.sanitizeBranchId(branchId)) {
          results.add(box);
        }
      }
    }
    results.sort((a, b) => a.boxNumber.compareTo(b.boxNumber));
    return results;
  }

  static Future<void> deleteBox(String id) async {
    final hiveBox = Hive.box(boxesBoxName);
    await hiveBox.delete(id);
    await hiveBox.flush();
  }

  static DonationBox createBox({
    required String boxNumber,
    required String holderName,
    required String branchId,
    required String branchName,
    String holderPhone = '',
    String holderAddress = '',
    String area = '',
    String notes = '',
    String? replacementForBoxId,
  }) {
    final cleanBoxNum = boxNumber.trim().toUpperCase();
    if (isBoxNumberTaken(cleanBoxNum)) {
      throw ArgumentError('Box number "$cleanBoxNum" has already been assigned in the past. Box numbers can never be reused.');
    }

    final id = '${branchId}_box_${const Uuid().v4()}';
    return DonationBox(
      id: id,
      boxNumber: cleanBoxNum,
      holderName: holderName,
      holderPhone: holderPhone,
      holderAddress: holderAddress,
      area: area,
      branchId: branchId,
      branchName: branchName,
      registeredDate: DateFormat('yyyy-MM-dd').format(DateTime.now()),
      isActive: true,
      notes: notes,
      syncStatus: 'pending',
      status: 'active',
      replacementForBoxId: replacementForBoxId,
    );
  }

  /// Reports an accident or compromise incident (snatched, stolen, broken) while preserving all historical data
  static Future<DonationBox> reportIncident({
    required String boxId,
    required String incidentType, // 'snatched', 'stolen', 'broken'
    required String incidentDate,
    String incidentReportedBy = '',
    String incidentNotes = '',
    String policeReportNo = '',
    double? estimatedCashLost,
  }) async {
    final box = getBox(boxId);
    if (box == null) throw Exception('Box not found: $boxId');

    final updated = box.copyWith(
      status: incidentType,
      isActive: false, // Compromised box cannot continue taking cash physically
      incidentType: incidentType,
      incidentDate: incidentDate,
      incidentReportedBy: incidentReportedBy,
      incidentNotes: incidentNotes,
      policeReportNo: policeReportNo,
      estimatedCashLost: estimatedCashLost,
      syncStatus: 'pending',
    );

    await saveBox(updated);
    debugPrint('[DonationBoxStorage] Incident ($incidentType) reported for box ${box.boxNumber}');
    return updated;
  }

  /// Assigns a brand new replacement box with a never-before-used box number, linking historical chain
  static Future<DonationBox> assignReplacementBox({
    required String compromisedBoxId,
    required String newBoxNumber,
    String? customHolderName,
    String? customPhone,
    String? customAddress,
    String? customArea,
    String notes = '',
  }) async {
    final oldBox = getBox(compromisedBoxId);
    if (oldBox == null) throw Exception('Original box not found: $compromisedBoxId');

    final cleanNewNo = newBoxNumber.trim().toUpperCase();
    if (isBoxNumberTaken(cleanNewNo)) {
      throw ArgumentError('Box number "$cleanNewNo" has already been assigned in the past. An assigned box number can never be reused.');
    }

    // 1. Create new replacement box
    final newBox = createBox(
      boxNumber: cleanNewNo,
      holderName: customHolderName ?? oldBox.holderName,
      holderPhone: customPhone ?? oldBox.holderPhone,
      holderAddress: customAddress ?? oldBox.holderAddress,
      area: customArea ?? oldBox.area,
      branchId: oldBox.branchId,
      branchName: oldBox.branchName,
      notes: notes.isNotEmpty
          ? notes
          : 'Replacement for ${oldBox.boxNumber} (${oldBox.status.toUpperCase()})',
      replacementForBoxId: oldBox.id,
    );
    await saveBox(newBox);

    // 2. Link old box to the new replacement box
    final updatedOldBox = oldBox.copyWith(
      replacedByBoxId: newBox.id,
      syncStatus: 'pending',
    );
    await saveBox(updatedOldBox);

    debugPrint('[DonationBoxStorage] Replaced box ${oldBox.boxNumber} with brand-new box ${newBox.boxNumber}');
    return newBox;
  }


  // ══════════════════════════════════════════════════════════════════════════
  // BOX OPENINGS CRUD
  // ══════════════════════════════════════════════════════════════════════════

  static Future<BoxOpening> saveOpening(BoxOpening opening) async {
    final hiveBox = Hive.box(openingsBoxName);
    await hiveBox.put(opening.id, opening.toMap());
    await hiveBox.flush();

    // Update last opened date on the box
    final box = getBox(opening.boxId);
    if (box != null) {
      await updateBox(box.copyWith(
        lastOpenedDate: opening.openDate,
        lastOpenedAmount: opening.amount,
        syncStatus: 'pending',
      ));
    }

    await _enqueueOpeningSync(opening);
    debugPrint('[DonationBoxStorage] Saved opening for ${opening.boxNumber} on ${opening.openDate}');
    return opening;
  }

  static BoxOpening createOpening({
    required String boxId,
    required String boxNumber,
    required String openDate,
    required double amount,
    required String collectedBy,
    required String branchId,
    required String branchName,
    String notes = '',
    String? physicalReceiptNo,
  }) {
    final parsed = DateTime.tryParse(openDate);
    final today = DateTime.now();
    final todayMidnight = DateTime(today.year, today.month, today.day, 23, 59, 59);
    if (parsed != null && parsed.isAfter(todayMidnight)) {
      throw ArgumentError('Cannot record donation box openings for future dates.');
    }

    final id = '${branchId}_opening_${const Uuid().v4()}';
    return BoxOpening(
      id: id,
      boxId: boxId,
      boxNumber: boxNumber,
      openDate: openDate,
      amount: amount,
      collectedBy: collectedBy,
      branchId: branchId,
      branchName: branchName,
      notes: notes,
      syncStatus: 'pending',
      timestamp: DateTime.now().toIso8601String(),
      physicalReceiptNo: physicalReceiptNo,
    );
  }

  /// Generates person-level audit analytics comparing lifetime money output vs accidents/incidents
  static List<PersonBoxAuditSummary> getPersonAuditSummaries(String branchId) {
    final allBoxes = getBoxes(branchId);
    final allOpenings = getOpenings(branchId);

    // Group openings by boxId
    final Map<String, List<BoxOpening>> openingsByBox = {};
    for (final op in allOpenings) {
      openingsByBox.putIfAbsent(op.boxId, () => []).add(op);
    }

    // Group boxes by person identity (normalized phone if available, else normalized name)
    final Map<String, List<DonationBox>> boxesByPerson = {};
    for (final box in allBoxes) {
      final phoneClean = box.holderPhone.trim().replaceAll(RegExp(r'[^0-9]'), '');
      final key = phoneClean.isNotEmpty ? phoneClean : box.holderName.trim().toLowerCase();
      final personKey = key.isNotEmpty ? key : box.holderName.trim().toLowerCase();
      boxesByPerson.putIfAbsent(personKey, () => []).add(box);
    }

    final List<PersonBoxAuditSummary> summaries = [];

    for (final entry in boxesByPerson.entries) {
      final pBoxes = entry.value;
      if (pBoxes.isEmpty) continue;

      final primary = pBoxes.first;
      int activeCount = 0;
      int compromisedCount = 0;
      int snatchedCount = 0;
      int stolenCount = 0;
      int brokenCount = 0;
      int replacedCount = 0;
      double totalMoney = 0.0;
      double totalLoss = 0.0;
      int openingsCount = 0;
      String? latestOpenDate;

      for (final b in pBoxes) {
        if (b.status == 'active' && b.isActive) {
          activeCount++;
        } else if (b.status == 'snatched') {
          compromisedCount++;
          snatchedCount++;
        } else if (b.status == 'stolen') {
          compromisedCount++;
          stolenCount++;
        } else if (b.status == 'broken') {
          compromisedCount++;
          brokenCount++;
        } else if (b.status == 'replaced') {
          replacedCount++;
        }

        if (b.estimatedCashLost != null) {
          totalLoss += b.estimatedCashLost!;
        }

        // Sum openings for this box
        final boxOps = openingsByBox[b.id] ?? [];
        for (final op in boxOps) {
          totalMoney += op.amount;
          openingsCount++;
          if (latestOpenDate == null || op.openDate.compareTo(latestOpenDate) > 0) {
            latestOpenDate = op.openDate;
          }
        }
      }

      summaries.add(PersonBoxAuditSummary(
        personName: primary.holderName,
        phone: primary.holderPhone,
        area: primary.area,
        branchId: primary.branchId,
        branchName: primary.branchName,
        totalBoxesAssigned: pBoxes.length,
        activeBoxesCount: activeCount,
        compromisedBoxesCount: compromisedCount,
        snatchedCount: snatchedCount,
        stolenCount: stolenCount,
        brokenCount: brokenCount,
        replacedCount: replacedCount,
        totalMoneyOutput: totalMoney,
        totalEstimatedCashLost: totalLoss,
        totalOpeningsCount: openingsCount,
        lastOpenedDate: latestOpenDate,
        boxes: pBoxes,
      ));
    }

    // Default sort: highest accidents/incidents first, then highest money output
    summaries.sort((a, b) {
      final incComp = b.totalIncidents.compareTo(a.totalIncidents);
      if (incComp != 0) return incComp;
      return b.totalMoneyOutput.compareTo(a.totalMoneyOutput);
    });

    return summaries;
  }

  static List<BoxOpening> getOpenings(String branchId) {
    if (!Hive.isBoxOpen(openingsBoxName)) return [];
    final hiveBox = Hive.box(openingsBoxName);
    final List<BoxOpening> results = [];
    for (var key in hiveBox.keys) {
      final raw = hiveBox.get(key);
      if (raw is Map) {
        final opening = BoxOpening.fromMap(raw, key.toString());
        if (branchId == 'all' ||
            LocalStorageService.sanitizeBranchId(opening.branchId) == LocalStorageService.sanitizeBranchId(branchId)) {
          results.add(opening);
        }
      }
    }
    results.sort((a, b) => b.openDate.compareTo(a.openDate));
    return results;
  }

  static List<BoxOpening> getOpeningsForBox(String boxId) {
    if (boxId.isEmpty || !Hive.isBoxOpen(openingsBoxName)) return [];
    final hiveBox = Hive.box(openingsBoxName);
    final List<BoxOpening> results = [];
    for (var key in hiveBox.keys) {
      final raw = hiveBox.get(key);
      if (raw is Map) {
        final opening = BoxOpening.fromMap(raw, key.toString());
        if (opening.boxId == boxId) {
          results.add(opening);
        }
      }
    }
    results.sort((a, b) => b.openDate.compareTo(a.openDate));
    return results;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // YEARLY REPORT
  // ══════════════════════════════════════════════════════════════════════════

  static List<BoxMonthlyReport> getYearlyReport(String boxId, int year) {
    final openings = getOpeningsForBox(boxId);
    final monthNames = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December',
    ];

    return List.generate(12, (i) {
      final month = i + 1;
      // Find openings in this month
      final monthOpenings = openings.where((o) {
        final date = DateTime.tryParse(o.openDate);
        return date != null && date.year == year && date.month == month;
      }).toList();

      if (monthOpenings.isEmpty) {
        return BoxMonthlyReport(
          month: month,
          monthName: monthNames[i],
          wasOpened: false,
        );
      }

      // Sum all openings in the month (could be opened multiple times)
      double totalAmount = 0;
      String? lastDate;
      String? lastCollector;
      final List<String> notesList = [];
      for (var o in monthOpenings) {
        totalAmount += o.amount;
        lastDate = o.openDate;
        lastCollector = o.collectedBy;
        if (o.notes.isNotEmpty) notesList.add(o.notes);
      }

      return BoxMonthlyReport(
        month: month,
        monthName: monthNames[i],
        wasOpened: true,
        openDate: lastDate,
        amount: totalAmount,
        collectedBy: lastCollector,
        notes: notesList.join('; '),
      );
    });
  }

  /// Export yearly report to Excel and let user choose save location.
  static Future<void> exportBoxYearlyReport(
    DonationBox box,
    int year,
  ) async {
    final report = getYearlyReport(box.id, year);
    final excel = Excel.createExcel();
    final sheet = excel['Box ${box.boxNumber} - $year'];
    excel.delete('Sheet1');

    // Header info
    sheet.appendRow([
      TextCellValue('Donation Box Yearly Report'),
    ]);
    sheet.appendRow([
      TextCellValue('Box Number: ${box.boxNumber}'),
    ]);
    sheet.appendRow([
      TextCellValue('Holder: ${box.holderName}'),
    ]);
    sheet.appendRow([
      TextCellValue('Area: ${box.area}'),
    ]);
    sheet.appendRow([
      TextCellValue('Address: ${box.holderAddress}'),
    ]);
    sheet.appendRow([
      TextCellValue('Year: $year'),
    ]);
    sheet.appendRow([]); // blank row

    // Column headers
    sheet.appendRow([
      TextCellValue('Month'),
      TextCellValue('Status'),
      TextCellValue('Date Opened'),
      TextCellValue('Amount (PKR)'),
      TextCellValue('Collected By'),
      TextCellValue('Notes'),
    ]);

    double yearTotal = 0;
    int openedCount = 0;
    for (var r in report) {
      if (r.wasOpened) {
        openedCount++;
        yearTotal += r.amount;
      }
      sheet.appendRow([
        TextCellValue(r.monthName),
        TextCellValue(r.wasOpened ? 'OPENED' : 'NOT OPENED'),
        TextCellValue(r.openDate ?? ''),
        r.wasOpened ? DoubleCellValue(r.amount) : TextCellValue(''),
        TextCellValue(r.collectedBy ?? ''),
        TextCellValue(r.notes ?? ''),
      ]);
    }

    // Summary row
    sheet.appendRow([]);
    sheet.appendRow([
      TextCellValue('TOTAL'),
      TextCellValue('$openedCount / 12 months opened'),
      TextCellValue(''),
      DoubleCellValue(yearTotal),
      TextCellValue(''),
      TextCellValue(''),
    ]);

    final bytes = excel.encode();
    if (bytes == null) return;

    final String? outputFile = await FilePicker.platform.saveFile(
      dialogTitle: 'Save Box Yearly Report',
      // Android, iOS and web require the bytes and write the file themselves.
      bytes: Uint8List.fromList(bytes),
      fileName: 'DonationBox_${box.boxNumber}_$year.xlsx',
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
    );

    if (outputFile != null) {
      final file = File(outputFile);
      if (!kIsWeb && !Platform.isAndroid && !Platform.isIOS) await file.writeAsBytes(bytes);
      debugPrint('[DonationBoxStorage] Exported yearly report to $outputFile');
    }
  }

  /// Export 12-Month Jan-Dec Matrix Report for ALL Boxes in branch to Excel
  static Future<void> exportAllBoxesYearlyReport({
    required String branchId,
    required String branchName,
    required int year,
  }) async {
    final boxes = getBoxes(branchId);
    final excel = Excel.createExcel();
    final sheetName = 'Boxes Annual $year';
    final sheet = excel[sheetName];
    excel.delete('Sheet1');

    // Header Info
    sheet.appendRow([TextCellValue('GMWF Donation Boxes — Annual 12-Month Performance Report')]);
    sheet.appendRow([TextCellValue('Branch: $branchName ($branchId)')]);
    sheet.appendRow([TextCellValue('Year: $year (January – December)')]);
    sheet.appendRow([TextCellValue('Total Registered Boxes: ${boxes.length}')]);
    sheet.appendRow([TextCellValue('Generated At: ${DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now())}')]);
    sheet.appendRow([]); // Blank row

    // Table Header
    final headers = [
      'Box #',
      'Holder Name',
      'Phone',
      'Area',
      'Address',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
      'Total Amount (PKR)',
      'Opened Months (out of 12)',
    ];
    sheet.appendRow(headers.map((h) => TextCellValue(h)).toList());

    final List<double> monthlyTotals = List.filled(12, 0.0);
    double grandTotal = 0.0;

    for (final box in boxes) {
      final report = getYearlyReport(box.id, year);
      double boxTotal = 0.0;
      int openedMonths = 0;
      final List<CellValue> row = [
        TextCellValue(box.boxNumber),
        TextCellValue(box.holderName),
        TextCellValue(box.holderPhone),
        TextCellValue(box.area),
        TextCellValue(box.holderAddress),
      ];

      for (int m = 0; m < 12; m++) {
        final monthReport = report.firstWhere((r) => r.month == m + 1);
        if (monthReport.wasOpened) {
          row.add(DoubleCellValue(monthReport.amount));
          boxTotal += monthReport.amount;
          monthlyTotals[m] += monthReport.amount;
          openedMonths++;
        } else {
          row.add(TextCellValue('-'));
        }
      }

      grandTotal += boxTotal;
      row.add(DoubleCellValue(boxTotal));
      row.add(TextCellValue('$openedMonths / 12'));
      sheet.appendRow(row);
    }

    // Grand Total Row
    sheet.appendRow([]);
    final totalRow = <CellValue>[
      TextCellValue('GRAND TOTAL'),
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue(''),
    ];
    for (int m = 0; m < 12; m++) {
      totalRow.add(DoubleCellValue(monthlyTotals[m]));
    }
    totalRow.add(DoubleCellValue(grandTotal));
    totalRow.add(TextCellValue(''));
    sheet.appendRow(totalRow);

    final bytes = excel.encode();
    if (bytes == null) return;

    final String? outputFile = await FilePicker.platform.saveFile(
      dialogTitle: 'Save Annual Donation Boxes Report ($year)',
      // Android, iOS and web require the bytes and write the file themselves.
      bytes: Uint8List.fromList(bytes),
      fileName: 'Donation_Boxes_Report_${year}_${branchId.replaceAll(' ', '_')}.xlsx',
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
    );

    if (outputFile != null) {
      final file = File(outputFile);
      if (!kIsWeb && !Platform.isAndroid && !Platform.isIOS) await file.writeAsBytes(bytes);
      debugPrint('[DonationBoxStorage] Exported all boxes yearly report to $outputFile');
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // FIRESTORE SYNC
  // ══════════════════════════════════════════════════════════════════════════

  static final Map<String, DateTime> _lastDownloadTimes = {};

  /// Local key for a cloud doc. Ids made on a PC already read `<branch>_box_<uuid>` /
  /// `<branch>_opening_<uuid>` and are used as they are; other ids get that prefix.
  static String localKeyFor(String branchId, String kind, String docId) {
    final prefix = '${branchId}_${kind}_';
    return docId.startsWith(prefix) ? docId : '$prefix$docId';
  }

  /// The cloud doc id of a box: its firestoreId when it came from the cloud, else its local id.
  static String boxCloudDocId(String boxLocalId) {
    try {
      if (Hive.isBoxOpen(boxesBoxName)) {
        final raw = Hive.box(boxesBoxName).get(boxLocalId);
        final fsId = raw is Map ? (raw['firestoreId'] ?? '').toString().trim() : '';
        if (fsId.isNotEmpty) return fsId;
      }
    } catch (e, st) { logQuiet(e, st, 'donation_box_storage#1'); }
    return boxLocalId;
  }

  static Future<void> downloadBoxes(String branchId, {bool force = false}) async {
    if (!BranchScope.mayDownload(branchId)) return; // branch scope (user, 2026-12-04)
    try {
      final now = DateTime.now();
      final last = _lastDownloadTimes[branchId];
      if (!force && last != null && now.difference(last).inHours < 2) {
        debugPrint('[DonationBoxStorage] downloadBoxes skipped for $branchId: cooldown active');
        return;
      }
      _lastDownloadTimes[branchId] = now;

      final db = FirebaseFirestore.instance;
      List<String> targetBranches = [];
      if (branchId == 'all' || branchId.isEmpty) {
        final bSnap = await db.collection('branches').get();
        targetBranches = bSnap.docs.map((d) => d.id).toList();
      } else {
        // The uploader writes under the folded id ('grt' → 'gujrat').
        targetBranches = [LocalStorageService.sanitizeBranchId(branchId)];
      }

      final hiveBox = Hive.box(boxesBoxName);
      final openingsBox = Hive.box(openingsBoxName);
      int totalBoxes = 0;

      // Stores a cloud doc under the local key the creating PC used, so the same box or
      // opening is one record everywhere. A local edit not uploaded yet is kept.
      Future<void> store(Box target, String bId, String kind, String docId, Map<String, dynamic> raw) async {
        final key = localKeyFor(bId, kind, docId);
        final existing = target.get(key);
        if (existing is Map && existing['syncStatus'] == 'pending') return;
        final data = LocalStorageService.sanitize(raw)
          ..['firestoreId'] = docId
          ..['syncStatus'] = 'synced';
        await target.put(key, data);
        // Earlier downloads prefixed ids that already carried the prefix; drop that copy.
        final legacyKey = '${bId}_${kind}_$docId';
        if (legacyKey != key && target.containsKey(legacyKey)) await target.delete(legacyKey);
      }

      for (final bId in targetBranches) {
        final snap = await db
            .collection('branches')
            .doc(bId)
            .collection('donation_boxes')
            .get();
        totalBoxes += snap.docs.length;
        for (var doc in snap.docs) {
          await store(hiveBox, bId, 'box', doc.id, doc.data());
        }

        // Download openings for each box
        for (var doc in snap.docs) {
          final openSnap = await db
              .collection('branches')
              .doc(bId)
              .collection('donation_boxes')
              .doc(doc.id)
              .collection('openings')
              .get();
          for (var openDoc in openSnap.docs) {
            await store(openingsBox, bId, 'opening', openDoc.id, openDoc.data());
          }
        }

        // Openings the upload queue used to write to a separate collection (before
        // 2026-10-18) are read too, so they are not lost.
        try {
          final legacy = await db.collection('branches').doc(bId).collection('donation_box_openings').get();
          for (var openDoc in legacy.docs) {
            await store(openingsBox, bId, 'opening', openDoc.id, openDoc.data());
          }
        } catch (e, st) { logQuiet(e, st, 'donation_box_storage#2'); }
      }
      await hiveBox.flush();
      await openingsBox.flush();
      debugPrint('[DonationBoxStorage] Downloaded $totalBoxes boxes for $branchId');
    } catch (e) {
      debugPrint('[DonationBoxStorage] Download failed: $e');
    }
  }

  static Future<void> _enqueueBoxSync(DonationBox box) async {
    try {
      await LocalStorageService.enqueueSync({
        'type': 'save_donation_box',
        'entityId': box.id,
        'boxId': box.id,
        'branchId': box.branchId,
        'data': box.toMap(),
        'timestamp': DateTime.now().toIso8601String(),
      });
      if (RealtimeManager().isConnected) {
        RealtimeManager().sendMessage(
          RealtimeEvents.payload(
            type: RealtimeEvents.saveDonationBox,
            data: {...box.toMap(), 'id': box.id}, // peers key the record by id
          ),
        );
      }
      // Uploaded by the queued item above. The direct write that was here was a second
      // write of the same document, left in the SDK's hidden queue whenever Firestore
      // did not answer (and sent again later, costing quota twice).
      SyncService().triggerUpload(urgent: true);
    } catch (e) {
      debugPrint('[DonationBoxStorage] Enqueue box sync failed: $e');
    }
  }

  static Future<void> _enqueueOpeningSync(BoxOpening opening) async {
    try {
      await LocalStorageService.enqueueSync({
        'type': 'save_box_opening',
        'entityId': opening.id,
        'openingId': opening.id,
        'boxId': opening.boxId,
        'branchId': opening.branchId,
        'data': opening.toMap(),
        'timestamp': DateTime.now().toIso8601String(),
      });
      if (RealtimeManager().isConnected) {
        RealtimeManager().sendMessage(
          RealtimeEvents.payload(
            type: RealtimeEvents.saveBoxOpening,
            data: {...opening.toMap(), 'id': opening.id}, // peers key the record by id
          ),
        );
      }
      // Uploaded by the queued item above. The direct write that was here was a second
      // write of the same document, left in the SDK's hidden queue whenever Firestore
      // did not answer (and sent again later, costing quota twice).
      SyncService().triggerUpload(urgent: true);
    } catch (e) {
      debugPrint('[DonationBoxStorage] Enqueue opening sync failed: $e');
    }
  }

  /// Sync a box to Firestore (called by ServerSyncManager or SyncService)
  static Future<bool> syncBoxToFirestore(Map<String, dynamic> data) async {
    try {
      final branchId = (data['branchId']?.toString() ?? '').toLowerCase().trim();
      if (branchId.isEmpty) return false;

      final db = FirebaseFirestore.instance;
      final boxData = data['data'] is Map ? Map<String, dynamic>.from(data['data']) : Map<String, dynamic>.from(data);
      final boxNumber = boxData['boxNumber']?.toString() ?? '';
      final boxId = boxData['id']?.toString() ?? data['boxId']?.toString() ?? '';
      final docId = (boxData['firestoreId']?.toString() ?? '').isNotEmpty
          ? boxData['firestoreId'].toString()
          : (boxNumber.isNotEmpty ? boxNumber : boxId);

      if (docId.isEmpty) return false;

      final docRef = db
          .collection('branches')
          .doc(branchId)
          .collection('donation_boxes')
          .doc(docId);

      await docRef.set({
        ...boxData,
        'syncedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      // Mark locally as synced
      if (boxId.isNotEmpty && Hive.isBoxOpen(boxesBoxName)) {
        final hiveBox = Hive.box(boxesBoxName);
        final raw = hiveBox.get(boxId);
        if (raw is Map) {
          final updated = Map<String, dynamic>.from(raw)
            ..['syncStatus'] = 'synced'
            ..['firestoreId'] = docId;
          await hiveBox.put(boxId, updated);
        }
      }

      debugPrint('[DonationBoxStorage] ✅ Box $docId synced to Firestore');
      return true;
    } catch (e) {
      debugPrint('[DonationBoxStorage] syncBoxToFirestore failed: $e');
      return false;
    }
  }

  /// Sync an opening to Firestore
  static Future<bool> syncOpeningToFirestore(Map<String, dynamic> data) async {
    try {
      final branchId = (data['branchId']?.toString() ?? '').toLowerCase().trim();
      final boxId = data['boxId']?.toString() ?? '';
      if (branchId.isEmpty) return false;

      final db = FirebaseFirestore.instance;
      final openData = data['data'] is Map ? Map<String, dynamic>.from(data['data']) : Map<String, dynamic>.from(data);
      final boxNumber = openData['boxNumber']?.toString() ?? '';
      final parentDocId = boxNumber.isNotEmpty ? boxNumber : (boxId.isNotEmpty ? boxId : 'unknown');
      final openingId = openData['id']?.toString() ?? data['openingId']?.toString() ?? '';

      final docRef = db
          .collection('branches')
          .doc(branchId)
          .collection('donation_boxes')
          .doc(parentDocId)
          .collection('openings')
          .doc(openingId.isNotEmpty ? openingId : null);

      await docRef.set({
        ...openData,
        'syncedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      // Mark locally as synced
      if (openingId.isNotEmpty && Hive.isBoxOpen(openingsBoxName)) {
        final openingsBox = Hive.box(openingsBoxName);
        final raw = openingsBox.get(openingId);
        if (raw is Map) {
          final updated = Map<String, dynamic>.from(raw)
            ..['syncStatus'] = 'synced'
            ..['firestoreId'] = docRef.id;
          await openingsBox.put(openingId, updated);
        }
      }

      debugPrint('[DonationBoxStorage] ✅ Opening ${docRef.id} for $parentDocId synced to Firestore');
      return true;
    } catch (e) {
      debugPrint('[DonationBoxStorage] syncOpeningToFirestore failed: $e');
      return false;
    }
  }

  /// Backfill any unsynced donation boxes or openings into the sync queue
  static Future<void> backfillUnsyncedBoxes([String? branchId]) async {
    try {
      if (!Hive.isBoxOpen(boxesBoxName) || !Hive.isBoxOpen(openingsBoxName)) return;
      final hiveBox = Hive.box(boxesBoxName);
      final openingsBox = Hive.box(openingsBoxName);
      final normBranch = (branchId ?? '').toLowerCase().trim();

      int boxedQueued = 0;
      for (var key in hiveBox.keys) {
        final raw = hiveBox.get(key);
        if (raw is Map) {
          final box = DonationBox.fromMap(raw, key.toString());
          if (normBranch.isNotEmpty && normBranch != 'all' && box.branchId.toLowerCase().trim() != normBranch) continue;
          if (box.syncStatus != 'synced') {
            await _enqueueBoxSync(box);
            boxedQueued++;
          }
        }
      }

      int openingsQueued = 0;
      for (var key in openingsBox.keys) {
        final raw = openingsBox.get(key);
        if (raw is Map) {
          final opening = BoxOpening.fromMap(raw, key.toString());
          if (normBranch.isNotEmpty && normBranch != 'all' && opening.branchId.toLowerCase().trim() != normBranch) continue;
          if (opening.syncStatus != 'synced') {
            await _enqueueOpeningSync(opening);
            openingsQueued++;
          }
        }
      }

      if (boxedQueued > 0 || openingsQueued > 0) {
        debugPrint('[DonationBoxStorage] Backfilled $boxedQueued boxes and $openingsQueued openings into sync queue');
        SyncService().triggerUpload(urgent: true);
      }
    } catch (e) {
      debugPrint('[DonationBoxStorage] backfillUnsyncedBoxes error: $e');
    }
  }
}
