// Blocks the app when its core data files are held by another copy of GMWF on this PC
// (Hive "lock failed … another process has locked a portion of the file"). Running with
// tokens / prescriptions / queue / stock boxes closed lost data silently (Haji Camp PCs).
import 'package:gmwf/utils/quiet_log.dart';
import 'dart:io';

import 'package:bitsdojo_window/bitsdojo_window.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../services/local_storage_service.dart';
import '../theme/theme_cache.dart';

class CoreStorageLockGate extends StatelessWidget {
  const CoreStorageLockGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: LocalStorageService.coreLockRevision,
      builder: (context, locked, _) {
        if (locked == 0) return child;
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeCache.forChoice(GThemeChoice.gmwf, dark: false),
          home: const _CoreStorageLockedScreen(),
        );
      },
    );
  }
}

class _CoreStorageLockedScreen extends StatefulWidget {
  const _CoreStorageLockedScreen();

  @override
  State<_CoreStorageLockedScreen> createState() => _CoreStorageLockedScreenState();
}

class _CoreStorageLockedScreenState extends State<_CoreStorageLockedScreen> {
  bool _busy = false;
  bool _stillLocked = false;

  @override
  void initState() {
    super.initState();
    // The window starts hidden (BDW_HIDE_ON_STARTUP) and MyApp reveals it on its first
    // frame; when this screen comes first, MyApp never paints, so reveal it here.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
        try {
          appWindow.show();
        } catch (e, st) { logQuiet(e, st, 'core_storage_lock_gate#1'); }
      }
    });
  }

  Future<void> _retry() async {
    setState(() {
      _busy = true;
      _stillLocked = false;
    });
    final ok = await LocalStorageService.retryLockedCoreBoxes();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _stillLocked = !ok;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Scaffold(
      backgroundColor: c.surface,
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Container(
            margin: const EdgeInsets.all(24),
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(
              color: c.surfaceRaised,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: c.border),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.lock_clock_rounded, size: 40, color: c.warning),
                const SizedBox(height: 16),
                Text('GMWF is already open', style: GText.h3(c.textPrimary)),
                const SizedBox(height: 10),
                Text(
                  'GMWF is already open or still closing on this PC. '
                  'Close the other window, wait 10 seconds, then press Retry.',
                  style: GText.body1(c.textSecondary),
                ),
                if (_stillLocked) ...[
                  const SizedBox(height: 12),
                  Text('Still in use by the other copy. Wait a little longer and try again.',
                      style: GText.body2(c.warning)),
                ],
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: _busy ? null : () => exit(0),
                      child: const Text('Close'),
                    ),
                    const SizedBox(width: 12),
                    FilledButton(
                      onPressed: _busy ? null : _retry,
                      child: _busy
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Text('Retry'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
