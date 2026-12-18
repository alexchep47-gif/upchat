import '../phone_mesh.dart';
import 'twin_stub.dart' if (dart.library.js_interop) 'twin_web.dart' as impl;

/// Two copies of the web app in one browser, side by side (web/twin.html):
/// the Bluetooth link between phones is replaced by a channel between the
/// two windows. Everything above it (encryption, relays, receipts) is the
/// app's own code. Null where the browser has no such channel.
PhoneMeshTransport? makeTwinTransport(String id, {bool viaParent = false}) =>
    impl.makeTwinTransport(id, viaParent: viaParent);
