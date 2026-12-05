// lib/pages/welfare/card_live_camera.dart
//
// Live camera for reading the FRONT of a CNIC (user, 2026-12-03: "add live
// camera"). Shows the webcam picture with a card-shaped frame; every moment it
// takes a still, lets the Windows text reader read it (English only, see
// services/card_photo_reader.dart) and stops by itself once the CNIC and the
// name are found. Fields found in different frames are joined. The result
// goes to the "Check the card details" box; nothing is saved from here.
//
// Windows desktop only (camera_windows); stills are deleted after reading.

import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;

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

class _CardLiveCameraDialog extends StatefulWidget {
  const _CardLiveCameraDialog({required this.auto});
  final bool auto;

  @override
  State<_CardLiveCameraDialog> createState() => _CardLiveCameraDialogState();
}

class _CardLiveCameraDialogState extends State<_CardLiveCameraDialog> {
  List<CameraDescription> _cameras = const [];
  CameraDescription? _camera;
  CameraController? _ctrl;
  String? _error;
  bool _closing = false;
  bool _busy = false; // one still at a time
  int _tries = 0;
  CnicParsedResult _found = CnicParsedResult.empty();
  Timer? _loop;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      _cameras = await availableCameras();
    } catch (e) {
      if (mounted) setState(() => _error = 'The camera could not be opened ($e).');
      return;
    }
    if (_cameras.isEmpty) {
      if (mounted) setState(() => _error = 'No camera found on this PC. Connect a webcam, or use "Choose photo".');
      return;
    }
    // A camera facing away from the user (document / external camera) first.
    _camera = _cameras.firstWhere((c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => _cameras.firstWhere((c) => c.lensDirection == CameraLensDirection.external, orElse: () => _cameras.first));
    await _open(_camera!);
  }

  Future<void> _open(CameraDescription cam) async {
    _loop?.cancel();
    final old = _ctrl;
    setState(() {
      _ctrl = null;
      _error = null;
    });
    await old?.dispose();
    // Highest resolution: small card text needs every pixel.
    final ctrl = CameraController(cam, CardPhotoReader.isPhone ? ResolutionPreset.high : ResolutionPreset.max, enableAudio: false);
    try {
      await ctrl.initialize();
    } catch (e) {
      await ctrl.dispose();
      if (mounted) setState(() => _error = 'The camera could not be started. Is another app using it? ($e)');
      return;
    }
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
      _loop = Timer.periodic(Duration(milliseconds: CardPhotoReader.isPhone ? 900 : 1500), (_) => _readOnce());
    }
  }

  String? _lastNote; // what the last "Take photo" gave, for the user
  String? _codeNote; // what the barcode / QR on the back gave

  Future<void> _readOnce({bool manual = false}) async {
    final ctrl = _ctrl;
    if (_busy || _closing || ctrl == null || !ctrl.value.isInitialized) return;
    _busy = true;
    if (manual) setState(() => _lastNote = 'Reading the photo…');
    String? path;
    try {
      final shot = await ctrl.takePicture();
      path = shot.path;
      // Back of the card: barcode / QR first (fast); front: the text.
      final code = await CardPhotoReader.readCode(path);
      var gotSomething = false;
      if (code.codeFound) {
        _codeNote = code.read.cnic.isNotEmpty
            ? 'Card code read: CNIC ${code.read.cnic}. Now show the FRONT for the name.'
            : 'A code was found on the card, but it holds no readable CNIC. Show the FRONT of the card.';
        if (code.read.isSuccess) {
          gotSomething = true;
          _found = CardPhotoReader.mergeReads(_found, code.read);
        }
      }
      if (!mounted || _closing) return;
      final res = await CardPhotoReader.readText(path);
      if (!mounted || _closing) return;
      _tries++;
      if (res.ok) {
        final read = CnicParserUtil.parseCardFrontText(res.text);
        gotSomething = gotSomething ||
            read.cnic.isNotEmpty ||
            read.name.isNotEmpty ||
            read.fatherName.isNotEmpty ||
            read.dob.isNotEmpty;
        _found = CardPhotoReader.mergeReads(_found, read);
      }
      _lastNote = gotSomething
          ? null
          : !res.ok && res.error.isNotEmpty && !res.error.startsWith('No text found')
              // A real problem with the reader: always show it (it was hidden
              // in live mode, so the camera seemed to read nothing for ever).
              ? res.error
              : !manual
                  ? null
                  : 'Nothing read on that photo. Hold the card closer (filling the frame), flat and still, '
                  'in good light without glare, then take it again.';
      setState(() {});
      // Done when CNIC + name are found; on a phone a CNIC read from the
      // card's code is also enough (the back has no printed name).
      if (CardPhotoReader.isComplete(_found) || (CardPhotoReader.isPhone && code.read.cnic.isNotEmpty)) _finish();
    } catch (e) {
      // Live: a missed still is fine; the next one tries again.
      if (mounted && (manual || _tries > 2)) setState(() => _lastNote = 'The photo could not be taken ($e). Try again.');
      _tries++;
    } finally {
      _busy = false;
      if (path != null) {
        try {
          File(path).deleteSync();
        } catch (_) {}
      }
    }
  }

  void _finish({bool cancel = false}) {
    if (_closing) return;
    _closing = true;
    _loop?.cancel();
    Navigator.pop(context, cancel ? null : _found);
  }

  @override
  void dispose() {
    _closing = true;
    _loop?.cancel();
    _ctrl?.dispose();
    super.dispose();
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
            SizedBox(width: 130, child: Text(label, style: GText.caption(c.textSecondary))),
            Expanded(
              child: Text(value.isEmpty ? '—' : value,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
            ),
          ]),
        );

    Widget preview;
    if (_error != null) {
      preview = Center(
        child: Padding(
          padding: const EdgeInsets.all(Gsp.sp4),
          child: Text(_error!, textAlign: TextAlign.center, style: GText.body2(c.danger)),
        ),
      );
    } else if (ctrl == null || !ctrl.value.isInitialized) {
      preview = Center(child: CircularProgressIndicator(color: c.brand));
    } else {
      preview = Stack(fit: StackFit.expand, children: [
        FittedBox(
          fit: BoxFit.cover,
          clipBehavior: Clip.hardEdge,
          // The box must have the camera's own shape, or the picture is
          // stretched. Phones report the size in landscape while the preview
          // is shown upright, so width and height are swapped there.
          child: SizedBox(
            width: phone ? (ctrl.value.previewSize?.height ?? 720) : (ctrl.value.previewSize?.width ?? 1280),
            height: phone ? (ctrl.value.previewSize?.width ?? 1280) : (ctrl.value.previewSize?.height ?? 720),
            // The Windows camera add-on always mirrors its picture (like a
            // selfie), which shows card text backwards. Mirror it back so the
            // card looks as it is. The stills that are read are not mirrored.
            child: Platform.isWindows
                ? Transform(
                    alignment: Alignment.center,
                    transform: Matrix4.diagonal3Values(-1, 1, 1),
                    child: CameraPreview(ctrl),
                  )
                : CameraPreview(ctrl),
          ),
        ),
        // Card-shaped guide (85.6 × 54 mm).
        Center(
          child: FractionallySizedBox(
            widthFactor: 0.78,
            child: AspectRatio(
              aspectRatio: 85.6 / 54,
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
          left: 0,
          right: 0,
          bottom: Gsp.sp3,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 6),
              decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(20)),
              child: Text(
                CardPhotoReader.isPhone
                    ? 'Hold the card (front or back) inside the frame'
                    : 'Hold the FRONT of the card inside the frame, flat and still',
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
        child: SingleChildScrollView(child: Column(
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
                      style: GText.body1Bold(c.textPrimary)),
                ),
                if (_cameras.length > 1)
                  DropdownButton<CameraDescription>(
                    value: _camera,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final cam in _cameras)
                        DropdownMenuItem(value: cam, child: Text(cam.name.split('<').first.trim(), overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (cam) {
                      if (cam != null && cam != _camera) _open(cam);
                    },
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
              return SizedBox(width: w, height: h, child: ClipRect(child: ColoredBox(color: Colors.black, child: preview)));
            }),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(
                  _error != null
                      ? ''
                      : !widget.auto
                          ? 'Hold the card in the frame and press "Take photo". Take more photos to fill missing fields.'
                          : _tries == 0
                              ? 'Reading starts in a moment…'
                              : CardPhotoReader.isPhone
                                  ? 'Reading… (try $_tries). Closes by itself when the CNIC is read.'
                                  : 'Reading… (try $_tries). Closes by itself when the CNIC and name are found.',
                  style: GText.caption(c.textSecondary),
                ),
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
                Text(CardPhotoReader.isPhone ? 'English text and barcode / QR are read. Urdu is not read: type an Urdu name yourself.' : 'English text only: Urdu is not read by Windows.',
                    style: GText.caption(c.textMuted)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
              child: Wrap(alignment: WrapAlignment.end, spacing: Gsp.sp3, children: [
                TextButton(onPressed: () => _finish(cancel: true), child: const Text('Cancel')),
                if (!widget.auto)
                  FilledButton.icon(
                    onPressed: (ctrl == null || _error != null || _busy) ? null : () => _readOnce(manual: true),
                    icon: const Icon(Icons.photo_camera_rounded, size: 18),
                    label: Text(_busy ? 'Reading…' : 'Take photo'),
                  ),
                (widget.auto ? FilledButton.icon : OutlinedButton.icon)(
                  onPressed: hasSome ? () => _finish() : null,
                  icon: const Icon(GIcons.checkCircle, size: 18),
                  label: const Text('Use what was found'),
                ),
              ]),
            ),
          ],
        )),
      ),
    );
  }
}
