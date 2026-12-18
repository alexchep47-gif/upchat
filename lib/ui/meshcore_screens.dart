import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../mesh/state/message_status.dart';
import '../meshcore/meshcore_client.dart';
import '../meshcore/meshcore_controller.dart';
import '../meshcore/protocol.dart';
import 'connect_screen.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'format.dart';
import 'theme.dart';

const _meshCoreColor = Color(0xFF0E9F8E);

/// Opens a MeshCore conversation (`ch:N` or `dm:<key>`).
Future<void> openMeshCoreChat(NavigatorState nav, MeshCoreController mc, String conversation) =>
    nav.push(MaterialPageRoute<void>(
      builder: (_) => ChangeNotifierProvider.value(value: mc, child: MeshCoreChatScreen(conversation: conversation)),
    ));

Future<void> openMeshCoreRadio(NavigatorState nav, MeshCoreController mc) => nav.push(MaterialPageRoute<void>(
      builder: (_) => ChangeNotifierProvider.value(value: mc, child: const MeshCoreRadioScreen()),
    ));

String _statusText(McMessage m) => switch (m.status) {
      MessageStatus.queued => 'en attente',
      MessageStatus.sent => m.isChannel ? 'envoyé' : 'envoyé · en attente de confirmation',
      MessageStatus.delivered => m.roundTripMs != null ? 'reçu · ${(m.roundTripMs! / 1000).toStringAsFixed(1)} s' : 'reçu',
      MessageStatus.failed => 'échec${m.error != null ? ' · ${m.error}' : ''}',
      _ => '',
    };

String _initial(String s) => s.trim().isEmpty ? '?' : s.trim().characters.first.toUpperCase();

// ---------------------------------------------------------------- conversation list rows

/// The MeshCore conversations, for the Messages tab.
class MeshCoreConversationTiles extends StatelessWidget {
  const MeshCoreConversationTiles({super.key, required this.controller});
  final MeshCoreController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Column(children: [
        for (final c in controller.conversations) _McTile(controller: controller, conversation: c),
      ]),
    );
  }
}

class _McTile extends StatelessWidget {
  const _McTile({required this.controller, required this.conversation});
  final MeshCoreController controller;
  final McConversation conversation;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final c = conversation;
    final last = c.last;
    final preview = last == null
        ? (c.isChannel ? (c.channel!.isPublic ? 'Canal public MeshCore' : 'Canal MeshCore · aucun message') : 'Message privé')
        : '${last.outgoing ? 'Moi : ' : (c.isChannel && last.senderName != null ? '${last.senderName} : ' : '')}${last.text}';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('mc-conv-${c.key}'),
        onTap: () => openMeshCoreChat(Navigator.of(context), controller, c.key),
        child: Padding(
          padding: const EdgeInsets.only(left: 12),
          child: Row(
            children: [
              c.isChannel
                  ? Avatar(label: '', seed: c.key.hashCode, size: 56, icon: c.channel!.isPublic ? Icons.public_rounded : Icons.tag_rounded)
                  : Avatar(label: _initial(c.title), seed: c.key.hashCode, size: 56),
              const SizedBox(width: 12),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(0, 10, 14, 10),
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.separator, width: 0.5))),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(c.title,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: t.text, letterSpacing: -0.3)),
                          ),
                          Container(
                            margin: const EdgeInsets.only(right: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(
                              color: _meshCoreColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: const Text('MeshCore',
                                style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: _meshCoreColor)),
                          ),
                          if (last != null)
                            Text(listTime(last.time),
                                style: TextStyle(fontSize: 14, color: c.unread > 0 ? UpTokens.accent : t.textSecondary)),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          Expanded(
                            child: Text(preview,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 15, color: t.textSecondary, height: 1.25)),
                          ),
                          if (c.unread > 0) CountPill(c.unread),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- chat

class MeshCoreChatScreen extends StatefulWidget {
  const MeshCoreChatScreen({super.key, required this.conversation});
  final String conversation;

  @override
  State<MeshCoreChatScreen> createState() => _MeshCoreChatScreenState();
}

class _MeshCoreChatScreenState extends State<MeshCoreChatScreen> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  late final MeshCoreController _mc;

  @override
  void initState() {
    super.initState();
    _mc = context.read<MeshCoreController>();
    _mc.viewing = widget.conversation;
    _mc.markRead(widget.conversation);
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    if (_mc.viewing == widget.conversation) _mc.viewing = null;
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    _text.clear();
    try {
      await _mc.send(widget.conversation, text);
    } catch (e) {
      _text.text = text;
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final mc = context.watch<MeshCoreController>();
    final t = UpTokens.of(context);
    final conv = widget.conversation;
    final channel = mc.channelOf(conv);
    final contact = mc.contactOf(conv);
    final title = mc.titleOf(conv);
    final String subtitle;
    if (!mc.connected) {
      subtitle = 'Radio MeshCore déconnectée';
    } else if (channel != null) {
      subtitle = channel.isPublic ? 'Canal public · lisible par toutes les radios MeshCore' : 'Canal privé · ${mc.client.myName}';
    } else if (contact != null) {
      subtitle = contact.pathLength < 0
          ? 'Route inconnue · diffusion dans le réseau'
          : contact.pathLength == 0
              ? 'En direct · chiffré de bout en bout'
              : '${contact.pathLength} relais · chiffré de bout en bout';
    } else {
      subtitle = 'Contact pas encore connu de la radio';
    }
    if (mc.viewing == conv) mc.markRead(conv);
    final msgs = mc.thread(conv).reversed.toList();
    final canSend = mc.connected && (channel != null || contact != null);
    return Scaffold(
      backgroundColor: t.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
              child: Row(
                children: [
                  const UpBackButton(label: 'Messages'),
                  Expanded(
                    child: Column(
                      children: [
                        Text(title,
                            key: const Key('mc-title'),
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: t.text)),
                        Text(subtitle,
                            key: const Key('mc-subtitle'),
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, color: mc.connected ? _meshCoreColor : t.textSecondary)),
                      ],
                    ),
                  ),
                  UpIconButton(
                    key: const Key('mc-open-radio'),
                    icon: Icons.cell_tower_rounded,
                    tooltip: 'Radio MeshCore',
                    onTap: () => openMeshCoreRadio(Navigator.of(context), mc),
                  ),
                ],
              ),
            ),
            Expanded(
              child: msgs.isEmpty
                  ? ListView(children: [
                      EmptyState(
                        icon: channel != null ? Icons.tag_rounded : Icons.lock_rounded,
                        title: channel != null ? 'Aucun message dans ce canal' : 'Aucun message',
                        message: channel != null
                            ? 'Les messages partent de radio en radio, sans Internet. Seules les radios qui ont ce canal les lisent.'
                            : 'Les messages privés MeshCore sont chiffrés pour ce contact seul, et sa radio confirme leur réception.',
                      ),
                    ])
                  : ListView.builder(
                      key: const Key('mc-messages'),
                      reverse: true,
                      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                      itemCount: msgs.length,
                      itemBuilder: (context, i) => _McBubble(message: msgs[i], showSender: channel != null),
                    ),
            ),
            if (canSend)
              _McComposer(
                controller: _text,
                focus: _focus,
                maxBytes: mc.maxBytes(conv),
                onSend: _send,
                hint: channel != null ? 'Message dans $title' : 'Message privé à $title',
              )
            else
              Padding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, math.max(MediaQuery.paddingOf(context).bottom, 12)),
                child: Text(
                  mc.connected
                      ? 'Attends que ce contact s’annonce pour lui écrire.'
                      : 'Reconnecte la radio MeshCore dans l’onglet Radio pour écrire.',
                  key: const Key('mc-cannot-send'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: t.textSecondary, fontSize: 14),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _McBubble extends StatelessWidget {
  const _McBubble({required this.message, required this.showSender});
  final McMessage message;
  final bool showSender;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final m = message;
    final mine = m.outgoing;
    final failed = m.status == MessageStatus.failed;
    final bg = mine ? (failed ? UpTokens.danger.withValues(alpha: 0.85) : t.bubbleMine) : t.bubbleOther;
    final fg = mine ? t.bubbleMineText : t.bubbleOtherText;
    final meta = [
      listTime(m.time),
      if (!mine && m.hops != null) m.hops == 0 ? 'direct' : '${m.hops} relais',
      if (!mine && m.snr != null) 'SNR ${m.snr!.toStringAsFixed(1)} dB',
      if (mine) _statusText(m),
    ].where((s) => s.isNotEmpty).join(' · ');
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
        child: Container(
          key: Key('mc-msg-${m.localId}'),
          margin: const EdgeInsets.symmetric(vertical: 3),
          padding: const EdgeInsets.fromLTRB(12, 7, 12, 7),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(18)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!mine && showSender && m.senderName != null)
                Text(m.senderName!,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: HSLColor.fromAHSL(1, (m.senderName.hashCode % 360).toDouble(), 0.55, t.dark ? 0.65 : 0.4)
                            .toColor())),
              Text(m.text, style: TextStyle(fontSize: 16.5, color: fg, height: 1.25)),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(meta,
                        key: mine ? Key('mc-status-${m.localId}') : null,
                        style: TextStyle(fontSize: 11.5, color: fg.withValues(alpha: 0.65))),
                  ),
                  if (mine && m.status == MessageStatus.delivered) ...[
                    const SizedBox(width: 3),
                    Icon(Icons.done_all_rounded, size: 14, color: fg.withValues(alpha: 0.8)),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _McComposer extends StatelessWidget {
  const _McComposer({
    required this.controller,
    required this.focus,
    required this.onSend,
    required this.hint,
    required this.maxBytes,
  });
  final TextEditingController controller;
  final FocusNode focus;
  final VoidCallback onSend;
  final String hint;
  final int maxBytes;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    final bytes = utf8.encode(controller.text).length;
    final ok = controller.text.trim().isNotEmpty && bytes <= maxBytes;
    final left = maxBytes - bytes;
    return Padding(
      padding: EdgeInsets.fromLTRB(8, 6, 8, math.max(bottom, 8)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (left < 40)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                left >= 0 ? '$left caractères restants' : 'Trop long de ${-left} caractères pour la radio',
                key: const Key('mc-remaining'),
                style: TextStyle(fontSize: 12.5, color: left >= 0 ? t.textSecondary : UpTokens.danger),
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Lifted(
                  child: Glass(
                    radius: 22,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: TextField(
                        key: const Key('mc-input'),
                        controller: controller,
                        focusNode: focus,
                        minLines: 1,
                        maxLines: 6,
                        textCapitalization: TextCapitalization.sentences,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => ok ? onSend() : null,
                        style: TextStyle(fontSize: 17, color: t.text),
                        decoration: InputDecoration(
                          hintText: hint,
                          filled: false,
                          border: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                key: const Key('mc-send'),
                tooltip: 'Envoyer',
                style: IconButton.styleFrom(
                  minimumSize: const Size(46, 46),
                  backgroundColor: UpTokens.accent,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: t.dark ? t.surfaceElevated : const Color(0xFFC9D3DD),
                  shape: const CircleBorder(),
                ),
                onPressed: ok ? onSend : null,
                icon: const Icon(Icons.arrow_upward_rounded),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- radio, contacts, channels

/// The MeshCore radio row of the Radio tab.
class MeshCoreRadioGroup extends StatelessWidget {
  const MeshCoreRadioGroup({super.key});

  @override
  Widget build(BuildContext context) {
    final mc = MeshCoreController.instance;
    if (mc == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: mc,
      builder: (context, _) {
        if (!mc.connected && mc.last == null && !mc.busy) return const SizedBox.shrink();
        final name = mc.connected ? mc.client.myName : (mc.last?['name'] as String? ?? 'Radio MeshCore');
        return InsetGroup(
          header: 'Radio MeshCore',
          footer: mc.error != null && !mc.connected ? mc.error : null,
          children: [
            InsetRow(
              key: const Key('mc-radio'),
              leading: const IconTile(icon: Icons.cell_tower_rounded, color: _meshCoreColor),
              title: name,
              subtitle: mc.connected
                  ? '${mc.linkLabel ?? ''} · ${mc.client.contacts.length} contact(s)'
                  : mc.busy
                      ? 'Connexion…'
                      : 'Déconnectée',
              trailing: mc.busy ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)) : null,
              onTap: mc.connected
                  ? () => openMeshCoreRadio(Navigator.of(context), mc)
                  : mc.busy
                      ? null
                      : () => mc.reconnectLast(),
            ),
          ],
        );
      },
    );
  }
}

class MeshCoreRadioScreen extends StatelessWidget {
  const MeshCoreRadioScreen({super.key});

  Future<void> _run(BuildContext context, Future<void> Function() action, {String? done}) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
      if (done != null) messenger.showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<String?> _ask(BuildContext context, String title, String initial, {String? hint, int max = 31, Key? key}) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(key: key, controller: c, autofocus: true, maxLength: max, decoration: InputDecoration(hintText: hint)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
          TextButton(key: const Key('mc-dialog-ok'), onPressed: () => Navigator.pop(context, c.text), child: const Text('OK')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mc = context.watch<MeshCoreController>();
    final t = UpTokens.of(context);
    final self = mc.client.self;
    final dev = mc.client.device;
    final contacts = mc.contacts;
    return Scaffold(
      backgroundColor: t.background,
      body: UpPage(
        title: 'MeshCore',
        leading: const UpBackButton(label: 'Radio'),
        slivers: [
          SliverList.list(children: [
            if (!mc.connected)
              EmptyState(
                icon: Icons.cell_tower_rounded,
                title: 'Radio déconnectée',
                message: mc.error ?? 'Reconnecte-la pour voir ses contacts et ses canaux.',
                action: FilledButton(
                  key: const Key('mc-reconnect'),
                  onPressed: mc.busy ? null : () => _run(context, mc.reconnectLast),
                  child: Text(mc.busy ? 'Connexion…' : 'Reconnecter'),
                ),
              ),
            if (mc.connected && self != null) ...[
              InsetGroup(
                header: 'Ma radio',
                children: [
                  InsetRow(
                    key: const Key('mc-rename'),
                    leading: Avatar(label: _initial(self.name), seed: self.publicKey.first, size: 40),
                    title: self.name,
                    subtitle: 'Clé ${mcHex(self.publicKey.sublist(0, 4)).toUpperCase()}… · ${mc.linkLabel ?? ''}',
                    onTap: () async {
                      final name = await _ask(context, 'Nom de la radio', self.name, key: const Key('mc-name-input'));
                      if (name != null && name.trim().isNotEmpty && context.mounted) {
                        await _run(context, () => mc.rename(name), done: 'Nom enregistré dans la radio');
                      }
                    },
                  ),
                  if (dev != null)
                    InsetRow(
                      icon: Icons.memory_rounded,
                      iconColor: const Color(0xFF8E8E93),
                      title: 'Micrologiciel',
                      value: dev.firmwareVersion.isEmpty ? 'code ${dev.firmwareCode}' : dev.firmwareVersion,
                      subtitle: dev.manufacturer.isEmpty ? null : dev.manufacturer,
                    ),
                  InsetRow(
                    icon: Icons.settings_input_antenna_rounded,
                    iconColor: const Color(0xFFF59E2E),
                    title: 'LoRa',
                    value: '${(self.frequencyKhz / 1000).toStringAsFixed(3)} MHz',
                    subtitle: 'Bande ${(self.bandwidthHz / 1000).toStringAsFixed(1)} kHz · SF${self.spreadingFactor} · '
                        'CR${self.codingRate} · ${self.txPower} dBm',
                  ),
                  if (mc.client.batteryMillivolts != null)
                    InsetRow(
                      icon: Icons.battery_std_rounded,
                      iconColor: const Color(0xFF30A46C),
                      title: 'Batterie',
                      value: '${(mc.client.batteryMillivolts! / 1000).toStringAsFixed(2)} V',
                    ),
                ],
              ),
              InsetGroup(
                header: 'Se faire connaître',
                footer: 'Une annonce fait connaître ta radio aux autres : ils pourront alors t’écrire en privé.',
                children: [
                  InsetRow(
                    key: const Key('mc-advertise'),
                    icon: Icons.campaign_rounded,
                    iconColor: UpTokens.accent,
                    title: 'S’annoncer dans tout le réseau',
                    onTap: () => _run(context, mc.advertise, done: 'Annonce envoyée'),
                  ),
                  InsetRow(
                    key: const Key('mc-share-location'),
                    icon: Icons.place_rounded,
                    iconColor: const Color(0xFFE8505B),
                    title: 'Position dans les annonces',
                    subtitle: self.latitude == 0 && self.longitude == 0
                        ? 'Aucune position enregistrée dans la radio'
                        : '${self.latitude.toStringAsFixed(5)}, ${self.longitude.toStringAsFixed(5)}',
                    trailing: Switch.adaptive(
                      key: const Key('mc-share-location-switch'),
                      value: self.sharesLocation,
                      onChanged: (v) => _run(context, () => mc.setShareLocation(v)),
                    ),
                  ),
                ],
              ),
              InsetGroup(
                header: 'Canaux',
                footer: 'Un canal « #nom » est rejoint par tous ceux qui tapent le même nom. '
                    'Un canal privé se partage avec sa clé.',
                children: [
                  for (final ch in mc.client.channels)
                    InsetRow(
                      key: Key('mc-channel-${ch.index}'),
                      icon: ch.isPublic ? Icons.public_rounded : Icons.tag_rounded,
                      iconColor: const Color(0xFF6C5CE7),
                      title: ch.isPublic ? 'Public' : ch.name,
                      subtitle: ch.isPublic ? 'Toutes les radios MeshCore' : 'Clé ${mcHex(ch.secret)}',
                      onTap: () => openMeshCoreChat(Navigator.of(context), mc, McMessage.channelKey(ch.index)),
                    ),
                  InsetRow(
                    key: const Key('mc-add-channel'),
                    icon: Icons.add_rounded,
                    iconColor: UpTokens.accent,
                    title: 'Ajouter un canal',
                    onTap: () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      showDragHandle: true,
                      builder: (_) => ChangeNotifierProvider.value(value: mc, child: const _AddChannelSheet()),
                    ),
                  ),
                ],
              ),
              InsetGroup(
                header: 'Contacts (${contacts.length})',
                footer: contacts.isEmpty
                    ? 'Aucun contact : la radio les ajoute quand elle entend leur annonce.'
                    : 'Appuie sur un contact pour lui écrire en privé.',
                children: [
                  for (final c in contacts)
                    InsetRow(
                      key: Key('mc-contact-${c.shortId}'),
                      leading: Avatar(label: _initial(c.name), seed: c.publicKey.first, size: 36),
                      title: c.name,
                      subtitle: [
                        McAdvType.label(c.type),
                        c.pathLength < 0 ? 'route inconnue' : (c.pathLength == 0 ? 'direct' : '${c.pathLength} relais'),
                        if (c.hasPosition) 'position connue',
                      ].join(' · '),
                      onTap: c.type == McAdvType.chat
                          ? () => openMeshCoreChat(Navigator.of(context), mc, McMessage.directKey(c.id))
                          : null,
                    ),
                  InsetRow(
                    key: const Key('mc-refresh-contacts'),
                    icon: Icons.refresh_rounded,
                    iconColor: const Color(0xFF8E8E93),
                    title: 'Actualiser',
                    onTap: () => _run(context, mc.refreshContacts),
                  ),
                ],
              ),
              InsetGroup(
                children: [
                  InsetRow(
                    key: const Key('mc-disconnect'),
                    icon: Icons.link_off_rounded,
                    title: 'Déconnecter',
                    destructive: true,
                    chevron: false,
                    onTap: () async {
                      await mc.disconnect();
                      if (context.mounted) Navigator.of(context).maybePop();
                    },
                  ),
                  InsetRow(
                    key: const Key('mc-forget'),
                    icon: Icons.delete_outline_rounded,
                    title: 'Oublier cette radio',
                    subtitle: 'Les messages restent sur le téléphone.',
                    destructive: true,
                    chevron: false,
                    onTap: () async {
                      await mc.forget();
                      if (context.mounted) Navigator.of(context).maybePop();
                    },
                  ),
                ],
              ),
            ],
          ]),
        ],
      ),
    );
  }
}

class _AddChannelSheet extends StatefulWidget {
  const _AddChannelSheet();

  @override
  State<_AddChannelSheet> createState() => _AddChannelSheetState();
}

class _AddChannelSheetState extends State<_AddChannelSheet> {
  final _name = TextEditingController();
  final _key = TextEditingController();
  bool _private = false;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final mc = context.read<MeshCoreController>();
    var name = _name.text.trim();
    if (!_private && name.isNotEmpty && !name.startsWith('#')) name = '#$name';
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await mc.addChannel(name, secretHex: _private ? _key.text : null);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Ajouter un canal MeshCore', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text)),
              const SizedBox(height: 12),
              Segmented(
                segments: const [
                  (Key('mc-channel-kind-hashtag'), Icons.tag_rounded, 'Hashtag'),
                  (Key('mc-channel-kind-private'), Icons.lock_rounded, 'Privé'),
                ],
                index: _private ? 1 : 0,
                onChanged: (i) => setState(() => _private = i == 1),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('mc-channel-name'),
                controller: _name,
                maxLength: 31,
                decoration: InputDecoration(labelText: 'Nom', hintText: _private ? 'Équipe' : '#douala'),
              ),
              if (_private)
                TextField(
                  key: const Key('mc-channel-secret'),
                  controller: _key,
                  decoration: const InputDecoration(
                    labelText: 'Clé partagée (32 caractères hexadécimaux)',
                    helperText: 'Laisse vide pour créer un canal avec une nouvelle clé.',
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_error!, key: const Key('mc-channel-error'), style: const TextStyle(color: UpTokens.danger)),
                ),
              const SizedBox(height: 16),
              FilledButton(
                key: const Key('mc-channel-save'),
                onPressed: _busy ? null : _add,
                child: Text(_busy ? 'Ajout…' : 'Ajouter à la radio'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
