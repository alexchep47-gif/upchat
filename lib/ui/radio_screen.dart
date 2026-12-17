import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../app/storage.dart';
import '../app/theme_mode.dart';
import '../mesh/proto/messages.dart';
import '../mesh/state/connection_machine.dart';
import '../platform/permissions.dart';
import 'channels_screen.dart';
import 'connect_screen.dart';
import 'format.dart';

class RadioScreen extends StatelessWidget {
  const RadioScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final ready = mesh.isReady;
    final me = mesh.client.myNode;
    return Scaffold(
      appBar: AppBar(title: const Text('Radio')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const _ConnectionCard(),
          if (ready && me != null) ...[
            const _Section('Ma radio'),
            ListTile(
              key: const Key('owner-tile'),
              leading: NodeBadge(label: me.shortName, seed: me.num, size: 40),
              title: Text(me.longName),
              subtitle: Text('${me.id} · ${me.user != null ? hardwareLabel(me.user!.hwModel) : ''}'),
              trailing: const Icon(Icons.edit_outlined),
              onTap: () => showDialog<void>(context: context, builder: (_) => _OwnerDialog(mesh: mesh)),
            ),
            if (mesh.client.metadata != null)
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: const Text('Micrologiciel'),
                subtitle: Text(mesh.client.metadata!.firmwareVersion),
              ),
            ListTile(
              leading: const Icon(Icons.settings_input_antenna),
              title: const Text('Réglages LoRa'),
              subtitle: Text(_loraSummary(mesh)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const LoraSettingsScreen())),
            ),
            ListTile(
              key: const Key('open-channels'),
              leading: const Icon(Icons.forum_outlined),
              title: const Text('Canaux'),
              subtitle: Text('${mesh.client.activeChannels.length} actif(s) · partager, importer, chiffrer'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ChannelsScreen())),
            ),
            const _PositionTile(),
          ],
          const _Section('Application'),
          ValueListenableBuilder<ThemeMode>(
            valueListenable: themeMode,
            builder: (context, mode, _) => ListTile(
              leading: const Icon(Icons.brightness_6_outlined),
              title: const Text('Thème'),
              trailing: DropdownButton<ThemeMode>(
                value: mode,
                underline: const SizedBox.shrink(),
                onChanged: (m) => setThemeMode(m ?? ThemeMode.system),
                items: const [
                  DropdownMenuItem(value: ThemeMode.system, child: Text('Système')),
                  DropdownMenuItem(value: ThemeMode.light, child: Text('Clair')),
                  DropdownMenuItem(value: ThemeMode.dark, child: Text('Sombre')),
                ],
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.notifications_outlined),
            title: const Text('Notifications de messages'),
            subtitle: const Text('Prévenir quand un message arrive et que l’app est en arrière-plan.'),
            onTap: () async {
              final ok = await mesh.notifier?.requestPermission() ?? false;
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text(ok
                      ? 'Notifications activées.'
                      : 'Notifications refusées : tu verras les messages en ouvrant l’app. Modifiable dans les réglages Android.'),
                ));
              }
            },
          ),
          if (mesh.savedRadioLabel != null)
            ListTile(
              leading: const Icon(Icons.link_off),
              title: const Text('Oublier cette radio'),
              subtitle: Text(mesh.savedRadioLabel!),
              onTap: () => mesh.forgetRadio(),
            ),
          ListTile(
            leading: const Icon(Icons.delete_forever_outlined),
            title: const Text('Effacer les données du téléphone'),
            subtitle: const Text('Messages et nœuds stockés ici. La radio n’est pas modifiée.'),
            onTap: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  title: const Text('Tout effacer ?'),
                  content: const Text('Tous les messages enregistrés sur ce téléphone seront supprimés. Action irréversible.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
                    FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Effacer')),
                  ],
                ),
              );
              if (ok == true) {
                await mesh.forgetRadio();
                await LocalStore.instance.wipeAll();
                mesh.clearHistory();
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('À propos d’UpChat'),
            onTap: () => showAboutDialog(
              context: context,
              applicationName: 'UpChat',
              applicationVersion: '2.0.0',
              applicationIcon: Image.asset('assets/upchat_mark.png', width: 48, height: 48),
              children: const [
                Text(
                  'Messagerie sans Internet ni réseau mobile, via une radio LoRa compatible avec le protocole '
                  'maillé ouvert Meshtastic. UpChat est une application indépendante, non affiliée à ce projet.\n\n'
                  'Bluetooth : bibliothèque flutter_blue_plus, utilisée ici sous sa licence non commerciale.\n'
                  'Cartes : © contributeurs OpenStreetMap.',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _loraSummary(MeshController mesh) {
    final cfg = mesh.client.configs[ConfigSection.lora]?.lora;
    if (cfg == null) return 'Chargement…';
    final region = regionLabels[cfg.region] ?? 'Région ${cfg.region}';
    final preset = cfg.usePreset ? (modemPresetLabels[cfg.modemPreset] ?? 'Préréglage ${cfg.modemPreset}') : 'Personnalisé';
    return '$region · $preset';
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 4),
        child: Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );
}

class _ConnectionCard extends StatelessWidget {
  const _ConnectionCard();

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final s = mesh.state;
    final (IconData icon, String title) = switch (s) {
      RadioConnectionState.ready => (Icons.check_circle, 'Connectée'),
      RadioConnectionState.connecting => (Icons.sync, 'Connexion…'),
      RadioConnectionState.configuring => (Icons.downloading, 'Lecture de la radio…'),
      RadioConnectionState.disconnecting => (Icons.sync_disabled, 'Déconnexion…'),
      RadioConnectionState.failed => (Icons.error_outline, 'Connexion perdue'),
      RadioConnectionState.disconnected => (Icons.portable_wifi_off, 'Aucune radio connectée'),
    };
    final busy = s == RadioConnectionState.connecting || s == RadioConnectionState.configuring;
    return Card(
      key: const Key('connection-card'),
      margin: const EdgeInsets.all(16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, key: Key('connection-state-${s.name}'), style: Theme.of(context).textTheme.titleMedium),
                      if (mesh.savedRadioLabel != null) Text(mesh.savedRadioLabel!),
                    ],
                  ),
                ),
              ],
            ),
            if (mesh.error != null && s != RadioConnectionState.ready)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(mesh.error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (s == RadioConnectionState.ready || busy)
                  OutlinedButton(
                    key: const Key('radio-disconnect'),
                    onPressed: () => mesh.disconnect(),
                    child: const Text('Déconnecter'),
                  )
                else ...[
                  FilledButton.icon(
                    key: const Key('radio-connect'),
                    icon: const Icon(Icons.add_link),
                    label: const Text('Connecter une radio'),
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => const ConnectScreen())),
                  ),
                  if (mesh.savedRadioLabel != null)
                    OutlinedButton(
                      onPressed: () async {
                        if (mesh.savedRadioLabel!.startsWith('Bluetooth') && !await Permissions.bluetooth(context)) return;
                        await mesh.reconnectLast();
                      },
                      child: const Text('Reconnecter'),
                    ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _OwnerDialog extends StatefulWidget {
  const _OwnerDialog({required this.mesh});
  final MeshController mesh;

  @override
  State<_OwnerDialog> createState() => _OwnerDialogState();
}

class _OwnerDialogState extends State<_OwnerDialog> {
  late final _long = TextEditingController(text: widget.mesh.client.myNode?.longName ?? '');
  late final _short = TextEditingController(text: widget.mesh.client.myNode?.shortName ?? '');
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _long.dispose();
    _short.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.mesh.client.setOwner(longName: _long.text.trim(), shortName: _short.text.trim());
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      setState(() {
        _error = '$e';
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Nom de ta radio'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const Key('owner-long'),
            controller: _long,
            maxLength: 39,
            decoration: const InputDecoration(labelText: 'Nom affiché'),
          ),
          TextField(
            key: const Key('owner-short'),
            controller: _short,
            maxLength: 4,
            decoration: const InputDecoration(labelText: 'Initiales (1 à 4 caractères)'),
          ),
          const Text('La radio redémarre quelques secondes pour appliquer le changement.'),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Annuler')),
        FilledButton(key: const Key('owner-save'), onPressed: _busy ? null : _save, child: const Text('Enregistrer')),
      ],
    );
  }
}

class _PositionTile extends StatefulWidget {
  const _PositionTile();

  @override
  State<_PositionTile> createState() => _PositionTileState();
}

class _PositionTileState extends State<_PositionTile> {
  bool _busy = false;

  Future<void> _share() async {
    final mesh = context.read<MeshController>();
    final messenger = ScaffoldMessenger.of(context);
    final ok = await Permissions.location(
      context,
      reason: 'Pour donner à ta radio la position de ce téléphone, afin que les autres te voient sur la carte.',
      alternative: 'Sans cela, ta radio utilise son propre GPS si elle en a un, ou reste sans position.',
    );
    if (!ok) return;
    setState(() => _busy = true);
    try {
      final p = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 20)),
      );
      await mesh.client.setFixedPosition(p.latitude, p.longitude, altitude: p.altitude.round());
      messenger.showSnackBar(const SnackBar(content: Text('Position envoyée à la radio.')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Position non envoyée : $e')));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    return ListTile(
      leading: const Icon(Icons.my_location),
      title: const Text('Fixer la position de la radio'),
      subtitle: const Text('Utilise la position actuelle du téléphone (utile si la radio n’a pas de GPS).'),
      trailing: _busy ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)) : null,
      onTap: _busy || !mesh.isReady ? null : _share,
    );
  }
}

class LoraSettingsScreen extends StatefulWidget {
  const LoraSettingsScreen({super.key});

  @override
  State<LoraSettingsScreen> createState() => _LoraSettingsScreenState();
}

class _LoraSettingsScreenState extends State<LoraSettingsScreen> {
  int? _region;
  int? _preset;
  int? _hops;
  bool _busy = false;
  String? _error;

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final cfg = mesh.client.configs[ConfigSection.lora];
    if (cfg == null) {
      return Scaffold(appBar: AppBar(title: const Text('Réglages LoRa')), body: const Center(child: CircularProgressIndicator()));
    }
    final lora = cfg.lora;
    final region = _region ?? lora.region;
    final preset = _preset ?? lora.modemPreset;
    final hops = _hops ?? (lora.hopLimit == 0 ? 3 : lora.hopLimit);
    final changed = region != lora.region || preset != lora.modemPreset || hops != lora.hopLimit;

    return Scaffold(
      appBar: AppBar(title: const Text('Réglages LoRa')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Toutes les radios d’un même groupe doivent avoir la même région et la même portée. '
            'Choisis la région légale de ton pays.',
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<int>(
            key: const Key('lora-region'),
            initialValue: region,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Région'),
            items: [for (final e in regionLabels.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
            onChanged: (v) => setState(() => _region = v),
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<int>(
            initialValue: modemPresetLabels.containsKey(preset) ? preset : null,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Portée / débit'),
            items: [for (final e in modemPresetLabels.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
            onChanged: (v) => setState(() => _preset = v),
          ),
          const SizedBox(height: 16),
          Text('Nombre de relais maximum : $hops'),
          Slider(
            value: hops.toDouble(),
            min: 1,
            max: 7,
            divisions: 6,
            label: '$hops',
            onChanged: (v) => setState(() => _hops = v.round()),
          ),
          const Text('Plus de relais = plus loin, mais plus d’encombrement des ondes. 3 convient à la plupart des cas.'),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: !changed || _busy || !mesh.isReady
                ? null
                : () async {
                    setState(() {
                      _busy = true;
                      _error = null;
                    });
                    try {
                      await mesh.client.setConfig(MeshConfig(
                        ConfigSection.lora,
                        lora.patch(region: region, modemPreset: preset, usePreset: true, hopLimit: hops, txEnabled: true).raw,
                      ));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Réglages envoyés. La radio redémarre puis se reconnecte.')),
                        );
                        Navigator.of(context).pop();
                      }
                    } catch (e) {
                      setState(() => _error = '$e');
                    }
                    if (mounted) setState(() => _busy = false);
                  },
            child: const Text('Appliquer (redémarre la radio)'),
          ),
        ],
      ),
    );
  }
}
