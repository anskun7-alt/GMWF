import 'package:flutter/foundation.dart';
import 'package:gmwf/utils/quiet_log.dart';

/// Disposes controllers that belong to a dialog / sheet once its closing animation is over.
///
/// `await showDialog(...)` returns as soon as the dialog is popped, but the dialog is still
/// on screen for its closing animation and its text fields still listen to their
/// controllers. Disposing them right away made that last frame throw ("A
/// TextEditingController was used after being disposed"), and the error screen replaced the
/// whole page with "Safe Mode Activated" (2026-12-11: the password check on the user page,
/// patient file and branches). Always use this instead of `ctrl.dispose()` after a dialog.
void disposeAfterClose(Iterable<ChangeNotifier?> notifiers) {
  final list = [for (final n in notifiers) if (n != null) n];
  if (list.isEmpty) return;
  // Dialog / sheet closing animations are 150–300 ms; wait well past them.
  Future<void>.delayed(const Duration(milliseconds: 800), () {
    for (final n in list) {
      try {
        n.dispose();
      } catch (e, st) {
        logQuiet(e, st, 'dispose_after_close');
      }
    }
  });
}
