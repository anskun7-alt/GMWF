// lib/widgets/photo_viewer.dart
//
// One look for every profile / student photo in the app (2026-12-03):
//   - GmwfPhotoViewer.show: the photo full size (zoomable), name under it,
//     "Change photo" and "Close".
//   - GmwfPhotoSource.pick: "Take photo" / "Choose from gallery", a bottom
//     sheet on phones and a small dialog on desktop.
// Screens keep their own saving code; these widgets only show and ask.

import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:image_picker/image_picker.dart';

import '../services/image_upload_service.dart';

class GmwfPhotoViewer {
  GmwfPhotoViewer._();

  /// [source] is a URL or base64 photo. [onChange] null = no "Change photo".
  static Future<void> show(
    BuildContext context, {
    required String source,
    String? title,
    String? subtitle,
    VoidCallback? onChange,
    bool urdu = false,
  }) {
    final Uint8List? bytes = source.startsWith('http') ? null : ImageUploadService.decodeBase64ToBytes(source);
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (ctx) {
        final c = ctx.comfort;
        final size = MediaQuery.sizeOf(ctx);
        final side = (size.shortestSide * 0.8).clamp(240.0, 560.0);
        Widget broken() => Container(
              width: side,
              height: side,
              color: c.surfaceSunken,
              alignment: Alignment.center,
              child: Icon(GIcons.image, size: 48, color: c.textMuted),
            );
        final img = bytes != null
            ? Image.memory(bytes, fit: BoxFit.contain, errorBuilder: (_, _, _) => broken())
            : Image.network(source, fit: BoxFit.contain, errorBuilder: (_, _, _) => broken());
        return Directionality(
          textDirection: urdu ? TextDirection.rtl : TextDirection.ltr,
          child: Dialog(
            backgroundColor: c.surface,
            insetPadding: const EdgeInsets.all(Gsp.sp4),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Gr.r4)),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: side + Gsp.sp4 * 2),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp2, Gsp.sp2),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        if (title != null && title.isNotEmpty)
                          Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: _nameStyle(title, GText.h3(c.textPrimary))),
                        if (subtitle != null && subtitle.isNotEmpty)
                          Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
                      ]),
                    ),
                    IconButton(
                      tooltip: urdu ? 'بند کریں' : 'Close',
                      onPressed: () => Navigator.pop(ctx),
                      icon: Icon(GIcons.close, color: c.textSecondary),
                    ),
                  ]),
                ),
                Container(
                  height: side,
                  margin: const EdgeInsets.symmetric(horizontal: Gsp.sp4),
                  decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(Gr.r3)),
                  clipBehavior: Clip.antiAlias,
                  child: InteractiveViewer(maxScale: 5, child: Center(child: img)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp2, Gsp.sp4, 0),
                  child: Text(urdu ? 'بڑا کرنے کے لیے انگلیوں یا ماؤس کے پہیے سے زوم کریں' : 'Pinch or scroll to zoom',
                      textAlign: TextAlign.center, style: GText.caption(c.textMuted)),
                ),
                Padding(
                  padding: const EdgeInsets.all(Gsp.sp4),
                  // Both choices right in the preview (user, 2026-12-03); the
                  // chosen source is handed to the screen's own photo code.
                  child: onChange == null
                      ? OutlinedButton(onPressed: () => Navigator.pop(ctx), child: Text(urdu ? 'بند کریں' : 'Close'))
                      : Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, alignment: WrapAlignment.center, children: [
                          FilledButton.icon(
                            onPressed: () {
                              Navigator.pop(ctx);
                              GmwfPhotoSource._preset(ImageSource.camera);
                              onChange();
                            },
                            icon: const Icon(Icons.photo_camera_rounded, size: 18),
                            label: Text(urdu ? 'نئی تصویر لیں' : 'Take photo'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () {
                              Navigator.pop(ctx);
                              GmwfPhotoSource._preset(ImageSource.gallery);
                              onChange();
                            },
                            icon: const Icon(GIcons.gallery, size: 18),
                            label: Text(urdu ? 'گیلری سے' : 'Choose from gallery'),
                          ),
                        ]),
                ),
              ]),
            ),
          ),
        );
      },
    );
  }

  static TextStyle _nameStyle(String text, TextStyle base) =>
      RegExp(r'[؀-ۿ]').hasMatch(text) ? base.copyWith(fontFamily: 'Noori', height: 1.6) : base;
}

class GmwfPhotoSource {
  GmwfPhotoSource._();

  static ImageSource? _presetSource;
  static DateTime? _presetAt;

  /// The preview already asked (Take photo / Gallery): the next [pick] within a
  /// moment returns that choice instead of asking again.
  static void _preset(ImageSource s) {
    _presetSource = s;
    _presetAt = DateTime.now();
  }

  /// Asks camera or gallery. Null when cancelled.
  static Future<ImageSource?> pick(BuildContext context, {String? title, bool urdu = false}) {
    final preset = _presetSource;
    final fresh = _presetAt != null && DateTime.now().difference(_presetAt!) < const Duration(seconds: 3);
    _presetSource = null;
    _presetAt = null;
    if (preset != null && fresh) return Future.value(preset);
    final heading = title ?? (urdu ? 'تصویر منتخب کریں' : 'Update photo');
    Widget body(BuildContext ctx) {
      final c = ctx.comfort;
      Widget option(IconData icon, String label, String hint, ImageSource src) => Material(
            color: c.surfaceSunken,
            borderRadius: BorderRadius.circular(Gr.r3),
            child: InkWell(
              borderRadius: BorderRadius.circular(Gr.r3),
              onTap: () => Navigator.pop(ctx, src),
              child: Padding(
                padding: const EdgeInsets.all(Gsp.sp3),
                child: Row(children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(Gr.r2)),
                    child: Icon(icon, color: c.brand, size: 22),
                  ),
                  const SizedBox(width: Gsp.sp3),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(label, style: GText.label(c.textPrimary)),
                      Text(hint, style: GText.caption(c.textMuted)),
                    ]),
                  ),
                  Icon(GIcons.chevronRight, color: c.textMuted, size: 20),
                ]),
              ),
            ),
          );
      return Directionality(
        textDirection: urdu ? TextDirection.rtl : TextDirection.ltr,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp4, Gsp.sp4),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(child: Text(heading, style: GText.h3(c.textPrimary))),
                IconButton(onPressed: () => Navigator.pop(ctx), icon: Icon(GIcons.close, color: c.textSecondary)),
              ]),
              const SizedBox(height: Gsp.sp2),
              // Material Rounded camera (GIcons has none yet; adding one means
              // regenerating g_icons.g.dart, which would undo its open wheat edit).
              option(Icons.photo_camera_rounded, urdu ? 'کیمرہ سے تصویر لیں' : 'Take photo',
                  urdu ? 'ابھی نئی تصویر کھینچیں' : 'Use the camera now', ImageSource.camera),
              const SizedBox(height: Gsp.sp2),
              option(GIcons.gallery, urdu ? 'گیلری سے منتخب کریں' : 'Choose from gallery',
                  urdu ? 'محفوظ تصویر چنیں' : 'Pick a saved picture', ImageSource.gallery),
            ]),
          ),
        ),
      );
    }

    final wide = MediaQuery.sizeOf(context).width >= 700 || kIsWeb;
    if (wide) {
      return showDialog<ImageSource>(
        context: context,
        builder: (ctx) => Dialog(
          backgroundColor: ctx.comfort.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Gr.r4)),
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: body(ctx)),
        ),
      );
    }
    return showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: context.comfort.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(Gr.r4))),
      builder: body,
    );
  }
}
