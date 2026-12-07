// test/add_medicine_page_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/pages/dispensary/dispensar/add_medicine_page.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/master_proforma_service.dart';
import 'package:gmwf/services/stock/stock_ledger.dart';
import 'package:gmwf/services/stock/stock_pool.dart';
import 'package:gmwf/services/stock/stock_reader.dart';
import 'package:gmwf/services/sync_service.dart';

void main() {
  late Directory tempDir;

  setUpAll(() async {
    SyncService.suppressUploadsForTests = true; // no upload passes (and their timers) in tests
    tempDir = await Directory.systemTemp.createTemp('hive_add_med_page_test');
    Hive.init(tempDir.path);
    await Hive.openBox('app_settings');
    await Hive.openBox('app_flags');
    await Hive.openBox(LocalStorageService.syncBox);
    await Hive.openBox(LocalStorageService.auditLogsBox);
    await Hive.openBox(LocalStorageService.stockBox);
    await Hive.openBox(StockLedger.movesBoxName);
    await Hive.openBox(MasterProformaService.boxName);
    StockLedger.resetCache();

    await Hive.box('app_settings').put('user_data', {
      'uid': 'disp-test-1',
      'username': 'Tester Dispenser',
      'role': 'dispenser',
    });
    await MasterProformaService.seedDefaultProformaIfEmpty();
  });

  // No Hive.close(): it waits on the screen's box listeners and never returns (the test
  // used to hang here). The temp folder is removed at the end.
  tearDownAll(() async {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  Widget wrap(Widget child) {
    return MaterialApp(
      theme: ThemeData.light().copyWith(
        extensions: const [GComfortColors.light],
      ),
      home: child,
    );
  }

  testWidgets('Guided flow: hidden list until typed, scanner Enter, quick-add, no-expiry note, stock & log write',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrap(const AddMedicinePage(
      branchId: 'gujrat',
      isDispenser: true,
      isAdmin: false,
      isEmbedded: true,
    )));
    await tester.pumpAndSettle();

    // Opens in Guided mode by default; the full list shows at once (like Update Stock).
    expect(find.text('Guided'), findsWidgets);
    expect(find.text('Express'), findsWidgets);
    expect(find.text('Step 1: Find the medicine'), findsOneWidget);

    // Search for something non-existent: Dispenser must NOT see "Register new medicine".
    final searchField = find.byType(TextField).first;
    await tester.enterText(searchField, 'zzznonexistent999');
    await tester.pumpAndSettle();
    expect(find.text('No medicine found for "zzznonexistent999"'), findsOneWidget);
    expect(find.text('Register new medicine'), findsNothing);

    // Scan exact barcode '079' (Metronidazole / Flagyl 200 mg) and press Enter -> opens Step 2 immediately.
    await tester.enterText(searchField, '079');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    // Now on Step 2: quantity starts blank, amber no-expiry note is visible, button disabled.
    expect(find.text('Quantity to add (optional)'), findsOneWidget);
    // (2026-12-07) This medicine has no batch here, so the stock opens a NEW batch: an
    // expiry month is required and the add button stays off until one is chosen.
    expect(find.text('Choose the expiry month. A new batch cannot be added without one.'), findsOneWidget);
    expect(find.text('Enter quantity or expiry date'), findsOneWidget);

    // Tap +100 quick-add chip -> live calculation; still no expiry, so the add is refused.
    await tester.tap(find.text('+100'));
    await tester.pumpAndSettle();
    expect(find.text('Stock after adding: 0 + 100 = 100'), findsOneWidget);
    expect(find.text('Add 100 to Stock (no expiry)'), findsNothing);
    expect(find.text('Choose the expiry month first'), findsOneWidget);
    expect(find.text('Choose the expiry month first. A new batch cannot be added without one.'), findsOneWidget);
    await tester.ensureVisible(find.text('Choose the expiry month first'));
    await tester.tap(find.text('Choose the expiry month first'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 300));
    expect(StockReader.batches(StockPool.of('gujrat', null)!), isEmpty);

    // Pick "1 year" expiry chip -> button label becomes "Add 100 to Stock".
    await tester.tap(find.text('1 year'));
    await tester.pumpAndSettle();
    expect(find.text('Add 100 to Stock'), findsOneWidget);

    // Clearing quantity while expiry is set -> button label becomes "Save Expiry Date".
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('Save Expiry Date'), findsOneWidget);

    // Re-add +50 and submit to stock.
    await tester.tap(find.text('+50'));
    await tester.pumpAndSettle();
    expect(find.text('Add 50 to Stock'), findsOneWidget);

    await tester.ensureVisible(find.text('Add 50 to Stock'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add 50 to Stock'));
    // The save writes Hive for real: let it finish outside the fake clock.
    for (var i = 0; i < 40 && find.text('Added to Stock!').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(milliseconds: 500)); // spinner never settles
    }

    // Step 3 Done screen shows new stock count.
    expect(find.text('Added to Stock!'), findsOneWidget);
    expect(find.text('New stock: 50'), findsOneWidget);

    // Verify existing StockLedger + audit_logs + sync_box received the exact writes.
    final pool = StockPool.of('gujrat', null)!;
    final batches = StockReader.batches(pool);
    expect(batches.length, 1);
    expect(StockReader.qty(batches.first), 50.0);

    final logs = LocalStorageService.getLocalInventoryLogs(branchId: 'gujrat');
    expect(logs.length, 1);
    expect(logs.first['action'], 'add_from_proforma');
    expect(logs.first['quantityAdded'], 50);

    final syncBox = Hive.box(LocalStorageService.syncBox);
    expect(
      syncBox.values.where((v) => v is Map && v['type'] == 'save_inventory_log').length,
      1,
    );

    // Returning via "Add another medicine" displays "Added in this session (1)".
    await tester.tap(find.text('Add another medicine'));
    await tester.pumpAndSettle();
    expect(find.text('Added in this session (1)'), findsOneWidget);

    // Let the toast / background timers started by the save run out before the test ends.
    // Real-time waits in between let any Hive write those timers start finish, or the next
    // test's Hive writes wait on it.
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(seconds: 3));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    }
    await tester.pump();
  });
}
