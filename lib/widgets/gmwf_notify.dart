// lib/widgets/gmwf_notify.dart
//
// One way to tell the user what just happened (on top of AppToast, always with an
// explicit kind — never guessed from a colour). Every message has the same shape:
//
//   what happened  →  where it is now  →  what to do next
//
//   GmwfNotify.saved(context, 'Patient', uploaded: false);
//       "Patient saved" · "Saved on this PC. It will upload when the internet is back."
//   GmwfNotify.failed(context, 'Could not save the payment',
//       why: 'The month is closed.', next: 'Ask the Principal to reopen it.');
//   GmwfNotify.done(context, 'Token issued', detail: 'Waiting for the doctor.');
//   GmwfNotify.info(context, 'Nothing to export', detail: 'The list is empty.');
//   GmwfNotify.warn(context, 'No phone number', next: 'Add one to send on WhatsApp.');
//
// [context] may be null (after an await): the toast host sits above every route.

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../design/components/app_toast.dart';

class GmwfNotify {
  GmwfNotify._();

  /// "this PC" on desktop / web, "this device" on phones and tablets.
  static String get here {
    if (kIsWeb) return 'this device';
    return switch (defaultTargetPlatform) {
      TargetPlatform.android || TargetPlatform.iOS || TargetPlatform.fuchsia => 'this device',
      _ => 'this PC',
    };
  }

  /// The words of a "saved" message. [uploaded]: true = already in the cloud,
  /// false = waiting on this PC, null = say nothing about it.
  @visibleForTesting
  static ({String title, String? message}) savedText(String what, {bool? uploaded, String? next}) {
    final where = switch (uploaded) {
      true => 'Uploaded to the cloud.',
      false => 'Saved on $here. It will upload when the internet is back.',
      null => null,
    };
    return (title: '$what saved', message: _join([where, next]));
  }

  /// The words of a "failed" message.
  @visibleForTesting
  static ({String title, String? message}) failedText(String what, {String? why, String? next}) =>
      (title: what, message: _join([why, next]));

  static String? _join(List<String?> parts) {
    final kept = [
      for (final part in parts)
        if (part != null && part.trim().isNotEmpty) part.trim(),
    ];
    return kept.isEmpty ? null : kept.join(' ');
  }

  /// "[what] saved" + where it is now.
  static Future<void> saved(BuildContext? context, String what,
      {bool? uploaded, String? next, String? actionLabel, VoidCallback? onAction}) {
    final t = savedText(what, uploaded: uploaded, next: next);
    return AppToast.show(
      title: t.title,
      message: t.message,
      kind: GToastKind.success,
      actionLabel: actionLabel,
      onAction: onAction,
    );
  }

  /// [what] says what did not happen ("Could not save the payment"), [why] the
  /// reason in plain words, [next] what the user can do. Stays a little longer.
  static Future<void> failed(BuildContext? context, String what,
      {String? why, String? next, String? actionLabel, VoidCallback? onAction}) {
    final t = failedText(what, why: why, next: next);
    return AppToast.show(
      title: t.title,
      message: t.message,
      kind: GToastKind.error,
      duration: const Duration(seconds: 7),
      actionLabel: actionLabel,
      onAction: onAction,
    );
  }

  /// Something finished that is not a save ("Token issued", "Report ready").
  static Future<void> done(BuildContext? context, String what,
          {String? detail, String? next, String? actionLabel, VoidCallback? onAction}) =>
      AppToast.show(
        title: what,
        message: _join([detail, next]),
        kind: GToastKind.success,
        actionLabel: actionLabel,
        onAction: onAction,
      );

  static Future<void> info(BuildContext? context, String what,
          {String? detail, String? next, String? actionLabel, VoidCallback? onAction}) =>
      AppToast.show(
        title: what,
        message: _join([detail, next]),
        kind: GToastKind.info,
        actionLabel: actionLabel,
        onAction: onAction,
      );

  /// The action went ahead, or was not possible, and the user should know why.
  static Future<void> warn(BuildContext? context, String what,
          {String? detail, String? next, String? actionLabel, VoidCallback? onAction}) =>
      AppToast.show(
        title: what,
        message: _join([detail, next]),
        kind: GToastKind.warning,
        duration: const Duration(seconds: 6),
        actionLabel: actionLabel,
        onAction: onAction,
      );
}
