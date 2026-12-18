import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Where the top of the phone points.
class HeadingReading {
  const HeadingReading(this.degrees, this.accuracy);

  /// 0–360, clockwise from north (true north when a position was given).
  final double degrees;

  /// Android sensor accuracy: 0 unreliable … 3 high. Below 2 the user
  /// should wave the phone in a figure eight.
  final int accuracy;

  bool get needsCalibration => accuracy < 2;
}

/// Compass heading from the phone's rotation sensor (Android only). Emits an
/// error and ends when the phone has no compass; on other platforms it ends
/// at once without values.
Stream<HeadingReading> headingStream({double? latitude, double? longitude}) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return const Stream.empty();
  return const EventChannel('upchat/heading').receiveBroadcastStream({'lat': latitude, 'lon': longitude}).map((
    dynamic e,
  ) {
    final list = (e as List).cast<num>();
    return HeadingReading(list[0].toDouble(), list[1].toInt());
  });
}
