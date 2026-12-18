import 'package:flutter/foundation.dart';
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
import 'design/widgets.dart';
import 'format.dart';
import 'internet_bridge.dart';
import 'meshcore_screens.dart';
import 'radio_settings_screen.dart';
import 'saved_radios.dart';
import 'theme.dart';
import 'update_row.dart';

class RadioScreen extends StatelessWidget {
  const RadioScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final ready = mesh.isReady;
    final me = mesh.client.myNode;
    return UpPage(
      title: 'Radio',
      slivers: [
        SliverList.list(children: [
          const _ConnectionCard(),
          const SavedRadiosGroup(),
          const MeshCoreRadioGroup(),
          if (ready && me != null) ...[
            InsetGroup(
              header: 'Ma radio',
              children: [
                InsetRow(
                  key: const Key('owner-tile'),
                  leading: NodeBadge(label: me.shortName, seed: me.num, size: 40),
                  title: me.longName,
                  subtitle: '${me.id} · ${me.user != null ? hardwareLabel(me.user!.hwModel) : ''}',
                  onTap: () => showDialog<void>(context: context, builder: (_) => _OwnerDialog(mesh: mesh)),
                ),
                if (mesh.client.metadata != null)
                  InsetRow(
                    icon: Icons.memory_rounded,
                    iconColor: const Color(0xFF8E8E93),
                    title: 'Micrologiciel',
                    value: mesh.client.metadata!.firmwareVersion,
                  ),
              ],
            ),
            InsetGroup(
              header: 'Réseau maillé',
              children: [
                InsetRow(
                  icon: Icons.settings_input_antenna_rounded,
                  iconColor: const Color(0xFFF59E2E),
                  title: 'Réglages LoRa',
                  subtitle: _loraSummary(mesh),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const LoraSettingsScreen())),
                ),
                InsetRow(
                  key: const Key('open-channels'),
                  icon: Icons.tag_rounded,
                  iconColor: const Color(0xFF6C5CE7),
                  title: 'Canaux',
                  subtitle: '${mesh.client.activeChannels.length} actif(s) · partager, importer, chiffrer',
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ChannelsScreen())),
                ),
                const _PositionTile(),
                InsetRow(
                  key: const Key('open-radio-settings'),
                  icon: Icons.tune_rounded,
                  iconColor: const Color(0xFF8E8E93),
                  title: 'Tous les réglages',
                  subtitle: 'Appareil, position, énergie, écran, Bluetooth, modules…',
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RadioSettingsScreen())),
                ),
              ],
            ),
          ],
          const InternetBridgeGroup(),
          const BackgroundGroup(),
          const _AppearanceGroup(),
          InsetGroup(
            header: 'Application',
            children: [
              // Browser notifications would need a push server: the web app
              // shows new messages while it is open, and claims nothing more.
              if (!kIsWeb)
                InsetRow(
                icon: Icons.notifications_rounded,
                iconColor: const Color(0xFFE8505B),
                title: 'Notifications de messages',
                subtitle: 'Prévenir quand un message arrive et que l’app est en arrière-plan.',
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
              const UpdateRow(),
              InsetRow(
                icon: Icons.info_rounded,
                iconColor: const Color(0xFF8E8E93),
                title: 'À propos d’UpChat',
                value: appVersion,
                onTap: () => showAboutDialog(
                  context: context,
                  applicationName: 'UpChat',
                  applicationVersion: appVersion,
                  applicationIcon: Image.asset('assets/upchat_mark.png', width: 48, height: 48),
                  children: const [
                    Text(
                      'Messagerie sans Internet ni réseau mobile, via une radio LoRa compatible avec les protocoles '
                      'maillés ouverts Meshtastic et MeshCore. UpChat est une application indépendante, non affiliée '
                      'à ces projets.\n\n'
                      'Bluetooth : bibliothèque flutter_blue_plus, utilisée ici sous sa licence non commerciale.\n'
                      'Cartes : © contributeurs OpenStreetMap.',
                    ),
                  ],
                ),
              ),
            ],
          ),
          InsetGroup(
            children: [
              if (mesh.savedRadioLabel != null)
                InsetRow(
                  icon: Icons.link_off_rounded,
                  title: 'Oublier cette radio',
                  subtitle: mesh.savedRadioLabel!,
                  destructive: true,
                  chevron: false,
                  onTap: () => mesh.forgetRadio(),
                ),
              InsetRow(
                icon: Icons.delete_forever_rounded,
                title: 'Effacer les données du téléphone',
                subtitle: 'Messages et nœuds stockés ici. La radio n’est pas modifiée.',
                destructive: true,
                chevron: false,
                onTap: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: const Text('Tout effacer ?'),
                      content: const Text('Tous les messages enregistrés sur ce téléphone seront supprimés. Action irréversible.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
                        TextButton(
                          onPressed: () => Navigator.pop(c, true),
                          child: const Text('Effacer', style: TextStyle(color: UpTokens.danger, fontWeight: FontWeight.w600)),
                        ),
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
            ],
          ),
        ]),
      ],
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

/// Theme, OLED black and glass blur.
class _AppearanceGroup extends StatelessWidget {
  const _AppearanceGroup();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([themeMode, UpTokens.oled, UpTokens.blurEnabled, UpTokens.nightRed]),
      builder: (context, _) => InsetGroup(
        header: 'Apparence',
        footer: 'Sans effet verre, les barres deviennent opaques : plus lisible et plus économe en batterie.',
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Segmented(
              index: ThemeMode.values.indexOf(themeMode.value),
              onChanged: (i) => setThemeMode(ThemeMode.values[i]),
              segments: const [
                (Key('theme-system'), Icons.brightness_auto_rounded, 'Auto'),
                (Key('theme-light'), Icons.light_mode_rounded, 'Clair'),
                (Key('theme-dark'), Icons.dark_mode_rounded, 'Sombre'),
              ],
            ),
          ),
          InsetRow(
            icon: Icons.contrast_rounded,
            iconColor: const Color(0xFF1C1C1E),
            title: 'Noir OLED',
            subtitle: 'Fond noir pur en mode sombre',
            trailing: Switch.adaptive(value: UpTokens.oled.value, onChanged: UpTokens.setOled),
          ),
          InsetRow(
            key: const Key('night-red'),
            icon: Icons.nightlight_round,
            iconColor: const Color(0xFFFF3B30),
            title: 'Vision de nuit',
            subtitle: 'Tout en rouge sur noir : garde les yeux habitués à l’obscurité',
            trailing: Switch.adaptive(value: UpTokens.nightRed.value, onChanged: UpTokens.setNightRed),
          ),
          InsetRow(
            icon: Icons.blur_on_rounded,
            iconColor: UpTokens.accent,
            title: 'Effet verre',
            trailing: Switch.adaptive(value: UpTokens.blurEnabled.value, onChanged: UpTokens.setBlur),
          ),
        ],
      ),
    );
  }
}

class _ConnectionCard extends StatelessWidget {
  const _ConnectionCard();

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final t = UpTokens.of(context);
    final s = mesh.state;
    final (IconData icon, String title, Color color) = switch (s) {
      RadioConnectionState.ready => (Icons.cell_tower_rounded, 'Connectée', UpTokens.accent),
      RadioConnectionState.connecting => (Icons.sync_rounded, 'Connexion…', UpTokens.accent),
      RadioConnectionState.configuring => (Icons.downloading_rounded, 'Lecture de la radio…', UpTokens.accent),
      RadioConnectionState.disconnecting => (Icons.sync_disabled_rounded, 'Déconnexion…', const Color(0xFF8E8E93)),
      RadioConnectionState.failed => (Icons.error_outline_rounded, 'Connexion perdue', UpTokens.danger),
      RadioConnectionState.disconnected => (Icons.portable_wifi_off_rounded, 'Aucune radio connectée', const Color(0xFF8E8E93)),
    };
    final busy = s == RadioConnectionState.connecting || s == RadioConnectionState.configuring;
    return Padding(
      key: const Key('connection-card'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: s == RadioConnectionState.ready
                ? const [Color(0xFF39B7F2), UpTokens.accentDeep, UpTokens.indigo]
                : [t.surface, t.surface],
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: s == RadioConnectionState.ready ? Colors.white.withValues(alpha: 0.2) : color.withValues(alpha: 0.14),
                  ),
                  child: busy
                      ? const Padding(padding: EdgeInsets.all(14), child: CircularProgressIndicator(strokeWidth: 2.4))
                      : Icon(icon, color: s == RadioConnectionState.ready ? Colors.white : color, size: 28),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        key: Key('connection-state-${s.name}'),
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.3,
                          color: s == RadioConnectionState.ready ? Colors.white : t.text,
                        ),
                      ),
                      if (mesh.savedRadioLabel != null)
                        Text(
                          mesh.savedRadioLabel!,
                          style: TextStyle(color: s == RadioConnectionState.ready ? Colors.white70 : t.textSecondary, fontSize: 14),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            if (mesh.error != null && s != RadioConnectionState.ready)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(mesh.error!, style: const TextStyle(color: UpTokens.danger, fontSize: 14)),
              ),
            const SizedBox(height: 14),
            if (s == RadioConnectionState.ready || busy)
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  key: const Key('radio-disconnect'),
                  style: s == RadioConnectionState.ready
                      ? OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white54))
                      : null,
                  onPressed: () => mesh.disconnect(),
                  child: const Text('Déconnecter'),
                ),
              )
            else
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('radio-connect'),
                      icon: const Icon(Icons.add_link_rounded),
                      label: const Text('Connecter une radio'),
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => const ConnectScreen())),
                    ),
                  ),
                  if (mesh.savedRadioLabel != null) ...[
                    const SizedBox(width: 10),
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
    return InsetRow(
      icon: Icons.my_location_rounded,
      iconColor: const Color(0xFF3B83D6),
      title: 'Fixer la position de la radio',
      subtitle: 'Utilise la position actuelle du téléphone (utile si la radio n’a pas de GPS).',
      trailing: _busy ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)) : null,
      chevron: false,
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
