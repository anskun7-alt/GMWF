// lib/widgets/gmwf_async_view.dart
//
// One way to show something that takes time to load: loading → error → empty → data.
//
// The screen makes the future ONCE (in initState, or again in its own reload
// method) and hands it in. Never write `future: load()` inside build(): every
// rebuild would start the load again.
//
//   late Future<List<Patient>> _patients = _load();          // in the State
//   void _reload() => setState(() => _patients = _load());
//
//   GmwfAsyncView<List<Patient>>(
//     future: _patients,
//     where: 'patients: load list',                           // for the error log
//     loadingMessage: 'Loading patients…',
//     skeleton: (_) => const GmwfTableSkeleton(message: 'Loading patients…'),
//     isEmpty: (list) => list.isEmpty,
//     empty: (_) => const GmwfEmptyState(illustration: GEmptyIllustrationKind.people, title: 'No patients yet'),
//     onRetry: _reload,
//     builder: (context, list) => PatientTable(list),
//   )
//
// When a NEW future is handed in while data is already on screen, the old data
// stays and a small "Updating…" tag shows, instead of the screen going blank.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GComfortColorsContext, GEmptyIllustrationKind, GIcons, GText, Gsp;

import '../utils/quiet_log.dart';
import 'gmwf_dialog.dart' show GmwfPrimaryButton;
import 'gmwf_empty_state.dart';
import 'gmwf_loading.dart';

class GmwfAsyncView<T> extends StatefulWidget {
  const GmwfAsyncView({
    super.key,
    required this.future,
    required this.builder,
    required this.loadingMessage,
    required this.where,
    this.loadingDetail,
    this.skeleton,
    this.inline = false,
    this.isEmpty,
    this.empty,
    this.onRetry,
    this.errorTitle,
    this.errorMessage,
    this.keepDataWhileReloading = true,
    this.updatingLabel = 'Updating…',
  });

  /// Made once by the screen (never inside build()).
  final Future<T> future;
  final Widget Function(BuildContext context, T data) builder;

  /// What is loading, e.g. "Loading this month's attendance…".
  final String loadingMessage;
  final String? loadingDetail;

  /// Short name of the place, written to the error log ("patients: load list").
  final String where;

  /// Placeholder shapes instead of the spinner (tables, tiles, lists).
  final WidgetBuilder? skeleton;

  /// One-row loader / error, for inside cards and panels.
  final bool inline;

  /// When this says true the [empty] view shows instead of [builder].
  final bool Function(T data)? isEmpty;
  final WidgetBuilder? empty;

  /// "Try again" on the error view: the screen makes a new future and rebuilds.
  final VoidCallback? onRetry;

  /// Default: "Could not load this".
  final String? errorTitle;

  /// Plain-words reason for an error. Default: [GmwfErrorState.plainReason].
  final String Function(Object error)? errorMessage;

  final bool keepDataWhileReloading;
  final String updatingLabel;

  @override
  State<GmwfAsyncView<T>> createState() => _GmwfAsyncViewState<T>();
}

class _GmwfAsyncViewState<T> extends State<GmwfAsyncView<T>> {
  bool _loading = true;
  bool _hasData = false;
  T? _data;
  Object? _error;
  int _run = 0;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(covariant GmwfAsyncView<T> old) {
    super.didUpdateWidget(old);
    if (!identical(old.future, widget.future)) _listen();
  }

  void _listen() {
    final run = ++_run;
    _loading = true;
    _error = null;
    if (!widget.keepDataWhileReloading) {
      _hasData = false;
      _data = null;
    }
    widget.future.then((value) {
      if (!mounted || run != _run) return;
      setState(() {
        _loading = false;
        _hasData = true;
        _data = value;
        _error = null;
      });
    }, onError: (Object e, StackTrace st) {
      logQuiet(e, st, widget.where);
      if (!mounted || run != _run) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null && !_hasData) {
      return GmwfErrorState(
        title: widget.errorTitle ?? 'Could not load this',
        message: widget.errorMessage?.call(_error!) ?? GmwfErrorState.plainReason(_error!),
        onRetry: widget.onRetry,
        inline: widget.inline,
      );
    }

    if (!_hasData) {
      final skeleton = widget.skeleton;
      if (skeleton != null) return skeleton(context);
      return widget.inline
          ? GmwfLoading.inline(message: widget.loadingMessage, detail: widget.loadingDetail)
          : GmwfLoading(message: widget.loadingMessage, detail: widget.loadingDetail);
    }

    final data = _data as T;
    final showEmpty = widget.isEmpty?.call(data) ?? false;
    final Widget content = showEmpty
        ? (widget.empty?.call(context) ??
            const GmwfEmptyState(illustration: GEmptyIllustrationKind.general, title: 'Nothing here yet'))
        : widget.builder(context, data);

    // Old data stays while a new load runs, or after a reload failed.
    final String? tag = _loading
        ? widget.updatingLabel
        : _error != null
            ? 'Could not update. Showing the last list.'
            : null;
    if (tag == null) return content;

    return Stack(
      children: [
        Positioned.fill(child: content),
        PositionedDirectional(
          top: Gsp.sp2,
          end: Gsp.sp2,
          child: _StatusTag(
            text: tag,
            busy: _loading,
            onRetry: _loading ? null : widget.onRetry,
          ),
        ),
      ],
    );
  }
}

class _StatusTag extends StatelessWidget {
  const _StatusTag({required this.text, required this.busy, this.onRetry});
  final String text;
  final bool busy;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final tone = busy ? c.brand : c.warning;
    return Semantics(
      liveRegion: true,
      child: Material(
        color: c.surface,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: tone.withValues(alpha: 0.35)),
        ),
        child: InkWell(
          onTap: onRetry,
          borderRadius: BorderRadius.circular(20),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (busy)
                  SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.8, color: tone))
                else
                  Icon(GIcons.warning, size: 14, color: tone),
                const SizedBox(width: Gsp.sp2),
                Text(text, style: GText.caption(c.textPrimary)),
                if (onRetry != null) ...[
                  const SizedBox(width: Gsp.sp2),
                  Text('Try again', style: GText.caption(c.brand).copyWith(fontWeight: FontWeight.w700)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "Could not load" with a plain reason, a Try again button and a note that the
/// details are in the log. Use it directly where a screen loads without a future.
class GmwfErrorState extends StatelessWidget {
  const GmwfErrorState({
    super.key,
    required this.title,
    this.message,
    this.onRetry,
    this.retryLabel = 'Try again',
    this.inline = false,
    this.showLogNote = true,
  });

  final String title;
  final String? message;
  final VoidCallback? onRetry;
  final String retryLabel;

  /// One row, for inside cards and panels.
  final bool inline;
  final bool showLogNote;

  static const logNote = 'The details were saved in the log on this device.';

  /// A reason a user can act on. The raw error text is never shown (it goes to the log).
  static String plainReason(Object error) {
    final text = error.toString().toLowerCase();
    if (error is TimeoutException || text.contains('timeout') || text.contains('timed out')) {
      return 'It took too long to answer. Check the connection and try again.';
    }
    if (error is SocketException ||
        text.contains('socketexception') ||
        text.contains('network') ||
        text.contains('unavailable') ||
        text.contains('failed host lookup')) {
      return 'No connection. Check the internet or the server PC and try again.';
    }
    if (text.contains('quota') || text.contains('resource-exhausted') || text.contains('429')) {
      return 'The cloud daily limit is used up. It opens again after 1:00 pm.';
    }
    if (text.contains('permission-denied') || text.contains('permission denied')) {
      return 'This account is not allowed to see this. Ask an admin.';
    }
    return 'Something went wrong while loading. Try again.';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    if (inline) {
      return Semantics(
        liveRegion: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gsp.sp4, horizontal: Gsp.sp4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(GIcons.warning, size: 18, color: c.warning),
              const SizedBox(width: Gsp.sp3),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: GText.body2Bold(c.textPrimary), maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (message != null && message!.isNotEmpty)
                      Text(message!, style: GText.caption(c.textSecondary), maxLines: 3, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              if (onRetry != null) ...[
                const SizedBox(width: Gsp.sp3),
                TextButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(GIcons.refresh, size: 16),
                  label: Text(retryLabel),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return Semantics(
      liveRegion: true,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(Gsp.sp6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(color: c.warning.withValues(alpha: 0.12), shape: BoxShape.circle),
                  alignment: Alignment.center,
                  child: Icon(GIcons.warning, size: 26, color: c.warning),
                ),
                const SizedBox(height: Gsp.sp4),
                Text(title, textAlign: TextAlign.center, style: GText.body1Bold(c.textPrimary)),
                if (message != null && message!.isNotEmpty) ...[
                  const SizedBox(height: Gsp.sp1),
                  Text(message!, textAlign: TextAlign.center, style: GText.body2(c.textSecondary)),
                ],
                if (onRetry != null) ...[
                  const SizedBox(height: Gsp.sp4),
                  GmwfPrimaryButton(label: retryLabel, icon: GIcons.refresh, onPressed: onRetry),
                ],
                if (showLogNote) ...[
                  const SizedBox(height: Gsp.sp3),
                  Text(logNote, textAlign: TextAlign.center, style: GText.caption(c.textMuted)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
