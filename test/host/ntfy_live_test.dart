import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/app/sos_net.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/rich.dart';

/// Against the real ntfy.sh (CI sets UPCHAT_NTFY_TOPIC to a fresh topic):
/// an alert, its photo and recording go out and come back, signature
/// checked.
void main() {
  final topic = Platform.environment['UPCHAT_NTFY_TOPIC'];
  test('SOS by Internet through ntfy.sh', () async {
    final me = await MeshIdentity.generate('Essai');
    final out = SosNet(topic: topic!);
    final a = SosAlert(id: 'live-${DateTime.now().millisecondsSinceEpoch}', from: me.peerHex, name: 'Essai', time: DateTime.now(),
        latitude: 3.848, longitude: 11.502, accuracy: 10, battery: 55);
    await out.publish(a, me);
    final photo = Uint8List.fromList(List.generate(20000, (i) => i % 251));
    await out.publishMedia(a.id, photo: true, bytes: photo);
    await out.publishMedia(a.id, photo: false, bytes: Uint8List.fromList(List.filled(3000, 7)), durationMs: 10000);

    final inn = SosNet(topic: topic);
    List<SosNetEvent> got = [];
    for (var i = 0; i < 10 && got.length < 3; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      inn.since = null;
      got = await inn.poll();
    }
    final alert = got.firstWhere((e) => e.alert?.id == a.id).alert!;
    expect(alert.battery, 55);
    expect(alert.latitude, 3.848);
    final pic = got.firstWhere((e) => e.mediaId == a.id && e.photo);
    expect(await inn.download(pic.url!), photo);
    final voice = got.firstWhere((e) => e.mediaId == a.id && !e.photo);
    expect(voice.durationMs, 10000);
    expect(await inn.download(voice.url!), hasLength(3000));
  }, skip: topic == null ? 'UPCHAT_NTFY_TOPIC absent' : false, timeout: const Timeout(Duration(minutes: 2)));
}
