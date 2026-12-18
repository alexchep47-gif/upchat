import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/mqtt/broker.dart';
import '../mesh/mqtt/mqtt_bridge.dart';
import 'design/widgets.dart';

/// "Pont Internet": when this phone has Internet (mobile data, Wi-Fi,
/// satellite box), it carries the radio's messages to the rest of the world
/// and back. The radio keeps encrypting: the server only relays.
class InternetBridgeGroup extends StatefulWidget {
  const InternetBridgeGroup({super.key});

  @override
  State<InternetBridgeGroup> createState() => _InternetBridgeGroupState();
}

class _InternetBridgeGroupState extends State<InternetBridgeGroup> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() change, String done) async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await change();
      messenger.showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Impossible : $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!brokerSupported) return const SizedBox.shrink();
    final mesh = context.watch<MeshController>();
    if (!mesh.isReady) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: mesh.bridge,
      builder: (context, _) {
        final b = mesh.bridge;
        final on = mesh.internetBridgeOn;
        final s = b.settings;
        final address = (s == null || s.address.isEmpty) ? MqttModuleSettings.defaultAddress : s.address;
        return InsetGroup(
          header: 'Pont Internet',
          footer: 'Quand ce téléphone a Internet (données mobiles, Wi-Fi, box satellite), il fait passer les '
              'messages de la radio vers le reste du monde, et ramène les réponses. Les messages restent '
              'chiffrés : le serveur ne peut pas les lire. Les radios voisines sans Internet doivent accepter '
              'les messages venus d’Internet pour les recevoir. La radio redémarre à chaque changement.',
          children: [
            InsetRow(
              key: const Key('bridge-switch'),
              icon: Icons.public_rounded,
              iconColor: const Color(0xFF34C759),
              title: 'Relayer par Internet',
              subtitle: on ? 'Serveur : $address' : 'Éteint',
              trailing: _busy
                  ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                  : Switch.adaptive(
                      value: on,
                      onChanged: (v) => _run(
                        () => mesh.setInternetBridge(v),
                        v ? 'Pont activé : la radio redémarre.' : 'Pont coupé : la radio redémarre.',
                      ),
                    ),
            ),
            if (on)
              InsetRow(
                key: const Key('bridge-status'),
                icon: _icon(b.state),
                iconColor: _color(b.state),
                title: _title(b),
                subtitle: _detail(b),
              ),
            if (on)
              InsetRow(
                key: const Key('bridge-server'),
                icon: Icons.dns_rounded,
                iconColor: const Color(0xFF8E8E93),
                title: 'Serveur',
                value: address,
                onTap: _busy ? null : () => _editServer(mesh),
              ),
            InsetRow(
              key: const Key('accept-internet'),
              icon: Icons.move_to_inbox_rounded,
              iconColor: const Color(0xFF0A84FF),
              title: 'Accepter les messages d’Internet',
              subtitle: 'Recevoir aussi ce qu’une radio voisine a reçu par Internet',
              trailing: Switch.adaptive(
                value: mesh.acceptsInternetMessages,
                onChanged: _busy
                    ? null
                    : (v) => _run(
                          () => mesh.setAcceptInternetMessages(v),
                          'Réglage envoyé : la radio redémarre.',
                        ),
              ),
            ),
          ],
        );
      },
    );
  }

  static IconData _icon(BridgeState s) => switch (s) {
        BridgeState.connected => Icons.check_circle_rounded,
        BridgeState.retrying => Icons.error_rounded,
        _ => Icons.hourglass_top_rounded,
      };

  static Color _color(BridgeState s) => switch (s) {
        BridgeState.connected => const Color(0xFF34C759),
        BridgeState.retrying => const Color(0xFFFF9500),
        _ => const Color(0xFF8E8E93),
      };

  static String _title(MqttBridge b) => switch (b.state) {
        BridgeState.off => 'Éteint',
        BridgeState.noRadio => 'En attente de la radio',
        BridgeState.connecting => 'Connexion au serveur…',
        BridgeState.connected => 'Relié au monde',
        BridgeState.retrying => b.error ?? 'Serveur injoignable',
      };

  static String? _detail(MqttBridge b) => switch (b.state) {
        BridgeState.connected =>
          '${b.sent} message${b.sent > 1 ? 's' : ''} envoyé${b.sent > 1 ? 's' : ''} · '
              '${b.received} reçu${b.received > 1 ? 's' : ''}',
        BridgeState.retrying => 'Nouvel essai dans ${b.retryDelay.inSeconds} s',
        BridgeState.noRadio => 'Le pont reprend dès que la radio est reconnectée',
        _ => null,
      };

  Future<void> _editServer(MeshController mesh) async {
    final s = mesh.bridge.settings;
    final address = TextEditingController(text: s?.address ?? '');
    final user = TextEditingController(text: s?.username ?? '');
    final pass = TextEditingController(text: s?.password ?? '');
    final root = TextEditingController(text: s?.root ?? '');
    var tls = s?.tls ?? false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('Serveur Internet'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                key: const Key('bridge-address'),
                controller: address,
                decoration: const InputDecoration(
                  labelText: 'Adresse',
                  hintText: MqttModuleSettings.defaultAddress,
                  helperText: 'Vide : serveur public Meshtastic',
                ),
              ),
              TextField(controller: user, decoration: const InputDecoration(labelText: 'Utilisateur (facultatif)')),
              TextField(
                controller: pass,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Mot de passe (facultatif)'),
              ),
              TextField(
                controller: root,
                decoration: const InputDecoration(labelText: 'Groupe (facultatif)', hintText: 'msh'),
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Connexion sécurisée (TLS)'),
                value: tls,
                onChanged: (v) => setLocal(() => tls = v),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Enregistrer')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    await _run(
      () => mesh.setInternetBridge(
        true,
        address: address.text.trim(),
        username: user.text,
        password: pass.text,
        root: root.text.trim(),
        tls: tls,
      ),
      'Serveur enregistré : la radio redémarre.',
    );
  }
}
