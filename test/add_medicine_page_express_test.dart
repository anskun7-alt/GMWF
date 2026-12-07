// test/add_medicine_page_express_test.dart
// Express flow of Add Medicine. In its own file: after the Guided test (same Hive instance)
// a leftover Hive write lock made this test wait for ever.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/pages/dispensary/dispensar/add_medicine_page.dart';
import 'package:gmwf/services/add_medicine_mode_service.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/master_proforma_service.dart';
import 'package:gmwf/services/stock/stock_ledger.dart';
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

  // Tapping Guided / Express saves the preferred mode in Hive. Let that real write finish
  // outside the fake test clock, or it blocks later Hive writes (the test hung here).
  Future<void> tapMode(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).first);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
  }

  Widget wrap(Widget child) {
    return MaterialApp(
      theme: ThemeData.light().copyWith(
        extensions: const [GComfortColors.light],
      ),
      home: child,
    );
  }

  testWidgets('Express flow: scanner adds & clears, preserves list across mode switch, full list toggle, admin register',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1100);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.runAsync(() => Hive.box('app_settings').put('user_data', {
      'uid': 'admin-test-1',
      'username': 'HQ Admin',
      'role': 'hq manager',
    }));

    await tester.pumpWidget(wrap(const AddMedicinePage(
      branchId: 'gujrat',
      isDispenser: false,
      isAdmin: true,
      isEmbedded: true,
    )));
    await tester.pumpAndSettle();

    // Admin sees "Register new medicine" on empty search.
    await tester.enterText(find.byType(TextField).first, 'zzznonexistent999');
    await tester.pumpAndSettle();
    expect(find.text('Register new medicine'), findsOneWidget);

    // Switch to Express via top segmented switch -> saves preferred mode immediately.
    await tapMode(tester, 'Express');
    expect(AddMedicineModeService.getPreferredMode(), AddMedicineMode.express);
    expect(find.text('Your list (0)'), findsOneWidget);

    // Scan barcode '079' + Enter -> adds to "Your list (1)" and clears search box.
    final expressSearch = find.byType(TextField).first;
    await tester.enterText(expressSearch, '079');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('Your list (1)'), findsOneWidget);
    expect((tester.widget<TextField>(expressSearch)).controller!.text, isEmpty);

    // Switch to Guided and back to Express -> picked item in Express is preserved!
    await tapMode(tester, 'Guided');
    await tapMode(tester, 'Express');
    expect(find.text('Your list (1)'), findsOneWidget);

    // Type filter pills are always shown (full list open by default).
    expect(find.text('Tablet'), findsWidgets);
    expect(find.text('Syrup'), findsWidgets);
    expect(find.text('Consumables'), findsWidgets);
  });
}
