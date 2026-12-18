import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'app/mesh_controller.dart';
import 'app/notifications.dart';
import 'app/storage.dart';
import 'app/theme_mode.dart';
import 'app/update_service.dart';
import 'platform/ble_link.dart';
import 'platform/permissions.dart';
import 'ui/home_shell.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LocalStore.instance.init();
  await loadAppVersion();
  final notifier = MessageNotifier();
  unawaited(notifier.init());
  final controller = MeshController(
    store: LocalStore.instance,
    notifier: notifier,
    bleLinkFactory: (address, name) => BleRadioLink(BleScanner.deviceFromAddress(address), name: name),
  );
  runApp(UpChatApp(controller: controller));
  // Reconnect to the last radio only if Android already allowed it: no
  // permission prompt at launch.
  final kind = LocalStore.instance.setting<String>('radio_kind');
  if (kind == RadioKind.network.name ||
      (kind == RadioKind.bluetooth.name && await Permissions.bluetoothAlreadyGranted())) {
    unawaited(controller.reconnectLast());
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
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<MeshController>.value(
      value: widget.controller,
      child: ListenableBuilder(
        listenable: Listenable.merge([themeMode, UpTokens.oled, UpTokens.blurEnabled]),
        builder: (context, _) => MaterialApp(
          title: 'UpChat',
          debugShowCheckedModeBanner: false,
          theme: UpTheme.light(),
          darkTheme: UpTheme.dark(oled: UpTokens.oled.value),
          themeMode: themeMode.value,
          home: const HomeShell(),
        ),
      ),
    );
  }
}
