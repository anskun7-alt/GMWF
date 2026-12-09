// lib/pages/settings/biometric/biometric_setup_guide.dart
//
// How to install and connect a ZKTeco device (redesign 2026-12-01). One way only:
// the branch PC reads the device on port 4370 (decision D2). Same steps as
// docs/ZKTECO_CONNECTION_GUIDE.md.
//
// 2026-12-09 (user: "the setup guide needs visuals"): every step has a small picture drawn
// from the theme (no image files, no fixed colours): the cable path, the machine's own
// screen with the values to type, the app button to press, the punch that turns green.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../../services/biometric/biometric_engine.dart';
import '../../../widgets/erp/office_erp.dart';

class BiometricSetupGuide extends StatelessWidget {
  const BiometricSetupGuide({super.key});

  static final _steps = <(String, String, List<String>, Widget)>[
    (
      'Put the machine on the branch network',
      'A network cable from the machine to the same router / switch as the branch server PC.',
      ['Mount it at the door, out of rain and direct sun.', 'Power it from a UPS if the branch has one.'],
      const _Path(nodes: [(GIcons.fingerprint, 'Machine'), (GIcons.network, 'Router'), (GIcons.desktop, 'Server PC')]),
    ),
    (
      'Give the machine a fixed address',
      'On the machine: M/OK → Comm. → Ethernet.',
      [
        'IP address: a free one on the PC\'s network, e.g. 192.168.1.201 (.201, .202 … for machines).',
        'Subnet mask 255.255.255.0 · Gateway = the router, e.g. 192.168.1.1.',
        'DHCP: Off, so the address never changes.',
      ],
      const _DeviceScreen(title: 'Ethernet', rows: [('IP Address', '192.168.1.201'), ('Subnet', '255.255.255.0'), ('Gateway', '192.168.1.1'), ('DHCP', 'OFF')]),
    ),
    (
      'Check the connection settings',
      'On the machine: M/OK → Comm. → PC Connection.',
      ['Port: 4370.', 'Comm Key: 0 (another number must also be typed in the app).', 'Cloud Server / ADMS: leave it off.'],
      const _DeviceScreen(title: 'PC Connection', rows: [('Port', '4370'), ('Comm Key', '0'), ('ADMS', 'OFF')]),
    ),
    (
      'Make sure the server PC is ready',
      'The GMWF installer adds the firewall rule and the reader service by itself.',
      ['Reader service must say "Working".', 'Sending must say this PC reads the branch machines (automatic on the server PC).'],
      const _AppStatus(icon: GIcons.checkCircle, text: 'Working — reading 1 machine', good: true),
    ),
    (
      'Add the machine in the app',
      'Attendance devices → Add device.',
      [
        '1. Find: press "Find devices on this network" and pick its address.',
        '2. Test: the app shows the model, serial number and clock.',
        '3. Place: choose branch, camp (if any), what it is for, and a clear name.',
        'One machine can only be added once (same serial number).',
      ],
      const _AppButton(icon: GIcons.add, text: 'Add device'),
    ),
    (
      'Give people PINs and add fingerprints',
      'Attendance devices → PINs.',
      [
        'Give everyone a PIN ("Give PINs to everyone without one", or type one).',
        'On the machine: M/OK → User Mgt → New User → User ID = their PIN → Enroll FP (press 3 times).',
        'Unknown PINs that punch are listed at the top of PINs: link them to the right person.',
      ],
      const _Path(nodes: [(GIcons.employee, 'Person'), (GIcons.qr, 'PIN 1024'), (GIcons.fingerprint, 'Finger × 3')]),
    ),
    (
      'Check it works',
      'Punch once, then look at Punches within 2 minutes.',
      [
        'Devices: status "Online", last punch "Just now".',
        '"No reply": check the cable, the address, and that PC and machine are on the same network.',
        'The machine clock is set to the PC time by itself when it is more than 2 minutes off.',
      ],
      const _AppStatus(icon: GIcons.fingerprint, text: 'Online · last punch just now', good: true),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return ListView(
      padding: EdgeInsets.zero,
      children: [
        Text('Install and connect a fingerprint machine', style: GText.h3(c.textPrimary)),
        const SizedBox(height: Gsp.sp1),
        Text('The branch server PC reads the machine over the network. Punches are sent on by the app. Nothing is ever cleared from the machine.',
            style: GText.body2(c.textSecondary)),
        const SizedBox(height: Gsp.sp4),
        for (final (i, s) in _steps.indexed) ...[
          _StepCard(number: i + 1, title: s.$1, lead: s.$2, points: s.$3, picture: s.$4),
          const SizedBox(height: Gsp.sp3),
        ],
        Text('Files on the reader PC: ${BiometricEngine.exchangeDir}', style: GText.caption(c.textMuted)),
      ],
    );
  }
}

class _StepCard extends StatelessWidget {
  const _StepCard({required this.number, required this.title, required this.lead, required this.points, required this.picture});
  final int number;
  final String title;
  final String lead;
  final List<String> points;
  final Widget picture;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final text = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Container(
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: c.brand, shape: BoxShape.circle),
          child: Text('$number', style: GText.label(c.onBrand)),
        ),
        const SizedBox(width: Gsp.sp3),
        Expanded(child: Text(title, style: GText.body1Bold(c.textPrimary))),
      ]),
      const SizedBox(height: Gsp.sp2),
      Text(lead, style: GText.body2Bold(c.textSecondary)),
      const SizedBox(height: Gsp.sp1),
      for (final p in points)
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 7, right: Gsp.sp2),
              child: Container(width: 5, height: 5, decoration: BoxDecoration(color: c.brand, shape: BoxShape.circle)),
            ),
            Expanded(child: Text(p, style: GText.body2(c.textPrimary))),
          ]),
        ),
    ]);
    final pic = Container(
      width: 300,
      height: 170,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: Gr.card, border: Border.all(color: c.border)),
      child: picture,
    );
    return OfficeErpCard(
      expand: false,
      padding: const EdgeInsets.all(Gsp.sp4),
      child: LayoutBuilder(builder: (context, box) {
        if (box.maxWidth < 640) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [text, const SizedBox(height: Gsp.sp3), Center(child: pic)]);
        }
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          pic,
          const SizedBox(width: Gsp.sp5),
          Expanded(child: text),
        ]);
      }),
    );
  }
}

/// Icons joined by arrows: what connects to what.
class _Path extends StatelessWidget {
  const _Path({required this.nodes});
  final List<(IconData, String)> nodes;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      for (final (i, (icon, label)) in nodes.indexed) ...[
        if (i > 0)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Row(children: [
                Expanded(child: Container(height: 2, color: c.brand.withValues(alpha: 0.5))),
                Icon(GIcons.chevronRight, size: 16, color: c.brand),
              ]),
            ),
          ),
        Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(color: c.surface, borderRadius: Gr.input, border: Border.all(color: c.brand.withValues(alpha: 0.5), width: 1.5)),
            child: Icon(icon, color: c.brand, size: 26),
          ),
          const SizedBox(height: Gsp.sp1),
          Text(label, style: GText.caption(c.textSecondary)),
        ]),
      ],
    ]);
  }
}

/// The machine's own small screen, with the values to type.
class _DeviceScreen extends StatelessWidget {
  const _DeviceScreen({required this.title, required this.rows});
  final String title;
  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      width: 230,
      padding: const EdgeInsets.all(Gsp.sp2),
      decoration: BoxDecoration(color: c.textPrimary, borderRadius: Gr.input),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: Gsp.sp1),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(4)),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title, style: GText.caption(c.brand).copyWith(fontWeight: FontWeight.w700)),
          Divider(height: 8, color: c.border),
          for (final (k, v) in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Row(children: [
                Expanded(child: Text(k, style: GFonts.mono(size: 11, color: c.textSecondary))),
                Text(v, style: GFonts.mono(size: 11, color: c.textPrimary).copyWith(fontWeight: FontWeight.w700)),
              ]),
            ),
        ]),
      ),
    );
  }
}

/// The app button to press.
class _AppButton extends StatelessWidget {
  const _AppButton({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    // The button with a soft ring around it: "press this one".
    return Container(
      padding: const EdgeInsets.all(Gsp.sp2),
      decoration: BoxDecoration(borderRadius: Gr.card, border: Border.all(color: c.brand.withValues(alpha: 0.4), width: 2)),
      child: IgnorePointer(child: FilledButton.icon(onPressed: () {}, icon: Icon(icon, size: 16), label: Text(text))),
    );
  }
}

/// A status line as the app shows it.
class _AppStatus extends StatelessWidget {
  const _AppStatus({required this.icon, required this.text, required this.good});
  final IconData icon;
  final String text;
  final bool good;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final tone = good ? c.success : c.danger;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp3),
      decoration: BoxDecoration(color: c.surface, borderRadius: Gr.input, border: Border.all(color: tone.withValues(alpha: 0.5))),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(color: tone.withValues(alpha: 0.14), shape: BoxShape.circle),
          child: Icon(icon, size: 18, color: tone),
        ),
        const SizedBox(width: Gsp.sp2),
        Flexible(child: Text(text, style: GText.body2Bold(c.textPrimary))),
      ]),
    );
  }
}
