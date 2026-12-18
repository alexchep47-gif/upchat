import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/app/update_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Real HTTP to a local server (the test binding blocks HTTP by default).
  setUpAll(() => HttpOverrides.global = null);

  const assets = [
    ReleaseAsset('UpChat-2.1.0-21-universal.apk', 'u', 90),
    ReleaseAsset('UpChat-2.1.0-21-universal.apk.sha256', 'us', 1),
    ReleaseAsset('UpChat-2.1.0-21-arm64-v8a.apk', 'a', 40),
    ReleaseAsset('UpChat-2.1.0-21-armeabi-v7a.apk', 'v7', 38),
    ReleaseAsset('UpChat-2.1.0-21-x86_64.apk', 'x', 45),
  ];

  test('picks the APK built for the phone processor, else the universal one', () {
    expect(UpdateService.pickApk(assets, ['arm64-v8a', 'armeabi-v7a'])!.url, 'a');
    expect(UpdateService.pickApk(assets, ['armeabi-v7a', 'armeabi'])!.url, 'v7');
    expect(UpdateService.pickApk(assets, ['riscv64'])!.url, 'u');
    expect(UpdateService.pickApk(assets, const [])!.url, 'u');
  });

  test('version comparison', () {
    expect(UpdateInfo.compareVersions('2.1.0', '2.0.0'), greaterThan(0));
    expect(UpdateInfo.compareVersions('2.0.10', '2.0.9'), greaterThan(0));
    expect(UpdateInfo.compareVersions('2.0.0', '2.0.0+20'), 0);
    expect(UpdateInfo.compareVersions('1.9.9', '2.0.0'), lessThan(0));
  });

  group('against a real HTTP server', () {
    late HttpServer server;
    late Directory dir;
    final apkBytes = List<int>.generate(300000, (i) => i * 7 % 256);
    var publishedSha = '';
    const channel = MethodChannel('upchat/platform');

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('upchat-upd');
      publishedSha = sha256.convert(apkBytes).toString();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';
      server.listen((req) {
        final res = req.response;
        switch (req.uri.path) {
          case '/latest':
            res.write(jsonEncode({
              'tag_name': 'v9.9.9',
              'html_url': '$base/page',
              'body': '- Nouveau design\n- Recherche Wi-Fi',
              'assets': [
                {'name': 'UpChat-9.9.9-99-universal.apk', 'browser_download_url': '$base/u.apk', 'size': apkBytes.length},
                {'name': 'UpChat-9.9.9-99-universal.apk.sha256', 'browser_download_url': '$base/u.sha', 'size': 90},
              ],
            }));
          case '/u.apk':
            res.contentLength = apkBytes.length;
            res.add(apkBytes);
          case '/u.sha':
            res.write('$publishedSha  UpChat-9.9.9-99-universal.apk\n');
          default:
            res.statusCode = 404;
        }
        res.close();
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'updateDirectory') return dir.path;
        return null;
      });
    });

    tearDown(() async {
      await server.close(force: true);
      await dir.delete(recursive: true);
    });

    UpdateService service() => _LocalUpdateService(server.port);

    test('download is checked against the published SHA-256', () async {
      final info = (await service().check())!;
      expect(info.isNewer, isTrue);
      expect(info.canInstallInApp, isTrue);
      final progress = <double>[];
      final path = await service().download(info, onProgress: progress.add);
      expect(await File(path).readAsBytes(), apkBytes);
      expect(progress.last, 1.0);
    });

    test('a tampered file is refused and deleted', () async {
      final info = (await service().check())!;
      publishedSha = 'a' * 64;
      await expectLater(service().download(info), throwsA(isA<UpdateException>()));
      expect(dir.listSync(), isEmpty);
    });
  });
}

/// Same service, pointed at the local test server instead of GitHub.
class _LocalUpdateService extends UpdateService {
  _LocalUpdateService(this.port) : super(platform: () async => {'version': '2.0.0', 'abis': <String>['arm64-v8a']});
  final int port;

  @override
  Future<UpdateInfo?> check() => checkUrl('http://127.0.0.1:$port/latest');
}
