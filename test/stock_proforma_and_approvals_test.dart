import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

import 'package:gmwf/pages/dispensary/widgets/stock_kpi_tile.dart';
import 'package:gmwf/services/master_proforma_service.dart';
import 'package:gmwf/services/stock/batch_merge.dart';
import 'package:gmwf/services/stock/stock_actions.dart';
import 'package:gmwf/services/stock/stock_delete_archive.dart';
import 'package:gmwf/services/stock/stock_empty_duplicates.dart';
import 'package:gmwf/services/stock/stock_ledger.dart';
import 'package:gmwf/services/stock/stock_pool.dart';
import 'package:gmwf/services/stock/stock_reader.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('stock_proforma_approvals_');
    Hive.init(tempDir.path);
    await StockLedger.ensureOpen();
  });

  tearDown(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets('StockTypePills wraps all categories into view without horizontal scrolling', (tester) async {
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: StockTypePills(
              types: const [
                'All',
                'Tablet',
                'Capsule',
                'Syrup',
                'Injection',
                'Nebulization',
                'Dressing Item',
                'Consumables',
                'Infusion',
              ],
              selected: 'All',
              onSelect: (t) => picked = t,
            ),
          ),
        ),
      ),
    );

    expect(find.byType(Wrap), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsNothing);
    await tester.tap(find.text('Infusion'));
    expect(picked, 'Infusion');
  });

  test('MasterProformaService.findSameMedicineStrength distinguishes 017 vs 019 and rejects empty dose', () {
    expect(MasterProformaService.findSameMedicineStrength('Chloropheniramine Maleate (CPM)', 'Tablet', '4 mg'), '017');
    expect(MasterProformaService.findSameMedicineStrength('Chloropheniramine Maleate (CPM)', 'Tablet', '5 mg'), '019');
    expect(MasterProformaService.findSameMedicineStrength('Chloropheniramine Maleate (CPM)', 'Tablet', ''), isNull);
  });

  test('StockReader.batches filters out non-proforma stock while keeping proforma stock', () async {
    final pool = StockPool.of('karachi', 'haji_camp')!;

    await StockActions.addBatch(
      pool,
      'proforma-017',
      {
        'name': 'Chloropheniramine Maleate (CPM)',
        'formula': 'Chloropheniramine Maleate (CPM)',
        'type': 'Tablet',
        'dose': '4 mg',
        'barcode': '017',
        'rollNo': '017',
        'isProforma': true,
      },
      initialQty: 50,
    );

    await StockActions.addBatch(
      pool,
      'non-proforma-custom',
      {
        'name': 'Local Custom Tonic',
        'type': 'Syrup',
        'dose': '100 ml',
        'isCustomized': true,
      },
      initialQty: 12,
    );

    final live = StockReader.batches(pool);
    expect(live.map((b) => b['medicineId']), ['proforma-017']);

    final withDeleted = StockReader.batches(pool, includeDeleted: true);
    expect(withDeleted.length, 2);
  });

  test('BatchMerge.applyRequest merges batches even when approving PC starts with empty pool', () async {
    final pool = StockPool.of('karachi', 'haji_camp')!;
    final req = {
      'requestId': 'req_merge_1',
      'reason': 'duplicate batch',
      'merge': {
        'pool': pool.key,
        'fromId': 'b_from',
        'intoId': 'b_into',
        'expiry': '01-12-2027',
      },
      'items': [
        {
          'medicineId': 'b_from',
          'name': 'Paracetamol (Panadol)',
          'type': 'Tablet',
          'dose': '500 mg',
          'barcode': '064',
          'expiryDate': '01-12-2027',
          'quantity': 15,
          'mergeRole': 'goes',
        },
        {
          'medicineId': 'b_into',
          'name': 'Paracetamol (Panadol)',
          'type': 'Tablet',
          'dose': '500 mg',
          'barcode': '064',
          'expiryDate': '01-12-2027',
          'quantity': 25,
          'mergeRole': 'stays',
        },
      ],
    };

    final moved = await BatchMerge.applyRequest(req, approvedBy: 'Doctor');
    expect(moved, 15);
    expect(StockLedger.item(pool.key, 'b_from')?['deleted'], isTrue);
    expect(StockReader.qty(StockLedger.item(pool.key, 'b_into')!), 40);
  });

  test('StockDeleteArchive.deleteBatch marks batch deleted with deleteInfo', () async {
    final pool = StockPool.of('karachi', 'haji_camp')!;
    await StockActions.addBatch(
      pool,
      'del-017',
      {
        'name': 'Chloropheniramine Maleate (CPM)',
        'type': 'Tablet',
        'dose': '4 mg',
        'barcode': '017',
      },
      initialQty: 10,
    );

    await StockDeleteArchive.deleteBatch(
      pool,
      'del-017',
      requestId: 'req_del_1',
      reason: 'duplicate',
      fate: 'damaged',
      approvedBy: 'Doctor',
    );

    final after = StockLedger.item(pool.key, 'del-017');
    expect(after?['deleted'], isTrue);
    expect(after?['deleteInfo']?['reason'], 'duplicate');
  });

  test('StockEmptyDuplicates retires null-- leftover record beside real batch', () {
    final pool = StockPool.of('gujrat', null)!;
    final toRetire = StockEmptyDuplicates.pick([
      {
        'pool': pool.key,
        'medicineId': 'proforma-017',
        'name': 'Chloropheniramine Maleate (CPM)',
        'type': 'Tablet',
        'dose': '4 mg',
        'barcode': '017',
        'quantity': 30,
      },
      {
        'pool': pool.key,
        'medicineId': 'null--cpm-5-mg',
        'name': 'Chloropheniramine Maleate (CPM)',
        'type': 'Tablet',
        'dose': '5 mg',
        'barcode': 't7',
        'quantity': 0,
      },
    ]);

    expect(toRetire.length, 1);
    expect(toRetire.first.record['medicineId'], 'null--cpm-5-mg');
  });
}
