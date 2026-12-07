// lib/widgets/gmwf_loading.dart
//
// One loading look for the app (user, 2026-12-05: "tell users what is happening
// a little when the loading is being done"). A spinner plus one line saying WHAT
// is loading ("Loading this month's attendance…") and an optional second line.
// After [slowAfter] a calm third line says it is still working, so a long wait
// never looks like a frozen screen.
//
//   GmwfLoading(message: 'Loading patients…', detail: 'Getting the list from the cloud')
//   GmwfLoading.inline(message: 'Loading branch records…')   // one row, for cards / lists
//
// Keep the small spinners inside buttons as they are; this is for screen / panel loaders.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GComfortColorsContext, GText, Gsp;

class GmwfLoading extends StatefulWidget {
  const GmwfLoading({
    super.key,
    required this.message,
    this.detail,
    this.slowAfter = const Duration(seconds: 10),
    this.slowMessage,
    this.padding = const EdgeInsets.all(Gsp.sp6),
  }) : inlineRow = false;

  /// One row (small spinner + text), for inside cards, tables and lists.
  const GmwfLoading.inline({
    super.key,
    required this.message,
    this.detail,
    this.slowAfter = const Duration(seconds: 10),
    this.slowMessage,
    this.padding = const EdgeInsets.symmetric(vertical: Gsp.sp5, horizontal: Gsp.sp4),
  }) : inlineRow = true;

  /// What is loading, e.g. "Loading this month's attendance…".
  final String message;

  /// Optional second line (where it comes from, what the user can do meanwhile).
  final String? detail;

  /// After this long the "still working" line appears. Null = never.
  final Duration? slowAfter;

  /// Text of the "still working" line (default: a calm generic one).
  final String? slowMessage;

  final EdgeInsetsGeometry padding;
  final bool inlineRow;

  static const defaultSlowMessage = 'Still working — a big list can take a little longer. You can keep this screen open.';

  @override
  State<GmwfLoading> createState() => _GmwfLoadingState();
}

class _GmwfLoadingState extends State<GmwfLoading> {
  Timer? _slowTimer;
  bool _slow = false;

  @override
  void initState() {
    super.initState();
    final after = widget.slowAfter;
    if (after != null) {
      _slowTimer = Timer(after, () {
        if (mounted) setState(() => _slow = true);
      });
    }
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final slowText = widget.slowMessage ?? GmwfLoading.defaultSlowMessage;

    if (widget.inlineRow) {
      return Semantics(
        liveRegion: true,
        label: widget.message,
        child: Padding(
          padding: widget.padding,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
              const SizedBox(width: Gsp.sp3),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.message, style: GText.body2Bold(c.textPrimary), maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (widget.detail != null && widget.detail!.isNotEmpty)
                      Text(widget.detail!, style: GText.caption(c.textSecondary), maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (_slow) Text(slowText, style: GText.caption(c.textMuted), maxLines: 2, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Semantics(
      liveRegion: true,
      label: widget.message,
      child: Center(
        child: SingleChildScrollView(
          padding: widget.padding,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.10), shape: BoxShape.circle),
                  child: CircularProgressIndicator(strokeWidth: 2.6, color: c.brand),
                ),
                const SizedBox(height: Gsp.sp4),
                Text(widget.message, textAlign: TextAlign.center, style: GText.body1Bold(c.textPrimary)),
                if (widget.detail != null && widget.detail!.isNotEmpty) ...[
                  const SizedBox(height: Gsp.sp1),
                  Text(widget.detail!, textAlign: TextAlign.center, style: GText.body2(c.textSecondary)),
                ],
                AnimatedSize(
                  duration: const Duration(milliseconds: 200),
                  child: _slow
                      ? Padding(
                          padding: const EdgeInsets.only(top: Gsp.sp3),
                          child: Text(slowText, textAlign: TextAlign.center, style: GText.caption(c.textMuted)),
                        )
                      : const SizedBox(width: double.infinity),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
