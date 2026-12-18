import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import 'app/mesh_controller.dart';
import 'app/notifications.dart';
import 'app/storage.dart';
import 'app/theme_mode.dart';
import 'app/update_service.dart';
import 'meshcore/links.dart';
import 'meshcore/meshcore_controller.dart';
import 'phone_mesh/phone_mesh_controller.dart';
import 'phone_mesh/twin/twin_transport.dart';
import 'platform/background.dart';
import 'platform/ble_link.dart';
import 'platform/permissions.dart';
import 'ui/home_shell.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // web/twin.html: two phones side by side in one browser, each with its own
  // storage, linked by a browser channel in place of Bluetooth.
  final twin = kIsWeb ? Uri.base.queryParameters['twin'] : null;
  final twinTransport =
      twin == null ? null : makeTwinTransport(twin, viaParent: Uri.base.queryParameters['relay'] == 'parent');
  if (twinTransport != null) {
    LocalStore.namespace = 'twin_${twin}_';
    LocalStore.memoryOnly = true;
  }
  // Already open when a desktop test opened it with initForTest.
  if (!LocalStore.instance.isOpen) await LocalStore.instance.init();
  await loadAppVersion();
  await _setUpMapCache();
  final notifier = MessageNotifier();
  unawaited(notifier.init());
  final controller = MeshController(
    store: LocalStore.instance,
    notifier: notifier,
    bleLinkFactory: (address, name) => BleRadioLink(BleScanner.deviceFromAddress(address), name: name),
  );
  BackgroundKeeper.instance = BackgroundKeeper(controller)..start();
  // Phone-to-phone chat (Android): back on at launch if it was on.
  final phones = defaultTargetPlatform == TargetPlatform.android && !kIsWeb
      ? PhoneMeshController(store: LocalStore.instance, notifier: notifier)
      : twinTransport != null
          ? PhoneMeshController(store: LocalStore.instance, notifier: notifier, transport: () => twinTransport)
          : null;
  PhoneMeshController.instance = phones;
  if (phones != null) BackgroundKeeper.instance!.attachPhones(phones);
  final meshcore = MeshCoreController.instance = MeshCoreController(
    store: LocalStore.instance,
    notifier: notifier,
    bleLink: (address, name) => MeshCoreBleLink(BleScanner.deviceFromAddress(address), name: name),
  );
  runApp(UpChatApp(controller: controller));
  if (phones != null) {
    unawaited(phones.load());
    if (phones.enabled && await Permissions.phonesAlreadyGranted()) unawaited(phones.start());
  }
  // Reconnect to the last radio only if Android already allowed it: no
  // permission prompt at launch.
  // Same for a MeshCore radio.
  final mcKind = meshcore.last?['kind'];
  if (mcKind == 'tcp' || (mcKind == 'ble' && await Permissions.bluetoothAlreadyGranted())) {
    unawaited(meshcore.reconnectLast());
  }
  final kind = LocalStore.instance.setting<String>('radio_kind');
  if (kind == RadioKind.network.name ||
      (kind == RadioKind.bluetooth.name && await Permissions.bluetoothAlreadyGranted())) {
    unawaited(controller.reconnectLast());
  }
}

/// Keeps every map tile the user has looked at for 30 days, in app storage
/// the system does not purge, so those areas still show without network.
/// Only tiles actually viewed are stored: OpenStreetMap forbids bulk
/// downloads.
Future<void> _setUpMapCache() async {
  if (kIsWeb) return;
  try {
    final dir = await getApplicationSupportDirectory();
    BuiltInMapCachingProvider.getOrCreateInstance(
      cacheDirectory: '${dir.path}/map_tiles',
      maxCacheSize: 300 * 1000 * 1000,
      overrideFreshAge: const Duration(days: 30),
    );
  } catch (_) {
    // Without a cache the map still works online.
  }
}

class UpChatApp extends StatefulWidget {
  const UpChatApp({super.key, required this.controller});
  final MeshController controller;

  @override
  State<UpChatApp> createState() => _UpChatAppState();
}

class _UpChatAppState extends State<UpChatApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.controller.appInForeground = state == AppLifecycleState.resumed;
    final phones = PhoneMeshController.instance;
    phones?.appInForeground = state == AppLifecycleState.resumed;
    MeshCoreController.instance?.appInForeground = state == AppLifecycleState.resumed;
    if (state == AppLifecycleState.resumed && phones?.viewingPeer != null) phones!.markPrivateRead(phones.viewingPeer!);
    // Android may refuse the service while the app is in the background.
    if (state == AppLifecycleState.resumed) unawaited(BackgroundKeeper.instance?.sync());
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<MeshController>.value(
      value: widget.controller,
      child: ListenableBuilder(
        listenable: Listenable.merge([themeMode, UpTokens.oled, UpTokens.blurEnabled, UpTokens.nightRed]),
        builder: (context, _) {
          final night = UpTokens.nightRed.value;
          return MaterialApp(
            title: 'UpChat',
            debugShowCheckedModeBanner: false,
            theme: UpTheme.light(),
            // Night vision: pure black background, then everything in red.
            darkTheme: UpTheme.dark(oled: night || UpTokens.oled.value),
            themeMode: night ? ThemeMode.dark : themeMode.value,
            builder: night
                ? (context, child) => ColorFiltered(colorFilter: UpTokens.nightRedFilter, child: child)
                : null,
            home: const HomeShell(),
          );
        },
      ),
    );
  }
}
