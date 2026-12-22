// lib/services/auto_update_service.dart

import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'dart:isolate';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as path;
import 'package:open_filex/open_filex.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'cloud/lan_firestore_gate.dart';

class UpdateInfo {
  final String latestVersion;
  final String minRequiredVersion;
  final String downloadUrl;
  final String releaseNotes;
  /// True only when the update may not be put off (set in `app_config/version`, or this
  /// version is below the minimum allowed one).
  final bool forceUpdate;
  final bool hasUpdate;

  /// Size of the installer in bytes, when the release page says it.
  final int? assetSize;

  /// SHA-256 of the installer (hex), when the release page says it. Checked after download.
  final String? sha256;

  UpdateInfo({
    required this.latestVersion,
    required this.minRequiredVersion,
    required this.downloadUrl,
    required this.releaseNotes,
    required this.forceUpdate,
    required this.hasUpdate,
    this.assetSize,
    this.sha256,
  });
}

/// Outcome of one download try. [retryable] = trying again later can help (network,
/// server busy); the part already downloaded is kept and continued.
class UpdateDownloadResult {
  final File? file;
  final String? error;
  final bool retryable;
  const UpdateDownloadResult.ok(File this.file)
      : error = null,
        retryable = false;
  const UpdateDownloadResult.failed(String this.error, {this.retryable = true}) : file = null;
  bool get ok => file != null;
}

class AutoUpdateService {
  /// Default fallback version of the GMWF application if PackageInfo is unavailable.
  static const String fallbackVersion = '1.6.8.2';

  /// Dynamically retrieves current installed application version (from pubspec.yaml via PackageInfo).
  /// Falls back to [fallbackVersion] if not yet resolved.
  static String get currentVersion => _cachedVersion.isNotEmpty ? _cachedVersion : fallbackVersion;

  /// Alias for [currentVersion] for backward compatibility.
  static String get resolvedVersion => currentVersion;

  /// LAN protocol. 3 = server-issued token numbers with per-PC offline blocks, idempotent
  /// number requests, token confirmation before the number is shown, unconfirmed-token count
  /// in pongs. Desks below [minProtocolVersion] are refused by the server: a mix of old and
  /// new numbering on one network gives two patients the same token number.
  static const int protocolVersion = 3;
  static const int minProtocolVersion = 3;
  static const String minSupportedVersion = '1.4.8';

  /// Default GitHub repository configuration for auto-updates.
  /// The releases are published here (user, 2026-12-16); gmwf-1122/GMWF is closed to the
  /// public, so PCs and phones found no update there.
  static const String defaultRepoOwner = 'anskun7-alt';
  static const String defaultRepoName = 'GMWF';

  static String _cachedVersion = '';

  /// Version with its patch number (user, 2026-12-09: small fixes ship as patches of the same
  /// version, not as a new version). pubspec `version: 1.6.7+2` = patch 2 of 1.6.7, shown and
  /// compared as "1.6.7.2"; the GitHub release tag is `v1.6.7.2`. Build number empty or 1 =
  /// no patch ("1.6.7"): Android gives build 1 when pubspec has none.
  static String withPatch(String version, String buildNumber) {
    final v = version.trim();
    var b = int.tryParse(buildNumber.trim()) ?? 0;
    // Android's own number holds the whole version (1.6.8+2 = 1060802, see build.gradle.kts):
    // the patch is its last two digits.
    if (b >= 1000000) b %= 100;
    if (v.isEmpty || b <= 1) return v;
    return '$v.$b';
  }

  /// Dynamically retrieves current installed application version from package_info_plus (pubspec.yaml).
  static Future<String> getAppVersion() async {
    if (_cachedVersion.isNotEmpty) return _cachedVersion;
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.version.isNotEmpty) {
        _cachedVersion = withPatch(info.version, info.buildNumber);
        return _cachedVersion;
      }
    } catch (e) {
      debugPrint('[AutoUpdateService] Error fetching PackageInfo: $e');
    }
    return fallbackVersion;
  }

  /// Version parts with the patch as a 4th part: "1.6.7+2" and "v1.6.7.2" both → [1, 6, 7, 2];
  /// "1.6.7", "1.6.7+1" → [1, 6, 7] (see [withPatch]).
  static List<int> versionParts(String v) {
    final raw = v.trim().replaceAll(RegExp(r'^[vV]'), '');
    final plus = raw.split('+');
    final base = plus.first.split('-').first.trim();
    final parts = base.split('.').where((s) => s.isNotEmpty).map((s) => int.tryParse(s) ?? 0).toList();
    if (plus.length > 1) {
      final b = int.tryParse(plus[1].split('-').first.trim()) ?? 0;
      while (parts.length < 3) {
        parts.add(0);
      }
      if (parts.length == 3 && b > 1) parts.add(b);
    }
    return parts;
  }

  /// Compares two versions (e.g. "1.2.4" vs "1.2.5", "1.6.7" vs "1.6.7.2" = patch 2).
  /// Returns 1 if v2 > v1 (update available), -1 if v1 > v2, 0 if equal.
  static int compareVersions(String v1, String v2) {
    try {
      final parts1 = versionParts(v1);
      final parts2 = versionParts(v2);

      final maxLength = parts1.length > parts2.length ? parts1.length : parts2.length;
      for (int i = 0; i < maxLength; i++) {
        final val1 = i < parts1.length ? parts1[i] : 0;
        final val2 = i < parts2.length ? parts2[i] : 0;
        if (val2 > val1) return 1;
        if (val1 > val2) return -1;
      }
    } catch (e) {
      debugPrint('[AutoUpdateService] Version comparison error: $e');
    }
    return 0;
  }

  /// Primary update check method: checks GitHub Releases first, then Firestore fallback, then raw GitHub repository fallback.
  static Future<UpdateInfo?> checkForUpdates({
    String? repoOwner,
    String? repoName,
    String? personalAccessToken,
  }) async {
    // Web users run in the browser and do not use binary desktop/mobile installers.
    if (kIsWeb) {
      return null;
    }

    final owner = repoOwner ?? defaultRepoOwner;
    final name = repoName ?? defaultRepoName;

    try {
      // 1. Try checking GitHub Releases ($defaultRepoOwner/$defaultRepoName)
      final ghInfo = await checkGitHubReleases(
        repoOwner: owner,
        repoName: name,
        personalAccessToken: personalAccessToken,
      );

      if (ghInfo != null && ghInfo.hasUpdate) {
        return ghInfo;
      }

      // 2. Fallback to Firestore app_config/version
      final fsInfo = await checkFirestoreVersion();
      if (fsInfo != null && fsInfo.hasUpdate) {
        return fsInfo;
      }

      // 3. Fallback to Raw GitHub pubspec repository check (immune to GitHub API 60 req/hr rate limits)
      final rawInfo = await checkRawGitHubFallback(
        repoOwner: owner,
        repoName: name,
      );
      if (rawInfo != null && rawInfo.hasUpdate) {
        return rawInfo;
      }

      // If checks succeeded but no update was available, return the latest release info (hasUpdate == false)
      return ghInfo ?? fsInfo ?? rawInfo;
    } catch (e) {
      debugPrint('[AutoUpdateService] General checkForUpdates error: $e');
      return null;
    }
  }

  /// Tier 3 fallback: Checks raw GitHub repository files when GitHub API is rate limited (HTTP 403) and Firestore is offline.
  static Future<UpdateInfo?> checkRawGitHubFallback({
    required String repoOwner,
    required String repoName,
  }) async {
    try {
      final url = Uri.parse('https://raw.githubusercontent.com/$repoOwner/$repoName/main/pubspec.yaml');
      final response = await http.get(url).timeout(const Duration(seconds: 6));
      if (response.statusCode == 200) {
        final content = response.body;
        final match = RegExp(r'version:\s*([\d.]+)(?:\+(\d+))?').firstMatch(content);
        if (match != null) {
          final rawVer = withPatch(match.group(1)?.trim() ?? '', match.group(2) ?? '');
          if (rawVer.isNotEmpty) {
            final installedVer = await getAppVersion();
            if (compareVersions(installedVer, rawVer) > 0) {
              final cleanTag = rawVer.startsWith('v') ? rawVer : 'v$rawVer';
              String downloadUrl = '';
              if (defaultTargetPlatform == TargetPlatform.windows) {
                downloadUrl = 'https://github.com/$repoOwner/$repoName/releases/download/$cleanTag/GMWF-$cleanTag-x64.exe';
              } else if (defaultTargetPlatform == TargetPlatform.android) {
                downloadUrl = 'https://github.com/$repoOwner/$repoName/releases/download/$cleanTag/app-arm64-v8a-release.apk';
              } else if (defaultTargetPlatform == TargetPlatform.macOS) {
                downloadUrl = 'https://github.com/$repoOwner/$repoName/releases/download/$cleanTag/GMWF-$cleanTag.dmg';
              }

              return UpdateInfo(
                latestVersion: rawVer,
                minRequiredVersion: installedVer,
                downloadUrl: downloadUrl,
                releaseNotes: '',
                forceUpdate: false,
                hasUpdate: downloadUrl.isNotEmpty,
              );
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[AutoUpdateService] Raw GitHub fallback check error: $e');
    }
    return null;
  }

  /// Checks Firestore `app_config/version` for available updates with platform-specific fallback.
  static Future<UpdateInfo?> checkFirestoreVersion() async {
    if (LanFirestoreGate.isLanDesk) return null; // desks on the LAN rely on the GitHub check only
    try {
      final doc = await FirebaseFirestore.instance.collection('app_config').doc('version').get();
      if (!doc.exists) {
        debugPrint('[AutoUpdateService] app_config/version document does not exist yet');
        return null;
      }

      final installedVer = await getAppVersion();
      final data = doc.data()!;
      final latestVersion = (data['latestVersion'] ?? installedVer).toString();
      final minRequiredVersion = (data['minRequiredVersion'] ?? installedVer).toString();
      final releaseNotes = (data['releaseNotes'] ?? '').toString();
      final forceUpdateFlag = data['forceUpdate'] as bool? ?? false;

      // Check platform-specific download URLs first, fallback to generic downloadUrl
      String rawUrl = '';
      if (defaultTargetPlatform == TargetPlatform.windows) {
        rawUrl = (data['windowsDownloadUrl'] ?? data['downloadUrl'] ?? '').toString();
      } else if (defaultTargetPlatform == TargetPlatform.android) {
        rawUrl = (data['androidDownloadUrl'] ?? data['downloadUrl'] ?? '').toString();
      } else if (defaultTargetPlatform == TargetPlatform.macOS) {
        rawUrl = (data['macOSDownloadUrl'] ?? data['downloadUrl'] ?? '').toString();
      } else {
        rawUrl = (data['downloadUrl'] ?? '').toString();
      }

      // Sanitize URL if Firestore has cross-platform extension mismatch
      String downloadUrl = rawUrl;
      final cleanTag = latestVersion.startsWith('v') ? latestVersion : 'v$latestVersion';
      if (defaultTargetPlatform == TargetPlatform.windows && downloadUrl.toLowerCase().endsWith('.apk')) {
        downloadUrl = 'https://github.com/$defaultRepoOwner/$defaultRepoName/releases/download/$cleanTag/GMWF-$cleanTag-x64.exe';
      } else if (defaultTargetPlatform == TargetPlatform.android && downloadUrl.toLowerCase().endsWith('.exe')) {
        downloadUrl = 'https://github.com/$defaultRepoOwner/$defaultRepoName/releases/download/$cleanTag/GMWF-$cleanTag.apk';
      }

      final isHigher = compareVersions(installedVer, latestVersion) > 0;
      final isMinRequiredHigher = compareVersions(installedVer, minRequiredVersion) > 0;
      // Required only when HQ says so, or this version is below the minimum allowed one.
      final forceUpdate = forceUpdateFlag || isMinRequiredHigher;

      return UpdateInfo(
        latestVersion: latestVersion,
        minRequiredVersion: minRequiredVersion,
        downloadUrl: downloadUrl,
        releaseNotes: releaseNotes,
        forceUpdate: forceUpdate,
        hasUpdate: isHigher && downloadUrl.isNotEmpty,
      );
    } catch (e) {
      debugPrint('[AutoUpdateService] Failed to check Firestore version: $e');
    }
    return null;
  }

  /// Checks GitHub Releases API for updates (supports public or private repo with token).
  static Future<UpdateInfo?> checkGitHubReleases({
    required String repoOwner,
    required String repoName,
    String? personalAccessToken,
  }) async {
    try {
      final installedVer = await getAppVersion();
      final url = Uri.parse('https://api.github.com/repos/$repoOwner/$repoName/releases/latest');
      final headers = <String, String>{
        'Accept': 'application/vnd.github.v3+json',
        'User-Agent': 'GMWF-App/1.0',
        if (personalAccessToken != null && personalAccessToken.isNotEmpty)
          'Authorization': 'Bearer $personalAccessToken',
      };

      final response = await http.get(url, headers: headers).timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final rawTag = (data['tag_name'] ?? '').toString();
        final tag = rawTag.replaceAll('v', '');
        final notes = (data['body'] ?? '').toString();

        String downloadUrl = '';
        Map<String, dynamic>? chosenAsset;
        final assets = data['assets'] as List?;
        if (assets != null && assets.isNotEmpty) {
          if (defaultTargetPlatform == TargetPlatform.android) {
            final apkAssets = assets.where(
              (a) => (a['name'] ?? '').toString().toLowerCase().endsWith('.apk'),
            ).toList();

            if (apkAssets.isNotEmpty) {
              // Architecture-aware APK matching for split-per-abi builds
              List<String> supportedAbis = [];
              try {
                final androidInfo = await DeviceInfoPlugin().androidInfo;
                supportedAbis = androidInfo.supportedAbis;
              } catch (_) {}

              // 1. First look for universal APK (GMWF-*.apk or app-release.apk without split ABI tags)
              Map<String, dynamic>? selectedApk = apkAssets.firstWhere(
                (a) {
                  final name = (a['name'] ?? '').toString().toLowerCase();
                  return (!name.contains('arm') && !name.contains('x86') && !name.contains('v7a') && !name.contains('v8a')) ||
                      name.contains('universal') ||
                      name == 'app-release.apk' ||
                      name.startsWith('gmwf-');
                },
                orElse: () => null,
              );

              // 2. If no universal APK, match device supported ABIs
              if (selectedApk == null && supportedAbis.isNotEmpty) {
                for (final abi in supportedAbis) {
                  final abiClean = abi.toLowerCase();
                  final match = apkAssets.firstWhere(
                    (a) {
                      final name = (a['name'] ?? '').toString().toLowerCase();
                      return name.contains(abiClean) ||
                          (abiClean.contains('arm64') && (name.contains('arm64') || name.contains('arm64-v8a'))) ||
                          (abiClean.contains('v7a') && (name.contains('v7a') || name.contains('armv7') || name.contains('armeabi'))) ||
                          (abiClean.contains('x86_64') && name.contains('x86_64'));
                    },
                    orElse: () => null,
                  );
                  if (match != null) {
                    selectedApk = match;
                    break;
                  }
                }
              }

              // 3. Fallback to first available APK
              selectedApk ??= apkAssets.first;

              downloadUrl = (selectedApk?['browser_download_url'] ?? selectedApk?['url'] ?? '').toString();
              chosenAsset = selectedApk;
            }
          } else if (defaultTargetPlatform == TargetPlatform.windows) {
            final exeAssets = assets.where(
              (a) => (a['name'] ?? '').toString().toLowerCase().endsWith('.exe') ||
                     (a['name'] ?? '').toString().toLowerCase().endsWith('.msi'),
            ).toList();

            if (exeAssets.isNotEmpty) {
              Map<String, dynamic>? selectedExe = exeAssets.firstWhere(
                (a) {
                  final name = (a['name'] ?? '').toString().toLowerCase();
                  return name.contains('x64') || name.contains('win64') || name.contains('64bit') || name.contains('setup');
                },
                orElse: () => exeAssets.first,
              );

              downloadUrl = (selectedExe?['browser_download_url'] ?? selectedExe?['url'] ?? '').toString();
              chosenAsset = selectedExe;
            }
          } else if (defaultTargetPlatform == TargetPlatform.macOS) {
            final macAsset = assets.firstWhere(
              (a) => (a['name'] ?? '').toString().toLowerCase().endsWith('.dmg') ||
                     (a['name'] ?? '').toString().toLowerCase().endsWith('.pkg'),
              orElse: () => null,
            );
            if (macAsset != null) {
              downloadUrl = (macAsset['browser_download_url'] ?? macAsset['url'] ?? '').toString();
              chosenAsset = Map<String, dynamic>.from(macAsset as Map);
            }
          }
        }

        // Direct binary release URL fallback per platform if asset is missing or html URL was returned
        if (downloadUrl.isEmpty || downloadUrl.contains('/releases/tag/') || downloadUrl.endsWith('/releases/latest')) {
          final cleanTag = rawTag.isNotEmpty ? rawTag : 'v$tag';
          if (defaultTargetPlatform == TargetPlatform.android) {
            downloadUrl = 'https://github.com/$repoOwner/$repoName/releases/download/$cleanTag/GMWF-$cleanTag.apk';
          } else if (defaultTargetPlatform == TargetPlatform.windows) {
            downloadUrl = 'https://github.com/$repoOwner/$repoName/releases/download/$cleanTag/GMWF-$cleanTag-x64.exe';
          } else {
            downloadUrl = 'https://github.com/$repoOwner/$repoName/releases/download/$cleanTag/GMWF-$cleanTag.dmg';
          }
        }

        final isHigher = compareVersions(installedVer, tag) > 0;
        final hasUpdate = isHigher;

        // Size and checksum of the chosen file, when the release page gives them and the
        // link is really that file (not the made-up fallback link above).
        int? assetSize;
        String? sha256;
        if (chosenAsset != null && downloadUrl == (chosenAsset['browser_download_url'] ?? chosenAsset['url'] ?? '').toString()) {
          final s = chosenAsset['size'];
          if (s is int && s > 0) assetSize = s;
          final digest = (chosenAsset['digest'] ?? '').toString().toLowerCase();
          if (digest.startsWith('sha256:') && digest.length == 7 + 64) sha256 = digest.substring(7);
        }

        return UpdateInfo(
          latestVersion: tag,
          minRequiredVersion: installedVer,
          downloadUrl: downloadUrl,
          releaseNotes: notes,
          forceUpdate: false,
          hasUpdate: hasUpdate,
          assetSize: assetSize,
          sha256: sha256,
        );
      }
    } catch (e) {
      debugPrint('[AutoUpdateService] Failed to fetch GitHub Release: $e');
    }
    return null;
  }

  /// Opens the installer or update download URL in external application if needed.
  static Future<bool> launchUpdateUrl(String url) async {
    final targetUrl = url.isNotEmpty ? url : 'https://github.com/$defaultRepoOwner/$defaultRepoName/releases/latest';
    try {
      final uri = Uri.parse(targetUrl);
      if (await canLaunchUrl(uri)) {
        return await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      debugPrint('[AutoUpdateService] Failed to launch update URL: $e');
    }
    return false;
  }

  // ── Update files ──────────────────────────────────────────────────────────

  /// Smallest size a real installer can have; anything smaller is an error page.
  static const int minInstallerBytes = 500 * 1024;

  /// Returns the app's cache or external cache directory for Android,
  /// avoiding Scoped Storage permission denials on Android 10+ while maintaining 100% FileProvider compatibility.
  static Future<String> _getAndroidDownloadDir() async {
    try {
      final extDirs = await getExternalCacheDirectories();
      if (extDirs != null && extDirs.isNotEmpty) {
        return extDirs.first.path;
      }
    } catch (_) {}

    try {
      final extStorageDirs = await getExternalStorageDirectories();
      if (extStorageDirs != null && extStorageDirs.isNotEmpty) {
        return extStorageDirs.first.path;
      }
    } catch (_) {}

    final tempDir = await getTemporaryDirectory();
    return tempDir.path;
  }

  /// Where update files are kept. Windows / macOS: `<app data>\updates`, which a temp
  /// clean-up does not touch, so a half-finished download continues after a restart.
  /// Android: the app's external cache (the package installer can read it).
  static Future<Directory> updatesDir() async {
    final Directory dir;
    if (defaultTargetPlatform == TargetPlatform.android) {
      dir = Directory(await _getAndroidDownloadDir());
    } else {
      dir = Directory(path.join((await getApplicationSupportDirectory()).path, 'updates'));
    }
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static String installerFileName(String version) {
    final v = version.replaceAll(RegExp(r'[^0-9A-Za-z._-]'), '');
    if (defaultTargetPlatform == TargetPlatform.android) return 'GMWF-$v.apk';
    if (defaultTargetPlatform == TargetPlatform.macOS) return 'GMWF-$v.dmg';
    return 'GMWF-$v-setup.exe';
  }

  static Future<String> installerPathFor(String version) async =>
      path.join((await updatesDir()).path, installerFileName(version));

  /// Deletes installers and half downloads of other versions (and the files older
  /// builds left in the temp folder). [keepVersion] null = delete all of them.
  static Future<void> cleanOldInstallers({String? keepVersion}) async {
    if (kIsWeb) return;
    final keep = keepVersion == null ? null : installerFileName(keepVersion).toLowerCase();
    try {
      final dir = await updatesDir();
      await for (final e in dir.list()) {
        if (e is! File) continue;
        final name = path.basename(e.path).toLowerCase();
        final ours = (name.startsWith('gmwf-') || name.startsWith('gmwf_update')) &&
            (name.endsWith('.exe') || name.endsWith('.apk') || name.endsWith('.dmg') || name.endsWith('.part'));
        if (!ours) continue;
        if (keep != null && (name == keep || name == '$keep.part')) continue;
        try {
          await e.delete();
        } catch (_) {}
      }
    } catch (_) {}
    try {
      final temp = await getTemporaryDirectory();
      for (final old in const ['GMWF_Setup_Update.exe', 'gmwf_update_installer.exe', 'GMWF_Update.dmg']) {
        final f = File(path.join(temp.path, old));
        if (await f.exists()) await f.delete();
      }
    } catch (_) {}
  }

  // ── Download (continues where it stopped) ─────────────────────────────────

  static Future<HttpClientResponse> _openFollowingRedirects(HttpClient client, String url, {int? rangeFrom}) async {
    var current = Uri.parse(url);
    for (var hop = 0; hop < 8; hop++) {
      final req = await client.getUrl(current);
      // Redirects are followed by hand so the Range header is sent on every hop.
      req.followRedirects = false;
      req.headers.set(HttpHeaders.userAgentHeader, 'GMWF-App/1.0');
      req.headers.set(HttpHeaders.acceptHeader, '*/*');
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (rangeFrom != null && rangeFrom > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$rangeFrom-');
      final res = await req.close().timeout(const Duration(seconds: 30));
      if (res.statusCode >= 300 && res.statusCode < 400) {
        final loc = res.headers.value(HttpHeaders.locationHeader);
        await res.drain<void>();
        if (loc == null || loc.isEmpty) throw const HttpException('Redirect without a target');
        current = current.resolve(loc);
        continue;
      }
      return res;
    }
    throw const HttpException('Too many redirects');
  }

  static String _httpProblem(int status) {
    if (status == 404) return 'The update file is not on the server yet.';
    if (status == 403 || status == 429) return 'The update server is busy. It will be tried again.';
    if (status >= 500) return 'The update server has a problem right now. It will be tried again.';
    return 'The update server answered with an error ($status).';
  }

  static Future<String> _sha256OfFile(String filePath) async {
    final digest = await crypto.sha256.bind(File(filePath).openRead()).first;
    return digest.toString();
  }

  /// Downloads [url] to [targetPath]. The bytes go to `<targetPath>.part` first; when
  /// that file already holds a part of the download, only the rest is asked for (HTTP
  /// Range), so a dropped connection or a closed app never starts the ~200 MB again.
  /// The finished file is checked (size, and SHA-256 when [sha256Hex] is known) before
  /// it gets its final name: a file at [targetPath] is always a complete installer.
  ///
  /// [onProgress] is called at most four times a second with bytes received / total
  /// (total 0 = not known).
  static Future<UpdateDownloadResult> downloadResumable(
    String url,
    String targetPath, {
    int? expectedSize,
    String? sha256Hex,
    required void Function(int received, int total) onProgress,
    bool Function()? isCancelled,
    Duration stallTimeout = const Duration(seconds: 45),
  }) async {
    final target = File(targetPath);
    final partPath = '$targetPath.part';
    final part = File(partPath);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    RandomAccessFile? out;
    try {
      // Already downloaded earlier?
      if (await target.exists()) {
        final len = await target.length();
        if (len >= minInstallerBytes && (expectedSize == null || len == expectedSize)) {
          onProgress(len, len);
          return UpdateDownloadResult.ok(target);
        }
        await target.delete();
      }

      var have = await part.exists() ? await part.length() : 0;
      if (expectedSize != null && have > expectedSize) {
        await part.delete();
        have = 0;
      }
      var total = expectedSize ?? 0;

      final alreadyWhole = expectedSize != null && have > 0 && have == expectedSize;
      if (!alreadyWhole) {
        var res = await _openFollowingRedirects(client, url, rangeFrom: have > 0 ? have : null);
        if (res.statusCode == 416 && have > 0) {
          // The kept part does not fit this file: start again from the beginning.
          await res.drain<void>();
          await part.delete();
          have = 0;
          res = await _openFollowingRedirects(client, url);
        }

        if (res.statusCode == 206) {
          final m = RegExp(r'bytes\s+(\d+)-(\d+)/(\d+|\*)')
              .firstMatch(res.headers.value(HttpHeaders.contentRangeHeader) ?? '');
          if (int.tryParse(m?.group(1) ?? '') != have) {
            await part.delete();
            return const UpdateDownloadResult.failed('The download could not be continued. It starts again.');
          }
          final t = int.tryParse(m?.group(3) ?? '');
          if (t != null && t > 0) total = t;
        } else if (res.statusCode == 200) {
          have = 0; // the server sent the whole file
          if (res.contentLength > 0) total = res.contentLength;
        } else {
          return UpdateDownloadResult.failed(_httpProblem(res.statusCode), retryable: res.statusCode != 404);
        }

        out = await part.open(mode: have > 0 ? FileMode.append : FileMode.write);
        var received = have;
        var lastTick = DateTime.now();
        onProgress(received, total);
        await for (final chunk in res.timeout(stallTimeout)) {
          if (isCancelled?.call() ?? false) {
            return const UpdateDownloadResult.failed('The download was stopped.');
          }
          await out.writeFrom(chunk);
          received += chunk.length;
          final now = DateTime.now();
          if (now.difference(lastTick).inMilliseconds >= 250) {
            lastTick = now;
            onProgress(received, total);
          }
        }
        await out.close();
        out = null;
        have = received;
        onProgress(have, total);
      }

      if (total > 0 && have < total) {
        return const UpdateDownloadResult.failed('The connection dropped. The download continues from where it stopped.');
      }
      if (have < minInstallerBytes || (total > 0 && have > total)) {
        await part.delete();
        return const UpdateDownloadResult.failed('The downloaded file is not a valid installer. It is downloaded again.');
      }
      if (sha256Hex != null && sha256Hex.isNotEmpty) {
        final got = await Isolate.run(() => _sha256OfFile(partPath));
        if (got.toLowerCase() != sha256Hex.toLowerCase()) {
          await part.delete();
          return const UpdateDownloadResult.failed('The file was damaged on the way. It is downloaded again.');
        }
      }
      await part.rename(target.path);
      return UpdateDownloadResult.ok(target);
    } on SocketException {
      return const UpdateDownloadResult.failed('No internet, or the update server cannot be reached.');
    } on HandshakeException {
      return const UpdateDownloadResult.failed('The secure connection failed. Check the date and time of this device.');
    } on TimeoutException {
      return const UpdateDownloadResult.failed('The connection is too slow or stopped.');
    } on HttpException {
      return const UpdateDownloadResult.failed('The connection dropped. The download continues from where it stopped.');
    } on FileSystemException {
      return const UpdateDownloadResult.failed('The update file could not be saved. Check the free disk space.');
    } catch (e) {
      debugPrint('[AutoUpdateService] download error: $e');
      return const UpdateDownloadResult.failed('The download stopped unexpectedly.');
    } finally {
      try {
        await out?.close();
      } catch (_) {}
      client.close(force: true);
    }
  }

  // ── Install ───────────────────────────────────────────────────────────────

  /// Arguments for the Windows installer (Inno Setup). Attended: no wizard pages, only
  /// the installer's progress window; it closes GMWF, installs and opens GMWF again.
  /// Unattended (server PC): no window at all.
  static List<String> windowsInstallerArgs({required bool unattended}) => unattended
      ? const ['/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-']
      : const ['/SILENT', '/NORESTART', '/SP-'];

  /// Attempts to install an APK using Android's native ACTION_INSTALL_PACKAGE intent
  /// via a platform MethodChannel (sets FLAG_GRANT_READ_URI_PERMISSION, needed on Android 7+).
  /// Returns null when the system installer opened, else the reason ('' = channel missing).
  static Future<String?> _installApkViaIntent(String filePath) async {
    try {
      const channel = MethodChannel('com.gmwf.app/install');
      final result = await channel.invokeMethod<bool>('installApk', {'filePath': filePath});
      return result == true ? null : '';
    } on PlatformException catch (e) {
      debugPrint('[AutoUpdateService] Native install intent error: ${e.code} - ${e.message}');
      return e.message ?? e.code;
    } on MissingPluginException {
      return '';
    } catch (e) {
      return e.toString();
    }
  }

  /// Starts the downloaded installer. Returns null when it started, else a plain
  /// sentence saying why not (shown to the user).
  static Future<String?> launchInstaller(String filePath, {bool unattended = false}) async {
    if (kIsWeb) return 'Updates are not used in the browser.';
    if (!await File(filePath).exists()) return 'The update file is missing. It is downloaded again.';
    try {
      if (defaultTargetPlatform == TargetPlatform.windows) {
        final args = windowsInstallerArgs(unattended: unattended);
        try {
          await Process.start(filePath, args, mode: ProcessStartMode.detached);
          return null;
        } catch (e) {
          // GMWF is not running as administrator: ask Windows for permission (the
          // "Do you want to allow this app to make changes?" question).
          debugPrint('[AutoUpdateService] direct start failed ($e); asking Windows for permission');
        }
        try {
          final quoted = filePath.replaceAll("'", "''");
          final argList = args.map((a) => "'$a'").join(',');
          final r = await Process.run('powershell.exe', [
            '-NoProfile',
            '-NonInteractive',
            '-WindowStyle',
            'Hidden',
            '-Command',
            "Start-Process -FilePath '$quoted' -ArgumentList $argList -Verb RunAs",
          ]).timeout(const Duration(minutes: 3));
          if (r.exitCode == 0) return null;
          return 'Windows did not get permission to install. Press "Install now" again and choose Yes when Windows asks.';
        } on TimeoutException {
          return 'Windows is still waiting for permission. Choose Yes in the Windows question, or press "Install now" again.';
        } catch (e) {
          debugPrint('[AutoUpdateService] elevated start failed ($e); opening the installer normally');
        }
        final result = await OpenFilex.open(filePath);
        return result.type == ResultType.done ? null : 'The installer could not be opened (${result.message}).';
      }

      if (defaultTargetPlatform == TargetPlatform.android) {
        final native = await _installApkViaIntent(filePath);
        if (native == null) return null;
        final result = await OpenFilex.open(filePath, type: 'application/vnd.android.package-archive');
        if (result.type == ResultType.done) return null;
        if (result.type == ResultType.permissionDenied) {
          return 'Android does not allow GMWF to install apps yet. Open Settings › Apps › GMWF › "Install unknown apps", switch it on, then press Install again.';
        }
        return native.isNotEmpty ? native : 'The Android installer could not be opened (${result.message}).';
      }

      final result = await OpenFilex.open(filePath);
      return result.type == ResultType.done ? null : 'The installer could not be opened (${result.message}).';
    } catch (e) {
      debugPrint('[AutoUpdateService] launchInstaller error: $e');
      return 'The installer could not be started.';
    }
  }
}
