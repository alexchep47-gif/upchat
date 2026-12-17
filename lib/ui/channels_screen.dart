import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app/mesh_controller.dart';
import '../mesh/proto/messages.dart';
import '../platform/permissions.dart';

Uint8List randomKey() {
  final r = Random.secure();
  return Uint8List.fromList(List.generate(32, (_) => r.nextInt(256)));
}

String channelKeyLabel(ChannelSettings s) {
  if (s.psk.isEmpty) return 'Non chiffré';
  if (s.usesDefaultKey) return 'Clé publique par défaut';
  if (s.psk.length == 1) return 'Clé simple n°${s.psk[0]}';
  return 'Chiffré AES-${s.psk.length * 8} privé';
}

class ChannelsScreen extends StatelessWidget {
  const ChannelsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final channels = [for (var i = 0; i < 8; i++) mesh.client.channels[i] ?? MeshChannel(index: i)];
    final active = channels.where((c) => c.isEnabled).toList();
    final free = channels.where((c) => !c.isEnabled && c.index != 0).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Canaux'),
        actions: [
          IconButton(
            tooltip: 'Partager les canaux',
            icon: const Icon(Icons.qr_code),
            onPressed: active.isEmpty
                ? null
                : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ShareChannelsScreen())),
          ),
          IconButton(
            tooltip: 'Importer des canaux',
            icon: const Icon(Icons.qr_code_scanner),
            onPressed: !mesh.isReady
                ? null
                : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ImportChannelsScreen())),
          ),
        ],
      ),
      body: ListView(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              'Un canal est un groupe de discussion chiffré. Seules les radios qui ont le même nom et la même clé '
              'peuvent lire ses messages. Le canal 0 (principal) porte aussi les positions et la télémétrie.',
            ),
          ),
          for (final c in active)
            ListTile(
              key: Key('channel-${c.index}'),
              leading: CircleAvatar(child: Text('${c.index}')),
              title: Text(mesh.channelTitle(c.index)),
              subtitle: Text('${c.index == 0 ? 'Principal · ' : ''}${channelKeyLabel(c.settings)}'),
              trailing: const Icon(Icons.edit_outlined),
              onTap: !mesh.isReady ? null : () => _edit(context, c),
            ),
          if (free.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: OutlinedButton.icon(
                key: const Key('channel-add'),
                icon: const Icon(Icons.add),
                label: const Text('Ajouter un canal privé'),
                onPressed: !mesh.isReady
                    ? null
                    : () => _edit(
                          context,
                          MeshChannel(
                            index: free.first.index,
                            role: ChannelRole.secondary,
                            settings: ChannelSettings(psk: randomKey()),
                          ),
                          isNew: true,
                        ),
              ),
            ),
        ],
      ),
    );
  }

  void _edit(BuildContext context, MeshChannel c, {bool isNew = false}) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ChannelEditScreen(channel: c, isNew: isNew)));
  }
}

class ChannelEditScreen extends StatefulWidget {
  const ChannelEditScreen({super.key, required this.channel, this.isNew = false});
  final MeshChannel channel;
  final bool isNew;

  @override
  State<ChannelEditScreen> createState() => _ChannelEditScreenState();
}

class _ChannelEditScreenState extends State<ChannelEditScreen> {
  late final _name = TextEditingController(text: widget.channel.settings.name);
  late Uint8List _psk = widget.channel.settings.psk;
  late bool _sharePosition = widget.channel.settings.positionPrecision > 0;
  bool _busy = false;
  String? _error;

  bool get _primary => widget.channel.index == 0;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final mesh = context.read<MeshController>();
    final name = _name.text.trim();
    if (!_primary && name.isEmpty) {
      setState(() => _error = 'Donne un nom au canal (11 caractères max).');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await mesh.client.setChannel(MeshChannel(
        index: widget.channel.index,
        role: _primary ? ChannelRole.primary : ChannelRole.secondary,
        settings: widget.channel.settings.copyWith(
          name: name,
          psk: _psk,
          positionPrecision: _sharePosition ? (widget.channel.settings.positionPrecision > 0 ? widget.channel.settings.positionPrecision : 13) : 0,
        ),
      ));
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      setState(() => _error = '$e');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _delete() async {
    final mesh = context.read<MeshController>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Supprimer ce canal ?'),
        content: const Text('Tu ne recevras plus ses messages. L’historique reste sur ce téléphone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Supprimer')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await mesh.client.setChannel(MeshChannel(index: widget.channel.index));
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
    final keyLabel = channelKeyLabel(widget.channel.settings.copyWith(psk: _psk));
    return Scaffold(
      appBar: AppBar(title: Text(widget.isNew ? 'Nouveau canal' : 'Canal ${widget.channel.index}')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            key: const Key('channel-name'),
            controller: _name,
            maxLength: 11,
            decoration: InputDecoration(
              labelText: 'Nom du canal',
              helperText: _primary ? 'Vide = nom par défaut lié au réglage radio' : null,
            ),
          ),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(_psk.length > 1 ? Icons.lock : Icons.lock_open),
            title: const Text('Clé de chiffrement'),
            subtitle: Text(keyLabel),
          ),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                key: const Key('channel-new-key'),
                onPressed: () => setState(() => _psk = randomKey()),
                child: const Text('Nouvelle clé privée'),
              ),
              if (_primary)
                OutlinedButton(
                  onPressed: () => setState(() => _psk = Uint8List.fromList([1])),
                  child: const Text('Clé publique par défaut'),
                ),
            ],
          ),
          if (_psk.length > 1)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Changer la clé coupe ce canal des radios qui ont l’ancienne : partage-leur le nouveau QR code.'),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Partager la position sur ce canal'),
            subtitle: const Text('Position approximative (environ 700 m) envoyée par ta radio.'),
            value: _sharePosition,
            onChanged: (v) => setState(() => _sharePosition = v),
          ),
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          const SizedBox(height: 16),
          FilledButton(
            key: const Key('channel-save'),
            onPressed: _busy ? null : _save,
            child: _busy ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Enregistrer sur la radio'),
          ),
          if (!widget.isNew && !_primary) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: _busy ? null : _delete,
              icon: const Icon(Icons.delete_outline),
              label: const Text('Supprimer le canal'),
            ),
          ],
        ],
      ),
    );
  }
}

class ShareChannelsScreen extends StatelessWidget {
  const ShareChannelsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final url = mesh.client.exportChannelSet().toUrl();
    return Scaffold(
      appBar: AppBar(title: const Text('Partager les canaux')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Fais scanner ce code par une autre radio compatible : elle rejoindra tes canaux avec les mêmes clés. '
            'Ne le montre qu’aux personnes de confiance.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          Center(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: QrImageView(data: url, size: 260, backgroundColor: Colors.white),
            ),
          ),
          const SizedBox(height: 24),
          SelectableText(url, key: const Key('share-url'), textAlign: TextAlign.center),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            icon: const Icon(Icons.copy),
            label: const Text('Copier le lien'),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: url));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Lien copié')));
              }
            },
          ),
        ],
      ),
    );
  }
}

class ImportChannelsScreen extends StatefulWidget {
  const ImportChannelsScreen({super.key});

  @override
  State<ImportChannelsScreen> createState() => _ImportChannelsScreenState();
}

class _ImportChannelsScreenState extends State<ImportChannelsScreen> {
  final _link = TextEditingController();
  bool _camera = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _openCamera() async {
    final ok = await Permissions.camera(context);
    if (ok && mounted) setState(() => _camera = true);
  }

  Future<void> _import(String raw) async {
    final mesh = context.read<MeshController>();
    ChannelSet set;
    try {
      set = ChannelSet.fromUrl(raw);
    } catch (_) {
      setState(() {
        _error = 'Ce lien ou ce QR code ne contient pas de canaux valides.';
        _camera = false;
      });
      return;
    }
    setState(() => _camera = false);
    final names = set.settings.map((s) => s.name.isEmpty ? 'Principal' : s.name).join(', ');
    final confirm = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Remplacer tes canaux ?'),
        content: Text(
          'Canaux reçus : $names.\n\nTes canaux actuels seront remplacés'
          '${set.loraConfig != null ? ' et les réglages radio (région, portée) aussi : la radio redémarrera' : ''}.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Importer')),
        ],
      ),
    );
    if (confirm != true) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await mesh.client.importChannelSet(set);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      setState(() => _error = '$e');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Importer des canaux')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_camera)
            SizedBox(
              height: 320,
              child: MobileScanner(
                onDetect: (capture) {
                  final v = capture.barcodes.map((b) => b.rawValue).whereType<String>().firstOrNull;
                  if (v != null && _camera) _import(v);
                },
              ),
            )
          else
            FilledButton.icon(
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scanner un QR code'),
              onPressed: _busy ? null : _openCamera,
            ),
          const SizedBox(height: 24),
          TextField(
            key: const Key('import-link'),
            controller: _link,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(labelText: 'Ou colle le lien de partage'),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            key: const Key('import-go'),
            onPressed: _busy ? null : () => _import(_link.text),
            child: const Text('Importer ce lien'),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ],
      ),
    );
  }
}
