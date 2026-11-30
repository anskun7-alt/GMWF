// lib/widgets/update_dialog_widget.dart

import 'dart:math' as math;
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../services/auto_update_service.dart';

class UpdateDialogWidget extends StatefulWidget {
  final UpdateInfo updateInfo;

  const UpdateDialogWidget({
    super.key,
    required this.updateInfo,
  });

  static bool _isShowingDialog = false;

  /// Primary entry-point to trigger update checking and display dialog.
  /// Fully protected against uncaught exceptions and overlapping dialogs.
  static Future<void> showUpdateDialogIfNeeded(
    BuildContext context, {
    bool isServerMode = false,
    bool manualCheck = false,
  }) async {
    if (_isShowingDialog && !manualCheck) {
      debugPrint('[UpdateDialogWidget] Update dialog already showing. Skipping redundant check.');
      return;
    }

    try {
      final updateInfo = await AutoUpdateService.checkForUpdates();
      if (updateInfo == null || !updateInfo.hasUpdate) {
        if (manualCheck && context.mounted) {
          AppToast.showSnackBar(context, 
            const SnackBar(
              content: Text('Your application is up to date!'),
              duration: Duration(seconds: 3),
            ),
          );
        }
        return;
      }

      if (isServerMode) {
        debugPrint('[UpdateDialogWidget] Headless server mode detected. Executing silent background auto-update...');
        await AutoUpdateService.performSilentHeadlessUpdate(updateInfo.downloadUrl);
        return;
      }

      if (!context.mounted) return;

      _isShowingDialog = true;
      await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => UpdateDialogWidget(updateInfo: updateInfo),
      );
    } catch (e) {
      debugPrint('[UpdateDialogWidget] Exception in showUpdateDialogIfNeeded: $e');
    } finally {
      _isShowingDialog = false;
    }
  }

  @override
  State<UpdateDialogWidget> createState() => _UpdateDialogWidgetState();
}

class _UpdateDialogWidgetState extends State<UpdateDialogWidget> {
  bool _isDownloading = false;
  double _downloadProgress = 0.0;
  String _statusMessage = '';

  Future<void> _startInAppDownload() async {
    if (_isDownloading) return;

    setState(() {
      _isDownloading = true;
      _downloadProgress = 0.01;
      _statusMessage = 'Connecting to update server...';
    });

    final success = await AutoUpdateService.downloadAndInstallUpdate(
      widget.updateInfo.downloadUrl,
      onProgress: (progress, statusMessage) {
        if (mounted) {
          setState(() {
            _downloadProgress = progress;
            _statusMessage = statusMessage;
          });
        }
      },
    );

    if (mounted) {
      if (success) {
        // Reset _isDownloading; keep dialog on screen since updates are mandatory.
        setState(() {
          _isDownloading = false;
        });
      } else {
        // Download or install failed — reset so the user can retry or dismiss
        setState(() {
          _isDownloading = false;
          if (_statusMessage.isEmpty ||
              _statusMessage.startsWith('Downloading') ||
              _statusMessage.startsWith('Connecting')) {
            _statusMessage = 'Download failed. Please check your network connection or download via browser.';
          }
        });
      }
    }
  }

  void _snoozeUpdate() {
    try {
      final snoozeUntil = DateTime.now().add(const Duration(hours: 24));
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        box.put('update_snoozed_until', snoozeUntil.toIso8601String());
        box.put('update_snoozed_version', widget.updateInfo.latestVersion);
      }
    } catch (e) {
      debugPrint('[UpdateDialogWidget] Error saving snooze setting: $e');
    }
    Navigator.of(context, rootNavigator: true).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    final media = MediaQuery.sizeOf(context);
    final maxCardWidth = math.min(480.0, media.width * 0.92);
    final maxCardHeight = math.min(620.0, media.height * 0.86);

    return PopScope(
      canPop: false,
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxCardWidth,
            maxHeight: maxCardHeight,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. FIXED HEADER — logo, title, version
              _buildFixedHeader(c),

              // 2. SCROLLABLE CONTENT BODY (Release notes + Status/Progress)
              Flexible(
                child: Scrollbar(
                  thumbVisibility: true,
                  radius: const Radius.circular(8),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Mandatory update banner if required
                        if (widget.updateInfo.forceUpdate) ...[
                          _tintedPanel(
                            tone: c.warning,
                            icon: Icons.warning_amber_rounded,
                            child: Text(
                              'This is a required update to ensure continued database sync and system security.',
                              style: TextStyle(fontSize: 12, color: c.textSecondary, height: 1.3),
                            ),
                          ),
                          const SizedBox(height: 14),
                        ],

                        // Release Notes Section
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: c.surfaceSunken,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.auto_awesome_rounded, size: 16, color: c.brand),
                                  const SizedBox(width: 7),
                                  Text(
                                    'What\'s New in this Release:',
                                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.textSecondary),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Text(
                                widget.updateInfo.releaseNotes.trim().isNotEmpty
                                    ? widget.updateInfo.releaseNotes.trim()
                                    : 'Performance optimizations, database sync enhancements, and general user experience improvements.',
                                style: TextStyle(fontSize: 13.5, color: c.textPrimary, height: 1.48),
                              ),
                            ],
                          ),
                        ),

                        // Progress bar or Error hints when active
                        if (_isDownloading || _statusMessage.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          _buildProgressOrErrorView(c),
                        ],
                      ],
                    ),
                  ),
                ),
              ),

              // 3. FIXED BOTTOM ACTION BUTTONS FOOTER
              _buildFixedFooter(c),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tintedPanel({required Color tone, required IconData icon, required Widget child}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: tone),
          const SizedBox(width: 10),
          Expanded(child: child),
        ],
      ),
    );
  }

  /// Fixed top header: logo, title and version transition pill.
  Widget _buildFixedHeader(GComfortColors c) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 14),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: c.surface,
              shape: BoxShape.circle,
              border: Border.all(color: c.border),
            ),
            child: Image.asset(
              'assets/logo/gmwf-1.webp',
              fit: BoxFit.contain,
              errorBuilder: (_, e, s) => Icon(Icons.system_update_rounded, color: c.brand, size: 28),
            ),
          ),
          const SizedBox(height: 12),

          // Title
          Text(
            widget.updateInfo.forceUpdate ? 'Mandatory Update Required' : 'New Version Available',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: c.textPrimary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),

          // Version transition pill
          FutureBuilder<String>(
            future: AutoUpdateService.getAppVersion(),
            builder: (context, snapshot) {
              final currentVer = snapshot.data ?? AutoUpdateService.currentVersion;
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  color: c.brand.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: c.brand.withValues(alpha: 0.35)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'v$currentVer',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textSecondary),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                      child: Icon(Icons.east_rounded, size: 13, color: c.brand),
                    ),
                    Text(
                      'v${widget.updateInfo.latestVersion}',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.brand),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  /// Live download progress or error state view.
  Widget _buildProgressOrErrorView(GComfortColors c) {
    if (_isDownloading) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: c.brand.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.brand.withValues(alpha: 0.35)),
        ),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _downloadProgress >= 1.0 ? 'Finalizing Setup...' : 'Downloading Assets...',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textSecondary),
                ),
                Text(
                  '${(_downloadProgress * 100).toInt()}%',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.brand),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: _downloadProgress > 0 ? _downloadProgress : null,
                backgroundColor: c.brand.withValues(alpha: 0.12),
                color: c.brand,
                minHeight: 6,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _statusMessage,
              style: TextStyle(fontSize: 11.5, color: c.textSecondary),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    } else if (_statusMessage.contains('Failed') ||
        _statusMessage.contains('Error') ||
        _statusMessage.contains('Denied') ||
        _statusMessage.contains('Timeout') ||
        _statusMessage.contains('Could not open installer')) {
      return _tintedPanel(
        tone: c.danger,
        icon: Icons.error_outline_rounded,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Installation Notice',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.textPrimary),
            ),
            const SizedBox(height: 4),
            Text(
              _statusMessage,
              style: TextStyle(fontSize: 11.5, color: c.textSecondary, height: 1.35),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: _startInAppDownload,
                  style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                  icon: const Icon(Icons.refresh_rounded, size: 15),
                  label: const Text('Retry'),
                ),
                OutlinedButton.icon(
                  onPressed: () => AutoUpdateService.launchUpdateUrl(widget.updateInfo.downloadUrl),
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                  icon: const Icon(Icons.open_in_browser_rounded, size: 15),
                  label: const Text('Download via Browser'),
                ),
              ],
            ),
          ],
        ),
      );
    } else {
      return Text(
        _statusMessage,
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.brand),
        textAlign: TextAlign.center,
      );
    }
  }

  /// Fixed bottom footer with the main action.
  Widget _buildFixedFooter(GComfortColors c) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
      child: FilledButton.icon(
        onPressed: _isDownloading ? null : _startInAppDownload,
        style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 13)),
        icon: Icon(
          _isDownloading ? Icons.hourglass_top_rounded : Icons.system_update_alt_rounded,
          size: 18,
        ),
        label: Text(
          _isDownloading
              ? (_downloadProgress >= 1.0 ? 'Installing...' : 'Downloading...')
              : 'Update Now',
        ),
      ),
    );
  }
}
