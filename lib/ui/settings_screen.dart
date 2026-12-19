import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../app/sos.dart';
import '../app/theme_mode.dart';
import '../phone_mesh/phone_mesh_controller.dart';
import '../platform/background.dart';
import '../platform/permissions.dart';
import 'activate.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'theme.dart';
import 'settings_more.dart';
import 'update_row.dart';

/// Everything about this phone: name, how it reaches the others
/// (Bluetooth, Wi‑Fi, hotspot), encrypted relaying, position, background,
/// appearance, updates.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.watch<PhoneMeshController>();
    return UpPage(
      title: 'Réglages',
      slivers: [
        SliverList.list(children: [
          _IdentityCard(p: p),
          _WaysGroup(p: p),
          if (PhoneMeshController.hasWifi && p.useWifi) _AddressesGroup(p: p),
          _RelayGroup(p: p),
          _PositionGroup(p: p),
          if (SosController.instance != null) SosSettingsGroup(sos: SosController.instance!),
          const InviteGroup(),
          const BackgroundGroup(),
          const AppearanceGroup(),
          const WallpaperGroup(),
          _AppGroup(p: p),
          _WipeGroup(p: p),
          const SizedBox(height: 12),
        ]),
      ],
    );
  }
}

Future<void> renamePhone(BuildContext context, PhoneMeshController p) async {
  final c = TextEditingController(text: p.nickname);
  final name = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Ton nom'),
      content: TextField(
        key: const Key('phone-name-input'),
        controller: c,
        autofocus: true,
        maxLength: 40,
        decoration: const InputDecoration(hintText: 'Pseudo visible des téléphones proches'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
        TextButton(key: const Key('phone-name-save'), onPressed: () => Navigator.pop(context, c.text), child: const Text('Enregistrer')),
      ],
    ),
  );
  if (name != null && name.trim().isNotEmpty) await p.rename(name);
}

String groupedFingerprint(String hex) =>
    [for (var i = 0; i < 32 && i < hex.length; i += 4) hex.substring(i, i + 4)].join(' ').toUpperCase();

class _IdentityCard extends StatelessWidget {
  const _IdentityCard({required this.p});
  final PhoneMeshController p;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final on = p.running;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Container(
        key: const Key('identity-card'),
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: on ? const [Color(0xFF39B7F2), UpTokens.accentDeep, UpTokens.indigo] : [t.surface, t.surface],
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                MyAvatarButton(p: p),
                const SizedBox(width: 14),
                Expanded(
                  child: Pressable(
                    key: const Key('phone-name'),
                    onTap: () => renamePhone(context, p),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Flexible(
                            child: Text(p.nickname,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: on ? Colors.white : t.text)),
                          ),
                          const SizedBox(width: 6),
                          Icon(Icons.edit_rounded, size: 16, color: on ? Colors.white70 : t.textSecondary),
                        ]),
                        Text(
                          on
                              ? '${p.peers.length} téléphone${p.peers.length > 1 ? 's' : ''} à portée'
                              : p.starting
                                  ? 'Activation…'
                                  : 'Éteint',
                          key: const Key('identity-state'),
                          style: TextStyle(fontSize: 14, color: on ? Colors.white70 : t.textSecondary),
                        ),
                      ],
                    ),
                  ),
                ),
                Switch.adaptive(
                  key: const Key('phone-mesh-switch'),
                  value: on,
                  onChanged: p.starting
                      ? null
                      : (v) => v ? activatePhones(context, p) : p.stop(),
                ),
              ],
            ),
            if (p.error != null && !on)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(p.error!, key: const Key('phone-error'), style: const TextStyle(color: UpTokens.danger, fontSize: 14)),
              ),
            if (p.myFingerprint.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(children: [
                  Icon(Icons.fingerprint_rounded, size: 16, color: on ? Colors.white70 : t.textSecondary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(groupedFingerprint(p.myFingerprint),
                        style: TextStyle(
                            fontSize: 13, fontFamily: 'monospace', color: on ? Colors.white70 : t.textSecondary)),
                  ),
                ]),
              ),
          ],
        ),
      ),
    );
  }
}

class _WaysGroup extends StatelessWidget {
  const _WaysGroup({required this.p});
  final PhoneMeshController p;

  String? _state(String way, bool used) {
    if (!used) return null;
    if (!p.running) return 'Prêt';
    if (p.activeWays.contains(way)) return 'Actif';
    return p.wayErrors[way] == null ? 'Arrêté' : 'Indisponible';
  }

  @override
  Widget build(BuildContext context) {
    if (!PhoneMeshController.hasBluetooth && !PhoneMeshController.hasWifi) {
      return InsetGroup(
        header: 'Liaisons',
        footer: p.customWays
            ? 'Mode d’essai : ces téléphones sont reliés par le navigateur, à la place du Bluetooth et du Wi‑Fi.'
            : 'Dans un navigateur, UpChat ne peut pas joindre les téléphones. Installe l’application Android.',
        children: const [],
      );
    }
    return InsetGroup(
      header: 'Liaisons',
      footer: 'Sans Internet ni réseau mobile. En Bluetooth, les téléphones se trouvent seuls à quelques dizaines de mètres. '
          'Sur un même Wi‑Fi, ou quand un téléphone partage sa connexion (point d’accès) et que les autres s’y '
          'connectent, ils se trouvent aussi : le point d’accès n’a pas besoin d’Internet.',
      children: [
        if (PhoneMeshController.hasBluetooth)
          InsetRow(
            key: const Key('way-bluetooth'),
            icon: Icons.bluetooth_rounded,
            iconColor: const Color(0xFF3B83D6),
            title: 'Bluetooth',
            subtitle: _state('ble', p.useBluetooth),
            trailing: Switch.adaptive(value: p.useBluetooth, onChanged: (v) => p.setBluetooth(v)),
          ),
        if (PhoneMeshController.hasWifi)
          InsetRow(
            key: const Key('way-wifi'),
            icon: Icons.wifi_rounded,
            iconColor: const Color(0xFF34C759),
            title: 'Wi‑Fi et point d’accès',
            subtitle: _state('lan', p.useWifi),
            trailing: Switch.adaptive(value: p.useWifi, onChanged: (v) => p.setWifi(v)),
          ),
      ],
    );
  }
}

class _AddressesGroup extends StatefulWidget {
  const _AddressesGroup({required this.p});
  final PhoneMeshController p;

  @override
  State<_AddressesGroup> createState() => _AddressesGroupState();
}

class _AddressesGroupState extends State<_AddressesGroup> {
  String? _mine;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  @override
  void didUpdateWidget(covariant _AddressesGroup old) {
    super.didUpdateWidget(old);
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final (ips, port) = await widget.p.lanAddress();
    final text = port == null || ips.isEmpty ? null : ips.map((ip) => '$ip:$port').join('\n');
    if (mounted && text != _mine) setState(() => _mine = text);
  }

  Future<void> _add() async {
    final c = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Ajouter un téléphone par son adresse'),
        content: TextField(
          key: const Key('address-input'),
          controller: c,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(hintText: '192.168.43.1 ou 192.168.43.1:47852'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
          TextButton(key: const Key('address-save'), onPressed: () => Navigator.pop(context, c.text), child: const Text('Ajouter')),
        ],
      ),
    );
    if (text == null || text.trim().isEmpty) return;
    final ok = await widget.p.addAddress(text);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Adresse non reconnue.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    return InsetGroup(
      header: 'Adresses',
      footer: 'Utile seulement si un réseau bloque la détection automatique : donne ton adresse à l’autre téléphone, '
          'ou ajoute la sienne.',
      children: [
        InsetRow(
          key: const Key('my-address'),
          icon: Icons.router_rounded,
          iconColor: const Color(0xFF8E8E93),
          title: 'Mon adresse',
          subtitle: !p.running ? 'Visible une fois UpChat actif' : _mine ?? 'Pas de réseau Wi‑Fi',
          chevron: false,
          onTap: _mine == null
              ? null
              : () {
                  Clipboard.setData(ClipboardData(text: _mine!.split('\n').first));
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Adresse copiée.')));
                },
        ),
        for (final a in p.addresses)
          InsetRow(
            key: Key('address-$a'),
            icon: Icons.lan_rounded,
            iconColor: const Color(0xFF34C759),
            title: a,
            chevron: false,
            trailing: IconButton(
              tooltip: 'Retirer',
              icon: const Icon(Icons.remove_circle_outline_rounded, color: UpTokens.danger),
              onPressed: () => p.removeAddress(a),
            ),
          ),
        InsetRow(
          key: const Key('address-add'),
          icon: Icons.add_rounded,
          iconColor: UpTokens.accent,
          title: 'Ajouter une adresse',
          onTap: _add,
        ),
      ],
    );
  }
}

class _RelayGroup extends StatelessWidget {
  const _RelayGroup({required this.p});
  final PhoneMeshController p;

  @override
  Widget build(BuildContext context) {
    final n = p.carried;
    return InsetGroup(
      header: 'Relais chiffré',
      footer: 'Ton téléphone garde jusqu’à 24 h les messages privés destinés à des téléphones absents, et les leur remet '
          'quand il les croise. Ces messages sont scellés : seul le destinataire peut les ouvrir, ton téléphone ne voit rien.',
      children: [
        InsetRow(
          key: const Key('relay-toggle'),
          icon: Icons.move_down_rounded,
          iconColor: const Color(0xFF8E4EC6),
          title: 'Relayer pour les autres',
          subtitle: p.relayEnabled
              ? (n == 0 ? 'Aucun message en transit' : '$n message${n > 1 ? 's' : ''} en transit')
              : 'Désactivé',
          trailing: Switch.adaptive(value: p.relayEnabled, onChanged: (v) => p.setRelay(v)),
        ),
      ],
    );
  }
}

class _PositionGroup extends StatelessWidget {
  const _PositionGroup({required this.p});
  final PhoneMeshController p;

  @override
  Widget build(BuildContext context) {
    return InsetGroup(
      header: 'Position',
      footer: 'Ta position est envoyée chaque minute à tous les téléphones proches, en clair. Désactive-la quand tu ne veux plus être vu.',
      children: [
        InsetRow(
          key: const Key('share-position'),
          icon: Icons.my_location_rounded,
          iconColor: const Color(0xFFFF9500),
          title: 'Partager ma position',
          subtitle: 'Visible sur la carte des téléphones proches',
          trailing: Switch.adaptive(value: p.sharingPosition, onChanged: (v) => setPositionSharing(context, p, v)),
        ),
      ],
    );
  }
}

/// Turns position sharing on (after the permission and a warning) or off.
Future<void> setPositionSharing(BuildContext context, PhoneMeshController p, bool on) async {
  if (!on) return p.setSharePosition(false);
  final go = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Partager ta position ?'),
      content: const Text('Tous les téléphones UpChat proches verront où tu es sur leur carte, tant que le partage reste actif.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
        TextButton(key: const Key('share-position-ok'), onPressed: () => Navigator.pop(c, true), child: const Text('Partager')),
      ],
    ),
  );
  if (go != true || !context.mounted) return;
  final ok = await Permissions.location(
    context,
    reason: 'Pour envoyer ta position aux téléphones proches.',
    alternative: 'Sans position, tu vois quand même celle des autres sur la carte.',
  );
  if (ok) await p.setSharePosition(true);
}

class _AppGroup extends StatelessWidget {
  const _AppGroup({required this.p});
  final PhoneMeshController p;

  @override
  Widget build(BuildContext context) {
    return InsetGroup(
      header: 'Application',
      children: [
        if (!kIsWeb)
          InsetRow(
            key: const Key('notifications-row'),
            icon: Icons.notifications_rounded,
            iconColor: const Color(0xFFE8505B),
            title: 'Notifications',
            subtitle: 'Messages reçus et nouvelles versions d’UpChat',
            onTap: () async {
              final ok = await p.notifier?.requestPermission() ?? false;
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text(ok
                      ? 'Notifications activées.'
                      : 'Notifications refusées : modifiable dans les réglages Android.'),
                ));
              }
            },
          ),
        const UpdateRow(),
        InsetRow(
          key: const Key('about-row'),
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
                'Messagerie entre téléphones, sans Internet ni réseau mobile : par Bluetooth, sur un même Wi‑Fi ou '
                'par un point d’accès. Les téléphones se relaient les messages ; les messages privés et vocaux privés '
                'sont chiffrés de bout en bout.\n\n'
                'Cartes : © contributeurs OpenStreetMap.',
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _WipeGroup extends StatelessWidget {
  const _WipeGroup({required this.p});
  final PhoneMeshController p;

  @override
  Widget build(BuildContext context) {
    return InsetGroup(
      children: [
        InsetRow(
          key: const Key('wipe'),
          icon: Icons.delete_forever_rounded,
          title: 'Tout effacer',
          subtitle: 'Messages, vocaux, clés et réglages de ce téléphone',
          destructive: true,
          chevron: false,
          onTap: () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text('Tout effacer ?'),
                content: const Text('Tes messages et tes clés seront supprimés et ton téléphone aura une nouvelle identité. '
                    'Action irréversible.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
                  TextButton(
                    key: const Key('wipe-confirm'),
                    onPressed: () => Navigator.pop(c, true),
                    child: const Text('Effacer', style: TextStyle(color: UpTokens.danger, fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
            );
            if (ok == true) await p.wipe();
          },
        ),
      ],
    );
  }
}

/// Theme, OLED black, night vision and glass blur.
class AppearanceGroup extends StatelessWidget {
  const AppearanceGroup({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([themeMode, UpTokens.oled, UpTokens.blurEnabled, UpTokens.nightRed]),
      builder: (context, _) => InsetGroup(
        header: 'Apparence',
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
            subtitle: 'Tout en rouge sur noir',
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

/// Keep receiving (and relaying) while UpChat is closed.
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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final v = await _keeper?.batteryUnrestricted();
    if (mounted) setState(() => _battery = v);
  }

  Future<void> _set(bool v) async {
    await _keeper?.setEnabled(v);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final keeper = _keeper;
    if (!BackgroundKeeper.supported || keeper == null) return const SizedBox.shrink();
    final on = keeper.enabled;
    return InsetGroup(
      header: 'Arrière-plan',
      footer: on
          ? 'Une notification discrète reste affichée tant qu’UpChat est actif : Android l’exige pour continuer à recevoir '
              'et relayer quand l’app est fermée.'
          : 'Les messages n’arrivent que lorsque l’app est ouverte.',
      children: [
        InsetRow(
          key: const Key('background-toggle'),
          icon: Icons.podcasts_rounded,
          iconColor: const Color(0xFF34C759),
          title: 'Rester actif app fermée',
          subtitle: 'Recevoir les messages et leurs notifications même quand UpChat est fermée',
          trailing: Switch.adaptive(value: on, onChanged: _set),
        ),
        if (on && _battery == false)
          InsetRow(
            key: const Key('battery-unrestricted'),
            icon: Icons.battery_alert_rounded,
            iconColor: const Color(0xFFFF9500),
            title: 'Batterie sans restriction',
            subtitle: 'Recommandé : sinon Android peut couper le Bluetooth et le Wi‑Fi quand l’écran reste éteint longtemps.',
            onTap: () => keeper.askBatteryUnrestricted(),
          ),
      ],
    );
  }
}
