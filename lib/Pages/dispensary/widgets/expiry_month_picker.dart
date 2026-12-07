// lib/pages/dispensary/widgets/expiry_month_picker.dart
//
// The ONE way a medicine batch's expiry is chosen (user, 2026-12-07: "remove the day picker,
// we only select the month and year"): the app's month picker. The answer is always the
// stored form `01-MM-yyyy` (ExpiryFormat), so no screen can save a day or another format.

import 'package:flutter/material.dart';
import 'package:gmwf/services/stock/expiry_format.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';

/// Opens the month picker for a batch expiry. Returns the stored form (`01-MM-yyyy`), or
/// null when cancelled.
///
/// [futureOnly] true (adding stock, editing a batch): only months AFTER this month can be
/// picked, the same rule the typed fields had. False (correcting a wrongly typed expiry on
/// the Expiry page): any month from 2020.
Future<String?> pickExpiryMonth(
  BuildContext context, {
  Object? current,
  bool futureOnly = true,
  String title = 'Expiry month',
}) async {
  final now = DateTime.now();
  final first = futureOnly ? DateTime(now.year, now.month + 1) : DateTime(2020, 1);
  final picked = await showGmwfMonthPicker(
    context,
    initial: ExpiryFormat.parseMonth(current),
    first: first,
    last: DateTime(now.year + 15, 12),
    title: title,
  );
  return picked == null ? null : ExpiryFormat.toStored(picked);
}
