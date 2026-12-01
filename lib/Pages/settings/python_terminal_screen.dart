// lib/pages/settings/python_terminal_screen.dart
//
// "Python Sync Engine" entry (server dashboard, settings). Since the biometric redesign of
// 2026-12-01 it opens the Biometric devices page on its Engine tab: engine status, Python
// check, per-device results and the log. The old free-form terminal (script picker,
// config.json, stdin box) was removed with it.

import 'package:flutter/material.dart';

import 'biometric_device_manager_page.dart';

class PythonTerminalScreen extends StatelessWidget {
  final VoidCallback? onBack;
  final bool isEmbedded;

  const PythonTerminalScreen({super.key, this.onBack, this.isEmbedded = false});

  @override
  Widget build(BuildContext context) {
    return BiometricDeviceManagerPage(onBack: onBack, isEmbedded: isEmbedded, initialTab: 4);
  }
}
