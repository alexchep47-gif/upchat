import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/app/mesh_controller.dart';
import 'package:upchat/mesh/proto/messages.dart';

void main() {
  test('bearing points the right way on the four axes', () {
    expect(bearingDegrees(0, 0, 1, 0), closeTo(0, 1e-9));
    expect(bearingDegrees(0, 0, 0, 1), closeTo(90, 1e-9));
    expect(bearingDegrees(1, 0, 0, 0), closeTo(180, 1e-9));
    expect(bearingDegrees(0, 1, 0, 0), closeTo(270, 1e-9));
  });

  test('bearing between two real places', () {
    // Yaoundé → Douala is roughly west-north-west (about 290°).
    final b = bearingDegrees(3.8480, 11.5021, 4.0511, 9.7679);
    expect(b, inInclusiveRange(275, 290));
    expect(compassPoint(b), 'O');
    expect(haversine(3.8480, 11.5021, 4.0511, 9.7679), inInclusiveRange(190000, 200000));
  });

  test('compass labels wrap around north', () {
    expect(compassPoint(0), 'N');
    expect(compassPoint(359), 'N');
    expect(compassPoint(44), 'NE');
    expect(compassPoint(135), 'SE');
    expect(compassPoint(225), 'SO');
    expect(compassPoint(-90), 'O');
    expect(compassPoint(315), 'NO');
  });

  test('rounded positions report how far off they may be', () {
    // Meshtastic documents 13 bits as about ±2.9 km and 16 bits as ±364 m.
    expect(MeshPosition(precisionBits: 13).uncertaintyMeters, closeTo(2918, 10));
    expect(MeshPosition(precisionBits: 16).uncertaintyMeters, closeTo(365, 2));
    expect(MeshPosition(precisionBits: 32).uncertaintyMeters, isNull);
    expect(MeshPosition().uncertaintyMeters, isNull);
  });
}
