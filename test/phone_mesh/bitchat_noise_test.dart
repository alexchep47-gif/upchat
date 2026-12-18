import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/bitchat_packet.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/phone_mesh.dart';

/// Private messages between UpChat and a bitchat phone made of bitchat's
/// own code (Noise session manager, payloads; tool/bitchat_interop
/// noise-peer). Run where that tool is built:
///
///   BITCHAT_INTEROP=tool/bitchat_interop/build/install/bitchat-interop/bin/bitchat-interop \
///     flutter test test/phone_mesh/bitchat_noise_test.dart
void main() {
  final tool = Platform.environment['BITCHAT_INTEROP'];
  final skip = tool == null ? 'BITCHAT_INTEROP non défini (outil bitchat non compilé)' : null;

  late _BitchatProcess bob;
  late PhoneMesh alice;

  setUp(() async {
    if (skip != null) return;
    bob = await _BitchatProcess.launch(tool!);
    alice = PhoneMesh(identity: await MeshIdentity.generate('Alice UpChat'), transport: bob);
    await alice.start();
    await _until(() => alice.peers.containsKey(bob.id), 'annonce de bitchat reçue');
  });

  tearDown(() async {
    if (skip != null) return;
    await alice.stop();
    bob.kill();
  });

  test('UpChat writes first: bitchat decrypts it, acknowledges, reads and answers', skip: skip, () async {
    final m = await alice.sendPrivate(bob.id, 'Bonjour bitchat, ici UpChat 🔒');
    final got = await bob.waitLine((l) => l.startsWith('GOT '));
    expect(got, 'GOT ${alice.myId} ${m.id} Bonjour bitchat, ici UpChat 🔒');
    await _until(() => m.status == PrivateStatus.read, 'accusés « reçu » puis « lu » de bitchat');
    await _until(
      () => alice.messages.any((x) => x.peer == bob.id && !x.mine && x.text == 'Reçu : Bonjour bitchat, ici UpChat 🔒'),
      'réponse chiffrée de bitchat',
    );
    expect(alice.fingerprint(bob.id), isNotNull);
    // The answer was acknowledged back to bitchat the way it expects.
    final answer = alice.messages.lastWhere((x) => x.peer == bob.id && !x.mine);
    expect(await bob.waitLine((l) => l == 'DELIVERED ${answer.id}'), isNotNull);
    await alice.markPrivateRead(bob.id);
    expect(await bob.waitLine((l) => l == 'READ ${answer.id}'), isNotNull);
  });

  test('bitchat writes first: UpChat answers its handshake and reads it', skip: skip, () async {
    bob.write('SEND ${alice.myId} Salut, c’est bitchat qui commence');
    await _until(
      () => alice.messages.any((x) => x.peer == bob.id && x.text == 'Salut, c’est bitchat qui commence'),
      'message de bitchat déchiffré',
    );
    final sent = await bob.waitLine((l) => l.startsWith('SENT '));
    expect(await bob.waitLine((l) => l == 'DELIVERED ${sent!.substring(5)}'), isNotNull);
  });

  test('a long private message (fragments, extended field) reaches bitchat whole', skip: skip, () async {
    final long = List.generate(120, (i) => 'mot$i').join(' ');
    expect(utf8.encode(long).length, greaterThan(512));
    final m = await alice.sendPrivate(bob.id, long);
    expect(await bob.waitLine((l) => l.startsWith('GOT ')), 'GOT ${alice.myId} ${m.id} $long');
    await _until(() => m.status >= PrivateStatus.delivered, 'accusé de réception');
  });
}

Future<void> _until(bool Function() ok, String what, {Duration timeout = const Duration(seconds: 20)}) async {
  final end = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException(what);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// The bitchat phone as a Bluetooth neighbour: its packets come in on one
/// link, ours go to its standard input.
class _BitchatProcess implements PhoneMeshTransport {
  _BitchatProcess._(this._p);
  final Process _p;
  late final String id;
  final _in = StreamController<(String, Uint8List)>.broadcast();
  final _links = StreamController<int>.broadcast();
  final _lines = <String>[];
  final _newLine = StreamController<void>.broadcast();
  final _early = <Uint8List>[];
  bool _on = false;

  static Future<_BitchatProcess> launch(String tool) async {
    final b = _BitchatProcess._(await Process.start(tool, ['noise-peer']));
    final ready = Completer<void>();
    b._p.stderr.transform(utf8.decoder).listen(stderr.write);
    b._p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      if (line.startsWith('ID ')) {
        b.id = line.substring(3);
        ready.complete();
      } else if (line.startsWith('PKT ')) {
        final bytes = unhex(line.substring(4));
        b._on ? b._in.add(('bitchat', bytes)) : b._early.add(bytes);
      } else {
        if (line.startsWith('ERROR')) stderr.writeln('bitchat: $line');
        b._lines.add(line);
        b._newLine.add(null);
      }
    });
    await ready.future.timeout(const Duration(seconds: 30));
    return b;
  }

  void write(String line) => _p.stdin.writeln(line);
  void kill() => _p.kill();

  /// The first output line (from the start) matching [test].
  Future<String?> waitLine(bool Function(String) test, {Duration timeout = const Duration(seconds: 20)}) async {
    final end = DateTime.now().add(timeout);
    var from = 0;
    while (true) {
      for (; from < _lines.length; from++) {
        if (test(_lines[from])) return _lines[from];
      }
      final left = end.difference(DateTime.now());
      if (left.isNegative) throw TimeoutException('bitchat n’a pas écrit la ligne attendue (${_lines.join(' | ')})');
      await _newLine.stream.first.timeout(left, onTimeout: () {});
    }
  }

  @override
  Stream<(String, Uint8List)> get incoming => _in.stream;
  @override
  Stream<int> get links => _links.stream;

  @override
  Future<void> start(Uint8List peerId) async {
    _on = true;
    scheduleMicrotask(() {
      _links.add(1);
      for (final b in _early) {
        _in.add(('bitchat', b));
      }
      _early.clear();
    });
  }

  @override
  Future<void> stop() async {
    _on = false;
    _links.add(0);
  }

  @override
  Future<void> send(Uint8List packet, {String? except}) async {
    if (except == 'bitchat') return;
    write('PKT ${hex(packet)}');
  }
}
