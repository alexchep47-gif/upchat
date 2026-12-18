import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/models.dart';
import '../mesh/state/message_status.dart';
import '../meshcore/meshcore_controller.dart';
import '../phone_mesh/phone_mesh.dart';
import '../phone_mesh/phone_mesh_controller.dart';
import 'chat_screen.dart';
import 'meshcore_screens.dart';
import 'phone_chat_screen.dart';
import 'design/widgets.dart';
import 'format.dart';
import 'theme.dart';

class ConversationsScreen extends StatefulWidget {
  const ConversationsScreen({super.key});

  @override
  State<ConversationsScreen> createState() => _ConversationsScreenState();
}

class _ConversationsScreenState extends State<ConversationsScreen> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final q = _query.trim().toLowerCase();
    final all = mesh.conversations();
    final list = q.isEmpty
        ? all
        : all.where((c) => c.title.toLowerCase().contains(q) || (c.last?.text.toLowerCase().contains(q) ?? false)).toList();
    return UpPage(
      title: 'Messages',
      bottom: all.isEmpty ? null : SearchField(hint: 'Rechercher', onChanged: (v) => setState(() => _query = v)),
      slivers: [
        if (q.isEmpty && PhoneMeshController.instance != null)
          SliverToBoxAdapter(
            child: ListenableBuilder(
              listenable: PhoneMeshController.instance!,
              builder: (context, _) {
                final phones = PhoneMeshController.instance!;
                return Column(children: [
                  _PhonesTile(phones: phones),
                  for (final c in phones.conversations) _PhonesTile(phones: phones, conversation: c),
                ]);
              },
            ),
          ),
        if (q.isEmpty && MeshCoreController.instance != null)
          SliverToBoxAdapter(child: MeshCoreConversationTiles(controller: MeshCoreController.instance!)),
        if (all.isEmpty && !(MeshCoreController.instance?.hasHistory ?? false))
          SliverToBoxAdapter(
            child: EmptyState(
              icon: Icons.cell_tower_rounded,
              title: mesh.isReady ? 'Aucun canal actif sur ta radio' : 'Discute sans réseau mobile',
              message: mesh.isReady
                  ? 'Ajoute un canal dans l’onglet Radio.'
                  : 'Relie une radio LoRa dans l’onglet Radio : tes messages voyagent de radio en radio, sur plusieurs kilomètres, sans Internet.',
            ),
          )
        else if (list.isEmpty && q.isNotEmpty)
          const SliverToBoxAdapter(
            child: EmptyState(icon: Icons.search_rounded, title: 'Aucun résultat', message: 'Essaie un autre mot.'),
          )
        else
          SliverList.builder(
            itemCount: list.length,
            itemBuilder: (context, i) => _ConversationTile(summary: list[i], last: i == list.length - 1),
          ),
      ],
    );
  }
}

class _ConversationTile extends StatelessWidget {
  const _ConversationTile({required this.summary, required this.last});
  final ConversationSummary summary;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final mesh = context.read<MeshController>();
    final t = UpTokens.of(context);
    final c = summary;
    final direct = ConversationKey.isDirect(c.key);
    final node = direct ? mesh.client.nodes[ConversationKey.value(c.key)] : null;
    final lastMsg = c.last;
    final preview = lastMsg == null
        ? (direct ? 'Message privé' : 'Canal partagé · aucun message')
        : lastMsg.isReaction
            ? 'a réagi ${lastMsg.text}'
            : lastMsg.isAlert
                ? '🆘 ${lastMsg.display}'
                : lastMsg.text;
    final muted = mesh.isMuted(c.key);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('conv-${c.key}'),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ChatScreen(conversation: c.key))),
        onLongPress: () {
          HapticFeedback.mediumImpact();
          showConversationOptions(context, c.key);
        },
        child: Padding(
          padding: const EdgeInsets.only(left: 12),
          child: Row(
            children: [
              direct
                  ? Avatar(label: node?.shortName ?? '?', seed: ConversationKey.value(c.key), size: 56)
                  : Avatar(label: '', seed: c.key.hashCode, size: 56, icon: Icons.tag_rounded),
              const SizedBox(width: 12),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(0, 10, 14, 10),
                  decoration: BoxDecoration(
                    border: last ? null : Border(bottom: BorderSide(color: t.separator, width: 0.5)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (direct) Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(Icons.lock_rounded, size: 14, color: t.textSecondary),
                          ),
                          Expanded(
                            child: Text(c.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: t.text, letterSpacing: -0.3)),
                          ),
                          if (muted)
                            Padding(
                              padding: const EdgeInsets.only(left: 4, right: 2),
                              child: Icon(Icons.notifications_off_rounded, key: Key('muted-${c.key}'), size: 15, color: t.textSecondary),
                            ),
                          if (lastMsg != null) ...[
                            if (lastMsg.outgoing) _Ticks(status: lastMsg.status),
                            const SizedBox(width: 4),
                            Text(listTime(lastMsg.time),
                                style: TextStyle(fontSize: 14, color: c.unread > 0 ? UpTokens.accent : t.textSecondary)),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text.rich(
                              TextSpan(children: [
                                if (lastMsg != null && lastMsg.outgoing)
                                  TextSpan(text: 'Moi : ', style: TextStyle(color: t.text)),
                                if (lastMsg != null && !lastMsg.outgoing && !direct)
                                  TextSpan(
                                    text: '${mesh.client.nodes[lastMsg.from]?.shortName ?? '?'} : ',
                                    style: TextStyle(color: t.text),
                                  ),
                                TextSpan(text: preview),
                              ]),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 15, color: t.textSecondary, height: 1.3),
                            ),
                          ),
                          if (c.unread > 0) Padding(
                            padding: const EdgeInsets.only(left: 8, top: 4),
                            child: CountPill(c.unread, muted: muted),
                          ),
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

class _Ticks extends StatelessWidget {
  const _Ticks({required this.status});
  final MessageStatus status;

  @override
  Widget build(BuildContext context) {
    final (IconData icon, Color color) = switch (status) {
      MessageStatus.queued => (Icons.schedule_rounded, UpTokens.of(context).textSecondary),
      MessageStatus.failed => (Icons.error_outline_rounded, UpTokens.danger),
      MessageStatus.relayed || MessageStatus.delivered => (Icons.done_all_rounded, UpTokens.accent),
      _ => (Icons.done_rounded, UpTokens.accent),
    };
    return Icon(icon, size: 17, color: color);
  }
}

/// Rounded search field, iOS style.
class SearchField extends StatelessWidget {
  const SearchField({super.key, required this.hint, required this.onChanged});
  final String hint;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return SizedBox(
      height: 40,
      child: TextField(
        onChanged: onChanged,
        textInputAction: TextInputAction.search,
        style: TextStyle(fontSize: 17, color: t.text),
        decoration: InputDecoration(
          hintText: hint,
          isDense: true,
          contentPadding: EdgeInsets.zero,
          fillColor: t.dark ? t.surfaceElevated : const Color(0x1F767680),
          prefixIcon: Icon(Icons.search_rounded, color: t.textSecondary, size: 20),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(11), borderSide: BorderSide.none),
        ),
      ),
    );
  }
}


/// Pinned first row: the chat with the phones around (no radio needed);
/// with [conversation], a private conversation with one of them.
class _PhonesTile extends StatelessWidget {
  const _PhonesTile({required this.phones, this.conversation});
  final PhoneMeshController phones;
  final PhoneConversation? conversation;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final c = conversation;
    final PhoneMessage? last;
    final String title;
    final String preview;
    final int unread;
    final bool live;
    if (c == null) {
      last = phones.messages.lastOrNull;
      final n = phones.peers.length;
      title = 'Téléphones proches';
      unread = phones.publicUnread;
      live = phones.running;
      preview = last != null
          ? '${last.mine ? 'Moi' : last.nickname} : ${last.text}'
          : phones.running
              ? (n == 0 ? 'Recherche de téléphones…' : '$n téléphone${n > 1 ? 's' : ''} à portée')
              : 'Sans radio ni Internet, en Bluetooth';
    } else {
      last = c.last;
      title = c.name;
      unread = c.unread;
      live = phones.running && phones.inRange(c.peer);
      preview = '${c.last.mine ? 'Moi : ' : ''}${c.last.text}';
    }
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key(c == null ? 'conv-phones' : 'conv-phone-${c.peer}'),
        onTap: () => openPhoneChat(Navigator.of(context), phones, peer: c?.peer),
        child: Padding(
          padding: const EdgeInsets.only(left: 12),
          child: Row(
            children: [
              c == null
                  ? const Avatar(label: '', seed: 7, size: 56, icon: Icons.phonelink_ring_rounded)
                  : Avatar(label: c.name.isEmpty ? '?' : c.name.substring(0, 1).toUpperCase(), seed: c.peer.hashCode, size: 56),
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
                          if (c != null) ...[
                            Icon(Icons.lock_rounded, size: 14, color: t.textSecondary),
                            const SizedBox(width: 4),
                          ],
                          Expanded(
                            child: Text(title,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: t.text, letterSpacing: -0.3)),
                          ),
                          if (live)
                            Container(
                              width: 8,
                              height: 8,
                              margin: const EdgeInsets.only(right: 6),
                              decoration: const BoxDecoration(color: Color(0xFF30A46C), shape: BoxShape.circle),
                            ),
                          if (last != null)
                            Text(listTime(last.time),
                                style: TextStyle(fontSize: 14, color: unread > 0 ? UpTokens.accent : t.textSecondary)),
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
                          if (unread > 0) CountPill(unread),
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
