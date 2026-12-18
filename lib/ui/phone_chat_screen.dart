import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../phone_mesh/phone_mesh.dart';
import '../phone_mesh/phone_mesh_controller.dart';
import '../platform/permissions.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'format.dart';
import 'theme.dart';

/// Chat with the phones around, over Bluetooth, without a radio or the
/// Internet. The public room, or with [peer] a private conversation
/// encrypted end to end (both compatible with bitchat).
class PhoneChatScreen extends StatefulWidget {
  const PhoneChatScreen({super.key, this.peer});

  /// The other phone's id, for a private conversation.
  final String? peer;

  @override
  State<PhoneChatScreen> createState() => _PhoneChatScreenState();
}

class _PhoneChatScreenState extends State<PhoneChatScreen> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  late final PhoneMeshController _phones;

  @override
  void initState() {
    super.initState();
    _phones = context.read<PhoneMeshController>();
    final peer = widget.peer;
    if (peer == null) {
      _phones.viewing = true;
      _phones.markRead();
    } else {
      _phones.viewingPeer = peer;
      _phones.markPrivateRead(peer);
    }
    _phones.load();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    if (widget.peer == null) {
      _phones.viewing = false;
    } else if (_phones.viewingPeer == widget.peer) {
      _phones.viewingPeer = null;
    }
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    if (!await Permissions.bluetooth(context, phones: true)) return;
    await _phones.start();
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    _text.clear();
    try {
      if (widget.peer != null) {
        await _phones.sendPrivate(widget.peer!, text);
      } else {
        await _phones.send(text);
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _rename() async {
    final c = TextEditingController(text: _phones.nickname);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Ton nom pour les téléphones proches'),
        content: TextField(
          key: const Key('phone-name-input'),
          controller: c,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(hintText: 'Pseudo'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
          TextButton(key: const Key('phone-name-save'), onPressed: () => Navigator.pop(context, c.text), child: const Text('Enregistrer')),
        ],
      ),
    );
    if (name != null && name.trim().isNotEmpty) await _phones.rename(name);
  }

  void _showPeers() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => ChangeNotifierProvider.value(value: _phones, child: const _PeersSheet()),
    );
  }

  void _showKeys() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => ChangeNotifierProvider.value(value: _phones, child: _KeysSheet(peer: widget.peer!)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<PhoneMeshController>();
    final t = UpTokens.of(context);
    final peers = p.peers;
    final peer = widget.peer;
    final String title;
    final String subtitle;
    final bool live;
    if (peer != null) {
      title = p.peerName(peer);
      live = p.running && p.inRange(peer);
      subtitle = !p.running
          ? 'Désactivé'
          : live
              ? 'À portée · chiffré de bout en bout'
              : 'Hors de portée · envoi à son retour';
    } else {
      title = 'Téléphones proches';
      live = p.running && peers.isNotEmpty;
      subtitle = !p.running
          ? 'Désactivé'
          : peers.isEmpty
              ? 'Recherche de téléphones…'
              : '${peers.length} téléphone${peers.length > 1 ? 's' : ''} · ${p.directLinks} en direct';
    }
    final msgs = (peer == null ? p.messages : p.thread(peer)).reversed.toList();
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
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (peer != null) ...[
                              Icon(Icons.lock_rounded, size: 14, color: t.textSecondary),
                              const SizedBox(width: 4),
                            ],
                            Flexible(
                              child: Text(title,
                                  key: const Key('phone-title'),
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: t.text)),
                            ),
                          ],
                        ),
                        Text(subtitle,
                            key: const Key('phone-subtitle'),
                            style: TextStyle(fontSize: 13, color: live ? UpTokens.accent : t.textSecondary)),
                      ],
                    ),
                  ),
                  if (peer == null)
                    UpIconButton(
                      key: const Key('phone-peers'),
                      icon: Icons.people_alt_rounded,
                      tooltip: 'Téléphones proches',
                      onTap: _showPeers,
                    )
                  else
                    UpIconButton(
                      key: const Key('phone-keys'),
                      icon: Icons.verified_user_rounded,
                      tooltip: 'Chiffrement',
                      onTap: _showKeys,
                    ),
                ],
              ),
            ),
            Expanded(
              child: peer == null && !p.running && p.messages.isEmpty
                  ? _Intro(controller: p, onStart: _start, onRename: _rename)
                  : ListView.builder(
                      key: const Key('phone-messages'),
                      reverse: true,
                      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                      itemCount: msgs.length + 1 + (p.running ? 0 : 1),
                      itemBuilder: (context, i) {
                        if (i == msgs.length) {
                          return peer == null ? const SizedBox.shrink() : _PrivateNote(name: title);
                        }
                        if (i == msgs.length + 1) return _OffBanner(controller: p, onStart: _start);
                        return _Bubble(message: msgs[i]);
                      },
                    ),
            ),
            if (p.running)
              _PhoneComposer(
                controller: _text,
                focus: _focus,
                onSend: _send,
                hint: peer == null ? 'Message aux téléphones proches' : 'Message privé à $title',
              ),
            if (!p.running) SizedBox(height: MediaQuery.paddingOf(context).bottom),
          ],
        ),
      ),
    );
  }
}

class _Intro extends StatelessWidget {
  const _Intro({required this.controller, required this.onStart, required this.onRename});
  final PhoneMeshController controller;
  final VoidCallback onStart;
  final VoidCallback onRename;

  @override
  Widget build(BuildContext context) {
    final p = controller;
    return ListView(
      children: [
        EmptyState(
          icon: Icons.bluetooth_connected_rounded,
          title: 'Discute sans radio ni Internet',
          message: 'Les téléphones proches (environ 30 à 100 m) se parlent en Bluetooth et se relaient les messages, '
              'jusqu’à 7 téléphones de distance. Compatible avec l’application bitchat.',
          action: FilledButton.icon(
            key: const Key('phone-mesh-start'),
            onPressed: p.starting ? null : onStart,
            icon: const Icon(Icons.power_settings_new_rounded),
            label: Text(p.starting ? 'Activation…' : 'Activer'),
          ),
        ),
        if (p.error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
            child: Text(p.error!, key: const Key('phone-error'), textAlign: TextAlign.center, style: const TextStyle(color: UpTheme.danger)),
          ),
        InsetGroup(
          footer: 'Les messages de ce salon sont publics : tous les téléphones à portée peuvent les lire.',
          children: [
            InsetRow(
              key: const Key('phone-name'),
              icon: Icons.badge_rounded,
              iconColor: UpTokens.accent,
              title: 'Mon nom',
              value: p.nickname,
              onTap: onRename,
            ),
          ],
        ),
      ],
    );
  }
}

class _OffBanner extends StatelessWidget {
  const _OffBanner({required this.controller, required this.onStart});
  final PhoneMeshController controller;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        children: [
          if (controller.error != null)
            Text(controller.error!, textAlign: TextAlign.center, style: const TextStyle(color: UpTheme.danger)),
          TextButton.icon(
            key: const Key('phone-mesh-start'),
            onPressed: controller.starting ? null : onStart,
            icon: const Icon(Icons.power_settings_new_rounded),
            label: const Text('Réactiver pour écrire et recevoir'),
          ),
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message});
  final PhoneMessage message;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final m = message;
    final bg = m.mine ? t.bubbleMine : t.bubbleOther;
    final fg = m.mine ? t.bubbleMineText : t.bubbleOtherText;
    return Align(
      alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
        child: Container(
          key: Key('phone-msg-${m.id}'),
          margin: const EdgeInsets.symmetric(vertical: 3),
          padding: const EdgeInsets.fromLTRB(12, 7, 12, 7),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(18)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!m.mine && !m.isPrivate)
                Text(m.nickname,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: _colorFor(m.from))),
              Text(m.text, style: TextStyle(fontSize: 16.5, color: fg, height: 1.25)),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    [
                      listTime(m.time),
                      if (!m.mine && m.hops > 0) 'via ${m.hops} téléphone${m.hops > 1 ? 's' : ''}',
                      if (m.mine && m.isPrivate) _statusLabel(m.status),
                    ].join(' · '),
                    key: m.isPrivate && m.mine ? Key('phone-status-${m.id}') : null,
                    style: TextStyle(fontSize: 11.5, color: fg.withValues(alpha: 0.6)),
                  ),
                  if (m.mine && m.isPrivate && m.status >= PrivateStatus.delivered) ...[
                    const SizedBox(width: 3),
                    Icon(Icons.done_all_rounded,
                        size: 14, color: m.status == PrivateStatus.read ? UpTokens.accent : fg.withValues(alpha: 0.6)),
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

String _statusLabel(int status) => switch (status) {
      PrivateStatus.sending => 'en attente',
      PrivateStatus.sent => 'envoyé',
      PrivateStatus.delivered => 'reçu',
      _ => 'lu',
    };

/// Top of a private conversation: who can read it.
class _PrivateNote extends StatelessWidget {
  const _PrivateNote({required this.name});
  final String name;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
      child: Column(
        children: [
          Icon(Icons.lock_rounded, color: t.textSecondary, size: 20),
          const SizedBox(height: 6),
          Text(
            'Messages chiffrés de bout en bout : seuls toi et $name pouvez les lire. '
            'Les téléphones qui les relaient ne voient rien.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: t.textSecondary, height: 1.3),
          ),
        ],
      ),
    );
  }
}

/// The keys of a private conversation, to check in person that nobody
/// sits in between.
class _KeysSheet extends StatelessWidget {
  const _KeysSheet({required this.peer});
  final String peer;

  static String _groups(String hex) =>
      [for (var i = 0; i < 32 && i < hex.length; i += 4) hex.substring(i, i + 4)].join(' ').toUpperCase();

  @override
  Widget build(BuildContext context) {
    final p = context.watch<PhoneMeshController>();
    final t = UpTokens.of(context);
    final theirs = p.fingerprint(peer);
    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Chiffrement de bout en bout', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text)),
          ),
          InsetGroup(
            footer: 'Pour être sûr de parler au bon téléphone, comparez vos empreintes de vive voix : '
                'chacun doit voir chez l’autre la même suite de caractères.',
            children: [
              InsetRow(
                key: const Key('phone-their-fingerprint'),
                icon: Icons.fingerprint_rounded,
                iconColor: UpTokens.accent,
                title: 'Son empreinte',
                subtitle: theirs == null ? 'Connue après le premier échange' : _groups(theirs),
              ),
              InsetRow(
                icon: Icons.fingerprint_rounded,
                iconColor: t.textSecondary,
                title: 'Mon empreinte',
                subtitle: _groups(p.myFingerprint),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Color _colorFor(String id) {
  const palette = [Color(0xFF2AABEE), Color(0xFFE5484D), Color(0xFF30A46C), Color(0xFFF0A020), Color(0xFF8E4EC6), Color(0xFF12A594)];
  return palette[utf8.encode(id).fold<int>(0, (a, b) => a + b) % palette.length];
}

class _PeersSheet extends StatelessWidget {
  const _PeersSheet();

  @override
  Widget build(BuildContext context) {
    final p = context.watch<PhoneMeshController>();
    final t = UpTokens.of(context);
    final peers = p.peers;
    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Téléphones proches', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text)),
          ),
          if (peers.isEmpty)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                p.running ? 'Aucun téléphone entendu pour l’instant.' : 'Active le salon pour voir les téléphones proches.',
                style: TextStyle(color: t.textSecondary),
              ),
            ),
          for (final peer in peers)
            ListTile(
              key: Key('phone-peer-${peer.id}'),
              leading: Avatar(label: peer.nickname.isEmpty ? '?' : peer.nickname.substring(0, 1), seed: peer.id.hashCode, size: 40),
              title: Text(peer.nickname),
              subtitle: Text('${peer.direct ? 'En direct' : 'Par relais'} · vu ${listTime(peer.lastSeen)}'),
              trailing: const Icon(Icons.lock_outline_rounded, size: 20),
              onTap: () {
                final nav = Navigator.of(context);
                nav.pop();
                openPhoneChat(nav, p, peer: peer.id);
              },
            ),
          if (peers.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 2, 20, 6),
              child: Text('Touche un téléphone pour lui écrire en privé.', style: TextStyle(fontSize: 13, color: t.textSecondary)),
            ),
          InsetGroup(
            children: [
              InsetRow(
                icon: Icons.fingerprint_rounded,
                iconColor: t.textSecondary,
                title: 'Mon identifiant',
                value: p.mesh?.myId ?? '',
              ),
              if (p.running)
                InsetRow(
                  key: const Key('phone-mesh-stop'),
                  icon: Icons.power_settings_new_rounded,
                  iconColor: UpTheme.danger,
                  title: 'Désactiver',
                  destructive: true,
                  onTap: () {
                    Navigator.pop(context);
                    p.stop();
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PhoneComposer extends StatelessWidget {
  const _PhoneComposer({required this.controller, required this.focus, required this.onSend, required this.hint});
  final TextEditingController controller;
  final FocusNode focus;
  final VoidCallback onSend;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    final bytes = utf8.encode(controller.text).length;
    final ok = controller.text.trim().isNotEmpty && bytes <= phoneMessageMaxBytes;
    return Padding(
      padding: EdgeInsets.fromLTRB(8, 6, 8, math.max(bottom, 8)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Lifted(
              child: Glass(
                radius: 22,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: TextField(
                    key: const Key('phone-input'),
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
            key: const Key('phone-send'),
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
    );
  }
}

/// Opens the public room, or the private conversation with [peer].
Future<void> openPhoneChat(NavigatorState nav, PhoneMeshController phones, {String? peer}) => nav.push(MaterialPageRoute<void>(
      builder: (_) => ChangeNotifierProvider.value(value: phones, child: PhoneChatScreen(peer: peer)),
    ));
