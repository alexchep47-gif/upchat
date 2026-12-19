import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import 'app/calls.dart';
import 'app/notifications.dart';
import 'app/sos.dart';
import 'app/storage.dart';
import 'app/theme_mode.dart';
import 'app/update_service.dart';
import 'phone_mesh/phone_mesh_controller.dart';
import 'phone_mesh/twin/twin_transport.dart';
import 'platform/background.dart';
import 'platform/permissions.dart';
import 'ui/design/wallpapers.dart';
import 'ui/home_shell.dart';
import 'ui/theme.dart';
import 'ui/update_row.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // web/twin.html: two phones side by side in one browser, each with its own
  // storage, linked by a browser channel in place of Bluetooth or Wi‑Fi.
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
  final phones = PhoneMeshController.instance = PhoneMeshController(
    store: LocalStore.instance,
    notifier: notifier,
    ways: twinTransport == null ? null : (_) => [('web', twinTransport)],
  );
  BackgroundKeeper.instance = BackgroundKeeper(phones, store: LocalStore.instance)..start();
  final sos = SosController.instance = SosController(phones: phones, store: LocalStore.instance);
  await loadWallpaper();
  runApp(UpChatApp(phones: phones, notifier: notifier));
  await phones.load();
  CallController.instance = CallController(phones: phones, notifier: notifier);
  unawaited(sos.refreshLock());
  // Alerts of UpChat users out of reach, by Internet (not on the trial page).
  if (twinTransport == null) sos.startListening();
  // Back on at launch if it was on, without any permission prompt.
  if (phones.enabled && (twinTransport != null || !phones.useBluetooth || await Permissions.phonesAlreadyGranted())) {
    unawaited(phones.start());
  }
  // New versions: a notification once per version.
  watchForUpdates(
    notify: notifier.showUpdate,
    notified: () => LocalStore.instance.setting<String>('update_notified'),
    markNotified: (v) => LocalStore.instance.setSetting('update_notified', v),
  );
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
  const UpChatApp({super.key, required this.phones, this.notifier});
  final PhoneMeshController phones;
  final MessageNotifier? notifier;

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
    final phones = widget.phones;
    phones.appInForeground = state == AppLifecycleState.resumed;
    if (state == AppLifecycleState.resumed) {
      if (phones.viewingPeer != null) phones.markPrivateRead(phones.viewingPeer!);
      if (phones.viewing) phones.markRead();
      // Android may refuse the service while the app is in the background.
      unawaited(BackgroundKeeper.instance?.sync());
    }
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<PhoneMeshController>.value(
      value: widget.phones,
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
            home: HomeShell(notifier: widget.notifier),
          );
        },
      ),
    );
  }
}
