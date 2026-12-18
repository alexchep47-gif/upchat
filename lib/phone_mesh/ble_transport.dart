import 'dart:async';

import 'package:flutter/services.dart';

import 'phone_mesh.dart';

/// The Android Bluetooth links (PhoneMeshBle.kt): this phone advertises the
/// mesh service and connects to the phones that do too.
class BlePhoneTransport implements PhoneMeshTransport {
  BlePhoneTransport() {
    _events = _eventChannel.receiveBroadcastStream().listen(_onEvent, onError: (Object _) {});
  }

  static const _method = MethodChannel('upchat/phone_mesh');
  static const _eventChannel = EventChannel('upchat/phone_mesh/events');

  late final StreamSubscription<dynamic> _events;
  final _in = StreamController<(String, Uint8List)>.broadcast();
  final _links = StreamController<int>.broadcast();
  final _errors = StreamController<String>.broadcast();

  /// Problems reported by Android after start (advertising refused…).
  Stream<String> get errors => _errors.stream;

  void _onEvent(dynamic e) {
    if (e is! Map) return;
    switch (e['type']) {
      case 'packet':
        final data = e['data'];
        if (data is Uint8List) _in.add((e['link'] as String, data));
      case 'links':
        _links.add(e['count'] as int);
      case 'error':
        _errors.add(e['message'] as String);
    }
  }

  @override
  Stream<(String, Uint8List)> get incoming => _in.stream;

  @override
  Stream<int> get links => _links.stream;

  @override
  Future<void> start(Uint8List peerId) async {
    try {
      await _method.invokeMethod<bool>('start', {'peerId': peerId});
    } on PlatformException catch (e) {
      throw PhoneMeshException(e.message ?? 'Bluetooth indisponible');
    }
  }

  @override
  Future<void> stop() => _method.invokeMethod<bool>('stop');

  @override
  Future<void> send(Uint8List packet, {String? except}) =>
      _method.invokeMethod<bool>('send', {'data': packet, 'except': except});

  Future<void> dispose() => _events.cancel();
}

class PhoneMeshException implements Exception {
  PhoneMeshException(this.message);
  final String message;
  @override
  String toString() => message;
}
