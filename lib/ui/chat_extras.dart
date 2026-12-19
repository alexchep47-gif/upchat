import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../phone_mesh/phone_mesh.dart';
import '../phone_mesh/phone_mesh_controller.dart';
import '../phone_mesh/rich.dart';
import '../platform/safety.dart';
import 'call_screen.dart';
import 'design/widgets.dart';
import 'photo_tools.dart';
import 'theme.dart';

/// A phone's picture, or its initial on a colour.
class PeerAvatar extends StatelessWidget {
  const PeerAvatar({super.key, required this.phones, required this.peer, required this.name, this.size = 40});
  final PhoneMeshController phones;
  final String peer;
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final fallback = Avatar(label: name.isEmpty ? '?' : name.characters.first.toUpperCase(), seed: peer.hashCode, size: size);
    return FutureBuilder<Uint8List?>(
      key: ValueKey('${peer}_${phones.avatarStamp(peer)}'),
      future: phones.avatar(peer),
      builder: (context, snap) {
        final bytes = snap.data;
        if (bytes == null) return fallback;
        return ClipOval(
          child: Image.memory(bytes, width: size, height: size, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => fallback),
        );
      },
    );
  }
}

/// The "+" of the composer: photo, camera, contact.
Future<void> showAttachSheet(BuildContext context, PhoneMeshController phones, {String? peer}) async {
  final messenger = ScaffoldMessenger.of(context);
  final choice = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            key: const Key('attach-gallery'),
            leading: const Icon(Icons.photo_library_rounded, color: UpTokens.accent),
            title: const Text('Photo de la galerie'),
            onTap: () => Navigator.pop(c, 'gallery'),
          ),
          ListTile(
            key: const Key('attach-camera'),
            leading: const Icon(Icons.photo_camera_rounded, color: Color(0xFF34C759)),
            title: const Text('Prendre une photo'),
            onTap: () => Navigator.pop(c, 'camera'),
          ),
          ListTile(
            key: const Key('attach-contact'),
            leading: const Icon(Icons.contact_phone_rounded, color: Color(0xFFF59E2E)),
            title: const Text('Contact du téléphone'),
            onTap: () => Navigator.pop(c, 'contact'),
          ),
          ListTile(
            key: const Key('attach-upchat-contact'),
            leading: const Icon(Icons.person_pin_rounded, color: Color(0xFF6C5CE7)),
            title: const Text('Contact UpChat'),
            subtitle: const Text('Un téléphone UpChat que tu connais'),
            onTap: () => Navigator.pop(c, 'upchat'),
          ),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return;
  try {
    switch (choice) {
      case 'gallery' || 'camera':
        final photo = await pickPhoto(camera: choice == 'camera');
        if (photo == null) return;
        if (!context.mounted) return;
        final caption = await _askCaption(context, photo.jpeg);
        if (caption == null) return;
        await phones.sendPhoto(photo.jpeg, caption: caption, width: photo.width, height: photo.height, peer: peer);
      case 'contact':
        final c = await Safety.pickContact();
        if (c == null) return;
        await phones.sendContact(ContactCard(name: c.name, phone: c.phone.isEmpty ? null : c.phone), peer: peer);
      case 'upchat':
        if (!context.mounted) return;
        final who = await _pickUpChatContact(context, phones, except: peer);
        if (who == null) return;
        await phones.sendContact(ContactCard(name: phones.peerName(who), upchatId: who), peer: peer);
    }
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Envoi impossible : $e')));
  }
}

Future<String?> _askCaption(BuildContext context, Uint8List jpeg) {
  final text = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      contentPadding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: ConstrainedBox(constraints: const BoxConstraints(maxHeight: 300), child: Image.memory(jpeg, fit: BoxFit.contain)),
          ),
          TextField(
            key: const Key('photo-caption'),
            controller: text,
            maxLength: 300,
            decoration: const InputDecoration(hintText: 'Légende (facultatif)'),
          ),
          Text('${(jpeg.length / 1000).toStringAsFixed(0)} ko', style: TextStyle(fontSize: 12, color: UpTokens.of(c).textSecondary)),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annuler')),
        FilledButton(key: const Key('photo-send'), onPressed: () => Navigator.pop(c, text.text), child: const Text('Envoyer')),
      ],
    ),
  );
}

Future<String?> _pickUpChatContact(BuildContext context, PhoneMeshController phones, {String? except}) {
  final known = [for (final p in phones.knownPeers) if (p.id != except && p.signingKey != null) p];
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: known.isEmpty
          ? const Padding(padding: EdgeInsets.all(24), child: Text('Aucun téléphone UpChat connu pour l’instant.'))
          : ListView(
              shrinkWrap: true,
              children: [
                for (final p in known)
                  ListTile(
                    leading: PeerAvatar(phones: phones, peer: p.id, name: phones.peerName(p.id)),
                    title: Text(phones.peerName(p.id)),
                    onTap: () => Navigator.pop(c, p.id),
                  ),
              ],
            ),
    ),
  );
}

/// A photo in a bubble; a tap shows it full screen.
class PhotoBody extends StatelessWidget {
  const PhotoBody({super.key, required this.message, required this.phones, required this.color});
  final PhoneMessage message;
  final PhoneMeshController phones;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FutureBuilder<Uint8List?>(
          future: phones.media(message.id),
          builder: (context, snap) {
            final bytes = snap.data;
            return GestureDetector(
              key: Key('phone-photo-${message.id}'),
              onTap: bytes == null ? null : () => showPhoto(context, bytes),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: bytes == null
                    ? Container(width: 220, height: 160, color: color.withValues(alpha: 0.1), child: Icon(Icons.image_rounded, color: color))
                    : ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 260, maxHeight: 320),
                        child: Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true),
                      ),
              ),
            );
          },
        ),
        if (message.text.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(message.text, style: TextStyle(fontSize: 16, color: color, height: 1.25)),
          ),
      ],
    );
  }
}

void showPhoto(BuildContext context, Uint8List bytes) {
  Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (c) => Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white),
      body: Center(child: InteractiveViewer(maxScale: 5, child: Image.memory(bytes))),
    ),
  ));
}

/// A contact in a bubble: call, SMS, or write on UpChat.
class ContactBody extends StatelessWidget {
  const ContactBody({super.key, required this.card, required this.phones, required this.color, this.onWrite});
  final ContactCard card;
  final PhoneMeshController phones;
  final Color color;
  final void Function(String peer)? onWrite;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 230,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(card.upchatId != null ? Icons.person_pin_rounded : Icons.contact_phone_rounded, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(card.name, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: color)),
                    if (card.phone != null) Text(card.phone!, style: TextStyle(fontSize: 14, color: color.withValues(alpha: 0.8))),
                    if (card.upchatId != null) Text('Sur UpChat', style: TextStyle(fontSize: 13, color: color.withValues(alpha: 0.7))),
                  ],
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 4,
            children: [
              if (card.phone != null) ...[
                TextButton(onPressed: () => Safety.dial(card.phone!), child: const Text('Appeler')),
                TextButton(onPressed: () => Safety.composeSms(card.phone!, ''), child: const Text('SMS')),
              ],
              if (card.upchatId != null && card.upchatId != phones.myId && onWrite != null)
                TextButton(onPressed: () => onWrite!(card.upchatId!), child: const Text('Écrire')),
            ],
          ),
        ],
      ),
    );
  }
}

/// Reactions under a bubble: each emoji with its count.
class ReactionsRow extends StatelessWidget {
  const ReactionsRow({super.key, required this.message, required this.myId, required this.onTap});
  final PhoneMessage message;
  final String myId;
  final void Function(String emoji) onTap;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final counts = <String, int>{};
    for (final e in message.reactions.values) {
      counts[e] = (counts[e] ?? 0) + 1;
    }
    final mine = message.reactions[myId];
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 2),
      child: Wrap(
        spacing: 4,
        children: [
          for (final e in counts.entries)
            GestureDetector(
              key: Key('reaction-${message.id}-${e.key}'),
              onTap: () => onTap(e.key),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: mine == e.key ? UpTokens.accent.withValues(alpha: 0.18) : t.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: mine == e.key ? UpTokens.accent : t.separator),
                ),
                child: Text('${e.key} ${e.value}', style: TextStyle(fontSize: 13, color: t.text)),
              ),
            ),
        ],
      ),
    );
  }
}

/// Long press on a message: react, copy.
Future<String?> pickReaction(BuildContext context, PhoneMessage m, String myId) {
  final mine = m.reactions[myId];
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            for (final e in reactionEmojis)
              InkWell(
                key: Key('react-$e'),
                borderRadius: BorderRadius.circular(24),
                onTap: () => Navigator.pop(c, e == mine ? '' : e),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: e == mine ? UpTokens.accent.withValues(alpha: 0.2) : null,
                  ),
                  child: Text(e, style: const TextStyle(fontSize: 30)),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

/// A contact's card: picture, the name given here, rename, write.
Future<void> showPeerSheet(BuildContext context, PhoneMeshController phones, String peer, {void Function()? onWrite}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (c) => ListenableBuilder(
      listenable: phones,
      builder: (c, _) {
        final t = UpTokens.of(c);
        final name = phones.peerName(peer);
        final own = phones.ownName(peer);
        final known = phones.knownPeers.where((p) => p.id == peer).firstOrNull;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              PeerAvatar(phones: phones, peer: peer, name: name, size: 88),
              const SizedBox(height: 10),
              Text(name, key: const Key('peer-sheet-name'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: t.text)),
              if (own != name) Text('Se nomme « $own »', style: TextStyle(color: t.textSecondary)),
              Text(
                phones.inRange(peer)
                    ? 'À portée${known?.direct == true ? ' · ${wayLabel(known?.via)}' : ' · par relais'}'
                    : 'Hors de portée',
                style: TextStyle(color: t.textSecondary),
              ),
              const SizedBox(height: 8),
              InsetGroup(
                children: [
                  InsetRow(
                    key: const Key('peer-rename'),
                    icon: Icons.edit_rounded,
                    iconColor: UpTokens.accent,
                    title: 'Renommer ce contact',
                    subtitle: 'Seulement sur ce téléphone',
                    onTap: () => renameContact(c, phones, peer),
                  ),
                  InsetRow(
                    key: const Key('peer-call-voice'),
                    icon: Icons.call_rounded,
                    iconColor: const Color(0xFF34C759),
                    title: 'Appel vocal',
                    subtitle: 'Sur le même Wi‑Fi ou point d’accès',
                    onTap: () {
                      Navigator.pop(c);
                      startCall(context, phones, peer, video: false);
                    },
                  ),
                  InsetRow(
                    key: const Key('peer-call-video'),
                    icon: Icons.videocam_rounded,
                    iconColor: const Color(0xFF34C759),
                    title: 'Appel vidéo',
                    subtitle: 'Sur le même Wi‑Fi ou point d’accès',
                    onTap: () {
                      Navigator.pop(c);
                      startCall(context, phones, peer, video: true);
                    },
                  ),
                  if (onWrite != null)
                    InsetRow(
                      icon: Icons.lock_rounded,
                      iconColor: const Color(0xFF34C759),
                      title: 'Message privé',
                      onTap: () {
                        Navigator.pop(c);
                        onWrite();
                      },
                    ),
                ],
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// Asks for the name to give [peer] on this phone.
Future<void> renameContact(BuildContext context, PhoneMeshController phones, String peer) async {
  final c = TextEditingController(text: phones.aliases[peer] ?? '');
  final name = await showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('Renommer le contact'),
      content: TextField(
        key: const Key('peer-rename-input'),
        controller: c,
        autofocus: true,
        maxLength: 40,
        decoration: InputDecoration(hintText: phones.ownName(peer), helperText: 'Vide : son propre nom'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Annuler')),
        FilledButton(key: const Key('peer-rename-save'), onPressed: () => Navigator.pop(d, c.text), child: const Text('Enregistrer')),
      ],
    ),
  );
  if (name != null) await phones.renameContact(peer, name);
}
