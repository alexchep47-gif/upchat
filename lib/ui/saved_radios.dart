import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/state/connection_machine.dart';
import '../platform/background.dart';
import '../platform/permissions.dart';
import 'connect_screen.dart';
import 'design/tokens.dart';
import 'design/widgets.dart';
import 'format.dart';

/// Every radio used on this phone: switch to one in a tap, forget one.
class SavedRadiosGroup extends StatelessWidget {
  const SavedRadiosGroup({super.key});

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final radios = mesh.savedRadios;
    if (radios.isEmpty) return const SizedBox.shrink();
    final current = mesh.currentRadioId;
    final active = mesh.state != RadioConnectionState.disconnected;
    return InsetGroup(
      header: 'Mes radios',
      footer: radios.length > 1
          ? 'Une radio à la fois. Chaque radio garde ses propres discussions. Appui long pour oublier une radio.'
          : 'Appui long pour oublier cette radio.',
      children: [
        for (final r in radios)
          _RadioRow(radio: r, inUse: active && r.id == current, ready: mesh.isReady && r.id == current),
        InsetRow(
          key: const Key('add-radio'),
          icon: Icons.add_rounded,
          iconColor: UpTokens.accent,
          title: 'Ajouter une radio',
          onTap: () => Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => const ConnectScreen())),
        ),
      ],
    );
  }
}

class _RadioRow extends StatelessWidget {
  const _RadioRow({required this.radio, required this.inUse, required this.ready});
  final SavedRadio radio;
  final bool inUse;
  final bool ready;

  @override
  Widget build(BuildContext context) {
    final bluetooth = radio.kind == RadioKind.bluetooth;
    final how = bluetooth ? 'Bluetooth' : 'Wi‑Fi · ${radio.address}';
    final when = radio.lastUsed == null ? '' : ' · ${relativeTime(radio.lastUsed)}';
    return GestureDetector(
      onLongPress: () => _forget(context),
      child: InsetRow(
        key: Key('saved-radio-${radio.id}'),
        icon: bluetooth ? Icons.bluetooth_rounded : Icons.wifi_rounded,
        iconColor: bluetooth ? const Color(0xFF0A84FF) : const Color(0xFF34C759),
        title: radio.title,
        subtitle: inUse ? (ready ? '$how · en cours d’utilisation' : '$how · connexion…') : '$how$when',
        trailing: inUse ? Icon(ready ? Icons.check_circle_rounded : Icons.sync_rounded, color: UpTokens.accent) : null,
        onTap: inUse ? null : () => _switch(context),
      ),
    );
  }

  Future<void> _switch(BuildContext context) async {
    final mesh = context.read<MeshController>();
    if (mesh.state != RadioConnectionState.disconnected) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Passer à ${radio.title} ?'),
          content: const Text('La radio actuelle sera déconnectée. Ses discussions restent sur le téléphone.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
            TextButton(key: const Key('switch-radio'), onPressed: () => Navigator.pop(c, true), child: const Text('Changer')),
          ],
        ),
      );
      if (ok != true) return;
    }
    if (!context.mounted) return;
    if (radio.kind == RadioKind.bluetooth && !await Permissions.bluetooth(context)) return;
    try {
      await mesh.connectSaved(radio);
    } catch (_) {
      // Shown in the connection card.
    }
  }

  Future<void> _forget(BuildContext context) async {
    final mesh = context.read<MeshController>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Oublier ${radio.title} ?'),
        content: Text(radio.id == mesh.currentRadioId && mesh.state != RadioConnectionState.disconnected
            ? 'Elle sera déconnectée et retirée de la liste. Ses discussions restent sur le téléphone.'
            : 'Elle sera retirée de la liste. Ses discussions restent sur le téléphone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
          TextButton(
            key: const Key('forget-radio'),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Oublier', style: TextStyle(color: UpTokens.danger)),
          ),
        ],
      ),
    );
    if (ok == true) await mesh.forgetSaved(radio);
  }
}

/// "Stay connected when the app is closed" and the battery exemption.
class BackgroundGroup extends StatefulWidget {
  const BackgroundGroup({super.key});

  @override
  State<BackgroundGroup> createState() => _BackgroundGroupState();
}

class _BackgroundGroupState extends State<BackgroundGroup> with WidgetsBindingObserver {
  bool? _battery;

  BackgroundKeeper? get _keeper => BackgroundKeeper.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from Android's battery dialog.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final v = await _keeper?.batteryUnrestricted();
    if (mounted) setState(() => _battery = v);
  }

  @override
  Widget build(BuildContext context) {
    context.watch<MeshController>();
    final keeper = _keeper;
    if (!BackgroundKeeper.supported || keeper == null) return const SizedBox.shrink();
    final on = keeper.enabled;
    return InsetGroup(
      header: 'Arrière-plan',
      footer: on
          ? 'Une notification discrète reste affichée tant que la radio est connectée : Android l’exige pour qu’UpChat continue de recevoir quand l’app est fermée.'
          : 'Les messages n’arrivent que lorsque l’app est ouverte.',
      children: [
        InsetRow(
          key: const Key('background-toggle'),
          icon: Icons.podcasts_rounded,
          iconColor: const Color(0xFF34C759),
          title: 'Rester connecté app fermée',
          subtitle: 'Recevoir les messages et leurs notifications même quand UpChat est fermée.',
          trailing: Switch.adaptive(value: on, onChanged: (v) => _set(v)),
          onTap: () => _set(!on),
        ),
        if (on && _battery == false)
          InsetRow(
            key: const Key('battery-unrestricted'),
            icon: Icons.battery_alert_rounded,
            iconColor: const Color(0xFFFF9500),
            title: 'Batterie sans restriction',
            subtitle: 'Recommandé avec une radio Wi‑Fi : sinon Android peut couper le réseau quand l’écran est éteint longtemps.',
            onTap: () => keeper.askBatteryUnrestricted(),
          ),
      ],
    );
  }

  Future<void> _set(bool v) async {
    await _keeper?.setEnabled(v);
    if (mounted) setState(() {});
  }
}
