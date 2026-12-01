// lib/pages/settings/biometric/biometric_setup_guide.dart
//
// How to install and connect a ZKTeco device (redesign 2026-12-01). One way only:
// the branch PC reads the device on port 4370 (decision D2). Same steps as
// docs/ZKTECO_CONNECTION_GUIDE.md.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../../services/biometric/biometric_engine.dart';
import '../../../widgets/erp/office_erp.dart';

class BiometricSetupGuide extends StatelessWidget {
  const BiometricSetupGuide({super.key});

  static const _steps = <(String, String, List<String>)>[
    (
      'Put the device on the branch network',
      'Use a network cable to the same router / switch as the branch server PC (Wi-Fi works on Wi-Fi models but a cable is more reliable).',
      ['Mount it at the door, out of rain and direct sun.', 'Keep it powered from a UPS if the branch has one.'],
    ),
    (
      'Give the device a fixed IP',
      'On the device: M/OK → Comm. → Ethernet.',
      [
        'IP address: one free address on the PC\'s network, e.g. 192.168.1.201 (use .201, .202 … for devices).',
        'Subnet mask: 255.255.255.0 · Gateway: the router, e.g. 192.168.1.1.',
        'DHCP: Off (so the address never changes).',
        'Ask the router admin to reserve that address if possible.',
      ],
    ),
    (
      'Check the connection settings',
      'On the device: M/OK → Comm. → PC Connection.',
      [
        'Port: 4370.',
        'Comm Key: 0 (if you set another number, enter the same one in the app).',
        'Cloud Server / ADMS: not needed — leave it off.',
      ],
    ),
    (
      'Make sure the branch server PC is ready',
      'The GMWF installer adds the firewall rule and the reader (Python) automatically.',
      [
        'Open Biometric devices → Engine: Python and the device library must show "Installed".',
        'Open the Sync tab: this PC must say it reads the branch devices (normally automatic on the server PC).',
      ],
    ),
    (
      'Add the device in the app',
      'Biometric devices → Add device.',
      [
        '1. Find: press "Find devices on this network", pick its IP.',
        '2. Test: the app connects and shows the model, serial number and clock.',
        '3. Place: choose the branch, the camp (if the branch has camps), what it is used for, and a clear name.',
        'The same device can only be added once (same serial number).',
      ],
    ),
    (
      'Give people PINs and add fingerprints',
      'Biometric devices → PINs.',
      [
        'Give everyone a PIN ("Give PINs to everyone without one", or type one).',
        'On the device: M/OK → User Mgt → New User → User ID = their PIN → Enroll FP (3 presses).',
        'Unknown PINs that punch are listed at the top of the PINs tab — link them to the right person.',
      ],
    ),
    (
      'Check it works',
      'Punch once, then look at the Punches tab within 2 minutes.',
      [
        'Devices tab: status "Online", last punch "Just now".',
        'If it says "No reply": check the cable, the IP, and that the PC and device are on the same network.',
        'The device clock is set to the PC time automatically when it is more than 2 minutes off.',
      ],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return SingleChildScrollView(
      child: OfficeErpCard(
        expand: false,
        title: 'Install and connect a ZKTeco device',
        subtitle: 'One way only: the branch PC reads the device over the network on port 4370. '
            'Punches are sent to the cloud by the app. Nothing is cleared from the device.',
        child: Padding(
          padding: const EdgeInsets.all(Gsp.sp4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (i, s) in _steps.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: Gsp.sp4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  CircleAvatar(radius: 14, backgroundColor: c.brand, child: Text('${i + 1}', style: GText.label(c.onBrand))),
                  const SizedBox(width: Gsp.sp3),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(s.$1, style: GText.body1Bold(c.textPrimary)),
                      const SizedBox(height: 2),
                      Text(s.$2, style: GText.body2(c.textSecondary)),
                      const SizedBox(height: Gsp.sp1),
                      for (final b in s.$3)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('•  ', style: GText.body2(c.textMuted)),
                            Expanded(child: Text(b, style: GText.body2(c.textPrimary))),
                          ]),
                        ),
                    ]),
                  ),
                ]),
              ),
            Divider(color: c.border),
            const SizedBox(height: Gsp.sp2),
            Text('Files on the reader PC: ${BiometricEngine.exchangeDir}', style: GText.caption(c.textMuted)),
          ]),
        ),
      ),
    );
  }
}
