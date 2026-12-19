import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../phone_mesh/phone_mesh.dart';
import '../phone_mesh/phone_mesh_controller.dart';
import 'activate.dart';
import 'design/widgets.dart';
import 'format.dart';
import 'phone_chat_screen.dart';
import 'theme.dart';

/// The public room with the phones around, then every private
/// conversation.
class ConversationsScreen extends StatefulWidget {
  const ConversationsScreen({super.key});

  @override
  State<ConversationsScreen> createState() => _ConversationsScreenState();
}

class _ConversationsScreenState extends State<ConversationsScreen> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final phones = context.watch<PhoneMeshController>();
    final q = _query.trim().toLowerCase();
    final all = phones.conversations;
    final list = q.isEmpty
        ? all
        : [for (final c in all) if (c.name.toLowerCase().contains(q) || c.last.preview.toLowerCase().contains(q)) c];
    return UpPage(
      title: 'Messages',
      bottom: all.isEmpty ? null : SearchField(hint: 'Rechercher', onChanged: (v) => setState(() => _query = v)),
      slivers: [
        SliverList.list(children: [
          if (q.isEmpty) _PhonesTile(phones: phones),
          for (final c in list) _PhonesTile(phones: phones, conversation: c),
          if (q.isNotEmpty && list.isEmpty)
            const EmptyState(icon: Icons.search_rounded, title: 'Aucun résultat', message: 'Essaie un autre mot.'),
          if (q.isEmpty && !phones.running && !phones.starting && all.isEmpty && phones.messages.isEmpty)
            EmptyState(
              icon: Icons.bluetooth_connected_rounded,
              title: 'Discute sans Internet',
              message: 'Les téléphones proches se parlent en Bluetooth, sur le même Wi‑Fi ou par un point d’accès, '
                  'et se relaient les messages. Tous doivent avoir UpChat.',
              action: FilledButton.icon(
                key: const Key('phone-mesh-start'),
                onPressed: () => activatePhones(context, phones),
                icon: const Icon(Icons.power_settings_new_rounded),
                label: const Text('Activer'),
              ),
            ),
        ]),
      ],
    );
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


/// Pinned first row: the chat with the phones around;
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
          ? '${last.mine ? 'Moi' : last.nickname} : ${last.preview}'
          : phones.running
              ? (n == 0 ? 'Recherche de téléphones…' : '$n téléphone${n > 1 ? 's' : ''} à portée')
              : 'Salon public des téléphones proches';
    } else {
      last = c.last;
      title = c.name;
      unread = c.unread;
      live = phones.running && phones.inRange(c.peer);
      preview = '${c.last.mine ? 'Moi : ' : ''}${c.last.preview}';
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
