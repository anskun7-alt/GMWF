// lib/pages/welfare/card_live_camera.dart
//
// Live camera for reading a CNIC (user, 2026-12-03: "add live camera").
// Shows the camera picture with a card-shaped frame; every moment it takes a
// still, reads the barcode / QR and the printed English text (Windows text
// reader on PCs, ML Kit on phones, see services/card_photo_reader.dart) and
// stops by itself once the card is read. Fields found in different stills are
// joined. The result goes to the "Check the card details" box; nothing is
// saved from here. Stills are deleted after reading.
//
// 2026-12-08 (user: camera not working on mobile, crashing, picture flipped,
// text not read, stretched on phones):
// - the barcode reader and photo preparation run in a background isolate
//   (they froze the screen for seconds per still and could crash phones);
// - the camera is never closed while a photo is being taken, and on phones it
//   is closed / reopened when the app goes to the background (Android shows
//   the camera permission prompt that way too);
// - "Flip" mirrors the picture, remembered on this device;
// - each still is cut to the card frame and enlarged before reading;
// - the picture box takes the camera's own shape in the phone's current
//   orientation (it assumed the size was always reported sideways).

import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';
import 'dart:convert' show LineSplitter;
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:hive_flutter/hive_flutter.dart';

import '../../services/card_photo_reader.dart';
import '../../utils/cnic_parser_util.dart';

/// Opens the camera; returns what was read, or null.
/// [auto] = read by itself every moment (Live camera); false = read only when
/// "Take photo" is pressed.
Future<CnicParsedResult?> showCardLiveCamera(BuildContext context, {bool auto = true}) {
  return showDialog<CnicParsedResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _CardLiveCameraDialog(auto: auto),
  );
}

/// Whether the live picture is mirrored, remembered on this device
/// (`app_settings`). Default: mirrored back on Windows (the Windows camera
/// add-on shows a selfie-style picture), as shown on phones.
const String kCardCameraMirrorKey = 'card_camera_mirror';

bool _savedMirror() {
  final fallback = !CardPhotoReader.isPhone && Platform.isWindows;
  try {
    if (Hive.isBoxOpen('app_settings')) {
      final v = Hive.box('app_settings').get(kCardCameraMirrorKey);
      if (v is bool) return v;
    }
  } catch (e, st) {
    logQuiet(e, st, 'card_live_camera#2');
  }
  return fallback;
}

void _saveMirror(bool v) {
  try {
    if (Hive.isBoxOpen('app_settings')) Hive.box('app_settings').put(kCardCameraMirrorKey, v);
  } catch (e, st) {
    logQuiet(e, st, 'card_live_camera#3');
  }
}

/// One still's reading.
class _StillRead {
  const _StillRead({required this.code, required this.res, required this.front, this.blurry = false, this.sharpness});
  final ({bool codeFound, CnicParsedResult read}) code;

  /// The card part of the picture was blurry (the error then says so, also
  /// in live mode: "hold it closer").
  final bool blurry;
  final double? sharpness;
  final CardPhotoReadResult res;
  final CnicParsedResult front; // parsed printed text (empty when none)

  bool get gotSomething =>
      code.read.isSuccess ||
      front.cnic.isNotEmpty ||
      front.name.isNotEmpty ||
      front.fatherName.isNotEmpty ||
      front.dob.isNotEmpty;
}

class _CardLiveCameraDialog extends StatefulWidget {
  const _CardLiveCameraDialog({required this.auto});
  final bool auto;

  @override
  State<_CardLiveCameraDialog> createState() => _CardLiveCameraDialogState();
}

class _CardLiveCameraDialogState extends State<_CardLiveCameraDialog> with WidgetsBindingObserver {
  List<CameraDescription> _cameras = const [];
  CameraDescription? _camera;
  CameraController? _ctrl;
  String? _error;
  bool _closing = false;
  bool _opening = false;
  bool _busy = false; // one still at a time
  int _tries = 0;
  CnicParsedResult _found = CnicParsedResult.empty();
  Timer? _loop;
  late bool _mirror = _savedMirror();

  /// Width / height of the picture area on screen (for cutting stills to the
  /// card frame). Set during layout.
  double? _boxAspect;

  /// A controller to close once the photo being taken is done: closing it
  /// in the middle of taking a photo crashed the camera add-on.
  CameraController? _disposeAfterShot;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  /// Phones: the camera must be let go when the app leaves the screen (and
  /// opened again on return), or it stops / crashes. Not on Windows, where
  /// "inactive" only means another window has the focus.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!CardPhotoReader.isPhone || _closing) return;
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      final ctrl = _ctrl;
      if (ctrl == null) return; // still opening (e.g. the permission prompt)
      _loop?.cancel();
      if (mounted) setState(() => _ctrl = null);
      _retire(ctrl);
    } else if (state == AppLifecycleState.resumed) {
      if (_ctrl == null && !_opening && _camera != null && _error == null) _open(_camera!);
    }
  }

  Future<void> _start() async {
    if (mounted) setState(() => _error = null);
    try {
      _cameras = await availableCameras();
    } catch (e) {
      if (mounted) setState(() => _error = _cameraProblem(e));
      return;
    }
    if (!mounted || _closing) return;
    if (_cameras.isEmpty) {
      setState(() => _error = CardPhotoReader.isPhone
          ? 'No camera found on this phone.'
          : 'No camera found on this PC. Connect a webcam, or use "Choose photo".');
      return;
    }
    // A camera facing away from the user (document / external camera) first.
    _camera ??= _cameras.firstWhere((c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => _cameras.firstWhere((c) => c.lensDirection == CameraLensDirection.external, orElse: () => _cameras.first));
    await _open(_camera!);
  }

  /// Plain words for a camera that would not start.
  String _cameraProblem(Object e) {
    final code = e is CameraException ? e.code.toLowerCase() : '';
    if (code.contains('denied') || code.contains('permission')) {
      return CardPhotoReader.isPhone
          ? 'GMWF is not allowed to use the camera. Open the phone\'s Settings › Apps › GMWF › Permissions, '
              'allow Camera, then press Try again.'
          : 'Windows does not let GMWF use the camera. Turn on camera access in Windows Settings › '
              'Privacy & security › Camera, then press Try again.';
    }
    if (code.contains('restricted')) {
      return 'The camera is blocked on this device (parental or work controls).';
    }
    final detail = e is CameraException ? (e.description ?? e.code) : '$e';
    return 'The camera could not be started. Is another app using it? Close it and press Try again. ($detail)';
  }

  /// Closes [ctrl] now, or after the photo being taken (never in the middle).
  void _retire(CameraController ctrl) {
    if (_busy) {
      final earlier = _disposeAfterShot;
      _disposeAfterShot = ctrl;
      if (earlier != null && earlier != ctrl) earlier.dispose();
      return;
    }
    ctrl.dispose();
  }

  Future<void> _open(CameraDescription cam) async {
    if (_opening) return;
    _opening = true;
    _loop?.cancel();
    final old = _ctrl;
    if (mounted) {
      setState(() {
        _ctrl = null;
        _error = null;
      });
    }
    if (old != null) _retire(old);
    // Windows: highest resolution (small card text needs every pixel).
    // Phones: 1080p; 720p (the old "high") left card letters too small for
    // the text reader, and full-size stills take long to prepare.
    final ctrl = CameraController(cam, CardPhotoReader.isPhone ? ResolutionPreset.veryHigh : ResolutionPreset.max,
        enableAudio: false);
    try {
      await ctrl.initialize();
    } catch (e) {
      _opening = false;
      await ctrl.dispose();
      if (mounted && !_closing) setState(() => _error = _cameraProblem(e));
      return;
    }
    _opening = false;
    if (!mounted || _closing) {
      await ctrl.dispose();
      return;
    }
    setState(() {
      _camera = cam;
      _ctrl = ctrl;
    });
    // Live: give the camera a moment to focus, then read about every 1.5 s.
    if (widget.auto) {
      _loop = Timer.periodic(Duration(milliseconds: CardPhotoReader.isPhone ? 1200 : 1500), (_) => _readOnce());
    }
  }

  String? _lastNote; // what the last "Take photo" gave, for the user
  String? _codeNote; // what the barcode / QR on the back gave

  /// Live check of the last still (user, 2026-12-08: the live camera should
  /// show that it is reading the text): how sharp the card part was, and the
  /// first words the reader saw.
  double? _liveSharp;
  String _liveText = '';
  bool _manualNow = false; // the still being read came from "Take photo"

  /// Reads one still: [crop] = only the card frame (enlarged); otherwise the
  /// whole picture. On phones a flipped picture is read flipped too.
  Future<_StillRead> _readStill(String path, {required bool crop}) async {
    String? prepared;
    try {
      final flip = CardPhotoReader.isPhone && _mirror;
      // Cut / mirror, sharpness check, and the text read (colour, then black
      // and white on Windows) in one step; the cut picture also goes to the
      // barcode reader.
      final front = await CardPhotoReader.readCardFront(path,
          boxAspect: crop ? _boxAspect : null, mirror: flip, quick: widget.auto && !_manualNow);
      prepared = front.preparedPath;
      if (!mounted || _closing) {
        return _StillRead(
            code: (codeFound: false, read: CnicParsedResult.empty()),
            res: const CardPhotoReadResult(text: ''),
            front: CnicParsedResult.empty());
      }
      final code = await CardPhotoReader.readCode(prepared ?? path);
      final res = front.res;
      final parsed = res.ok ? CnicParserUtil.parseCardFrontText(res.text) : CnicParsedResult.empty();
      return _StillRead(code: code, res: res, front: parsed, blurry: front.blurry, sharpness: front.sharpness);
    } finally {
      if (prepared != null) {
        try {
          File(prepared).deleteSync();
        } catch (e, st) {
          logQuiet(e, st, 'card_live_camera#4');
        }
      }
    }
  }

  Future<void> _readOnce({bool manual = false}) async {
    final ctrl = _ctrl;
    if (_busy || _closing || ctrl == null || !ctrl.value.isInitialized) return;
    _busy = true;
    _manualNow = manual;
    if (manual) setState(() => _lastNote = 'Reading the photo…');
    String? path;
    try {
      final shot = await ctrl.takePicture();
      path = shot.path;
      if (!mounted || _closing) return;
      // Mostly the card frame alone (bigger letters); every third live still
      // the whole picture, in case the card is held outside the frame.
      final crop = manual || _tries % 3 != 2;
      var r = await _readStill(path, crop: crop);
      if (manual && crop && !r.gotSomething && mounted && !_closing) r = await _readStill(path, crop: false);
      if (!mounted || _closing) return;
      _tries++;
      if (r.code.codeFound) {
        _codeNote = r.code.read.cnic.isNotEmpty
            ? 'Card code read: CNIC ${r.code.read.cnic}. Now show the FRONT for the name.'
            : 'A code was found on the card, but it holds no readable CNIC. Show the FRONT of the card.';
        if (r.code.read.isSuccess) _found = CardPhotoReader.mergeReads(_found, r.code.read);
      }
      if (r.res.ok) _found = CardPhotoReader.mergeReads(_found, r.front);
      final res = r.res;
      _liveSharp = r.sharpness ?? _liveSharp;
      _liveText = res.ok
          ? const LineSplitter().convert(res.text).map((l) => l.trim()).where((l) => l.length > 1).take(4).join('  ·  ')
          : '';
      _lastNote = r.gotSomething
          ? null
          : !res.ok && res.error.isNotEmpty && !res.error.startsWith('No text found')
              // A real problem with the reader, or a blurry picture ("hold it
              // closer"): always show it (it was hidden in live mode, so the
              // camera seemed to read nothing for ever).
              ? res.error
              : !manual
                  ? null
                  : 'Nothing read on that photo. Hold the card closer (filling the frame), flat and still, '
                      'in good light without glare, then take it again.';
      setState(() {});
      // Done when CNIC + name are found; on a phone a CNIC read from the
      // card's code is also enough (the back has no printed name).
      if (CardPhotoReader.isComplete(_found) || (CardPhotoReader.isPhone && r.code.read.cnic.isNotEmpty)) _finish();
    } catch (e) {
      // Live: a missed still is fine; the next one tries again.
      if (mounted && !_closing && (manual || _tries > 2)) {
        setState(() => _lastNote = 'The photo could not be taken ($e). Try again.');
      }
      _tries++;
    } finally {
      _busy = false;
      final later = _disposeAfterShot;
      _disposeAfterShot = null;
      later?.dispose();
      if (path != null) {
        try {
          File(path).deleteSync();
        } catch (e, st) {
          logQuiet(e, st, 'card_live_camera#1');
        }
      }
      if (mounted && manual) setState(() {});
    }
  }

  void _finish({bool cancel = false}) {
    if (_closing) return;
    _closing = true;
    _loop?.cancel();
    Navigator.pop(context, cancel ? null : _found);
  }

  void _toggleMirror() {
    setState(() => _mirror = !_mirror);
    _saveMirror(_mirror);
  }

  @override
  void dispose() {
    _closing = true;
    WidgetsBinding.instance.removeObserver(this);
    _loop?.cancel();
    final ctrl = _ctrl;
    _ctrl = null;
    if (ctrl != null) _retire(ctrl);
    super.dispose();
  }

  /// Live check box: a sharpness bar ("Sharp" / "Blurry — move the card
  /// closer and hold still") and the words the reader saw on the last still.
  Widget _liveCheck(GComfortColors c) {
    final s = _liveSharp;
    final good = s != null && s >= CardPhotoReader.blurryBelow;
    // Bar: 0 … 3× the blur limit.
    final fill = s == null ? 0.0 : (s / (CardPhotoReader.blurryBelow * 3)).clamp(0.04, 1.0);
    final color = s == null ? c.textMuted : (good ? c.success : c.warning);
    return Container(
      padding: const EdgeInsets.all(Gsp.sp2),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: BorderRadius.circular(Gr.r3),
        border: Border.all(color: c.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(good ? GIcons.checkCircle : Icons.blur_on_rounded, size: 16, color: color),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Text(
              s == null
                  ? 'Picture: checking…'
                  : good
                      ? 'Picture: sharp enough to read'
                      : 'Picture: blurry — move the card closer and hold it still',
              style: GText.caption(color),
            ),
          ),
        ]),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(value: fill, minHeight: 6, color: color, backgroundColor: c.border),
        ),
        const SizedBox(height: 6),
        Text(
          _liveText.isEmpty ? 'Text seen: nothing yet' : 'Text seen: $_liveText',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: GText.caption(c.textSecondary),
        ),
      ]),
    );
  }

  /// The camera picture in its own shape (never stretched), mirrored when
  /// [_mirror]. The size is taken long × short in the screen's current
  /// orientation: phones may report it either way round.
  Widget _cameraPicture(BuildContext context, CameraController ctrl) {
    final ps = ctrl.value.previewSize ?? const Size(1280, 720);
    final long = math.max(ps.width, ps.height);
    final short = math.min(ps.width, ps.height);
    final upright = CardPhotoReader.isPhone && MediaQuery.orientationOf(context) == Orientation.portrait;
    final Widget preview = _mirror
        ? Transform(
            alignment: Alignment.center,
            transform: Matrix4.diagonal3Values(-1, 1, 1),
            child: CameraPreview(ctrl),
          )
        : CameraPreview(ctrl);
    return FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(width: upright ? short : long, height: upright ? long : short, child: preview),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final ctrl = _ctrl;
    final phone = CardPhotoReader.isPhone;
    final hasSome = _found.cnic.isNotEmpty || _found.name.isNotEmpty;

    Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Icon(value.isEmpty ? Icons.radio_button_unchecked_rounded : GIcons.checkCircle,
                size: 16, color: value.isEmpty ? c.textMuted : c.success),
            const SizedBox(width: Gsp.sp2),
            SizedBox(width: phone ? 110 : 130, child: Text(label, style: GText.caption(c.textSecondary))),
            Expanded(
              child: Text(value.isEmpty ? '—' : value,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
            ),
          ]),
        );

    Widget preview;
    if (_error != null) {
      preview = Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(Gsp.sp4),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_error!, textAlign: TextAlign.center, style: GText.body2(Colors.white)),
            const SizedBox(height: Gsp.sp3),
            FilledButton.icon(
              onPressed: _start,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Try again'),
            ),
          ]),
        ),
      );
    } else if (ctrl == null || !ctrl.value.isInitialized) {
      preview = GmwfLoading(message: 'Starting the camera…');
    } else {
      preview = Stack(fit: StackFit.expand, children: [
        _cameraPicture(context, ctrl),
        // Card-shaped guide (85.6 × 54 mm).
        Center(
          child: FractionallySizedBox(
            widthFactor: CardPhotoReader.guideWidthFactor,
            child: AspectRatio(
              aspectRatio: CardPhotoReader.cardAspect,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.9), width: 3),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: Gsp.sp2,
          right: Gsp.sp2,
          bottom: Gsp.sp3,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 6),
              decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(20)),
              child: Text(
                phone
                    ? 'Hold the card (front or back) so it fills the frame'
                    : 'Hold the FRONT of the card close, filling the frame, flat and still',
                textAlign: TextAlign.center,
                style: GText.caption(Colors.white),
              ),
            ),
          ),
        ),
      ]);
    }

    return Dialog(
      insetPadding: EdgeInsets.all(phone ? Gsp.sp2 : Gsp.sp4),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: SingleChildScrollView(
            child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 14, 8, 10),
              child: Row(children: [
                Icon(Icons.videocam_rounded, color: c.brand),
                const SizedBox(width: Gsp.sp2),
                Expanded(
                  child: Text(widget.auto ? 'Live camera — read the card' : 'Take a photo of the card',
                      maxLines: 2, overflow: TextOverflow.ellipsis, style: GText.body1Bold(c.textPrimary)),
                ),
                IconButton(tooltip: 'Close', onPressed: () => _finish(cancel: true), icon: Icon(GIcons.close, color: c.textSecondary)),
              ]),
            ),
            // Fixed-size picture area (never stretched): as wide as the
            // dialog, at most ~45 % of the screen height.
            LayoutBuilder(builder: (context, box) {
              final screenH = MediaQuery.sizeOf(context).height;
              final w = box.maxWidth;
              final h = (w / (phone ? 3 / 4 : 16 / 9)).clamp(160.0, screenH * 0.45);
              _boxAspect = w / h;
              return SizedBox(width: w, height: h, child: ClipRect(child: ColoredBox(color: Colors.black, child: preview)));
            }),
            // Picture tools: Flip, and the camera choice when there are several.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
              child: Wrap(spacing: Gsp.sp2, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                TextButton.icon(
                  onPressed: _error != null ? null : _toggleMirror,
                  icon: const Icon(Icons.flip_rounded, size: 18),
                  label: Text(_mirror ? 'Flip picture (flipped)' : 'Flip picture'),
                ),
                if (_cameras.length > 1)
                  DropdownButton<CameraDescription>(
                    value: _camera,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final cam in _cameras)
                        DropdownMenuItem(
                          value: cam,
                          child: Text(_cameraLabel(cam), overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (cam) {
                      if (cam != null && cam != _camera && !_busy) _open(cam);
                    },
                  ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(
                  _error != null
                      ? ''
                      : !widget.auto
                          ? 'Hold the card in the frame and press "Take photo". Take more photos to fill missing fields.'
                          : _tries == 0
                              ? 'Reading starts in a moment…'
                              : phone
                                  ? 'Reading… (try $_tries). Closes by itself when the CNIC is read.'
                                  : 'Reading… (try $_tries). Closes by itself when the CNIC and name are found.',
                  style: GText.caption(c.textSecondary),
                ),
                if (_tries > 0 && _error == null) ...[
                  const SizedBox(height: 6),
                  _liveCheck(c),
                ],
                if (_codeNote != null) ...[
                  const SizedBox(height: 4),
                  Text(_codeNote!, style: GText.caption(c.info)),
                ],
                if (_lastNote != null) ...[
                  const SizedBox(height: 4),
                  Text(_lastNote!, style: GText.caption(_busy ? c.info : c.warning)),
                ],
                const SizedBox(height: Gsp.sp2),
                row('CNIC', _found.cnic),
                row('Name', _found.name),
                row('Father / husband', _found.fatherName),
                row('Date of birth', _found.dob),
                const SizedBox(height: Gsp.sp1),
                Text(
                    phone
                        ? 'English text and barcode / QR are read. Urdu is not read: type an Urdu name yourself.'
                        : TesseractReader.isInstalled &&
                                TesseractReader.languages(TesseractReader.exe!).contains('urd')
                            ? 'English text, and Urdu where Tesseract can read it. Check every field.'
                            : 'English text only: Urdu is not read on this PC.',
                    style: GText.caption(c.textMuted)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
              // Buttons of one width and height (user, 2026-12-08); stacked
              // full width on a narrow phone.
              child: _equalButtons([
                OutlinedButton.icon(
                  onPressed: () => _finish(cancel: true),
                  icon: const Icon(GIcons.close, size: 18),
                  label: const Text('Cancel', maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
                if (!widget.auto)
                  FilledButton.icon(
                    onPressed: (ctrl == null || _error != null || _busy) ? null : () => _readOnce(manual: true),
                    icon: const Icon(Icons.photo_camera_rounded, size: 18),
                    label: Text(_busy ? 'Reading…' : 'Take photo', maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                (widget.auto ? FilledButton.icon : OutlinedButton.icon)(
                  onPressed: hasSome ? () => _finish() : null,
                  icon: const Icon(GIcons.checkCircle, size: 18),
                  label: const Text('Use what was found', maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ]),
            ),
          ],
        )),
      ),
    );
  }

  /// Buttons of one width and height (44); stacked full width when narrow.
  Widget _equalButtons(List<Widget> buttons) => LayoutBuilder(builder: (context, box) {
        Widget sized(Widget b) => SizedBox(height: 44, child: b);
        if (box.maxWidth < 420) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (i, b) in buttons.indexed) ...[
              if (i > 0) const SizedBox(height: Gsp.sp2),
              sized(b),
            ],
          ]);
        }
        return Row(children: [
          for (final (i, b) in buttons.indexed) ...[
            if (i > 0) const SizedBox(width: Gsp.sp2),
            Expanded(child: sized(b)),
          ],
        ]);
      });

  /// "Back camera" / "Front camera" on phones (their names are numbers);
  /// the device name on PCs.
  String _cameraLabel(CameraDescription cam) {
    if (CardPhotoReader.isPhone) {
      final same = _cameras.where((c) => c.lensDirection == cam.lensDirection).toList();
      final base = switch (cam.lensDirection) {
        CameraLensDirection.back => 'Back camera',
        CameraLensDirection.front => 'Front camera',
        CameraLensDirection.external => 'External camera',
      };
      return same.length > 1 ? '$base ${same.indexOf(cam) + 1}' : base;
    }
    return cam.name.split('<').first.trim();
  }
}
