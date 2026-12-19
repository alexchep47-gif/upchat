import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/voice.dart';
import '../phone_mesh/phone_mesh.dart';
import '../phone_mesh/phone_mesh_controller.dart';
import '../platform/permissions.dart';
import 'activate.dart';
import 'call_screen.dart';
import 'chat_extras.dart';
import 'design/wallpapers.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'format.dart';
import 'settings_screen.dart' show renamePhone;
import 'theme.dart';

/// Chat with the phones around (Bluetooth, same Wi‑Fi or hotspot), without
/// the Internet: text and voice messages. The public room, or with [peer] a private conversation
/// encrypted end to end.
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
  final _recorder = VoiceRecorder();

  @override
  void initState() {
    super.initState();
    _phones = context.read<PhoneMeshController>();
    final peer = widget.peer;
    if (peer == null) {
      _phones.viewing = true;
    } else {
      _phones.viewingPeer = peer;
    }
    // After this frame: marking read notifies the screens being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (peer == null) {
        _phones.markRead();
      } else {
        _phones.markPrivateRead(peer);
      }
    });
    _phones.load();
    _text.addListener(() => setState(() {}));
    _recorder.addListener(_onRecorder);
    _recorder.onLimit = (r) => _sendVoice(r);
  }

  void _onRecorder() {
    if (mounted) setState(() {});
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
    _recorder.removeListener(_onRecorder);
    _recorder.dispose();
    super.dispose();
  }

  Future<void> _start() => activatePhones(context, _phones);

  Future<void> _record() async {
    if (!await Permissions.microphone(context)) return;
    try {
      await _recorder.start();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Micro indisponible.')));
      }
    }
  }

  Future<void> _stopAndSend() async => _sendVoice(await _recorder.stop());

  Future<void> _sendVoice(Recording? r) async {
    if (r == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Message vocal trop court.')));
      }
      return;
    }
    try {
      await _phones.sendVoice(r, peer: widget.peer);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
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

  Future<void> _rename() => renamePhone(context, _phones);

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
      builder: (context) => ChangeNotifierProvider.value(
        value: _phones,
        child: _KeysSheet(peer: widget.peer!),
      ),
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
      body: Stack(
        children: [
          const Positioned.fill(child: ChatWallpaper()),
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
                  child: Row(
                    children: [
                      const UpBackButton(label: 'Messages'),
                      if (peer != null)
                        GestureDetector(
                          onTap: () => showPeerSheet(context, p, peer),
                          child: Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: PeerAvatar(phones: p, peer: peer, name: title, size: 34),
                          ),
                        ),
                      Expanded(
                        child: Column(
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (peer != null) ...[Icon(Icons.lock_rounded, size: 14, color: t.textSecondary), const SizedBox(width: 4)],
                                Flexible(
                                  child: Text(
                                    title,
                                    key: const Key('phone-title'),
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: t.text),
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              subtitle,
                              key: const Key('phone-subtitle'),
                              style: TextStyle(fontSize: 13, color: live ? UpTokens.accent : t.textSecondary),
                            ),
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
                      else ...[
                        UpIconButton(
                          key: const Key('phone-call-voice'),
                          icon: Icons.call_rounded,
                          tooltip: 'Appel vocal (même Wi‑Fi)',
                          onTap: () => startCall(context, p, peer, video: false),
                        ),
                        UpIconButton(
                          key: const Key('phone-call-video'),
                          icon: Icons.videocam_rounded,
                          tooltip: 'Appel vidéo (même Wi‑Fi)',
                          onTap: () => startCall(context, p, peer, video: true),
                        ),
                        UpIconButton(
                          key: const Key('phone-keys'),
                          icon: Icons.verified_user_rounded,
                          tooltip: 'Chiffrement',
                          onTap: _showKeys,
                        ),
                      ],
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
                            return _Bubble(
                              message: msgs[i],
                              phones: p,
                              onWrite: (who) => openPhoneChat(Navigator.of(context), p, peer: who),
                            );
                          },
                        ),
                ),
                if (p.running && _recorder.recording)
                  _RecordingBar(recorder: _recorder, onCancel: _recorder.cancel, onSend: _stopAndSend)
                else if (p.running)
                  _PhoneComposer(
                    controller: _text,
                    focus: _focus,
                    onSend: _send,
                    onRecord: _record,
                    onAttach: () => showAttachSheet(context, p, peer: peer),
                    hint: peer == null ? 'Message aux téléphones proches' : 'Message privé à $title',
                  ),
                if (!p.running) SizedBox(height: MediaQuery.paddingOf(context).bottom),
              ],
            ),
          ),
        ],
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
          title: 'Discute sans Internet',
          message:
              'Les téléphones proches se parlent en Bluetooth (environ 30 à 100 m), sur le même Wi‑Fi ou par un '
              'point d’accès, et se relaient les messages jusqu’à 7 téléphones de distance. Tous doivent avoir UpChat.',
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
            child: Text(
              p.error!,
              key: const Key('phone-error'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: UpTheme.danger),
            ),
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
            Text(
              controller.error!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: UpTheme.danger),
            ),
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
  const _Bubble({required this.message, required this.phones, required this.onWrite});
  final PhoneMessage message;
  final PhoneMeshController phones;
  final void Function(String peer) onWrite;

  Future<void> _react(BuildContext context) async {
    final e = await pickReaction(context, message, phones.myId);
    if (e == null) return;
    await phones.react(message, e.isEmpty ? null : e);
  }

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final m = message;
    final bg = m.mine ? t.bubbleMine : t.bubbleOther;
    final fg = m.mine ? t.bubbleMineText : t.bubbleOtherText;
    return Align(
      alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: phones.running ? () => _react(context) : null,
        child: Column(
          crossAxisAlignment: m.mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            ConstrainedBox(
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
                      Text(
                        phones.authorName(m),
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: _colorFor(m.from)),
                      ),
                    if (m.voice != null)
                      _VoiceBody(message: m, phones: phones, color: fg)
                    else if (m.photo != null)
                      PhotoBody(message: m, phones: phones, color: fg)
                    else if (m.contact != null)
                      ContactBody(card: m.contact!, phones: phones, color: fg, onWrite: onWrite)
                    else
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
                          Icon(
                            Icons.done_all_rounded,
                            size: 14,
                            color: m.status == PrivateStatus.read ? UpTokens.accent : fg.withValues(alpha: 0.6),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (m.reactions.isNotEmpty)
              ReactionsRow(message: m, myId: phones.myId, onTap: (e) => phones.react(m, m.reactions[phones.myId] == e ? null : e)),
          ],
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

  static String _groups(String hex) => [for (var i = 0; i < 32 && i < hex.length; i += 4) hex.substring(i, i + 4)].join(' ').toUpperCase();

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
            child: Text(
              'Chiffrement de bout en bout',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text),
            ),
          ),
          InsetGroup(
            footer:
                'Pour être sûr de parler au bon téléphone, comparez vos empreintes de vive voix : '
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
            child: Text(
              'Téléphones proches',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text),
            ),
          ),
          if (peers.isEmpty)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                p.running ? 'Aucun téléphone entendu pour l’instant.' : 'Active UpChat pour voir les téléphones proches.',
                style: TextStyle(color: t.textSecondary),
              ),
            ),
          for (final peer in peers)
            ListTile(
              key: Key('phone-peer-${peer.id}'),
              leading: PeerAvatar(phones: p, peer: peer.id, name: p.peerName(peer.id)),
              title: Text(p.peerName(peer.id)),
              subtitle: Text('${peer.direct ? 'En direct · ${wayLabel(peer.via)}' : 'Par relais'} · vu ${listTime(peer.lastSeen)}'),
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
              InsetRow(icon: Icons.fingerprint_rounded, iconColor: t.textSecondary, title: 'Mon identifiant', value: p.mesh?.myId ?? ''),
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
  const _PhoneComposer({
    required this.controller,
    required this.focus,
    required this.onSend,
    required this.onRecord,
    required this.onAttach,
    required this.hint,
  });
  final TextEditingController controller;
  final FocusNode focus;
  final VoidCallback onSend;
  final VoidCallback onRecord;
  final VoidCallback onAttach;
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
          IconButton(
            key: const Key('phone-attach'),
            tooltip: 'Photo, contact',
            style: IconButton.styleFrom(minimumSize: const Size(42, 46)),
            onPressed: onAttach,
            icon: const Icon(Icons.add_circle_outline_rounded, color: UpTokens.accent, size: 28),
          ),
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
          if (controller.text.trim().isEmpty)
            IconButton(
              key: const Key('phone-record'),
              tooltip: 'Message vocal',
              style: IconButton.styleFrom(
                minimumSize: const Size(46, 46),
                backgroundColor: UpTokens.accent,
                foregroundColor: Colors.white,
                shape: const CircleBorder(),
              ),
              onPressed: onRecord,
              icon: const Icon(Icons.mic_rounded),
            )
          else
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
Future<void> openPhoneChat(NavigatorState nav, PhoneMeshController phones, {String? peer}) => nav.push(
  MaterialPageRoute<void>(
    builder: (_) => ChangeNotifierProvider.value(
      value: phones,
      child: PhoneChatScreen(peer: peer),
    ),
  ),
);

/// While recording a voice message: time, loudness, cancel or send.
class _RecordingBar extends StatelessWidget {
  const _RecordingBar({required this.recorder, required this.onCancel, required this.onSend});
  final VoiceRecorder recorder;
  final VoidCallback onCancel;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    final left = VoiceRecorder.maxDuration - recorder.elapsed;
    return Padding(
      key: const Key('phone-recording'),
      padding: EdgeInsets.fromLTRB(8, 6, 8, math.max(bottom, 8)),
      child: Row(
        children: [
          IconButton(
            key: const Key('phone-record-cancel'),
            tooltip: 'Annuler',
            onPressed: onCancel,
            icon: const Icon(Icons.delete_outline_rounded, color: UpTokens.danger),
          ),
          Expanded(
            child: Lifted(
              child: Glass(
                radius: 22,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                child: Row(
                  children: [
                    const Icon(Icons.fiber_manual_record_rounded, color: UpTokens.danger, size: 14),
                    const SizedBox(width: 8),
                    Text(
                      formatDuration(recorder.elapsed.inMilliseconds),
                      style: TextStyle(fontSize: 16, color: t.text, fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: recorder.level,
                          minHeight: 6,
                          color: UpTokens.accent,
                          backgroundColor: t.separator,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text('${math.max(0, left.inSeconds)} s', style: TextStyle(fontSize: 13, color: t.textSecondary)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            key: const Key('phone-record-send'),
            tooltip: 'Envoyer le message vocal',
            style: IconButton.styleFrom(
              minimumSize: const Size(46, 46),
              backgroundColor: UpTokens.accent,
              foregroundColor: Colors.white,
              shape: const CircleBorder(),
            ),
            onPressed: onSend,
            icon: const Icon(Icons.arrow_upward_rounded),
          ),
        ],
      ),
    );
  }
}

/// A voice message in a bubble: play or stop, progress, length.
class _VoiceBody extends StatelessWidget {
  const _VoiceBody({required this.message, required this.phones, required this.color});
  final PhoneMessage message;
  final PhoneMeshController phones;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final v = message.voice!;
    return ListenableBuilder(
      listenable: VoicePlayer.instance,
      builder: (context, _) {
        final player = VoicePlayer.instance;
        final playing = player.playing == message.id;
        final progress = playing && v.durationMs > 0 ? (player.position.inMilliseconds / v.durationMs).clamp(0.0, 1.0) : 0.0;
        return SizedBox(
          width: 210,
          child: Row(
            children: [
              IconButton(
                key: Key('phone-play-${message.id}'),
                tooltip: playing ? 'Arrêter' : 'Écouter',
                visualDensity: VisualDensity.compact,
                onPressed: () => player.toggle(message.id, () => phones.sound(message.id), v.mime),
                icon: Icon(playing ? Icons.stop_rounded : Icons.play_arrow_rounded, color: color, size: 30),
              ),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 4,
                    color: color,
                    backgroundColor: color.withValues(alpha: 0.25),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formatDuration(playing ? player.position.inMilliseconds : v.durationMs),
                key: Key('phone-voice-${message.id}'),
                style: TextStyle(fontSize: 13, color: color.withValues(alpha: 0.8)),
              ),
            ],
          ),
        );
      },
    );
  }
}
