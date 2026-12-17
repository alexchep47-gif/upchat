import 'dart:async';
import 'dart:typed_data';

/// A physical link to a LoRa radio (Bluetooth LE, TCP/Wi‑Fi…).
///
/// Implementations deliver whole `FromRadio` protobuf frames on [frames]
/// and accept whole `ToRadio` frames in [send]. Framing details stay inside
/// the transport.
abstract class RadioLink {
  /// Human readable description, e.g. "Bluetooth · T-Echo 1a2b".
  String get label;

  /// Stable identifier used to reconnect (BLE address, host:port).
  String get address;

  Stream<Uint8List> get frames;

  /// Completes when the link closes. Never completes with an error; see
  /// [closeReason] for why it closed.
  Future<void> get done;

  /// Set when the link closed because of an error.
  String? closeReason;

  Future<void> open();

  Future<void> send(Uint8List toRadio);

  /// Called once the radio config handshake starts; BLE uses it to drain
  /// the FromRadio characteristic.
  Future<void> poll() async {}

  Future<void> close();
}

class RadioLinkException implements Exception {
  RadioLinkException(this.message);
  final String message;
  @override
  String toString() => message;
}
