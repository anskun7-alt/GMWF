// lib/pages/settings/biometric_device_manager_page.dart
//
// Entry point kept for the five places that open it (attendance tab, employees tab,
// settings, server dashboard). Since the redesign of 2026-12-01 the page itself is
// pages/settings/biometric/biometric_devices_page.dart (Office ERP kit); the old
// 3,100-line card page was replaced (see git history before 2026-12-01).

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../home/home_module_host.dart';
import 'biometric/biometric_devices_page.dart';

class BiometricDeviceManagerPage extends StatelessWidget {
  final String branchId;
  final VoidCallback? onBack;
  final String? currentUserRole;
  final bool isEmbedded;
  final int initialTab;

  /// Page picked by the host (server sidebar); the page then hides its own tabs.
  final int? tab;
  final ValueChanged<int>? onTabChanged;

  const BiometricDeviceManagerPage({
    super.key,
    this.branchId = '',
    this.onBack,
    this.currentUserRole,
    this.isEmbedded = false,
    this.initialTab = 0,
    this.tab,
    this.onTabChanged,
  });

  @override
  Widget build(BuildContext context) {
    final page = BiometricDevicesPage(
      branchId: branchId,
      currentUserRole: currentUserRole,
      onBack: isEmbedded ? null : onBack,
      initialTab: initialTab,
      tab: tab,
      onTabChanged: onTabChanged,
    );
    if (isEmbedded || HomeModuleHost.isModuleRoot(context)) return page;
    return Scaffold(backgroundColor: context.comfort.background, body: SafeArea(child: page));
  }
}
