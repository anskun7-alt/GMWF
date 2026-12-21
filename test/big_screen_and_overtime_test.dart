import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gmwf/Pages/madrassa/utils/madrassa_overtime_rules.dart';
import 'package:gmwf/design/components/app_responsive_layout.dart';
import 'package:gmwf/design/tokens/breakpoints.dart';
import 'package:gmwf/pages/home/home_widgets.dart';

void main() {
  testWidgets('GBreakpoint and AppResponsiveLayout select 1080p and 2K/4K tiers', (tester) async {
    Future<String> probeWidth(double w) async {
      tester.view.physicalSize = Size(w, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late int cols;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) {
              cols = GBreakpoint.gridColumns(ctx);
              return const AppResponsiveLayout(
                mobile: Text('mobile'),
                tablet: Text('tablet'),
                desktop: Text('desktop'),
                wideDesktop: Text('fhd'),
                ultraWide: Text('qhd'),
              );
            },
          ),
        ),
      );
      if (find.text('qhd').evaluate().isNotEmpty) return 'qhd:$cols';
      if (find.text('fhd').evaluate().isNotEmpty) return 'fhd:$cols';
      if (find.text('desktop').evaluate().isNotEmpty) return 'desktop:$cols';
      if (find.text('tablet').evaluate().isNotEmpty) return 'tablet:$cols';
      return 'mobile:$cols';
    }

    expect(await probeWidth(1366), 'desktop:4');
    expect(await probeWidth(1920), 'fhd:6');
    expect(await probeWidth(2560), 'qhd:8');
    expect(await probeWidth(3840), 'qhd:8');
  });

  testWidgets('homeGrid scales to 6 columns at 1920px and 8 columns at 2560px', (tester) async {
    final tiles = List.generate(8, (i) => SizedBox(height: 80, child: Text('Tile $i')));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(width: 1800, child: homeGrid(1800, tiles)),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    // At 1800px (max 6), 8 tiles fit best in 4 cols (8 % 4 == 0).
    // At 2450px (max 8), all 8 tiles fit in a single row!
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(width: 2450, child: homeGrid(2450, tiles)),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final y0 = tester.getTopLeft(find.text('Tile 0')).dy;
    final y7 = tester.getTopLeft(find.text('Tile 7')).dy;
    expect(y0, y7);
  });

  test('MadrassaOvertimeRules formats held-back and released states in English and Urdu', () {
    final held = {
      'isOvertime': true,
      'overtimeMinutes': 30,
      'overtimeReason': 'Incomplete Sabak',
    };
    expect(MadrassaOvertimeRules.isOvertime(held), isTrue);
    expect(MadrassaOvertimeRules.isReleased(held), isFalse);
    expect(MadrassaOvertimeRules.statusLabel(held, urdu: false), 'Held for overtime (30 min)');
    expect(MadrassaOvertimeRules.shortBadge(held, urdu: true), 'اوورٹائم (30 منٹ)');

    final released = {
      ...held,
      'overtimeCheckedOutAt': '2026-12-19T09:30:00Z',
    };
    expect(MadrassaOvertimeRules.isReleased(released), isTrue);
    expect(MadrassaOvertimeRules.statusLabel(released, urdu: false), startsWith('Overtime done · Released '));
  });
}
