// lib/widgets/read_only_document_tile.dart
import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import '../services/image_upload_service.dart';

/// Read-only document tile for displaying student and guardian documents (B-Form, CNIC, etc.).
/// Allows users (e.g. parents) to view thumbnails and tap to enlarge & zoom full-screen.
/// Does NOT contain any edit, upload, or delete capabilities.
class ReadOnlyDocumentTile extends StatelessWidget {
  final String label;
  final IconData icon;
  final String? documentUri;

  const ReadOnlyDocumentTile({
    super.key,
    required this.label,
    required this.icon,
    this.documentUri,
  });

  bool get _hasDoc => documentUri != null && documentUri!.trim().isNotEmpty;

  void _showEnlargedDialog(BuildContext context) {
    if (!_hasDoc) return;
    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return Dialog(
          insetPadding: const EdgeInsets.all(12),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 8, 12),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c.brand.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(icon, color: c.brand, size: 18),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        label,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.textPrimary, fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      icon: Icon(Icons.close_rounded, color: c.textMuted),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: Container(
                  color: c.surfaceSunken,
                  constraints: const BoxConstraints(maxHeight: 600),
                  child: InteractiveViewer(
                    panEnabled: true,
                    minScale: 0.5,
                    maxScale: 4.0,
                    child: _buildImageWidget(ctx, documentUri!),
                  ),
                ),
              ),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
                child: Text(
                  'Pinch or double tap to zoom • Read Only',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: c.textMuted, fontSize: 11),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildImageWidget(BuildContext ctx, String uri) {
    if (uri.startsWith('data:image') || uri.startsWith('data:application') || !uri.startsWith('http')) {
      final bytes = ImageUploadService.decodeBase64ToBytes(uri);
      if (bytes != null) {
        return Image.memory(bytes, fit: BoxFit.contain);
      }
    }
    final c = ctx.comfort;
    return Image.network(
      uri,
      fit: BoxFit.contain,
      errorBuilder: (_, __, ___) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.broken_image_rounded, color: c.textMuted, size: 64),
              const SizedBox(height: 8),
              Text('Unable to display image', style: TextStyle(color: c.textSecondary)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildThumbnail(BuildContext context) {
    if (!_hasDoc) {
      return Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: context.comfort.surfaceSunken,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: context.comfort.border),
        ),
        child: Icon(icon, color: context.comfort.textMuted, size: 24),
      );
    }

    final uri = documentUri!;
    Widget imageWidget;
    if (uri.startsWith('data:image') || uri.startsWith('data:application') || !uri.startsWith('http')) {
      final bytes = ImageUploadService.decodeBase64ToBytes(uri);
      if (bytes != null) {
        imageWidget = Image.memory(bytes, fit: BoxFit.cover, width: 48, height: 48);
      } else {
        imageWidget = Icon(icon, color: context.comfort.textMuted, size: 24);
      }
    } else {
      imageWidget = Image.network(
        uri,
        fit: BoxFit.cover,
        width: 48,
        height: 48,
        errorBuilder: (_, __, ___) => Icon(icon, color: context.comfort.textMuted, size: 24),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          border: Border.all(color: context.comfort.border),
          borderRadius: BorderRadius.circular(10),
        ),
        child: imageWidget,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.comfort.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.comfort.border),
      ),
      child: Row(
        children: [
          _buildThumbnail(context),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                    color: context.comfort.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _hasDoc ? 'Document available (Tap to Enlarge)' : 'No document uploaded',
                  style: TextStyle(
                    fontSize: 11,
                    color: _hasDoc ? context.comfort.success : context.comfort.textMuted,
                    fontWeight: _hasDoc ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ],
            ),
          ),
          if (_hasDoc)
            InkWell(
              onTap: () => _showEnlargedDialog(context),
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: context.comfort.brand.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: context.comfort.brand.withValues(alpha: 0.2)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.zoom_in_rounded, size: 16, color: context.comfort.brand),
                    SizedBox(width: 4),
                    Text(
                      'Enlarge',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: context.comfort.brand,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
