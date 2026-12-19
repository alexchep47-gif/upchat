import 'dart:async';
import 'dart:typed_data';

import 'phone_mesh.dart';

/// Several ways to reach the phones around at once (Bluetooth and the
/// network): packets from all, sent on all. Link ids get the way's name in
/// front ("ble:…", "lan:…"), so the mesh knows how a phone was heard.
class MultiTransport implements PhoneMeshTransport {
  MultiTransport(this.ways) {
    for (final (name, t) in ways) {
      _subs.add(t.incoming.listen((e) => _in.add(('$name:${e.$1}', e.$2))));
      _subs.add(t.links.listen((n) {
        _counts[name] = n;
        _links.add(_counts.values.fold(0, (a, b) => a + b));
      }));
    }
  }

  final List<(String, PhoneMeshTransport)> ways;
  final _in = StreamController<(String, Uint8List)>.broadcast();
  final _links = StreamController<int>.broadcast();
  final _counts = <String, int>{};
  final _subs = <StreamSubscription<Object?>>[];
  final _on = <String>{};

  /// Why a way could not start (name → message).
  final errors = <String, String>{};

  /// The ways that are running.
  Set<String> get running => Set.unmodifiable(_on);

  @override
  Stream<(String, Uint8List)> get incoming => _in.stream;
  @override
  Stream<int> get links => _links.stream;

  /// Starts every way it can; fails only if none starts.
  @override
  Future<void> start(Uint8List peerId) async {
    errors.clear();
    for (final (name, t) in ways) {
      try {
        await t.start(peerId);
        _on.add(name);
      } catch (e) {
        errors[name] = '$e';
      }
    }
    if (_on.isEmpty) throw StateError(errors.values.join(' · '));
  }

  @override
  Future<void> stop() async {
    for (final (name, t) in ways) {
      if (!_on.remove(name)) continue;
      try {
        await t.stop();
      } catch (_) {}
    }
    _counts.clear();
    _links.add(0);
  }

  @override
  Future<void> send(Uint8List packet, {String? except}) async {
    for (final (name, t) in ways) {
      if (!_on.contains(name)) continue;
      final prefix = '$name:';
      final skip = except != null && except.startsWith(prefix) ? except.substring(prefix.length) : null;
      try {
        await t.send(packet, except: skip);
      } catch (_) {}
    }
  }
}
