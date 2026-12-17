import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/mesh/state/connection_machine.dart';
import 'package:upchat/mesh/state/message_status.dart';
import 'package:upchat/mesh/transport/stream_framing.dart';
import 'package:upchat/mesh/transport/tcp_link.dart';
import 'dart:typed_data';

void main() {
  group('ConnectionMachine', () {
    test('happy path', () {
      final m = ConnectionMachine();
      m.fire(RadioConnectionEvent.connect);
      m.fire(RadioConnectionEvent.linkOpened);
      m.fire(RadioConnectionEvent.configComplete);
      expect(m.state, RadioConnectionState.ready);
      m.fire(RadioConnectionEvent.disconnect);
      m.fire(RadioConnectionEvent.closed);
      expect(m.state, RadioConnectionState.disconnected);
    });

    test('every transition outside the table is refused and keeps the state', () {
      for (final from in RadioConnectionState.values) {
        for (final event in RadioConnectionEvent.values) {
          final m = ConnectionMachine(from);
          final allowed = ConnectionMachine.table[from]!.containsKey(event);
          if (allowed) {
            expect(m.fire(event), ConnectionMachine.table[from]![event]);
          } else {
            expect(() => m.fire(event), throwsA(isA<IllegalTransition>()));
            expect(m.state, from);
          }
        }
      }
    });

    test('cannot be ready without a configuration', () {
      final m = ConnectionMachine()..fire(RadioConnectionEvent.connect);
      expect(() => m.fire(RadioConnectionEvent.configComplete), throwsA(isA<IllegalTransition>()));
    });
  });

  group('MessageStatusMachine', () {
    test('delivered and received are final', () {
      for (final e in MessageStatusEvent.values) {
        expect(MessageStatusMachine.next(MessageStatus.delivered, e), isNull);
        expect(MessageStatusMachine.next(MessageStatus.received, e), isNull);
      }
    });

    test('a late error never turns a relayed message into failed', () {
      expect(MessageStatusMachine.next(MessageStatus.relayed, MessageStatusEvent.error), isNull);
      expect(MessageStatusMachine.next(MessageStatus.relayed, MessageStatusEvent.ack), MessageStatus.delivered);
    });

    test('only failed messages can be retried', () {
      for (final s in MessageStatus.values) {
        final next = MessageStatusMachine.next(s, MessageStatusEvent.retry);
        expect(next, s == MessageStatus.failed ? MessageStatus.queued : isNull);
      }
    });
  });

  group('StreamDeframer', () {
    test('reassembles split frames and skips console noise', () {
      final a = StreamFraming.wrap(Uint8List.fromList([1, 2, 3]));
      final b = StreamFraming.wrap(Uint8List.fromList(List.filled(300, 7)));
      final noise = 'DEBUG | boot\r\n'.codeUnits;
      final all = [...noise, ...a, ...noise, ...b, 0x94];
      final d = StreamDeframer();
      final out = <Uint8List>[];
      for (var i = 0; i < all.length; i += 5) {
        out.addAll(d.add(all.sublist(i, i + 5 > all.length ? all.length : i + 5)));
      }
      expect(out, hasLength(2));
      expect(out[0], [1, 2, 3]);
      expect(out[1].length, 300);
    });

    test('oversized header is treated as noise', () {
      final d = StreamDeframer();
      final bad = [0x94, 0xC3, 0xFF, 0xFF, ...StreamFraming.wrap(Uint8List.fromList([9]))];
      expect(d.add(bad).single, [9]);
    });

    test('refuses to wrap more than 512 bytes', () {
      expect(() => StreamFraming.wrap(Uint8List(513)), throwsArgumentError);
    });
  });

  group('TcpRadioLink.parse', () {
    test('accepts host and host:port', () {
      expect(TcpRadioLink.parse('192.168.1.42').port, 4403);
      expect(TcpRadioLink.parse(' radio.local:4404 ').host, 'radio.local');
      expect(TcpRadioLink.parse('10.0.2.2:4404').port, 4404);
    });
    test('rejects garbage', () {
      for (final bad in ['', 'pas une adresse', 'x:0', 'x:70000', 'host:abc', 'a b:1']) {
        expect(() => TcpRadioLink.parse(bad), throwsFormatException, reason: bad);
      }
    });
  });
}
