import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/mesh_client.dart';
import '../mesh/models.dart';
import '../mesh/state/message_status.dart';
import 'format.dart';
import 'node_detail_screen.dart';
import 'theme.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.conversation});
  final String conversation;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  late final MeshController _mesh;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _mesh = context.read<MeshController>();
    _mesh.openConversation = widget.conversation;
    WidgetsBinding.instance.addPostFrameCallback((_) => _mesh.markRead(widget.conversation));
    _input.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    if (_mesh.openConversation == widget.conversation) _mesh.openConversation = null;
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _input.text;
    final err = MeshClient.validateText(text);
    if (err != null || _sending) return;
    setState(() => _sending = true);
    try {
      await _mesh.send(widget.conversation, text);
      _input.clear();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final messages = mesh.thread(widget.conversation).reversed.toList();
    if (mesh.unread(widget.conversation) > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => mesh.markRead(widget.conversation));
    }
    final direct = ConversationKey.isDirect(widget.conversation);
    final peer = direct ? mesh.client.nodes[ConversationKey.value(widget.conversation)] : null;
    final bytes = utf8.encode(_input.text.trim()).length;
    final tooLong = bytes > maxTextBytes;
    final canSend = mesh.isReady && !_sending && _input.text.trim().isNotEmpty && !tooLong;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(mesh.conversationTitle(widget.conversation), maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(
              direct
                  ? 'Message privé · chiffré pour ce nœud'
                  : 'Canal · ${mesh.client.nodes.length} nœud${mesh.client.nodes.length > 1 ? 's' : ''} connu${mesh.client.nodes.length > 1 ? 's' : ''}',
              style: const TextStyle(fontSize: 12, color: Colors.white70, fontWeight: FontWeight.w400),
            ),
          ],
        ),
        actions: [
          if (peer != null)
            IconButton(
              tooltip: 'Infos du nœud',
              icon: const Icon(Icons.info_outline),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => NodeDetailScreen(nodeNum: peer.num)),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        direct
                            ? 'Écris ton premier message. Il passera de radio en radio jusqu’à ce nœud.'
                            : 'Tout le monde sur ce canal recevra tes messages.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView.builder(
                    key: const Key('chat-list'),
                    controller: _scroll,
                    reverse: true,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                    itemCount: messages.length,
                    itemBuilder: (context, i) => _Bubble(message: messages[i], showSender: !direct),
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('chat-input'),
                      controller: _input,
                      minLines: 1,
                      maxLines: 5,
                      textCapitalization: TextCapitalization.sentences,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => canSend ? _send() : null,
                      decoration: InputDecoration(
                        hintText: mesh.isReady ? 'Message' : 'Connecte une radio pour écrire',
                        counterText: bytes > 150 ? '$bytes/$maxTextBytes' : null,
                        counterStyle: TextStyle(color: tooLong ? UpTheme.danger : null),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    key: const Key('chat-send'),
                    tooltip: 'Envoyer',
                    iconSize: 22,
                    style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
                    onPressed: canSend ? _send : null,
                    icon: _sending
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send_rounded),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, required this.showSender});
  final MeshMessage message;
  final bool showSender;

  @override
  Widget build(BuildContext context) {
    final mesh = context.read<MeshController>();
    final m = message;
    final mine = m.outgoing;
    final scheme = Theme.of(context).colorScheme;
    final bg = mine ? scheme.primary : scheme.surfaceContainerHighest;
    final fg = mine ? scheme.onPrimary : scheme.onSurface;
    final sender = mesh.client.nodes[m.from];

    final meta = <String>[clock(m.time)];
    if (!mine) {
      if (m.hops != null) meta.add(m.hops == 0 ? 'direct' : '${m.hops} saut${m.hops! > 1 ? 's' : ''}');
      if (m.snr != null) meta.add('SNR ${m.snr!.toStringAsFixed(1)}');
    }

    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: () => _actions(context, mesh),
        child: Container(
          key: Key('msg-${m.key}'),
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.8),
          margin: const EdgeInsets.symmetric(vertical: 3),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18),
              topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(mine ? 18 : 4),
              bottomRight: Radius.circular(mine ? 4 : 18),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showSender && !mine)
                Text(
                  sender?.longName ?? nodeIdFromNumSafe(m.from),
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: scheme.primary),
                ),
              SelectableText(m.text, style: TextStyle(color: fg, fontSize: 16)),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(meta.join(' · '), style: TextStyle(color: fg.withValues(alpha: 0.7), fontSize: 11)),
                  if (mine) ...[const SizedBox(width: 4), _StatusIcon(message: m, color: fg)],
                ],
              ),
              if (mine && m.status == MessageStatus.failed && m.error != null)
                Text(m.error!, style: TextStyle(color: fg, fontSize: 11, fontStyle: FontStyle.italic)),
            ],
          ),
        ),
      ),
    );
  }

  static String nodeIdFromNumSafe(int n) => '!${n.toRadixString(16).padLeft(8, '0')}';

  void _actions(BuildContext context, MeshController mesh) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text('Copier'),
              onTap: () {
                Clipboard.setData(ClipboardData(text: message.text));
                Navigator.pop(c);
              },
            ),
            if (message.status == MessageStatus.failed)
              ListTile(
                leading: const Icon(Icons.refresh),
                title: const Text('Renvoyer'),
                enabled: mesh.isReady,
                onTap: () {
                  Navigator.pop(c);
                  mesh.retry(message);
                },
              ),
            if (!message.outgoing && !message.isDirect)
              ListTile(
                leading: const Icon(Icons.lock_outline),
                title: const Text('Répondre en privé'),
                onTap: () {
                  Navigator.pop(c);
                  Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => ChatScreen(conversation: ConversationKey.direct(message.from)),
                  ));
                },
              ),
          ],
        ),
      ),
    );
  }
}

class _StatusIcon extends StatelessWidget {
  const _StatusIcon({required this.message, required this.color});
  final MeshMessage message;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final (IconData icon, String label, Color c) = switch (message.status) {
      MessageStatus.queued => (Icons.schedule, 'En attente', color),
      MessageStatus.sent => (Icons.check, 'Envoyé à la radio', color),
      MessageStatus.relayed => (Icons.done_all, 'Relayé par le maillage', color.withValues(alpha: 0.75)),
      MessageStatus.delivered => (Icons.done_all, 'Reçu par le destinataire', const Color(0xFF9BE7B4)),
      MessageStatus.failed => (Icons.error_outline, 'Échec', const Color(0xFFFFC4C4)),
      MessageStatus.received => (Icons.check, 'Reçu', color),
    };
    return Semantics(
      label: label,
      child: Tooltip(message: label, child: Icon(icon, size: 15, color: c, key: Key('status-${message.status.name}'))),
    );
  }
}
