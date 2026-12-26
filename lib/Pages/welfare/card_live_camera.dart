// lib/pages/welfare/card_live_camera.dart
//
// Live camera for reading a CNIC (user, 2026-12-03: "add live camera").
// Shows the camera picture with a card-shaped frame; every moment it takes a
// still and reads the printed English text (Windows text reader on PCs, ML
// Kit on phones, see services/card_photo_reader.dart); the barcode / QR is
// read only when the text gives no CNIC. Fields found in different stills
// are joined. Nothing is saved from here: every still is deleted after
// reading.
//
// 2026-12-10 (user: "live camera not working, taken picture not working …
// taking a lot more time … only focus on text retrieval"; "can we mark what
// is read from where in the camera?"):
// - no card picture, blurring or keeping of stills any more;
// - stills are read whole and upright by the kept Windows reader (~0.1–0.3 s
//   instead of several seconds);
// - under the camera: the last still read, with a coloured box around every
//   field found (CNIC, name, father, birth date, phone) and a grey box where
//   the Urdu name is printed (no reader here can read Nastaliq: it is typed);
// - a phone number written on a copy: the number seen most often over the
//   stills is taken, so one misread still no longer blocks it.

import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'dart:async';
import 'dart:convert' show LineSplitter;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:hive_flutter/hive_flutter.dart';

import '../../services/card_photo_reader.dart';
import '../../services/urdu_line_reader.dart';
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

/// Camera that stays open on the entry page (user, 2026-12-09: thousands of
/// card copies). It reads card after card: every card read goes to [onRead]
/// at once. While [paused] (the form holds a card not saved yet) it takes no
/// stills. A card is given only once: the same CNIC again is ignored until
/// another card was read, or [readAgainToken] changes.
Widget cardLiveCameraPanel({
  Key? key,
  required ValueChanged<CnicParsedResult> onRead,
  bool paused = false,
  int readAgainToken = 0,
}) =>
    _CardLiveCameraDialog(key: key, auto: true, onRead: onRead, paused: paused, readAgainToken: readAgainToken);

/// Whether the live picture is mirrored, remembered on this device
/// (`app_settings`). Default: mirrored back on Windows (the Windows camera
/// add-on shows a selfie-style picture).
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

/// Box colours on the picture (fixed: they sit on a photo, not on the theme).
const _markColors = <CardMarkKind, Color>{
  CardMarkKind.cnic: Color(0xFF16A34A),
  CardMarkKind.name: Color(0xFF2563EB),
  CardMarkKind.father: Color(0xFF9333EA),
  CardMarkKind.dob: Color(0xFFEA580C),
  CardMarkKind.phone: Color(0xFFDB2777),
  CardMarkKind.urdu: Color(0xFF64748B),
};

/// The last still read, kept in memory only (never written anywhere), with
/// where each field was found.
class _Shot {
  const _Shot(this.bytes, this.width, this.height, this.marks);
  final Uint8List bytes;
  final int width, height;
  final List<CardMark> marks;
}

class _CardLiveCameraDialog extends StatefulWidget {
  const _CardLiveCameraDialog({super.key, required this.auto, this.onRead, this.paused = false, this.readAgainToken = 0});
  final bool auto;

  /// Set = the panel on the entry page (no dialog, keeps reading).
  final ValueChanged<CnicParsedResult>? onRead;
  final bool paused;
  final int readAgainToken;
  bool get embedded => onRead != null;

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

  /// A controller to close once the photo being taken is done: closing it
  /// in the middle of taking a photo crashed the camera add-on.
  CameraController? _disposeAfterShot;

  String? _lastNote; // a problem to show (blurry, reader error …)
  String? _codeNote; // what the barcode / QR gave
  String _liveText = ''; // first words of the last still
  _Shot? _shot; // last still with its boxes
  int? _lastMs; // how long the last read took

  /// Phone numbers seen on the stills of the card being read, with counts.
  final Map<String, int> _phones = {};
  MobileProblem _phoneSeenProblem = MobileProblem.none;

  /// Panel: the CNIC last given to the form (that card is ignored while it
  /// stays under the camera), and the try at which the current card was
  /// complete.
  String _lastGiven = '';
  int? _cnicAtTry;
  int? _readyAtTry;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    CardPhotoReader.warmUp();
    UrduLineReader.warmUp();
    _start();
  }

  /// Phones: the camera must be let go when the app leaves the screen (and
  /// opened again on return). Not on Windows.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!CardPhotoReader.isPhone || _closing) return;
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      final ctrl = _ctrl;
      if (ctrl == null) return;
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
    _camera ??= _cameras.firstWhere((c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => _cameras.firstWhere((c) => c.lensDirection == CameraLensDirection.external, orElse: () => _cameras.first));
    await _open(_camera!);
  }

  String _cameraProblem(Object e) {
    final code = e is CameraException ? e.code.toLowerCase() : '';
    if (code.contains('denied') || code.contains('permission')) {
      return CardPhotoReader.isPhone
          ? 'GMWF is not allowed to use the camera. Open the phone\'s Settings › Apps › GMWF › Permissions, '
              'allow Camera, then press Try again.'
          : 'Windows does not let GMWF use the camera. Turn on camera access in Windows Settings › '
              'Privacy & security › Camera, then press Try again.';
    }
    if (code.contains('restricted')) return 'The camera is blocked on this device (parental or work controls).';
    final detail = e is CameraException ? (e.description ?? e.code) : '$e';
    return 'The camera could not be started. Is another app using it? Close it and press Try again. ($detail)';
  }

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
    // Windows: the camera's best size (small card text needs the pixels);
    // phones: Full HD.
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
    if (widget.auto) {
      _loop = Timer.periodic(Duration(milliseconds: CardPhotoReader.isPhone ? 1200 : 900), (_) => _readOnce());
    }
  }

  @override
  void didUpdateWidget(covariant _CardLiveCameraDialog old) {
    super.didUpdateWidget(old);
    if (old.readAgainToken != widget.readAgainToken) {
      _lastGiven = '';
      _newCard();
    }
  }

  /// Forget what was gathered for the card being read.
  void _newCard() {
    _found = CnicParsedResult.empty();
    _cnicAtTry = null;
    _readyAtTry = null;
    _phones.clear();
    _phoneSeenProblem = MobileProblem.none;
    _codeNote = null;
  }

  /// The phone seen most often; a tie between different numbers = doubtful.
  ({String phone, MobileProblem problem}) _bestPhone() {
    if (_phones.isEmpty) return (phone: '', problem: _phoneSeenProblem);
    final sorted = _phones.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final tie = sorted.length > 1 && sorted[1].value == sorted[0].value;
    final problem = tie || sorted.length > 1
        ? MobileProblem.doubtful
        : _phoneSeenProblem == MobileProblem.unclear || _phoneSeenProblem == MobileProblem.several
            ? MobileProblem.doubtful
            : _phoneSeenProblem;
    return (phone: sorted.first.key, problem: problem);
  }

  CnicParsedResult _withPhone(CnicParsedResult r) {
    final p = _bestPhone();
    return CnicParsedResult(
      cnic: r.cnic,
      name: r.name,
      nameUrdu: r.nameUrdu,
      fatherNameUrdu: r.fatherNameUrdu,
      fatherName: r.fatherName,
      dob: r.dob,
      rawText: r.rawText,
      isSuccess: r.isSuccess,
      phone: p.phone,
      phoneProblem: p.problem,
      cnicDoubt: r.cnicDoubt,
    );
  }

  Future<void> _readOnce({bool manual = false}) async {
    final ctrl = _ctrl;
    if (_busy || _closing || ctrl == null || !ctrl.value.isInitialized) return;
    if (widget.embedded && widget.paused) return;
    _busy = true;
    if (manual) setState(() => _lastNote = 'Reading the photo…');
    String? path;
    String? prepared;
    try {
      final shot = await ctrl.takePicture();
      path = shot.path;
      if (!mounted || _closing) return;
      final sw = Stopwatch()..start();
      final front = await CardPhotoReader.readCardFront(path,
          mirror: CardPhotoReader.isPhone && _mirror, quick: widget.auto && !manual);
      prepared = front.preparedPath;
      if (!mounted || _closing) return;
      final res = front.res;
      final parsed = res.ok ? CnicParserUtil.parseCardFrontText(res.text) : CnicParsedResult.empty();
      // The barcode / QR (back of the card) only when the text gave no CNIC:
      // every "Take photo", every third live still.
      var code = (codeFound: false, read: CnicParsedResult.empty());
      if (parsed.cnic.isEmpty && (manual || _tries % 3 == 0)) {
        code = await CardPhotoReader.readCode(prepared ?? path);
        if (!mounted || _closing) return;
      }
      _tries++;
      _lastMs = sw.elapsedMilliseconds;

      // Panel: a still is used only when it shows a CNIC, or belongs to the
      // card already being read. The card just given is ignored.
      final stillCnic = CnicParserUtil.normalizeCnic(code.read.cnic.isNotEmpty ? code.read.cnic : parsed.cnic);
      final use = !widget.embedded || (stillCnic.isNotEmpty ? stillCnic != _lastGiven : _found.cnic.isNotEmpty);
      if (stillCnic.isNotEmpty && _found.cnic.isNotEmpty && CnicParserUtil.normalizeCnic(_found.cnic) != stillCnic) {
        _newCard(); // another card came under the camera
      }
      if (use && code.codeFound) {
        _codeNote = code.read.cnic.isNotEmpty
            ? 'Card code read: CNIC ${code.read.cnic}. Now show the FRONT for the name.'
            : 'A code was found on the card, but it holds no readable CNIC. Show the FRONT of the card.';
        if (code.read.isSuccess) _found = CardPhotoReader.mergeReads(_found, code.read);
      }
      var stillPhone = '';
      if (use && res.ok) {
        _found = CardPhotoReader.mergeReads(_found, parsed);
        final m = CnicParserUtil.readMobile(res.text);
        stillPhone = m.phone;
        if (m.phone.isNotEmpty) _phones[m.phone] = (_phones[m.phone] ?? 0) + 1;
        if (m.problem != MobileProblem.none && _phoneSeenProblem == MobileProblem.none) _phoneSeenProblem = m.problem;
      }
      if (_found.cnic.isNotEmpty) _cnicAtTry ??= _tries;

      // What was read where: this still, with boxes (memory only).
      if (res.ok && front.read.hasBoxes) {
        try {
          final bytes = await File(prepared ?? path).readAsBytes();
          _shot = _Shot(bytes, front.read.width, front.read.height,
              CardPhotoReader.marksFor(front.read, parsed, phone: stillPhone));
        } catch (e, st) {
          logQuiet(e, st, 'card_live_camera#shot');
        }
      }
      _liveText = res.ok
          ? const LineSplitter().convert(res.text).map((l) => l.trim()).where((l) => l.length > 1).take(5).join('  ·  ')
          : '';
      final gotSomething = parsed.cnic.isNotEmpty || parsed.name.isNotEmpty || code.read.isSuccess;
      _lastNote = gotSomething
          ? null
          : !res.ok && res.error.isNotEmpty && res.error != CardPhotoReader.noTextMessage
              ? res.error
              : !manual
                  ? null
                  : 'Nothing read on that photo. Hold the card closer (filling the frame), flat and still, '
                      'in good light without glare, then take it again.';
      setState(() {});

      // Done when CNIC + name are found (a CNIC alone after waiting a little:
      // old cards have an Urdu-only name). Then one more still is waited for
      // a phone written on a copy, unless one is already seen.
      final waited = _cnicAtTry != null && _tries - _cnicAtTry! >= (widget.embedded ? 1 : 2);
      final ready = CardPhotoReader.isComplete(_found) ||
          (_found.cnic.isNotEmpty && waited) ||
          (CardPhotoReader.isPhone && code.read.cnic.isNotEmpty && use);
      if (ready) _readyAtTry ??= _tries;
      if (ready && (_phones.isNotEmpty || _tries - _readyAtTry! >= 1 || manual)) {
        final given = _withPhone(_found);
        if (widget.embedded) {
          _lastGiven = CnicParserUtil.normalizeCnic(given.cnic);
          _newCard();
          setState(() {});
          widget.onRead!(given);
        } else {
          _finish();
        }
      }
    } catch (e) {
      if (mounted && !_closing && (manual || _tries > 2)) {
        setState(() => _lastNote = 'The photo could not be taken ($e). Try again.');
      }
      _tries++;
    } finally {
      _busy = false;
      final later = _disposeAfterShot;
      _disposeAfterShot = null;
      later?.dispose();
      for (final p in [prepared, path]) {
        if (p == null) continue;
        try {
          final f = File(p);
          if (f.existsSync()) f.deleteSync();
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
    Navigator.pop(context, cancel ? null : _withPhone(_found));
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

  /// The camera picture in its own shape (never stretched), mirrored when
  /// [_mirror].
  Widget _cameraPicture(BuildContext context, CameraController ctrl) {
    final ps = ctrl.value.previewSize ?? const Size(1280, 720);
    final long = math.max(ps.width, ps.height);
    final short = math.min(ps.width, ps.height);
    final upright = CardPhotoReader.isPhone && MediaQuery.orientationOf(context) == Orientation.portrait;
    final Widget preview = _mirror
        ? Transform(alignment: Alignment.center, transform: Matrix4.diagonal3Values(-1, 1, 1), child: CameraPreview(ctrl))
        : CameraPreview(ctrl);
    return FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(width: upright ? short : long, height: upright ? long : short, child: preview),
    );
  }

  /// The last still read, with a coloured box around each field found.
  Widget _readPicture(GComfortColors c) {
    final s = _shot;
    if (s == null || s.width <= 0 || s.height <= 0) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('What was read, and where (last picture)', style: GText.caption(c.textSecondary)),
      const SizedBox(height: 4),
      ClipRRect(
        borderRadius: BorderRadius.circular(Gr.r2),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 240),
          child: AspectRatio(
            aspectRatio: s.width / s.height,
            child: Stack(fit: StackFit.expand, children: [
              Image.memory(s.bytes, fit: BoxFit.fill, gaplessPlayback: true, cacheWidth: 1000),
              CustomPaint(painter: _MarksPainter(s)),
            ]),
          ),
        ),
      ),
      const SizedBox(height: 4),
      Wrap(spacing: Gsp.sp3, runSpacing: 2, children: [
        for (final k in CardMarkKind.values)
          if (s.marks.any((m) => m.kind == k))
            Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 10, height: 10, decoration: BoxDecoration(color: _markColors[k], borderRadius: BorderRadius.circular(2))),
              const SizedBox(width: 4),
              Text(_kindLabel(k), style: GText.caption(c.textSecondary)),
            ]),
      ]),
      if (s.marks.any((m) => m.kind == CardMarkKind.urdu))
        Text('Grey boxes: the Urdu name is printed there. It cannot be read by the camera: type it.',
            style: GText.caption(c.textMuted)),
    ]);
  }

  static String _kindLabel(CardMarkKind k) => switch (k) {
        CardMarkKind.cnic => 'CNIC',
        CardMarkKind.name => 'Name',
        CardMarkKind.father => 'Father / husband',
        CardMarkKind.dob => 'Date of birth',
        CardMarkKind.phone => 'Phone',
        CardMarkKind.urdu => 'Urdu (type it)',
      };

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final ctrl = _ctrl;
    final phone = CardPhotoReader.isPhone;
    final hasSome = _found.cnic.isNotEmpty || _found.name.isNotEmpty;

    Widget row(String label, String value, CardMarkKind kind) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Icon(value.isEmpty ? Icons.radio_button_unchecked_rounded : GIcons.checkCircle,
                size: 16, color: value.isEmpty ? c.textMuted : _markColors[kind]),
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
            FilledButton.icon(onPressed: _start, icon: const Icon(Icons.refresh_rounded, size: 18), label: const Text('Try again')),
          ]),
        ),
      );
    } else if (ctrl == null || !ctrl.value.isInitialized) {
      preview = GmwfLoading(message: 'Starting the camera…');
    } else {
      preview = Stack(fit: StackFit.expand, children: [
        _cameraPicture(context, ctrl),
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
                phone ? 'Hold the card (front or back) so it fills the frame' : 'Hold the FRONT of the card in the frame, flat and still',
                textAlign: TextAlign.center,
                style: GText.caption(Colors.white),
              ),
            ),
          ),
        ),
      ]);
    }

    Widget pictureBox() => LayoutBuilder(builder: (context, box) {
          final screenH = MediaQuery.sizeOf(context).height;
          final w = box.maxWidth;
          final h = (w / (phone ? 3 / 4 : 16 / 9)).clamp(160.0, screenH * 0.42);
          return SizedBox(width: w, height: h, child: ClipRect(child: ColoredBox(color: Colors.black, child: preview)));
        });

    Widget tools() => Wrap(spacing: Gsp.sp2, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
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
                  DropdownMenuItem(value: cam, child: Text(_cameraLabel(cam), overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (cam) {
                if (cam != null && cam != _camera && !_busy) _open(cam);
              },
            ),
        ]);

    Widget seen() => Text(
          _liveText.isEmpty
              ? 'Text seen: nothing yet'
              : 'Text seen${_lastMs == null ? '' : ' ($_lastMs ms)'}: $_liveText',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: GText.caption(c.textSecondary),
        );

    if (widget.embedded) {
      final paused = widget.paused;
      final status = _error != null
          ? ''
          : paused
              ? 'Paused: save this entry (Enter) or clear it (Esc), then the next card is read.'
              : _found.cnic.isNotEmpty
                  ? 'Card ${_found.cnic} found, reading the rest…'
                  : 'Ready: put the next card (or copy) under the camera.';
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(borderRadius: BorderRadius.circular(Gr.r3), child: pictureBox()),
          const SizedBox(height: 4),
          tools(),
          if (status.isNotEmpty)
            Row(children: [
              Icon(paused ? Icons.pause_circle_rounded : Icons.document_scanner_rounded,
                  size: 16, color: paused ? c.warning : c.brand),
              const SizedBox(width: Gsp.sp2),
              Expanded(child: Text(status, style: GText.caption(paused ? c.warning : c.textSecondary))),
            ]),
          if (_tries > 0 && _error == null && !paused) ...[const SizedBox(height: 4), seen()],
          if (_lastNote != null && !paused) ...[
            const SizedBox(height: 4),
            Text(_lastNote!, style: GText.caption(c.warning)),
          ],
          if (_shot != null) ...[const SizedBox(height: Gsp.sp2), _readPicture(c)],
        ],
      );
    }

    final best = _bestPhone();
    if (phone) return _phoneScreen(context, c, ctrl, preview, best.phone, hasSome);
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
            pictureBox(),
            Padding(padding: const EdgeInsets.fromLTRB(12, 6, 12, 0), child: tools()),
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
                              : 'Reading… (picture $_tries). Closes by itself when the card is read.',
                  style: GText.caption(c.textSecondary),
                ),
                if (_tries > 0 && _error == null) ...[const SizedBox(height: 4), seen()],
                if (_codeNote != null) ...[
                  const SizedBox(height: 4),
                  Text(_codeNote!, style: GText.caption(c.info)),
                ],
                if (_lastNote != null) ...[
                  const SizedBox(height: 4),
                  Text(_lastNote!, style: GText.caption(_busy ? c.info : c.warning)),
                ],
                const SizedBox(height: Gsp.sp2),
                row('CNIC', _found.cnic, CardMarkKind.cnic),
                row('Name', _found.name, CardMarkKind.name),
                if (_found.nameUrdu.isNotEmpty) row('Name (Urdu)', _found.nameUrdu, CardMarkKind.urdu),
                row('Father / husband', _found.fatherName, CardMarkKind.father),
                row('Date of birth', _found.dob, CardMarkKind.dob),
                row('Phone (on copy)', best.phone, CardMarkKind.phone),
                if (_shot != null) ...[const SizedBox(height: Gsp.sp2), _readPicture(c)],
                const SizedBox(height: Gsp.sp1),
                Text(
                    'English text and barcode / QR are read. The Urdu name is read when the card is sharp and upright: '
                    'always compare it with the card.',
                    style: GText.caption(c.textMuted)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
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

  /// Phones: the whole screen (2026-12-22, user: "in the mobile the user
  /// interface is bad"). Picture on top filling what is left, what was found
  /// as a small grid, and the buttons always at the bottom within reach of the
  /// thumb. No scrolling to reach a button, no reader's raw text.
  Widget _phoneScreen(BuildContext context, GComfortColors c, CameraController? ctrl, Widget preview, String phoneNo,
      bool hasSome) {
    Widget found(String label, String value, CardMarkKind kind) => Container(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: 6),
          decoration: BoxDecoration(
            color: value.isEmpty ? c.surfaceSunken : _markColors[kind]!.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(Gr.r2),
            border: Border.all(color: value.isEmpty ? c.border : _markColors[kind]!.withValues(alpha: 0.5)),
          ),
          child: Row(children: [
            Icon(value.isEmpty ? Icons.radio_button_unchecked_rounded : GIcons.checkCircle,
                size: 16, color: value.isEmpty ? c.textMuted : _markColors[kind]),
            const SizedBox(width: 6),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary)),
                Text(value.isEmpty ? 'Not read yet' : value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: value.isEmpty ? GText.body2(c.textMuted) : GText.body2Bold(c.textPrimary)),
              ]),
            ),
          ]),
        );

    final status = _error != null
        ? ''
        : !widget.auto
            ? 'Fill the frame with the card, then press Take photo.'
            : _tries == 0
                ? 'Starting to read…'
                : _found.cnic.isEmpty
                    ? 'Reading… hold the card still and fill the frame.'
                    : 'Card found. Reading the rest…';
    final note = _lastNote ?? _codeNote;

    Widget overlayButton({required IconData icon, required String label, VoidCallback? onTap}) => Material(
          color: Colors.black.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(22),
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 18, color: Colors.white),
                const SizedBox(width: 6),
                Text(label, style: GText.caption(Colors.white).copyWith(fontWeight: FontWeight.w600)),
              ]),
            ),
          ),
        );

    CameraDescription? other;
    if (_cameras.length > 1 && _camera != null) {
      other = _cameras[(_cameras.indexOf(_camera!) + 1) % _cameras.length];
    }

    return Dialog.fullscreen(
      backgroundColor: c.surface,
      child: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, 6, 4, 6),
            child: Row(children: [
              Expanded(
                child: Text(widget.auto ? 'Scan the card' : 'Photo of the card',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body1Bold(c.textPrimary)),
              ),
              TextButton.icon(
                onPressed: () => _finish(cancel: true),
                icon: const Icon(GIcons.close, size: 18),
                label: const Text('Close'),
              ),
            ]),
          ),
          Expanded(
            child: ClipRect(
              child: ColoredBox(
                color: Colors.black,
                child: Stack(fit: StackFit.expand, children: [
                  preview,
                  if (_error == null)
                    PositionedDirectional(
                      top: Gsp.sp2,
                      start: Gsp.sp2,
                      end: Gsp.sp2,
                      child: Row(children: [
                        overlayButton(
                          icon: Icons.flip_rounded,
                          label: _mirror ? 'Flipped' : 'Flip picture',
                          onTap: _toggleMirror,
                        ),
                        const Spacer(),
                        if (other != null)
                          overlayButton(
                            icon: Icons.cameraswitch_rounded,
                            label: 'Other camera',
                            onTap: _busy ? null : () => _open(other!),
                          ),
                      ]),
                    ),
                ]),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2, Gsp.sp3, Gsp.sp3),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              if (status.isNotEmpty)
                Row(children: [
                  Icon(_found.cnic.isEmpty ? Icons.document_scanner_rounded : GIcons.checkCircle,
                      size: 16, color: _found.cnic.isEmpty ? c.brand : c.success),
                  const SizedBox(width: 6),
                  Expanded(child: Text(status, style: GText.caption(c.textSecondary))),
                ]),
              if (note != null) ...[
                const SizedBox(height: 4),
                Text(note, maxLines: 3, overflow: TextOverflow.ellipsis, style: GText.caption(_busy ? c.info : c.warning)),
              ],
              if (_found.cnicDoubt.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text('The number was also read as ${_found.cnicDoubt}. Compare it with the card.',
                    style: GText.caption(c.warning)),
              ],
              const SizedBox(height: Gsp.sp2),
              found('CNIC', _found.cnic, CardMarkKind.cnic),
              const SizedBox(height: 6),
              Row(children: [
                Expanded(child: found('Name', _found.name, CardMarkKind.name)),
                const SizedBox(width: 6),
                Expanded(child: found('Father / husband', _found.fatherName, CardMarkKind.father)),
              ]),
              const SizedBox(height: 6),
              Row(children: [
                Expanded(child: found('Date of birth', _found.dob, CardMarkKind.dob)),
                const SizedBox(width: 6),
                Expanded(child: found('Phone on copy', phoneNo, CardMarkKind.phone)),
              ]),
              const SizedBox(height: 4),
              Text(
                  _found.nameUrdu.isNotEmpty
                      ? 'Urdu name read: ${_found.nameUrdu}. Compare it with the card.'
                      : 'The Urdu name is read when the card is sharp. If it is not, type it in the form.',
                  style: GText.caption(_found.nameUrdu.isNotEmpty ? c.textPrimary : c.textMuted)),
              const SizedBox(height: Gsp.sp2),
              Row(children: [
                if (!widget.auto) ...[
                  Expanded(
                    child: SizedBox(
                      height: 50,
                      child: FilledButton.icon(
                        onPressed: (ctrl == null || _error != null || _busy) ? null : () => _readOnce(manual: true),
                        icon: const Icon(Icons.photo_camera_rounded, size: 20),
                        label: Text(_busy ? 'Reading…' : 'Take photo', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                  ),
                  const SizedBox(width: Gsp.sp2),
                ],
                Expanded(
                  child: SizedBox(
                    height: 50,
                    child: (widget.auto ? FilledButton.icon : OutlinedButton.icon)(
                      onPressed: hasSome ? () => _finish() : null,
                      icon: const Icon(GIcons.checkCircle, size: 20),
                      label: const Text('Use this', maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }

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

/// Draws the field boxes over the still (picture pixels → widget size).
class _MarksPainter extends CustomPainter {
  _MarksPainter(this.shot);
  final _Shot shot;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / shot.width, sy = size.height / shot.height;
    for (final m in shot.marks) {
      final color = _markColors[m.kind]!;
      final r = Rect.fromLTRB(m.rect.left * sx - 3, m.rect.top * sy - 3, m.rect.right * sx + 3, m.rect.bottom * sy + 3);
      final urdu = m.kind == CardMarkKind.urdu;
      canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(3)),
          Paint()..color = color.withValues(alpha: urdu ? 0.12 : 0.18));
      canvas.drawRRect(
          RRect.fromRectAndRadius(r, const Radius.circular(3)),
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = urdu ? 1.5 : 2);
      final tp = TextPainter(
        text: TextSpan(
            text: ' ${m.label} ',
            style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700, backgroundColor: color)),
        textDirection: TextDirection.ltr,
      )..layout();
      final y = r.top - tp.height >= 0 ? r.top - tp.height : r.bottom;
      tp.paint(canvas, Offset(r.left.clamp(0, math.max(0, size.width - tp.width)).toDouble(), y));
    }
  }

  @override
  bool shouldRepaint(_MarksPainter old) => !identical(old.shot, shot);
}
