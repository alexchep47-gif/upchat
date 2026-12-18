import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Version of this build, filled at start-up from Android.
String appVersion = const String.fromEnvironment('UPCHAT_VERSION', defaultValue: '');

/// Reads the installed version from Android (no-op elsewhere).
Future<void> loadAppVersion() async {
  if (kIsWeb) return;
  try {
    final m = await const MethodChannel('upchat/platform').invokeMapMethod<String, Object?>('appInfo');
    final v = m?['version'];
    if (v is String && v.isNotEmpty) appVersion = v;
  } catch (_) {}
}

/// One APK of a GitHub release.
class ReleaseAsset {
  const ReleaseAsset(this.name, this.url, this.size);
  final String name;
  final String url;
  final int size;
}

class UpdateInfo {
  const UpdateInfo({
    required this.latestVersion,
    required this.currentVersion,
    required this.releaseUrl,
    required this.notes,
    this.apk,
    this.sha256Url,
  });

  final String latestVersion;
  final String currentVersion;
  final String releaseUrl;
  final String notes;

  /// The APK chosen for this phone's processor (or the universal one).
  final ReleaseAsset? apk;

  /// SHA-256 checksum file published by CI next to the APK.
  final String? sha256Url;

  bool get isNewer => compareVersions(latestVersion, currentVersion) > 0;
  bool get canInstallInApp => apk != null && sha256Url != null;

  static int compareVersions(String a, String b) {
    List<int> parts(String v) => v.split('+').first.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final pa = parts(a), pb = parts(b);
    for (var i = 0; i < 3; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }
}

enum InstallOutcome {
  /// Android's installer is open: the user confirms there.
  started,

  /// Android asks, once, to allow UpChat to install apps.
  needsPermission,
}

class UpdateException implements Exception {
  const UpdateException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Over-the-air updates from the GitHub releases: download inside the app,
/// SHA-256 check against the published checksum, then Android's installer
/// after a native check that the file is UpChat, signed with the same key,
/// and newer than the installed build.
class UpdateService {
  UpdateService({HttpClient Function()? http, MethodChannel? channel, Future<Map<String, Object?>> Function()? platform})
      : _http = http ?? HttpClient.new,
        _channel = channel ?? const MethodChannel('upchat/platform'),
        _platformInfo = platform;

  static const releasesApi = 'https://api.github.com/repos/alexchep47-gif/upchat/releases/latest';
  static const releasesPage = 'https://github.com/alexchep47-gif/upchat/releases/latest';

  final HttpClient Function() _http;
  final MethodChannel _channel;
  final Future<Map<String, Object?>> Function()? _platformInfo;

  Future<Map<String, Object?>> _info() async {
    if (_platformInfo != null) return _platformInfo();
    final m = await _channel.invokeMapMethod<String, Object?>('appInfo');
    return m ?? const {};
  }

  /// Picks the APK for [abis] (most preferred first), else the universal
  /// one. Names follow CI: `UpChat-<version>-<build>-<abi|universal>.apk`.
  static ReleaseAsset? pickApk(List<ReleaseAsset> assets, List<String> abis) {
    final apks = assets.where((a) => a.name.endsWith('.apk')).toList();
    for (final abi in abis) {
      for (final a in apks) {
        if (a.name.endsWith('-$abi.apk')) return a;
      }
    }
    for (final a in apks) {
      if (a.name.endsWith('-universal.apk')) return a;
    }
    return apks.isEmpty ? null : apks.first;
  }

  Future<String> _get(Uri uri, {Duration timeout = const Duration(seconds: 15)}) async {
    final client = _http();
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      req.headers.set(HttpHeaders.userAgentHeader, 'UpChat-Android');
      final res = await req.close().timeout(timeout);
      final body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode != 200) throw UpdateException('HTTP ${res.statusCode}');
      return body;
    } finally {
      client.close();
    }
  }

  /// Latest release, or null when offline / unreachable.
  Future<UpdateInfo?> check() => checkUrl(releasesApi);

  @visibleForTesting
  Future<UpdateInfo?> checkUrl(String api) async {
    try {
      final info = await _info();
      final current = (info['version'] as String?) ?? appVersion;
      final abis = ((info['abis'] as List?) ?? const []).whereType<String>().toList();
      final data = jsonDecode(await _get(Uri.parse(api))) as Map<String, dynamic>;
      final tag = (data['tag_name'] as String? ?? '').replaceFirst(RegExp('^v'), '');
      final assets = [
        for (final a in (data['assets'] as List? ?? const []).whereType<Map>())
          if (a['name'] is String && a['browser_download_url'] is String)
            ReleaseAsset(a['name'] as String, a['browser_download_url'] as String, (a['size'] as num?)?.toInt() ?? 0),
      ];
      final apk = pickApk(assets, abis);
      final sha = apk == null ? null : assets.where((a) => a.name == '${apk.name}.sha256').firstOrNull;
      return UpdateInfo(
        latestVersion: tag.isEmpty ? current : tag,
        currentVersion: current,
        releaseUrl: data['html_url'] as String? ?? releasesPage,
        notes: data['body'] as String? ?? '',
        apk: apk,
        sha256Url: sha?.url,
      );
    } catch (e) {
      debugPrint('Update check failed: $e');
      return null;
    }
  }

  /// Downloads the APK into the updates folder and checks its SHA-256.
  /// Returns the path of the verified file.
  Future<String> download(UpdateInfo info, {void Function(double progress)? onProgress}) async {
    final apk = info.apk;
    final shaUrl = info.sha256Url;
    if (apk == null || shaUrl == null) {
      throw const UpdateException('Cette version ne peut pas être vérifiée : télécharge-la depuis la page des versions.');
    }
    final String expected;
    try {
      expected = (await _get(Uri.parse(shaUrl))).trim().split(RegExp(r'\s+')).first.toLowerCase();
    } catch (_) {
      throw const UpdateException('Empreinte de la mise à jour introuvable. Vérifie Internet et réessaie.');
    }
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) {
      throw const UpdateException('Empreinte de la mise à jour invalide.');
    }
    final dir = await _channel.invokeMethod<String>('updateDirectory');
    if (dir == null) throw const UpdateException('Dossier de mise à jour indisponible.');
    final file = File('$dir/${apk.name}');
    if (await file.exists() && await sha256OfFile(file) == expected) {
      onProgress?.call(1);
      return file.path;
    }
    final part = File('${file.path}.part');
    final sink = part.openWrite();
    final digest = _DigestSink();
    final hasher = sha256.startChunkedConversion(digest);
    final client = _http();
    try {
      final req = await client.getUrl(Uri.parse(apk.url)).timeout(const Duration(seconds: 30));
      req.headers.set(HttpHeaders.userAgentHeader, 'UpChat-Android');
      final res = await req.close().timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) throw UpdateException('Téléchargement refusé (HTTP ${res.statusCode}).');
      final total = res.contentLength > 0 ? res.contentLength : apk.size;
      var received = 0;
      await for (final chunk in res.timeout(const Duration(seconds: 60))) {
        sink.add(chunk);
        hasher.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress?.call((received / total).clamp(0, 1).toDouble());
      }
      await sink.close();
      hasher.close();
    } catch (e) {
      await sink.close().catchError((_) {});
      if (await part.exists()) await part.delete();
      if (e is UpdateException) rethrow;
      throw const UpdateException('Téléchargement interrompu. Vérifie Internet et réessaie.');
    } finally {
      client.close();
    }
    if (digest.value.toString() != expected) {
      await part.delete();
      throw const UpdateException('Fichier corrompu (empreinte différente) : mise à jour annulée.');
    }
    if (await file.exists()) await file.delete();
    await part.rename(file.path);
    try {
      await for (final e in Directory(dir).list()) {
        if (e is File && e.path != file.path) await e.delete();
      }
    } catch (_) {}
    return file.path;
  }

  /// Opens Android's installer on a verified APK.
  Future<InstallOutcome> install(String path) async {
    try {
      final r = await _channel.invokeMethod<String>('installUpdate', {'path': path});
      return r == 'needs_permission' ? InstallOutcome.needsPermission : InstallOutcome.started;
    } on PlatformException catch (e) {
      throw UpdateException(e.message ?? 'Installation impossible.');
    }
  }

  static Future<String> sha256OfFile(File f) async => (await sha256.bind(f.openRead()).first).toString();
}

class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
