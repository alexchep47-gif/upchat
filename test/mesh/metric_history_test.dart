import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/mesh/models.dart';
import 'package:upchat/mesh/proto/messages.dart';
import 'package:upchat/ui/metrics_chart.dart';

void main() {
  MeshNode withBattery(MeshNode n, int level, {double? temp}) {
    n.deviceMetrics = DeviceMetrics(batteryLevel: level, voltage: 3.7);
    if (temp != null) n.environment = EnvironmentMetrics(temperature: temp);
    return n;
  }

  test('keeps one point per time, in order, and caps the history', () {
    final n = MeshNode(1);
    withBattery(n, 90).recordMetrics(100);
    withBattery(n, 88).recordMetrics(100); // same time: replaces
    withBattery(n, 80).recordMetrics(50); // older: ignored
    withBattery(n, 70).recordMetrics(200);
    expect(n.history.map((s) => (s.time, s.battery)), [(100, 88), (200, 70)]);

    n.recordMetrics(0); // no time: ignored
    expect(n.history, hasLength(2));
    MeshNode(2).recordMetrics(300); // nothing measured: ignored
    for (var i = 0; i < MeshNode.maxHistory + 20; i++) {
      withBattery(n, i % 100).recordMetrics(1000 + i);
    }
    expect(n.history, hasLength(MeshNode.maxHistory));
    expect(n.history.last.time, 1000 + MeshNode.maxHistory + 19);
  });

  test('history survives storage and merges with what the radio sent since', () {
    final stored = MeshNode(1);
    withBattery(stored, 95, temp: 21.5).recordMetrics(100);
    withBattery(stored, 90, temp: 22).recordMetrics(200);
    final restored = MeshNode.fromJson(stored.toJson());
    expect(restored.history.map((s) => (s.time, s.battery, s.temperature)), [(100, 95, 21.5), (200, 90, 22.0)]);

    final live = MeshNode(1);
    withBattery(live, 85).recordMetrics(200); // overlaps the stored point
    withBattery(live, 80).recordMetrics(300);
    live.mergeHistory(restored.history);
    expect(live.history.map((s) => s.time), [100, 200, 300]);
    expect(live.history[1].battery, 85, reason: 'the radio’s point wins');
  });

  test('chart points skip missing values and mains power, and honour the period', () {
    final n = MeshNode(1);
    withBattery(n, 50).recordMetrics(1000);
    withBattery(n, 101).recordMetrics(2000); // mains power
    n.deviceMetrics = DeviceMetrics(voltage: 4.1);
    n.recordMetrics(3000);
    withBattery(n, 40).recordMetrics(4000);
    final battery = metricKinds.firstWhere((k) => k.key == 'battery');
    expect(metricPoints(n.history, battery).map((p) => p.$2), [50, 40]);
    final since = DateTime.fromMillisecondsSinceEpoch(2500 * 1000);
    expect(metricPoints(n.history, battery, since: since).map((p) => p.$2), [40]);
    expect(battery.format(40), '40 %');
  });
}
