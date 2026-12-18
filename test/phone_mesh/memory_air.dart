import 'dart:async';
import 'dart:typed_data';

import 'package:upchat/phone_mesh/phone_mesh.dart';

/// Phones in memory, each in range of the ones listed as its neighbours:
/// stands in for the Bluetooth links (which only real phones have) so the
/// mesh itself — signatures, relaying, fragments — runs for real.
class MemoryAir {
  final _nodes = <String, MemoryNode>{};
  final _pending = <Future<void>>[];
  int largest = 0;

  /// Every packet sent, as on the air.
  final log = <Uint8List>[];

  MemoryNode node(String name, List<String> neighbours) => _nodes[name] = MemoryNode(this, name, neighbours);

  Future<void> settle() async {
    for (var i = 0; i < 50; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      if (_pending.isEmpty) continue;
      final now = List.of(_pending);
      _pending.clear();
      await Future.wait(now);
    }
  }
}

class MemoryNode implements PhoneMeshTransport {
  MemoryNode(this.air, this.name, this.neighbours);
  final MemoryAir air;
  final String name;
  final List<String> neighbours;
  final _in = StreamController<(String, Uint8List)>.broadcast();
  final _links = StreamController<int>.broadcast();
  bool on = false;

  @override
  Stream<(String, Uint8List)> get incoming => _in.stream;
  @override
  Stream<int> get links => _links.stream;

  int get _up => neighbours.where((n) => air._nodes[n]!.on).length;

  // Like Bluetooth: both ends see the link when a neighbour turns on or off.
  void _changed() {
    scheduleMicrotask(() => _links.add(_up));
    for (final n in neighbours) {
      final other = air._nodes[n]!;
      if (other.on) scheduleMicrotask(() => other._links.add(other._up));
    }
  }

  @override
  Future<void> start(Uint8List peerId) async {
    on = true;
    _changed();
  }

  @override
  Future<void> stop() async {
    on = false;
    _changed();
  }

  @override
  Future<void> send(Uint8List packet, {String? except}) async {
    if (!on) return;
    if (packet.length > air.largest) air.largest = packet.length;
    air.log.add(Uint8List.fromList(packet));
    for (final n in neighbours) {
      if (n == except) continue;
      final to = air._nodes[n]!;
      if (!to.on) continue;
      air._pending.add(Future<void>(() => to._in.add((name, Uint8List.fromList(packet)))));
    }
  }
}
