// lib/services/sync_activity.dart
//
// What the cloud link is doing right now, split into the two things users care about:
//   - Uploading: this PC is sending its changes (the queue count says how many are left).
//   - Downloading: this PC is fetching data (e.g. "patients", "today's tokens").
// A screen that is still empty while a download runs can then say so, instead of looking
// broken ("downloading patients…" rather than a blank list).

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

class SyncActivity {
  SyncActivity._();

  /// True while an upload pass runs.
  static final ValueNotifier<bool> uploading = ValueNotifier<bool>(false);

  /// Downloads in progress: label → started at. Several can run at once.
  static final ValueNotifier<Map<String, DateTime>> downloads =
      ValueNotifier<Map<String, DateTime>>(const {});

  static int _seq = 0;

  static bool get isDownloading => downloads.value.isNotEmpty;

  /// The newest running download in plain words, or null.
  static String? get downloadLabel {
    final m = downloads.value;
    if (m.isEmpty) return null;
    final newest = m.entries.reduce((a, b) => a.value.isAfter(b.value) ? a : b).key;
    return newest.split('#').first;
  }

  /// Marks a download as running; call the returned function when it ends.
  static VoidCallback beginDownload(String what) {
    final id = '$what#${_seq++}';
    final at = DateTime.now();
    _afterBuild(() => downloads.value = {...downloads.value, id: at});
    var ended = false;
    return () {
      if (ended) return;
      ended = true;
      _afterBuild(() => downloads.value = Map<String, DateTime>.from(downloads.value)..remove(id));
    };
  }

  /// Changing the notifier while a frame is being built throws "setState() called during
  /// build" in the listening status pill; such a change waits for the end of the frame.
  static void _afterBuild(VoidCallback change) {
    final binding = SchedulerBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      binding.addPostFrameCallback((_) => change());
    } else {
      change();
    }
  }

  /// Runs [work] while showing "Downloading [what]".
  static Future<T> download<T>(String what, Future<T> Function() work) async {
    final end = beginDownload(what);
    try {
      return await work();
    } finally {
      end();
    }
  }

  @visibleForTesting
  static void resetForTests() {
    uploading.value = false;
    downloads.value = const {};
  }
}
