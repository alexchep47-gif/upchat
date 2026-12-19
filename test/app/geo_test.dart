import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/phone_mesh.dart';
import 'package:upchat/ui/format.dart';

void main() {
  test('distance between two real places', () {
    // Yaoundé → Douala: about 195 km as the crow flies.
    expect(haversine(3.8480, 11.5021, 4.0511, 9.7679), inInclusiveRange(190000, 200000));
    expect(haversine(3.8480, 11.5021, 3.8480, 11.5021), 0);
  });

  test('distance labels', () {
    expect(distanceLabel(42), '42 m');
    expect(distanceLabel(1500), '1.5 km');
    expect(distanceLabel(25000), '25 km');
  });

  test('voice message length', () {
    expect(formatDuration(0), '0:00');
    expect(formatDuration(4300), '0:04');
    expect(formatDuration(15000), '0:15');
    expect(formatDuration(75000), '1:15');
  });

  test('a position survives the trip at 1e-7 degree', () {
    final p = PeerPosition(3.8480123, 11.5021456, 12, DateTime(2026));
    final back = PeerPosition.decode(p.encode(), DateTime(2026))!;
    expect(back.latitude, closeTo(3.8480123, 1e-7));
    expect(back.longitude, closeTo(11.5021456, 1e-7));
    expect(back.accuracy, 12);
  });
}
