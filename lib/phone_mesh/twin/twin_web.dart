import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import '../phone_mesh.dart';

@JS('BroadcastChannel')
extension type _Channel._(JSObject _) implements JSObject {
  external factory _Channel(String name);
  external void postMessage(JSAny? message);
  external void close();
  external set onmessage(JSFunction? f);
}

extension type _MessageEvent._(JSObject _) implements JSObject {
  external JSAny? get data;
}

extension type _Window._(JSObject _) implements JSObject {
  external _Window get parent;
  external void postMessage(JSAny? message, String targetOrigin);
  external void addEventListener(String type, JSFunction f);
  external void removeEventListener(String type, JSFunction f);
}

@JS('window')
external _Window get _window;

PhoneMeshTransport? makeTwinTransport(String id, {bool viaParent = false}) => _TwinTransport(id, viaParent);

/// Prefix of the messages relayed by the page that holds both phones.
const _prefix = 'upchat-twin:';

/// Each window says hello every few seconds; a window not heard from for
/// a while is out of range (closed, reloaded, or its phone mesh stopped).
class _TwinTransport implements PhoneMeshTransport {
  _TwinTransport(this.me, this.viaParent);
  final String me;

  /// Through the holding page (it passes each message to the other phone):
  /// works even where the page's frames are sandboxed. Otherwise a
  /// BroadcastChannel between windows of the same site.
  final bool viaParent;
  JSFunction? _listener;
  bool _open = false;

  static const _hello = Duration(seconds: 2);
  static const _gone = Duration(seconds: 7);

  _Channel? _ch;
  Timer? _timer;
  final _seen = <String, DateTime>{};
  final _in = StreamController<(String, Uint8List)>.broadcast();
  final _links = StreamController<int>.broadcast();

  @override
  Stream<(String, Uint8List)> get incoming => _in.stream;

  @override
  Stream<int> get links => _links.stream;

  void _post(Map<String, Object?> m) {
    if (!_open) return;
    final text = jsonEncode(m);
    if (viaParent) {
      _window.parent.postMessage('$_prefix$text'.toJS, '*');
    } else {
      _ch?.postMessage(text.toJS);
    }
  }

  void _count() => _links.add(_seen.length);

  void _onMessage(_MessageEvent e) {
    final raw = e.data;
    if (raw == null || !raw.isA<JSString>()) return;
    var text = (raw as JSString).toDart;
    if (viaParent) {
      if (!text.startsWith(_prefix)) return;
      text = text.substring(_prefix.length);
    }
    final Map<String, dynamic> m;
    try {
      m = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final from = m['from'];
    if (from is! String || from == me) return;
    switch (m['kind']) {
      case 'hello':
        final isNew = !_seen.containsKey(from);
        _seen[from] = DateTime.now();
        if (isNew) {
          _post({'from': me, 'kind': 'hello'});
          _count();
        }
      case 'bye':
        if (_seen.remove(from) != null) _count();
      case 'pkt':
        if (!_seen.containsKey(from)) return; // not "in range" yet
        _seen[from] = DateTime.now();
        final data = m['data'];
        if (data is String) _in.add((from, base64Decode(data)));
    }
  }

  @override
  Future<void> start(Uint8List peerId) async {
    if (_open) return;
    _open = true;
    if (viaParent) {
      final l = ((_MessageEvent e) => _onMessage(e)).toJS;
      _listener = l;
      _window.addEventListener('message', l);
    } else {
      final ch = _Channel('upchat-twin');
      ch.onmessage = ((_MessageEvent e) => _onMessage(e)).toJS;
      _ch = ch;
    }
    _post({'from': me, 'kind': 'hello'});
    _timer = Timer.periodic(_hello, (_) {
      _post({'from': me, 'kind': 'hello'});
      final before = _seen.length;
      final now = DateTime.now();
      _seen.removeWhere((_, t) => now.difference(t) > _gone);
      if (_seen.length != before) _count();
    });
    _count();
  }

  @override
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    _post({'from': me, 'kind': 'bye'});
    _open = false;
    _ch?.close();
    _ch = null;
    final l = _listener;
    if (l != null) _window.removeEventListener('message', l);
    _listener = null;
    _seen.clear();
    _count();
  }

  @override
  Future<void> send(Uint8List packet, {String? except}) async {
    if (!_open) throw StateError('Réseau des téléphones arrêté');
    if (_seen.keys.every((k) => k == except)) return; // nobody else in range
    _post({'from': me, 'kind': 'pkt', 'data': base64Encode(packet)});
  }
}
