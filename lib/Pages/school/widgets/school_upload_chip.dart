// lib/pages/school/widgets/school_upload_chip.dart
//
// Where a School record is: uploaded, on this PC waiting to upload, or waiting
// for the cloud's daily limit (user, 2026-12-09: "it is not saving the data or
// not uploading properly" — the screens never said which). The app's shared
// SyncStateChip, fed with the stored School record (read through SchoolStore,
// key-indexed, values read live).

import 'package:flutter/widgets.dart';
import 'package:gmwf/widgets/sync_state_chip.dart';

import '../core/school_store.dart';

class SchoolUploadChip extends StatelessWidget {
  const SchoolUploadChip(this.collection, this.branchId, this.id, {super.key, this.dense = true});

  final SchoolCollection collection;
  final String branchId;
  final String id;

  /// Short words for table cells.
  final bool dense;

  @override
  Widget build(BuildContext context) =>
      SyncStateChip.forRecord(SchoolStore.get(collection, branchId, id), dense: dense);
}

/// The upload state of a whole day document (attendance), for a toolbar.
class SchoolDayUploadChip extends StatelessWidget {
  const SchoolDayUploadChip(this.record, {super.key});
  final Map<String, dynamic>? record;

  @override
  Widget build(BuildContext context) => SyncStateChip.forRecord(record, dense: true);
}
