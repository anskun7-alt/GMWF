// lib/widgets/gmwf_loading_view.dart
//
// The app's opening screen (shown while the session and the local data are read).
// Redesigned 2026-12-07 (user: "they look like not from our app"): the real logo, the
// name in English and Urdu, the gold rule of the brand, one slim progress line and ONE
// honest sentence about what is happening. Theme tokens only; calm motion.
//
//   GmwfLoadingView(message: 'Signing you in…', subMessage: 'Checking your account on this PC')
//   GmwfLoadingView(isFullPage: false)   // inside another page

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;

import '../constants/navigator_key.dart';
import '../services/auto_update_service.dart';

class GmwfLoadingView extends StatefulWidget {
  final String? message;
  final String? subMessage;
  final bool isFullPage;

  /// After this long a "taking longer than usual" note with a Try again button shows.
  final Duration slowAfter;

  const GmwfLoadingView({
    super.key,
    this.message,
    this.subMessage,
    this.isFullPage = true,
    this.slowAfter = const Duration(seconds: 10),
  });

  @override
  State<GmwfLoadingView> createState() => _GmwfLoadingViewState();
}

class _GmwfLoadingViewState extends State<GmwfLoadingView> {
  Timer? _slowTimer;
  bool _slow = false;

  @override
  void initState() {
    super.initState();
    _slowTimer = Timer(widget.slowAfter, () {
      if (mounted) setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    super.dispose();
  }

  void _tryAgain() {
    final nav = navigatorKey.currentState;
    if (nav != null) {
      nav.pushReplacementNamed('/home');
    } else {
      Navigator.pushReplacementNamed(context, '/home');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final size = MediaQuery.sizeOf(context);
    final compact = size.height < 520 || !widget.isFullPage;
    final logoSize = compact ? 72.0 : (size.shortestSide * 0.16).clamp(84.0, 112.0);
    final message = widget.message ?? 'Opening GMWF…';

    final content = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 380),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          GLogo(GBrand.gmwf, size: logoSize),
          SizedBox(height: compact ? 14 : 22),
          Text(
            GBrand.gmwf.name,
            textAlign: TextAlign.center,
            style: (compact ? GText.h3(c.textPrimary) : GText.h2(c.textPrimary)),
          ),
          const SizedBox(height: 2),
          Directionality(
            textDirection: TextDirection.rtl,
            child: Text(
              'گلزار مدینہ ویلفیئر فاؤنڈیشن',
              textAlign: TextAlign.center,
              style: GText.urdu(c.textSecondary, size: compact ? 15 : 17),
            ),
          ),
          const SizedBox(height: 14),
          // The gold rule of the brand.
          Container(
            width: 44,
            height: 3,
            decoration: BoxDecoration(color: c.accent, borderRadius: BorderRadius.circular(2)),
          ),
          SizedBox(height: compact ? 20 : 30),
          SizedBox(
            width: 220,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(minHeight: 3, backgroundColor: c.brandSoft, color: c.brand),
            ),
          ),
          const SizedBox(height: 14),
          Semantics(
            liveRegion: true,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 250),
              child: Text(
                message,
                key: ValueKey(message),
                textAlign: TextAlign.center,
                style: GText.body2Bold(c.textPrimary),
              ),
            ),
          ),
          if (widget.subMessage != null && widget.subMessage!.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(widget.subMessage!, textAlign: TextAlign.center, style: GText.caption(c.textSecondary)),
          ],
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            alignment: Alignment.topCenter,
            child: !_slow
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.only(top: 22),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.border),
                      ),
                      child: Row(
                        children: [
                          Icon(GIcons.time, size: 20, color: c.warning),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('This is taking longer than usual', style: GText.body2Bold(c.textPrimary)),
                                Text('GMWF is still opening the data saved on this device.',
                                    style: GText.caption(c.textSecondary)),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: _tryAgain,
                            icon: const Icon(GIcons.refresh, size: 16),
                            label: const Text('Try again'),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );

    final centered = Center(
      child: SingleChildScrollView(padding: const EdgeInsets.all(24), child: content),
    );

    if (!widget.isFullPage) {
      return ColoredBox(color: c.background, child: centered);
    }

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: Column(
          children: [
            Expanded(child: centered),
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                'Version ${AutoUpdateService.currentVersion}',
                style: GText.caption(c.textMuted),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
