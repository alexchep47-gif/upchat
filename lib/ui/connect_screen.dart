import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/transport/tcp_link.dart';
import '../platform/ble_link.dart';
import '../platform/permissions.dart';

/// Pick a radio: nearby Bluetooth radios, or a radio on the Wi‑Fi network.
class ConnectScreen extends StatelessWidget {
  const ConnectScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Connecter une radio'),
          bottom: const TabBar(tabs: [
            Tab(key: Key('connect-tab-ble'), icon: Icon(Icons.bluetooth), text: 'Bluetooth'),
            Tab(key: Key('connect-tab-wifi'), icon: Icon(Icons.wifi), text: 'Wi‑Fi'),
          ]),
        ),
        body: const TabBarView(children: [_BluetoothTab(), _NetworkTab()]),
      ),
    );
  }
}

class _BluetoothTab extends StatefulWidget {
  const _BluetoothTab();

  @override
  State<_BluetoothTab> createState() => _BluetoothTabState();
}

class _BluetoothTabState extends State<_BluetoothTab> {
  StreamSubscription<List<BleRadioCandidate>>? _scan;
  List<BleRadioCandidate> _found = const [];
  bool _scanning = false;
  String? _error;
  String? _connecting;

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
        if (mounted) setState(() => _scanning = false);
      },
    );
  }

  Future<void> _connect(BleRadioCandidate c) async {
    final mesh = context.read<MeshController>();
    await _scan?.cancel();
    setState(() {
      _scanning = false;
      _connecting = c.device.remoteId.str;
      _error = null;
    });
    try {
      await mesh.connectBluetooth(c.device.remoteId.str, c.name);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _error = mesh.error ?? '$e');
    }
    if (mounted) setState(() => _connecting = null);
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Allume ta radio LoRa et garde-la à quelques mètres. Si elle demande un code, il s’affiche sur son écran '
          '(par défaut 123456 sur les modèles sans écran).',
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          key: const Key('ble-scan'),
          onPressed: _scanning || _connecting != null ? null : _start,
          icon: _scanning
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.bluetooth_searching),
          label: Text(_scanning ? 'Recherche…' : 'Rechercher les radios'),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        const SizedBox(height: 8),
        for (final c in _found)
          Card(
            child: ListTile(
              leading: const Icon(Icons.router),
              title: Text(c.name.isEmpty ? 'Radio sans nom' : c.name),
              subtitle: Text('Signal ${c.rssi} dBm'),
              trailing: _connecting == c.device.remoteId.str
                  ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.chevron_right),
              onTap: _connecting == null ? () => _connect(c) : null,
            ),
          ),
        if (!_scanning && _found.isEmpty && _error == null)
          const Padding(
            padding: EdgeInsets.only(top: 24),
            child: Text(
              'Aucune radio affichée pour l’instant. Pas de Bluetooth ? Une radio avec Wi‑Fi se connecte aussi '
              'depuis l’onglet Wi‑Fi.',
              textAlign: TextAlign.center,
            ),
          ),
      ],
    );
  }
}

class _NetworkTab extends StatefulWidget {
  const _NetworkTab();

  @override
  State<_NetworkTab> createState() => _NetworkTabState();
}

class _NetworkTabState extends State<_NetworkTab> {
  final _host = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _host.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final mesh = context.read<MeshController>();
    final value = _host.text.trim();
    try {
      TcpRadioLink.parse(value);
    } catch (e) {
      setState(() => _error = 'Adresse invalide. Exemple : 192.168.1.42 ou meshradio.local:4403');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await mesh.connectNetwork(value);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _error = mesh.error ?? '$e');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Pour une radio reliée au même réseau Wi‑Fi (ou Ethernet) que ce téléphone. Saisis son adresse IP, '
          'visible sur son écran ou dans ta box. Port par défaut : 4403.',
        ),
        const SizedBox(height: 16),
        TextField(
          key: const Key('tcp-host'),
          controller: _host,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: const InputDecoration(labelText: 'Adresse de la radio', hintText: '192.168.1.42'),
          onSubmitted: (_) => _connect(),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          key: const Key('tcp-connect'),
          onPressed: _busy ? null : _connect,
          icon: _busy
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.link),
          label: Text(_busy ? 'Connexion…' : 'Se connecter'),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_error!, key: const Key('tcp-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
      ],
    );
  }
}
