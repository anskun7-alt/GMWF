// lib/widgets/update_dialog_widget.dart
//
// The screens of the app update (the flow itself is services/app_updater.dart):
//
//   UpdateStatusHost   a small card in the bottom corner while an update downloads
//                      ("Downloading update 1.6.8 · 43% · You can keep working"), and
//                      the opener of the "Update ready" dialog. Sits once in the app
//                      root, above every screen.
//   UpdateReadyDialog  "Update ready to install": what happens next in numbered steps,
//                      what is new, Install now / Later. Starts the installer by itself
//                      after a countdown when the app opened it.
//
// Built on the shared dialog (GmwfDialog) and the theme tokens, like the rest of the app.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;

import '../constants/navigator_key.dart';
import '../design/components/app_toast.dart';
import '../services/app_updater.dart';
import '../services/auto_update_service.dart';
import 'gmwf_dialog.dart';

/// Old entry point, kept so every screen that asks for an update check keeps working.
class UpdateDialogWidget {
  UpdateDialogWidget._();

  /// Looks for an update. When there is one it downloads in the background and the
  /// "Update ready" dialog opens by itself. [manualCheck] = the user asked: always answers.
  static Future<void> showUpdateDialogIfNeeded(
    BuildContext context, {
    bool isServerMode = false,
    bool manualCheck = false,
  }) =>
      AppUpdater.instance.check(manual: manualCheck, serverMode: isServerMode);
}

// ═════════════════════════════════════════════════════════════════════════════
// Status card (bottom corner) + dialog opener
// ═════════════════════════════════════════════════════════════════════════════

class UpdateStatusHost extends StatefulWidget {
  const UpdateStatusHost({super.key, this.updater});

  /// The update flow to show; the app's own when null (previews pass a fake one).
  final AppUpdater? updater;

  @override
  State<UpdateStatusHost> createState() => _UpdateStatusHostState();
}

class _UpdateStatusHostState extends State<UpdateStatusHost> {
  late final AppUpdater _u = widget.updater ?? AppUpdater.instance;
  bool _collapsed = false;
  bool _dialogOpen = false;
  UpdateStage _lastStage = UpdateStage.idle;

  @override
  void initState() {
    super.initState();
    _u.onNotice = _notice;
    _u.installPrompt.addListener(_openDialog);
    _u.state.addListener(_onState);
    unawaited(_u.onAppStart());
  }

  @override
  void dispose() {
    _u.installPrompt.removeListener(_openDialog);
    _u.state.removeListener(_onState);
    if (_u.onNotice == _notice) _u.onNotice = null;
    super.dispose();
  }

  void _notice(String title, String message, {bool success = true}) {
    AppToast.show(title: title, message: message, kind: success ? GToastKind.success : GToastKind.warning);
  }

  void _onState() {
    final stage = _u.state.value.stage;
    // A new stage that needs the user (ready, stopped) opens the card again.
    if (stage != _lastStage && (stage == UpdateStage.ready || stage == UpdateStage.failed) && _collapsed && mounted) {
      setState(() => _collapsed = false);
    }
    _lastStage = stage;
  }

  Future<void> _openDialog() async {
    if (_dialogOpen) return;
    final ctx = navigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return;
    _dialogOpen = true;
    try {
      await showDialog<void>(
        context: ctx,
        barrierDismissible: false,
        builder: (_) => UpdateReadyDialog(updater: _u, countDown: _u.promptCountsDown),
      );
    } finally {
      _dialogOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<UpdateState>(
      valueListenable: _u.state,
      builder: (context, s, _) {
        final card = _cardFor(context, s);
        if (card == null) return const SizedBox.shrink();
        final media = MediaQuery.of(context);
        final phone = media.size.width < GmwfDialog.phoneWidth;
        return PositionedDirectional(
          start: phone ? 12 : 16,
          end: phone ? 12 : null,
          bottom: (phone ? 12 : 16) + media.padding.bottom,
          child: card,
        );
      },
    );
  }

  Widget? _cardFor(BuildContext context, UpdateState s) {
    final c = context.comfort;
    final v = s.version;
    switch (s.stage) {
      case UpdateStage.idle:
      case UpdateStage.checking:
        return null;

      case UpdateStage.available:
        return _UpdateCard(
          icon: GIcons.download,
          title: 'Update $v is available',
          line: s.total > 0
              ? '${(s.total / (1024 * 1024)).round()} MB. You are on mobile data.'
              : 'You are on mobile data.',
          action: ('Download', _u.startDownload),
        );

      case UpdateStage.downloading:
        final pct = s.fraction == null ? null : (s.fraction! * 100).round();
        if (_collapsed) {
          return _UpdateChip(
            icon: GIcons.download,
            label: pct == null ? 'Update downloading' : 'Update $pct%',
            onTap: () => setState(() => _collapsed = false),
          );
        }
        if (s.waitingToRetry) {
          return _UpdateCard(
            icon: GIcons.syncProblem,
            tone: c.warning,
            title: 'Update $v: download paused',
            line: '${s.message ?? 'The connection dropped.'} It tries again by itself.',
            fraction: s.fraction,
            action: ('Try now', _u.startDownload),
            onHide: () => setState(() => _collapsed = true),
          );
        }
        return _UpdateCard(
          icon: GIcons.download,
          title: 'Downloading update $v',
          line: [
            if (s.sizeText.isNotEmpty) s.sizeText,
            if (pct != null) '$pct%',
            'You can keep working',
          ].join(' · '),
          fraction: s.fraction,
          showBar: true,
          onHide: () => setState(() => _collapsed = true),
        );

      case UpdateStage.ready:
        if (_dialogOpen) return null;
        return _UpdateCard(
          icon: GIcons.checkCircle,
          tone: c.success,
          title: 'Update $v is ready',
          line: 'Installing takes about 2 minutes.',
          action: ('Install', _u.openInstallDialog),
        );

      case UpdateStage.installing:
        if (_dialogOpen) return null;
        return _UpdateCard(
          icon: GIcons.sync,
          title: 'Installing update $v',
          line: 'GMWF will close and open again by itself.',
          showBar: true,
        );

      case UpdateStage.failed:
        return _UpdateCard(
          icon: GIcons.warning,
          tone: c.danger,
          title: 'Update $v: download stopped',
          line: s.message ?? 'The download could not be finished.',
          action: ('Try again', _u.startDownload),
        );
    }
  }
}

class _UpdateCard extends StatelessWidget {
  const _UpdateCard({
    required this.icon,
    required this.title,
    required this.line,
    this.tone,
    this.fraction,
    this.showBar = false,
    this.action,
    this.onHide,
  });

  final IconData icon;
  final Color? tone;
  final String title;
  final String line;
  final double? fraction;

  /// Show the progress bar even when the size is not known yet (moving bar).
  final bool showBar;
  final (String, VoidCallback)? action;
  final VoidCallback? onHide;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final t = tone ?? c.brand;
    return Semantics(
      liveRegion: true,
      container: true,
      label: '$title. $line',
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Material(
          color: c.surface,
          elevation: 8,
          shadowColor: Colors.black.withValues(alpha: 0.25),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Gr.r3),
            side: BorderSide(color: c.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(12, 12, 8, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GmwfIconTile(icon: icon, tone: t, size: 36),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(title, style: GText.body2Bold(c.textPrimary), maxLines: 2, overflow: TextOverflow.ellipsis),
                          const SizedBox(height: 2),
                          Text(line, style: GText.caption(c.textSecondary), maxLines: 3, overflow: TextOverflow.ellipsis),
                        ],
                      ),
                    ),
                    if (action != null) ...[
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: action!.$2,
                        style: FilledButton.styleFrom(
                          backgroundColor: c.brand,
                          foregroundColor: c.onBrand,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                        ),
                        child: Text(action!.$1),
                      ),
                    ],
                    if (onHide != null)
                      TextButton(
                        onPressed: onHide,
                        style: TextButton.styleFrom(
                          foregroundColor: c.textSecondary,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 32),
                        ),
                        child: const Text('Hide'),
                      ),
                  ],
                ),
              ),
              if (showBar || fraction != null)
                LinearProgressIndicator(
                  value: fraction,
                  minHeight: 4,
                  backgroundColor: c.brandSoft,
                  color: t,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UpdateChip extends StatelessWidget {
  const _UpdateChip({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Align(
      alignment: AlignmentDirectional.bottomStart,
      child: Material(
        color: c.surface,
        elevation: 4,
        shadowColor: Colors.black.withValues(alpha: 0.2),
        shape: StadiumBorder(side: BorderSide(color: c.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 16, color: c.brand),
              const SizedBox(width: 6),
              Text(label, style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// "Update ready to install"
// ═════════════════════════════════════════════════════════════════════════════

class UpdateReadyDialog extends StatefulWidget {
  const UpdateReadyDialog({super.key, this.updater, this.countDown = true});

  final AppUpdater? updater;

  /// Start the installer by itself after [AppUpdater.installCountdown].
  final bool countDown;

  /// Release notes as plain lines: headings and list marks of the release page removed.
  static List<String> plainNotes(String raw) {
    final out = <String>[];
    for (var line in raw.replaceAll('\r', '').split('\n')) {
      line = line.trim();
      // Headings ("## What's new") only repeat the box title.
      if (line.isEmpty || line.startsWith('#')) continue;
      line = line
          .replaceFirst(RegExp(r'^[-*•]\s+'), '')
          .replaceAll(RegExp(r'\*\*|__|`'), '')
          .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m.group(1) ?? '')
          .trim();
      if (line.isEmpty || RegExp(r'^[-=_*\s]+$').hasMatch(line)) continue;
      out.add(line);
    }
    return out;
  }

  @override
  State<UpdateReadyDialog> createState() => _UpdateReadyDialogState();
}

class _UpdateReadyDialogState extends State<UpdateReadyDialog> {
  late final AppUpdater _u = widget.updater ?? AppUpdater.instance;
  Timer? _ticker;
  late int _secondsLeft = widget.countDown ? AppUpdater.installCountdown.inSeconds : -1;
  int _installingFor = 0;
  bool _allNotes = false;

  bool get _android => defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _u.state.addListener(_onState);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _u.state.removeListener(_onState);
    super.dispose();
  }

  void _onState() {
    if (!mounted) return;
    final s = _u.state.value;
    // The update went away (file missing → downloading again): nothing to install now.
    if (s.stage != UpdateStage.ready && s.stage != UpdateStage.installing) {
      Navigator.of(context, rootNavigator: true).maybePop();
      return;
    }
    // A problem stops the countdown: the user reads it and decides.
    if (s.stage == UpdateStage.ready && s.message != null) _secondsLeft = -1;
    if (s.stage != UpdateStage.installing) _installingFor = 0;
    setState(() {});
  }

  void _tick() {
    if (!mounted) return;
    final s = _u.state.value;
    if (s.stage == UpdateStage.installing) {
      setState(() => _installingFor++);
      return;
    }
    if (_secondsLeft < 0) return;
    if (_secondsLeft == 0) {
      _secondsLeft = -1;
      _install();
      return;
    }
    setState(() => _secondsLeft--);
  }

  void _install() {
    _secondsLeft = -1;
    unawaited(_u.install());
  }

  void _later() {
    _u.postpone();
    Navigator.of(context, rootNavigator: true).pop();
  }

  List<(String, String)> get _steps => _android
      ? const [
          ('Android asks "Update this app?"', 'Tap Update.'),
          ('If Android asks to allow installs from GMWF', 'Switch it on, then press Back.'),
          ('Tap Open when it is done', 'Your data stays on this phone.'),
        ]
      : const [
          ('GMWF closes', 'Save what you are typing first.'),
          ('Windows may ask for permission', 'Press Yes.'),
          ('The update installs', 'About 1–2 minutes. Do not switch off the PC.'),
          ('GMWF opens again by itself', 'Sign in as usual. Your data stays on this PC.'),
        ];

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final s = _u.state.value;
    final installing = s.stage == UpdateStage.installing;
    final required = s.info?.forceUpdate == true;
    final canLater = !installing && _u.postponesLeft > 0;
    final notes = UpdateReadyDialog.plainNotes(s.info?.releaseNotes ?? '');
    final shownNotes = _allNotes ? notes : notes.take(4).toList();

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Brand + versions.
        Row(children: [
          const GLogo(GBrand.gmwf, size: 44),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(GBrand.gmwf.name, style: GText.body1Bold(c.textPrimary)),
              const SizedBox(height: 4),
              _VersionPill(from: AutoUpdateService.currentVersion, to: s.version),
            ]),
          ),
        ]),
        const SizedBox(height: 16),

        if (s.message != null && !installing) ...[
          _Note(tone: c.danger, bg: c.dangerBg, icon: GIcons.warning, text: s.message!),
          const SizedBox(height: 12),
        ] else if (_u.lastInstallDidNotFinish && !installing) ...[
          _Note(
            tone: c.warning,
            bg: c.warningBg,
            icon: GIcons.info,
            text: 'The last try did not finish. Press "Install now" and wait until GMWF opens again.',
          ),
          const SizedBox(height: 12),
        ],

        Text(installing ? 'Installing now' : 'What happens next', style: GText.overline(c.textMuted)),
        const SizedBox(height: 8),
        for (final (i, step) in _steps.indexed)
          _StepRow(
            number: i + 1,
            title: step.$1,
            line: step.$2,
            active: installing && i == 0,
            last: i == _steps.length - 1,
          ),

        if (installing && _installingFor >= 20) ...[
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: _u.installWasCancelled,
              icon: const Icon(GIcons.refresh, size: 16),
              label: const Text('The installer did not open? Try again'),
            ),
          ),
        ],

        if (notes.isNotEmpty && !installing) ...[
          const SizedBox(height: 16),
          Text('What is new', style: GText.overline(c.textMuted)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: c.surfaceSunken,
              borderRadius: BorderRadius.circular(Gr.r2),
              border: Border.all(color: c.border),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              for (final n in shownNotes)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 7),
                      child: Container(width: 4, height: 4, decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle)),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(n, style: GText.body2(c.textPrimary))),
                  ]),
                ),
              if (notes.length > shownNotes.length)
                TextButton(
                  onPressed: () => setState(() => _allNotes = true),
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: EdgeInsets.zero),
                  child: Text('Show all ${notes.length}'),
                ),
            ]),
          ),
        ],
      ],
    );

    final String footText;
    if (installing) {
      footText = _android ? 'Opening the Android installer…' : 'Starting the installer… GMWF will close.';
    } else if (_secondsLeft >= 0) {
      footText = 'Starts by itself in $_secondsLeft s';
    } else if (required) {
      footText = 'This update is needed to keep working.';
    } else {
      footText = 'Downloaded and checked.';
    }

    return PopScope(
      canPop: false,
      child: GmwfDialog(
        icon: installing ? GIcons.sync : GIcons.download,
        title: installing ? 'Installing the update' : 'Update ready to install',
        subtitle: installing
            ? 'Please wait. Do not close this window yourself.'
            : (required ? 'Needed to keep working with the other PCs.' : 'Takes about 2 minutes. Your data is kept.'),
        showClose: false,
        maxWidth: 500,
        body: body,
        footerLeading: Row(children: [
          if (installing) ...[
            SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
            const SizedBox(width: 8),
          ],
          Flexible(child: Text(footText, style: GText.caption(c.textSecondary), maxLines: 2)),
        ]),
        actions: installing
            ? const []
            : [
                if (canLater)
                  TextButton(
                    onPressed: _later,
                    child: Text('Later (${AppUpdater.postponeFor.inMinutes} min)'),
                  ),
                GmwfPrimaryButton(label: 'Install now', icon: GIcons.download, onPressed: _install),
              ],
      ),
    );
  }
}

class _VersionPill extends StatelessWidget {
  const _VersionPill({required this.from, required this.to});
  final String from;
  final String to;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(999)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text('Version $from', style: GText.caption(c.textSecondary)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Icon(GIcons.forward, size: 13, color: c.brand),
        ),
        Text(to, style: GText.caption(c.brandStrong).copyWith(fontWeight: FontWeight.w700)),
      ]),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.tone, required this.bg, required this.icon, required this.text});
  final Color tone;
  final Color bg;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(Gr.r2),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 18, color: tone),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: GText.body2(c.textPrimary))),
      ]),
    );
  }
}

/// One numbered step with a line joining it to the next one.
class _StepRow extends StatelessWidget {
  const _StepRow({required this.number, required this.title, required this.line, required this.active, required this.last});
  final int number;
  final String title;
  final String line;
  final bool active;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return IntrinsicHeight(
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Column(children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? c.brand : c.brandSoft,
              shape: BoxShape.circle,
            ),
            child: active
                ? SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
                : Text('$number', style: GText.caption(c.brandStrong).copyWith(fontWeight: FontWeight.w700)),
          ),
          if (!last) Expanded(child: Container(width: 2, color: c.border)),
        ]),
        const SizedBox(width: 12),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(top: 3, bottom: last ? 0 : 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(title, style: GText.body2Bold(c.textPrimary)),
              Text(line, style: GText.caption(c.textSecondary)),
            ]),
          ),
        ),
      ]),
    );
  }
}
