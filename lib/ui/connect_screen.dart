import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/transport/tcp_link.dart';
import '../meshcore/links.dart';
import '../meshcore/meshcore_controller.dart';
import '../platform/ble_link.dart';
import '../platform/network_discovery.dart';
import '../platform/permissions.dart';
import '../platform/radio_family.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'theme.dart';

/// Pick a radio: nearby Bluetooth radios, or a radio on the Wi‑Fi network.
class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key});

  /// Builds the Wi‑Fi search (tests swap it).
  static NetworkRadioFinder Function() finderFactory = NetworkRadioFinder.new;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    return UpPage(
      title: 'Connecter une radio',
      largeTitle: false,
      bottom: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Segmented(
          index: _tab,
          onChanged: (i) => setState(() => _tab = i),
          segments: const [
            (Key('connect-tab-ble'), Icons.bluetooth_rounded, 'Bluetooth'),
            (Key('connect-tab-wifi'), Icons.wifi_rounded, 'Wi‑Fi'),
          ],
        ),
      ),
      slivers: [
        SliverToBoxAdapter(
          child: AnimatedSwitcher(
            duration: UpTokens.medium,
            switchInCurve: UpTokens.ease,
            transitionBuilder: (child, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(
                position: Tween(begin: const Offset(0, 0.03), end: Offset.zero).animate(a),
                child: child,
              ),
            ),
            child: _tab == 0
                ? const _BluetoothTab(key: ValueKey('ble'))
                : kIsWeb
                ? const EmptyState(
                    key: ValueKey('wifi-web'),
                    icon: Icons.wifi_off_rounded,
                    title: 'Wi‑Fi dans l’app Android',
                    message:
                        'Un navigateur ne peut pas ouvrir de connexion directe vers une radio du réseau local. '
                        'Ici, relie ta radio en Bluetooth, ou installe l’app Android pour le Wi‑Fi.',
                  )
                : const _NetworkTab(key: ValueKey('wifi')),
          ),
        ),
      ],
    );
  }
}

/// iOS segmented control with a sliding glass thumb.
class Segmented extends StatelessWidget {
  const Segmented({super.key, required this.index, required this.onChanged, required this.segments});
  final int index;
  final ValueChanged<int> onChanged;
  final List<(Key, IconData, String)> segments;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Container(
      height: 40,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: t.dark ? t.surfaceElevated : const Color(0x1F767680),
        borderRadius: BorderRadius.circular(11),
      ),
      child: LayoutBuilder(
        builder: (context, c) {
          final w = c.maxWidth / segments.length;
          return Stack(
            children: [
              AnimatedPositioned(
                duration: const Duration(milliseconds: 300),
                curve: UpTokens.ease,
                left: w * index,
                width: w,
                top: 0,
                bottom: 0,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: t.dark ? const Color(0xFF3A4A5C) : Colors.white,
                    borderRadius: BorderRadius.circular(8),
                    boxShadow: [
                      BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: 6, offset: const Offset(0, 2)),
                    ],
                  ),
                ),
              ),
              Positioned.fill(
                child: Row(
                  children: [
                    for (var i = 0; i < segments.length; i++)
                      Expanded(
                        child: Semantics(
                          selected: i == index,
                          button: true,
                          child: GestureDetector(
                            key: segments[i].$1,
                            behavior: HitTestBehavior.opaque,
                            onTap: () => onChanged(i),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(segments[i].$2, size: 17, color: t.text),
                                const SizedBox(width: 6),
                                Text(
                                  segments[i].$3,
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: t.text,
                                    fontWeight: i == index ? FontWeight.w600 : FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _BluetoothTab extends StatefulWidget {
  const _BluetoothTab({super.key});

  @override
  State<_BluetoothTab> createState() => _BluetoothTabState();
}

class _BluetoothTabState extends State<_BluetoothTab> {
  StreamSubscription<List<BleRadioCandidate>>? _scan;
  List<BleRadioCandidate> _found = const [];
  bool _scanning = false;
  bool _scanned = false;
  bool _showOthers = false;
  String? _error;
  String? _connecting;

  @override
  void initState() {
    super.initState();
    if (kIsWeb) {
      FlutterBluePlus.isSupported.then((ok) {
        if (!ok && mounted) {
          setState(
            () => _error =
                'Bluetooth indisponible ici. Allume le Bluetooth de l’appareil et ouvre UpChat dans Chrome ou Edge : '
                'Safari et Firefox ne le permettent pas. Sinon, installe l’app Android.',
          );
        }
      });
    }
  }

  @override
  void dispose() {
    _scan?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() => _error = null);
    final ok = await Permissions.bluetooth(context);
    if (!ok || !mounted) return;
    await _scan?.cancel();
    setState(() {
      _scanning = true;
      _found = const [];
    });
    _scan = BleScanner.scan().listen(
      (list) => setState(() => _found = list),
      onError: (Object e) => setState(() => _error = 'Recherche impossible : $e'),
      onDone: () {
        if (mounted) {
          setState(() {
            _scanning = false;
            _scanned = true;
          });
        }
      },
    );
  }

  Future<void> _connect(BleRadioCandidate c) async {
    final mesh = context.read<MeshController>();
    final mc = MeshCoreController.instance;
    await _scan?.cancel();
    setState(() {
      _scanning = false;
      _connecting = c.device.remoteId.str;
      _error = null;
    });
    try {
      if (c.family == RadioFamily.meshcore && mc != null) {
        await mc.connectBluetooth(c.device.remoteId.str, c.name);
      } else {
        await mesh.connectBluetooth(c.device.remoteId.str, c.name);
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      final why = c.family == RadioFamily.meshcore ? mc?.error : mesh.error;
      if (mounted) setState(() => _error = why ?? '$e');
    }
    if (mounted) setState(() => _connecting = null);
  }

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final radios = _found.where((c) => c.match != BleMatch.other).toList();
    final others = _found.where((c) => c.match == BleMatch.other).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Hero(
          icon: Icons.bluetooth_searching_rounded,
          searching: _scanning,
          text: kIsWeb
              ? 'Allume ta radio et garde-la à quelques mètres. Le navigateur va afficher les radios proches : '
                    'choisis la tienne. Si elle demande un code, il s’affiche sur son écran (123456 sans écran).'
              : 'Allume ta radio et garde-la à quelques mètres. Si elle demande un code, il s’affiche sur son écran '
                    '(123456 sur les modèles sans écran).',
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: FilledButton.icon(
            key: const Key('ble-scan'),
            onPressed: _scanning || _connecting != null ? null : _start,
            icon: _scanning
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.radar_rounded),
            label: Text(_scanning ? 'Recherche…' : (_scanned ? 'Relancer la recherche' : 'Rechercher les radios')),
          ),
        ),
        if (_error != null) _ErrorNote(_error!),
        if (radios.isNotEmpty) InsetGroup(header: 'Radios à proximité', children: [for (final c in radios) _bleRow(c)]),
        if (_scanned && radios.isEmpty && _error == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 20, 32, 4),
            child: Text(
              'Aucune radio trouvée. Vérifie qu’elle est allumée, que son Bluetooth est actif et qu’elle n’est pas '
              'déjà connectée à un autre téléphone (une radio connectée ne s’annonce plus).',
              textAlign: TextAlign.center,
              style: TextStyle(color: t.textSecondary, fontSize: 14, height: 1.35),
            ),
          ),
        if (others.isNotEmpty)
          _showOthers
              ? InsetGroup(
                  header: 'Autres appareils Bluetooth',
                  footer: 'Ta radio a un nom inhabituel ? Elle peut se trouver ici.',
                  children: [for (final c in others) _bleRow(c)],
                )
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextButton(
                    key: const Key('ble-show-others'),
                    onPressed: () => setState(() => _showOthers = true),
                    child: Text('Afficher les autres appareils (${others.length})'),
                  ),
                ),
        if (!kIsWeb && !_scanning && _found.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 16, 32, 0),
            child: Text(
              'Pas de Bluetooth ? Une radio avec Wi‑Fi se connecte aussi depuis l’onglet Wi‑Fi.',
              textAlign: TextAlign.center,
              style: TextStyle(color: t.textSecondary, fontSize: 14),
            ),
          ),
      ],
    );
  }

  Widget _bleRow(BleRadioCandidate c) {
    final id = c.device.remoteId.str;
    final parts = <String>[
      if (c.match != BleMatch.other) c.family.label,
      if (c.paired) 'Déjà appairée',
      if (c.rssi != null) _signal(c.rssi!),
      if (c.match == BleMatch.likely && !c.paired) 'Radio probable',
    ];
    return InsetRow(
      key: Key('ble-$id'),
      leading: IconTile(
        icon: c.match == BleMatch.other ? Icons.bluetooth_rounded : Icons.cell_tower_rounded,
        color: c.match == BleMatch.other ? const Color(0xFF8E8E93) : UpTokens.accent,
      ),
      title: c.name.isEmpty ? 'Radio sans nom' : c.name,
      subtitle: parts.isEmpty ? null : parts.join(' · '),
      trailing: _connecting == id
          ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
          : null,
      chevron: _connecting != id,
      onTap: _connecting == null ? () => _connect(c) : null,
    );
  }

  static String _signal(int rssi) {
    final q = rssi >= -60
        ? 'excellent'
        : rssi >= -75
        ? 'bon'
        : rssi >= -88
        ? 'faible'
        : 'très faible';
    return 'Signal $q ($rssi dBm)';
  }
}

class _NetworkTab extends StatefulWidget {
  const _NetworkTab({super.key});

  @override
  State<_NetworkTab> createState() => _NetworkTabState();
}

class _NetworkTabState extends State<_NetworkTab> {
  final _host = TextEditingController();
  NetworkRadioFinder? _finder;
  StreamSubscription<NetworkRadio>? _search;
  final List<NetworkRadio> _found = [];
  bool _searching = false;
  bool _searched = false;
  String? _busy;
  String? _error;
  bool _meshCore = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startSearch());
  }

  @override
  void dispose() {
    _search?.cancel();
    _finder?.stop();
    _host.dispose();
    super.dispose();
  }

  void _startSearch() {
    if (!mounted || _searching) return;
    _search?.cancel();
    _finder = ConnectScreen.finderFactory();
    final mc = MeshCoreController.instance;
    final last = mc?.last;
    if (mc != null && mc.connected && last?['kind'] == 'tcp') {
      final link = MeshCoreTcpLink.parse(last!['address'] as String);
      _finder!.inUse = {'${link.host}:${link.port}'};
    }
    setState(() {
      _searching = true;
      _found.clear();
    });
    _search = _finder!.search().listen(
      (r) {
        if (mounted) setState(() => _found.add(r));
      },
      onDone: () {
        if (mounted) {
          setState(() {
            _searching = false;
            _searched = true;
          });
        }
      },
      onError: (Object _) {},
    );
  }

  Future<void> _connect(String value, {RadioFamily? family}) async {
    final mesh = context.read<MeshController>();
    final mc = MeshCoreController.instance;
    final meshcore = (family ?? (_meshCore ? RadioFamily.meshcore : RadioFamily.meshtastic)) == RadioFamily.meshcore;
    try {
      meshcore ? MeshCoreTcpLink.parse(value) : TcpRadioLink.parse(value);
      if (value.isEmpty) throw const FormatException('vide');
    } catch (e) {
      setState(() => _error = meshcore
          ? 'Adresse invalide. Exemple : 192.168.1.42 ou 192.168.1.42:5000'
          : 'Adresse invalide. Exemple : 192.168.1.42 ou meshradio.local:4403');
      return;
    }
    _finder?.stop();
    await _search?.cancel();
    setState(() {
      _busy = value;
      _searching = false;
      _error = null;
    });
    try {
      if (meshcore && mc != null) {
        await mc.connectNetwork(value);
      } else {
        await mesh.connectNetwork(value);
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _error = (meshcore ? mc?.error : mesh.error) ?? '$e');
    }
    if (mounted) setState(() => _busy = null);
  }

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Hero(
          icon: Icons.wifi_rounded,
          searching: _searching,
          text:
              'UpChat cherche les radios reliées au même réseau Wi‑Fi que ce téléphone, ou dont tu as rejoint '
              'le point d’accès.',
        ),
        if (_found.isNotEmpty)
          InsetGroup(
            header: 'Radios sur ce réseau',
            children: [
              for (final r in _found)
                InsetRow(
                  key: Key(r.family == RadioFamily.meshcore ? 'wifi-meshcore-${r.address}' : 'wifi-radio-${r.address}'),
                  icon: r.family == RadioFamily.meshcore ? Icons.cell_tower_rounded : Icons.router_rounded,
                  iconColor: r.family == RadioFamily.meshcore ? const Color(0xFF0E9F8E) : null,
                  title: r.name ?? r.host,
                  subtitle: '${r.family.label} · ${r.name != null ? r.address : 'port ${r.port}'}',
                  trailing: _busy == r.address
                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                      : null,
                  chevron: _busy != r.address,
                  onTap: _busy == null ? () => _connect(r.address, family: r.family) : null,
                ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: OutlinedButton.icon(
            key: const Key('wifi-scan'),
            onPressed: _searching || _busy != null ? null : _startSearch,
            icon: _searching
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded),
            label: Text(_searching ? 'Recherche sur le réseau…' : 'Chercher à nouveau'),
          ),
        ),
        if (_searched && _found.isEmpty)
          Padding(
            key: const Key('wifi-none'),
            padding: const EdgeInsets.fromLTRB(32, 14, 32, 0),
            child: Text(
              'Aucune radio n’a répondu sur ce réseau. Vérifie que son Wi‑Fi est activé dans ses réglages réseau, '
              'ou saisis son adresse ci-dessous.',
              textAlign: TextAlign.center,
              style: TextStyle(color: t.textSecondary, fontSize: 14, height: 1.35),
            ),
          ),
        InsetGroup(
          header: 'Saisir l’adresse',
          footer: _meshCore
              ? 'Adresse IP de la radio MeshCore (micrologiciel « companion » Wi‑Fi). Port par défaut : 5000.'
              : 'Adresse IP visible sur l’écran de la radio ou dans ta box. Port par défaut : 4403.',
          children: [
            InsetRow(
              key: const Key('tcp-meshcore'),
              icon: Icons.cell_tower_rounded,
              iconColor: const Color(0xFF0E9F8E),
              title: 'Radio MeshCore',
              trailing: Switch.adaptive(
                key: const Key('tcp-meshcore-switch'),
                value: _meshCore,
                onChanged: (v) => setState(() {
                  _meshCore = v;
                  _error = null;
                }),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('tcp-host'),
                      controller: _host,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      style: TextStyle(fontSize: 17, color: t.text),
                      decoration: const InputDecoration(
                        hintText: '192.168.1.42',
                        filled: false,
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.symmetric(vertical: 12),
                      ),
                      onSubmitted: (_) => _connect(_host.text.trim()),
                    ),
                  ),
                  TextButton(
                    key: const Key('tcp-connect'),
                    onPressed: _busy != null ? null : () => _connect(_host.text.trim()),
                    child: _busy != null && _busy == _host.text.trim()
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Connecter', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (_error != null) _ErrorNote(_error!, key: const Key('tcp-error')),
      ],
    );
  }
}

/// Big round glyph with expanding rings while a search runs.
class _Hero extends StatefulWidget {
  const _Hero({required this.icon, required this.searching, required this.text});
  final IconData icon;
  final bool searching;
  final String text;

  @override
  State<_Hero> createState() => _HeroState();
}

class _HeroState extends State<_Hero> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));

  @override
  void didUpdateWidget(_Hero old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void initState() {
    super.initState();
    _sync();
  }

  void _sync() {
    if (widget.searching && !_c.isAnimating) {
      _c.repeat();
    } else if (!widget.searching && _c.isAnimating) {
      _c.stop();
      _c.value = 0;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
      child: Column(
        children: [
          SizedBox(
            width: 132,
            height: 132,
            child: AnimatedBuilder(
              animation: _c,
              builder: (context, _) => CustomPaint(
                painter: _RingsPainter(progress: reduce ? 0 : _c.value, active: widget.searching),
                child: Center(
                  child: Container(
                    width: 76,
                    height: 76,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF5CC8F7), UpTokens.accentDeep],
                      ),
                      boxShadow: [BoxShadow(color: Color(0x552AABEE), blurRadius: 24, offset: Offset(0, 8))],
                    ),
                    child: Icon(widget.icon, color: Colors.white, size: 36),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            widget.text,
            textAlign: TextAlign.center,
            style: TextStyle(color: t.textSecondary, fontSize: 15, height: 1.35),
          ),
        ],
      ),
    );
  }
}

class _RingsPainter extends CustomPainter {
  _RingsPainter({required this.progress, required this.active});
  final double progress;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    if (!active) return;
    final c = size.center(Offset.zero);
    for (var i = 0; i < 3; i++) {
      final p = (progress + i / 3) % 1;
      final r = 38 + p * 28;
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = UpTokens.accent.withValues(alpha: (1 - p) * 0.5),
      );
    }
  }

  @override
  bool shouldRepaint(_RingsPainter old) => old.progress != progress || old.active != active;
}

class _ErrorNote extends StatelessWidget {
  const _ErrorNote(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Glass(
        radius: 14,
        tint: UpTokens.danger.withValues(alpha: 0.12),
        highlight: false,
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            const Icon(Icons.error_outline_rounded, color: UpTokens.danger),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text, style: const TextStyle(color: UpTokens.danger, fontSize: 14)),
            ),
          ],
        ),
      ),
    );
  }
}
