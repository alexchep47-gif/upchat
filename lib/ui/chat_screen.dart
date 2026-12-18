import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../app/mesh_controller.dart';
import '../mesh/mesh_client.dart';
import '../mesh/models.dart';
import '../mesh/state/message_status.dart';
import 'design/glass.dart';
import 'design/wallpapers.dart';
import 'design/widgets.dart';
import 'format.dart';
import 'node_detail_screen.dart';
import 'sos.dart';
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
  final _focus = FocusNode();
  late final MeshController _mesh;
  bool _sending = false;
  MeshMessage? _replyTo;

  void _startReply(MeshMessage m) {
    HapticFeedback.selectionClick();
    setState(() => _replyTo = m);
    _focus.requestFocus();
  }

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
    _focus.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _input.text;
    final err = MeshClient.validateText(text);
    if (err != null || _sending) return;
    HapticFeedback.lightImpact();
    setState(() => _sending = true);
    try {
      await _mesh.send(widget.conversation, text, replyTo: _replyTo);
      _input.clear();
      if (mounted) setState(() => _replyTo = null);
      if (_scroll.hasClients) {
        _scroll.animateTo(0, duration: UpTokens.medium, curve: UpTokens.ease);
      }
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
    final t = UpTokens.of(context);
    final messages = mesh.thread(widget.conversation).reversed.toList();
    final reactions = mesh.reactions(widget.conversation);
    if (mesh.unread(widget.conversation) > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => mesh.markRead(widget.conversation));
    }
    final direct = ConversationKey.isDirect(widget.conversation);
    final peer = direct ? mesh.client.nodes[ConversationKey.value(widget.conversation)] : null;
    final bytes = utf8.encode(_input.text.trim()).length;
    final tooLong = bytes > maxTextBytes;
    final canSend = mesh.isReady && !_sending && _input.text.trim().isNotEmpty && !tooLong;
    final top = MediaQuery.paddingOf(context).top;
    const headerHeight = 56.0;
    final known = mesh.client.nodes.length;
    final subtitle = direct
        ? (peer?.lastHeardAt != null ? 'entendu ${relativeTime(peer!.lastHeardAt)}' : 'message privé chiffré')
        : '$known nœud${known > 1 ? 's' : ''} connu${known > 1 ? 's' : ''}';

    return Scaffold(
      backgroundColor: t.background,
      resizeToAvoidBottomInset: true,
      body: Stack(
        children: [
          Positioned.fill(child: ChatWallpaper(style: chatBackgrounds[mesh.wallpaper(widget.conversation) % chatBackgrounds.length])),
          Column(
            children: [
              Expanded(
                child: messages.isEmpty
                    ? Center(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(32, top + headerHeight, 32, 0),
                          child: Glass(
                            radius: 18,
                            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                            child: Text(
                              direct
                                  ? 'Écris ton premier message. Il passera de radio en radio jusqu’à ce nœud.'
                                  : 'Tout le monde sur ce canal recevra tes messages.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: t.text, fontSize: 15),
                            ),
                          ),
                        ),
                      )
                    : ListView.builder(
                        key: const Key('chat-list'),
                        controller: _scroll,
                        reverse: true,
                        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: EdgeInsets.fromLTRB(8, 8, 8, top + headerHeight + 8),
                        itemCount: messages.length,
                        itemBuilder: (context, i) {
                          final m = messages[i];
                          final older = i + 1 < messages.length ? messages[i + 1] : null;
                          final newer = i > 0 ? messages[i - 1] : null;
                          final newDay = older == null || !_sameDay(older.time, m.time);
                          final tail = newer == null || !_sameGroup(m, newer);
                          final firstOfGroup = older == null || newDay || !_sameGroup(older, m);
                          return Column(
                            children: [
                              if (newDay) _DayChip(label: dayLabel(m.time)),
                              _SwipeToReply(
                                onReply: () => _startReply(m),
                                child: _Bubble(
                                  message: m,
                                  conversation: widget.conversation,
                                  quote: mesh.messageById(widget.conversation, m.replyId),
                                  reactions: reactions[m.packetId] ?? const {},
                                  showSender: !direct && firstOfGroup,
                                  tail: tail,
                                  spaced: firstOfGroup,
                                  onReply: () => _startReply(m),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
              ),
              if (_replyTo != null)
                _ReplyPreview(
                  message: _replyTo!,
                  author: _replyTo!.outgoing ? 'Toi' : (mesh.client.nodes[_replyTo!.from]?.longName ?? 'Message'),
                  onCancel: () => setState(() => _replyTo = null),
                ),
              _InputBar(
                controller: _input,
                focus: _focus,
                ready: mesh.isReady,
                sending: _sending,
                canSend: canSend,
                bytes: bytes,
                tooLong: tooLong,
                onSend: _send,
              ),
            ],
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Glass(
              radius: 0,
              highlight: false,
              child: Container(
                padding: EdgeInsets.only(top: top),
                height: top + headerHeight,
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.separator, width: 0.5))),
                child: Row(
                  children: [
                    const UpBackButton(),
                    Expanded(
                      child: Semantics(
                        button: true,
                        label: 'Options de la conversation',
                        child: GestureDetector(
                          key: const Key('chat-title'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () => showConversationOptions(context, widget.conversation),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      mesh.conversationTitle(widget.conversation),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: t.text, letterSpacing: -0.3),
                                    ),
                                  ),
                                  if (mesh.isMuted(widget.conversation))
                                    Padding(
                                      padding: const EdgeInsets.only(left: 4),
                                      child: Icon(Icons.notifications_off_rounded, size: 15, color: t.textSecondary),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 1),
                              Text(subtitle, style: TextStyle(fontSize: 13, color: t.textSecondary)),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 10, left: 6),
                      child: Semantics(
                        button: peer != null,
                        label: peer != null ? 'Infos du nœud' : null,
                        child: Pressable(
                          onTap: peer == null
                              ? null
                              : () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(builder: (_) => NodeDetailScreen(nodeNum: peer.num)),
                                  ),
                          child: direct
                              ? Avatar(label: peer?.shortName ?? '?', seed: ConversationKey.value(widget.conversation), size: 38)
                              : Avatar(label: '', seed: widget.conversation.hashCode, size: 38, icon: Icons.tag_rounded),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  /// Consecutive messages from the same sender within 5 minutes share one
  /// tail and one name label.
  static bool _sameGroup(MeshMessage a, MeshMessage b) =>
      a.outgoing == b.outgoing && a.from == b.from && b.time.difference(a.time).inMinutes.abs() < 5 && _sameDay(a.time, b.time);
}

class _InputBar extends StatelessWidget {
  const _InputBar({
    required this.controller,
    required this.focus,
    required this.ready,
    required this.sending,
    required this.canSend,
    required this.bytes,
    required this.tooLong,
    required this.onSend,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final bool ready;
  final bool sending;
  final bool canSend;
  final int bytes;
  final bool tooLong;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    final hasText = controller.text.trim().isNotEmpty;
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
                  padding: const EdgeInsets.only(left: 6, right: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        key: const Key('chat-input'),
                        controller: controller,
                        focusNode: focus,
                        minLines: 1,
                        maxLines: 6,
                        textCapitalization: TextCapitalization.sentences,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => canSend ? onSend() : null,
                        style: TextStyle(fontSize: 17, color: t.text),
                        decoration: InputDecoration(
                          hintText: ready ? 'Message' : 'Connecte une radio pour écrire',
                          filled: false,
                          border: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
                        ),
                      ),
                      if (bytes > 150)
                        Padding(
                          padding: const EdgeInsets.only(right: 8, bottom: 6),
                          child: Text(
                            '$bytes/$maxTextBytes',
                            style: TextStyle(fontSize: 12, color: tooLong ? UpTheme.danger : t.textSecondary),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          AnimatedScale(
            scale: hasText ? 1 : 0.86,
            duration: UpTokens.fast,
            curve: UpTokens.ease,
            child: IconButton(
              key: const Key('chat-send'),
              tooltip: 'Envoyer',
              iconSize: 22,
              style: IconButton.styleFrom(
                minimumSize: const Size(46, 46),
                backgroundColor: UpTokens.accent,
                foregroundColor: Colors.white,
                disabledBackgroundColor: t.dark ? t.surfaceElevated : const Color(0xFFC9D3DD),
                disabledForegroundColor: Colors.white70,
                shape: const CircleBorder(),
              ),
              onPressed: canSend ? onSend : null,
              icon: sending
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.arrow_upward_rounded),
            ),
          ),
        ],
      ),
    );
  }
}

class _DayChip extends StatelessWidget {
  const _DayChip({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: t.dark ? Colors.black.withValues(alpha: 0.32) : Colors.black.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.message,
    required this.conversation,
    required this.quote,
    required this.reactions,
    required this.showSender,
    required this.tail,
    required this.spaced,
    required this.onReply,
  });
  final MeshMessage message;
  final String conversation;
  final MeshMessage? quote;
  final Map<String, Set<int>> reactions;
  final bool showSender;
  final bool tail;
  final bool spaced;
  final VoidCallback onReply;

  @override
  Widget build(BuildContext context) {
    final mesh = context.read<MeshController>();
    final t = UpTokens.of(context);
    final m = message;
    final mine = m.outgoing;
    final bg = m.isAlert
        ? Color.alphaBlend(UpTokens.danger.withValues(alpha: 0.16), mine ? t.bubbleMine : t.bubbleOther)
        : mine
            ? t.bubbleMine
            : t.bubbleOther;
    final fg = mine ? t.bubbleMineText : t.bubbleOtherText;
    final metaColor = mine
        ? (t.dark ? const Color(0xFF9CC9F0) : const Color(0xFF3D8CC4))
        : t.textSecondary;
    final sender = mesh.client.nodes[m.from];

    final meta = <String>[];
    if (!mine) {
      if (m.viaInternet) meta.add('via Internet');
      if (m.hops != null && !m.viaInternet) meta.add(m.hops == 0 ? 'direct' : '${m.hops} saut${m.hops! > 1 ? 's' : ''}');
      if (m.snr != null) meta.add('SNR ${m.snr!.toStringAsFixed(1)}');
    }
    meta.add(clock(m.time));

    final maxWidth = math.min(MediaQuery.sizeOf(context).width * 0.78, 460.0);
    return _Appear(
      fresh: DateTime.now().difference(m.time).inSeconds < 3,
      mine: mine,
      child: Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: Padding(
          padding: EdgeInsets.only(top: spaced ? 6 : 1.5, bottom: 1.5, left: mine ? 48 : 0, right: mine ? 0 : 48),
          child: GestureDetector(
            onLongPress: () {
              HapticFeedback.mediumImpact();
              _actions(context, mesh);
            },
            child: CustomPaint(
              key: Key('msg-${m.key}'),
              painter: _BubblePainter(color: bg, mine: mine, tail: tail, dark: t.dark),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(mine ? 12 : 18, 7, mine ? 18 : 12, 7),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showSender && !mine)
                        GestureDetector(
                          onTap: () => _openSender(context),
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 2),
                            child: Text(
                              sender?.longName ?? nodeIdFromNumSafe(m.from),
                              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: _nameColor(m.from)),
                            ),
                          ),
                        ),
                      if (m.isAlert)
                        const Padding(
                          padding: EdgeInsets.only(bottom: 2),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.sos_rounded, color: UpTokens.danger, size: 20),
                            SizedBox(width: 4),
                            Text('Alerte', style: TextStyle(color: UpTokens.danger, fontWeight: FontWeight.w700, fontSize: 14)),
                          ]),
                        ),
                      if (quote != null)
                        _QuoteBox(
                          author: quote!.outgoing ? 'Toi' : (mesh.client.nodes[quote!.from]?.longName ?? 'Message'),
                          text: quote!.display,
                          color: quote!.outgoing ? UpTokens.accent : _nameColor(quote!.from),
                          textColor: fg,
                        ),
                      Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.end,
                        spacing: 8,
                        children: [
                          Text(m.display, style: TextStyle(color: fg, fontSize: 16.5, height: 1.3, letterSpacing: -0.2)),
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(meta.join(' · '), style: TextStyle(color: metaColor, fontSize: 12)),
                                if (mine) ...[const SizedBox(width: 3), _StatusIcon(message: m, color: metaColor)],
                              ],
                            ),
                          ),
                        ],
                      ),
                      if (mine && m.status == MessageStatus.failed && m.error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(m.error!, style: const TextStyle(color: UpTokens.danger, fontSize: 12.5)),
                        ),
                      if (reactions.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 5),
                          child: Wrap(
                            spacing: 4,
                            runSpacing: 4,
                            children: [
                              for (final e in reactions.entries)
                                _ReactionChip(
                                  emoji: e.key,
                                  count: e.value.length,
                                  mine: e.value.contains(mesh.myNum),
                                  onMyBubble: m.outgoing,
                                  onTap: () => mesh.react(conversation, m, e.key),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static Color _nameColor(int seed) {
    const colors = [Color(0xFF2A9EF1), Color(0xFF6C5CE7), Color(0xFFE8505B), Color(0xFFE08A1E), Color(0xFF3B83D6), Color(0xFFD9468C), Color(0xFF4A5FD6)];
    return colors[seed.abs() % colors.length];
  }

  static String nodeIdFromNumSafe(int n) => '!${n.toRadixString(16).padLeft(8, '0')}';

  void _openSender(BuildContext context) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => NodeDetailScreen(nodeNum: message.from)));
  }

  void _actions(BuildContext context, MeshController mesh) {
    final t = UpTokens.of(context);
    final canAct = mesh.isReady && message.status != MessageStatus.failed;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      showDragHandle: false,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (canAct)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Glass(
                    radius: 30,
                    tint: t.surfaceElevated.withValues(alpha: 0.94),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        for (final e in quickReactions)
                          Pressable(
                            key: Key('react-$e'),
                            onTap: () {
                              Navigator.pop(c);
                              HapticFeedback.lightImpact();
                              mesh.react(conversation, message, e).catchError((Object err) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$err')));
                                }
                                return null;
                              });
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(6),
                              child: Text(e, style: const TextStyle(fontSize: 28)),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              Glass(
                radius: 18,
                tint: t.surfaceElevated.withValues(alpha: 0.94),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (canAct)
                      InsetRow(
                        key: const Key('action-reply'),
                        icon: Icons.reply_rounded,
                        title: 'Répondre',
                        chevron: false,
                        onTap: () {
                          Navigator.pop(c);
                          onReply();
                        },
                      ),
                    InsetRow(
                      icon: Icons.copy_rounded,
                      title: 'Copier',
                      chevron: false,
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: message.display));
                        Navigator.pop(c);
                      },
                    ),
                    InsetRow(
                      key: const Key('action-details'),
                      icon: Icons.info_outline_rounded,
                      title: 'Détails de l’envoi',
                      chevron: false,
                      onTap: () {
                        Navigator.pop(c);
                        showMessageDetails(context, message);
                      },
                    ),
                    if (message.status == MessageStatus.failed && mesh.isReady)
                      InsetRow(
                        icon: Icons.refresh_rounded,
                        title: 'Renvoyer',
                        chevron: false,
                        onTap: () {
                          Navigator.pop(c);
                          mesh.retry(message);
                        },
                      ),
                    if (!message.outgoing) ...[
                      InsetRow(
                        icon: Icons.person_rounded,
                        title: 'Profil de l’expéditeur',
                        chevron: false,
                        onTap: () {
                          Navigator.pop(c);
                          _openSender(context);
                        },
                      ),
                      if (!message.isDirect)
                        InsetRow(
                          icon: Icons.lock_rounded,
                          title: 'Répondre en privé',
                          chevron: false,
                          onTap: () {
                            Navigator.pop(c);
                            Navigator.of(context).push(MaterialPageRoute<void>(
                              builder: (_) => ChatScreen(conversation: ConversationKey.direct(message.from)),
                            ));
                          },
                        ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniBubble extends StatelessWidget {
  const _MiniBubble({required this.color, required this.width});
  final Color color;
  final double width;

  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: 12,
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(6)),
      );
}

/// Reactions offered on a long press.
const quickReactions = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

class _ReactionChip extends StatelessWidget {
  const _ReactionChip({required this.emoji, required this.count, required this.mine, required this.onMyBubble, required this.onTap});
  final String emoji;
  final int count;
  final bool mine;
  final bool onMyBubble;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final base = onMyBubble ? (t.dark ? Colors.white : UpTokens.accentDeep) : UpTokens.accent;
    return Pressable(
      onTap: mine ? null : onTap,
      child: AnimatedContainer(
        duration: UpTokens.fast,
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: base.withValues(alpha: mine ? 0.28 : 0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          count > 1 ? '$emoji $count' : emoji,
          style: TextStyle(fontSize: 14, color: onMyBubble ? t.bubbleMineText : t.bubbleOtherText),
        ),
      ),
    );
  }
}

class _QuoteBox extends StatelessWidget {
  const _QuoteBox({required this.author, required this.text, required this.color, required this.textColor});
  final String author;
  final String text;
  final Color color;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 4, top: 2),
      padding: const EdgeInsets.fromLTRB(8, 3, 8, 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border(left: BorderSide(color: color, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(author, style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 13.5)),
          Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: textColor.withValues(alpha: 0.85), fontSize: 14)),
        ],
      ),
    );
  }
}

/// The message being answered, above the input field.
class _ReplyPreview extends StatelessWidget {
  const _ReplyPreview({required this.message, required this.author, required this.onCancel});
  final MeshMessage message;
  final String author;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Padding(
      key: const Key('reply-preview'),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
      child: Glass(
        radius: 16,
        padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
        child: Row(
          children: [
            const Icon(Icons.reply_rounded, color: UpTokens.accent, size: 22),
            const SizedBox(width: 10),
            Container(width: 2.5, height: 34, color: UpTokens.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Réponse à $author', style: const TextStyle(color: UpTokens.accent, fontWeight: FontWeight.w600, fontSize: 14)),
                  Text(message.display, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: t.textSecondary, fontSize: 14)),
                ],
              ),
            ),
            IconButton(
              key: const Key('reply-cancel'),
              tooltip: 'Annuler la réponse',
              onPressed: onCancel,
              icon: Icon(Icons.close_rounded, color: t.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

/// Drag a bubble towards the left to answer it, as in most messengers.
class _SwipeToReply extends StatefulWidget {
  const _SwipeToReply({required this.child, required this.onReply});
  final Widget child;
  final VoidCallback onReply;

  @override
  State<_SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<_SwipeToReply> with SingleTickerProviderStateMixin {
  static const _trigger = 64.0;
  late final AnimationController _back = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
  double _dx = 0;
  bool _armed = false;

  @override
  void initState() {
    super.initState();
    _back.addListener(() => setState(() => _dx = _dx * (1 - _back.value)));
  }

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final progress = (-_dx / _trigger).clamp(0.0, 1.0);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (_) => _back.stop(),
      onHorizontalDragUpdate: (d) {
        setState(() => _dx = (_dx + d.delta.dx).clamp(-_trigger * 1.4, 0));
        final armed = -_dx >= _trigger;
        if (armed && !_armed) HapticFeedback.selectionClick();
        _armed = armed;
      },
      onHorizontalDragEnd: (_) {
        if (_armed) widget.onReply();
        _armed = false;
        _back.forward(from: 0);
      },
      child: Stack(
        alignment: Alignment.centerRight,
        children: [
          if (progress > 0)
            Positioned(
              right: 6,
              child: Opacity(
                opacity: progress,
                child: Transform.scale(
                  scale: 0.6 + 0.4 * progress,
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.22), shape: BoxShape.circle),
                    child: const Icon(Icons.reply_rounded, color: Colors.white, size: 20),
                  ),
                ),
              ),
            ),
          Transform.translate(offset: Offset(_dx, 0), child: widget.child),
        ],
      ),
    );
  }
}

/// Where a message stands, step by step, with what the radios reported.
void showMessageDetails(BuildContext context, MeshMessage m) {
  final mesh = context.read<MeshController>();
  final t = UpTokens.of(context);
  final steps = <(String, String, bool)>[];
  if (m.outgoing) {
    final s = m.status;
    final reached = {
      MessageStatus.queued: 0,
      MessageStatus.sent: 1,
      MessageStatus.relayed: 2,
      MessageStatus.delivered: 3,
      MessageStatus.failed: -1,
      MessageStatus.received: 0,
    }[s]!;
    steps
      ..add(('En file', 'Le message attend son tour dans l’app.', true))
      ..add(('Accepté par ta radio', 'Ta radio l’a pris en charge pour l’émettre.', reached >= 1))
      ..add((
        m.isDirect ? 'Relayé' : 'Entendu sur le maillage',
        m.isDirect
            ? 'Une autre radio l’a répété en direction du destinataire.'
            : 'Une radio voisine l’a répété : c’est la meilleure preuve possible pour un canal.',
        reached >= 2,
      ));
    if (m.isDirect) steps.add(('Reçu par le destinataire', 'Sa radio a confirmé la réception.', reached >= 3));
  }
  final facts = <(String, String)>[
    ('Heure', '${dayLabel(m.time)} · ${clock(m.time)}'),
    if (!m.outgoing) ('Expéditeur', mesh.client.nodes[m.from]?.longName ?? _Bubble.nodeIdFromNumSafe(m.from)),
    if (!m.outgoing && m.viaInternet) ('Trajet', 'Arrivé par Internet, puis par radio'),
    if (!m.outgoing && m.hops != null && !m.viaInternet) ('Trajet', m.hops == 0 ? 'Reçu en direct' : '${m.hops} répétition${m.hops! > 1 ? 's' : ''} par d’autres radios'),
    if (m.snr != null) ('Signal (SNR)', '${m.snr!.toStringAsFixed(1)} dB'),
    if (m.rssi != null) ('Puissance (RSSI)', '${m.rssi} dBm'),
    ('Chiffrement', m.isDirect ? 'Privé, chiffré pour ce nœud' : 'Clé de « ${mesh.channelTitle(m.channel)} »'),
  ];
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Glass(
          key: const Key('message-details'),
          radius: 20,
          tint: t.surfaceElevated.withValues(alpha: 0.96),
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Détails', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text)),
              const SizedBox(height: 4),
              Text(m.display, maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(color: t.textSecondary, fontSize: 15)),
              if (steps.isNotEmpty) ...[
                const SizedBox(height: 14),
                for (var i = 0; i < steps.length; i++)
                  _Step(title: steps[i].$1, text: steps[i].$2, done: steps[i].$3, last: i == steps.length - 1),
              ],
              if (m.status == MessageStatus.failed)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('Échec : ${m.error ?? 'inconnu'}', style: const TextStyle(color: UpTokens.danger, fontSize: 15)),
                ),
              const SizedBox(height: 10),
              for (final f in facts)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      SizedBox(width: 130, child: Text(f.$1, style: TextStyle(color: t.textSecondary, fontSize: 15))),
                      Expanded(child: Text(f.$2, style: TextStyle(color: t.text, fontSize: 15))),
                    ],
                  ),
                ),
              const SizedBox(height: 6),
              Text(
                'Un message de canal n’a pas d’accusé de réception : personne ne confirme l’avoir lu.',
                style: TextStyle(color: t.textSecondary, fontSize: 12.5),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _Step extends StatelessWidget {
  const _Step({required this.title, required this.text, required this.done, required this.last});
  final String title;
  final String text;
  final bool done;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final c = done ? UpTokens.accent : t.separator;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            children: [
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(color: done ? c : Colors.transparent, shape: BoxShape.circle, border: Border.all(color: c, width: 2)),
                child: done ? const Icon(Icons.check_rounded, size: 14, color: Colors.white) : null,
              ),
              if (!last) Expanded(child: Container(width: 2, color: c)),
            ],
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(color: done ? t.text : t.textSecondary, fontWeight: FontWeight.w600, fontSize: 15.5)),
                  Text(text, style: TextStyle(color: t.textSecondary, fontSize: 13.5)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Mute, background, export and info for one conversation.
Future<void> showConversationOptions(BuildContext context, String key) {
  final mesh = context.read<MeshController>();
  final t = UpTokens.of(context);
  final direct = ConversationKey.isDirect(key);
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: ListenableBuilder(
          listenable: mesh,
          builder: (c, _) => Glass(
            key: const Key('conversation-options'),
            radius: 20,
            tint: t.surfaceElevated.withValues(alpha: 0.96),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Text(mesh.conversationTitle(key), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text)),
                ),
                InsetRow(
                  key: const Key('option-mute'),
                  icon: mesh.isMuted(key) ? Icons.notifications_off_rounded : Icons.notifications_rounded,
                  iconColor: const Color(0xFFE8505B),
                  title: 'Sourdine',
                  subtitle: 'Pas de notification ; les non-lus restent comptés.',
                  chevron: false,
                  trailing: Switch.adaptive(value: mesh.isMuted(key), onChanged: (v) => mesh.setMuted(key, v)),
                  onTap: () => mesh.setMuted(key, !mesh.isMuted(key)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text('FOND DE DISCUSSION', style: TextStyle(fontSize: 13, color: t.textSecondary, letterSpacing: 0.2)),
                  ),
                ),
                SizedBox(
                  height: 108,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: chatBackgrounds.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 10),
                    itemBuilder: (c, i) {
                      final selected = mesh.wallpaper(key) % chatBackgrounds.length == i;
                      return Pressable(
                        key: Key('wallpaper-$i'),
                        onTap: () => mesh.setWallpaper(key, i),
                        child: Column(
                          children: [
                            AnimatedContainer(
                              duration: UpTokens.fast,
                              width: 60,
                              height: 80,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: selected ? UpTokens.accent : t.separator, width: selected ? 2.5 : 1),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Stack(
                                  children: [
                                    Positioned.fill(child: ChatWallpaper(style: chatBackgrounds[i])),
                                    Positioned(
                                      left: 6,
                                      top: 16,
                                      child: _MiniBubble(color: t.bubbleOther, width: 32),
                                    ),
                                    Positioned(
                                      right: 6,
                                      top: 36,
                                      child: _MiniBubble(color: t.bubbleMine, width: 26),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(chatBackgrounds[i].name, style: TextStyle(fontSize: 12, color: selected ? UpTokens.accent : t.textSecondary)),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                InsetRow(
                  icon: Icons.format_paint_rounded,
                  iconColor: const Color(0xFF6C5CE7),
                  title: 'Utiliser ce fond partout',
                  chevron: false,
                  onTap: () => mesh.setWallpaper(key, mesh.wallpaper(key), everywhere: true),
                ),
                InsetRow(
                  key: const Key('option-checkin'),
                  icon: Icons.schedule_send_rounded,
                  iconColor: const Color(0xFF34C759),
                  title: 'Check-in automatique',
                  subtitle: mesh.checkInConversation == key || mesh.checkInConversation == null
                      ? checkInSummary(mesh)
                      : 'Actif dans « ${mesh.conversationTitle(mesh.checkInConversation!)} »',
                  onTap: () {
                    Navigator.pop(c);
                    showCheckInPicker(context, key);
                  },
                ),
                InsetRow(
                  key: const Key('option-sos'),
                  icon: Icons.sos_rounded,
                  iconColor: UpTokens.danger,
                  title: 'Envoyer un SOS',
                  subtitle: 'Appel à l’aide avec ta position.',
                  destructive: true,
                  chevron: false,
                  onTap: !mesh.isReady
                      ? null
                      : () {
                          Navigator.pop(c);
                          confirmAndSendSos(context, key);
                        },
                ),
                InsetRow(
                  key: const Key('option-export'),
                  icon: Icons.ios_share_rounded,
                  iconColor: UpTokens.accent,
                  title: 'Exporter la discussion',
                  subtitle: 'En texte, vers l’app de ton choix.',
                  chevron: false,
                  onTap: () {
                    Navigator.pop(c);
                    SharePlus.instance.share(ShareParams(
                      text: mesh.exportConversation(key),
                      subject: 'UpChat · ${mesh.conversationTitle(key)}',
                    ));
                  },
                ),
                if (direct)
                  InsetRow(
                    icon: Icons.person_rounded,
                    iconColor: const Color(0xFF8E8E93),
                    title: 'Profil du nœud',
                    onTap: () {
                      Navigator.pop(c);
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => NodeDetailScreen(nodeNum: ConversationKey.value(key))),
                      );
                    },
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// New bubbles pop in from their side with a short spring.
class _Appear extends StatefulWidget {
  const _Appear({required this.child, required this.fresh, required this.mine});
  final Widget child;
  final bool fresh;
  final bool mine;

  @override
  State<_Appear> createState() => _AppearState();
}

class _AppearState extends State<_Appear> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 320), value: widget.fresh ? 0 : 1);

  @override
  void initState() {
    super.initState();
    if (widget.fresh) _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Same widget structure whether fresh or not: switching it would rebuild
    // the bubble (and drop a touch in progress) when it stops being fresh.
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) _c.value = 1;
    final curve = CurvedAnimation(parent: _c, curve: Curves.easeOutBack);
    return AnimatedBuilder(
      animation: curve,
      builder: (context, child) => Opacity(
        opacity: _c.value,
        child: Transform.scale(
          scale: 0.85 + 0.15 * curve.value,
          alignment: widget.mine ? Alignment.bottomRight : Alignment.bottomLeft,
          child: child,
        ),
      ),
      child: widget.child,
    );
  }
}

/// Rounded bubble with a small curled tail on the last message of a group.
class _BubblePainter extends CustomPainter {
  _BubblePainter({required this.color, required this.mine, required this.tail, required this.dark});
  final Color color;
  final bool mine;
  final bool tail;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    const r = 18.0;
    const tailW = 6.0;
    final left = mine ? 0.0 : tailW;
    final right = mine ? size.width - tailW : size.width;
    final body = RRect.fromLTRBAndCorners(
      left,
      0,
      right,
      size.height,
      topLeft: const Radius.circular(r),
      topRight: const Radius.circular(r),
      bottomLeft: Radius.circular(!mine && tail ? 6 : r),
      bottomRight: Radius.circular(mine && tail ? 6 : r),
    );
    var path = Path()..addRRect(body);
    if (tail) {
      // Curled tail at the bottom corner, merging into the bubble.
      final h = size.height;
      final t = Path();
      if (mine) {
        t
          ..moveTo(right, h - 16)
          ..cubicTo(right, h - 5, right + 2, h - 1, right + tailW, h)
          ..cubicTo(right - 2, h + 0.5, right - 8, h, right - 14, h)
          ..lineTo(right - 14, h - 16)
          ..close();
      } else {
        t
          ..moveTo(left, h - 16)
          ..cubicTo(left, h - 5, left - 2, h - 1, left - tailW, h)
          ..cubicTo(left + 2, h + 0.5, left + 8, h, left + 14, h)
          ..lineTo(left + 14, h - 16)
          ..close();
      }
      path = Path.combine(PathOperation.union, path, t);
    }
    canvas.drawShadow(path, Colors.black.withValues(alpha: dark ? 0.5 : 0.25), 0.6, false);
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_BubblePainter old) =>
      old.color != color || old.mine != mine || old.tail != tail || old.dark != dark;
}

/// Chat background: a soft two-tone gradient with a faint pattern of
/// radio waves and mesh dots, drawn once.
class ChatWallpaper extends StatelessWidget {
  const ChatWallpaper({super.key, this.style = const ChatBackground('Ondes')});
  final ChatBackground style;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: style.colors(t)),
        ),
        child: style.pattern ? CustomPaint(painter: _PatternPainter(dark: t.dark), size: Size.infinite) : const SizedBox.expand(),
      ),
    );
  }
}

class _PatternPainter extends CustomPainter {
  _PatternPainter({required this.dark});
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..color = (dark ? Colors.white : const Color(0xFF1B4F7A)).withValues(alpha: dark ? 0.045 : 0.07)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    final dot = Paint()..color = ink.color;
    const cell = 96.0;
    final rnd = math.Random(7);
    for (var y = -cell / 2; y < size.height + cell; y += cell) {
      for (var x = -cell / 2; x < size.width + cell; x += cell) {
        final cx = x + rnd.nextDouble() * 40;
        final cy = y + rnd.nextDouble() * 40;
        switch (rnd.nextInt(3)) {
          case 0: // radio waves
            for (var k = 1; k <= 3; k++) {
              canvas.drawArc(Rect.fromCircle(center: Offset(cx, cy), radius: 5.0 * k), -2.4, 1.6, false, ink);
            }
            canvas.drawCircle(Offset(cx, cy), 1.8, dot);
          case 1: // three mesh nodes
            final a = Offset(cx, cy);
            final b = Offset(cx + 16, cy + 6);
            final c = Offset(cx + 6, cy + 18);
            canvas
              ..drawLine(a, b, ink)
              ..drawLine(b, c, ink)
              ..drawLine(c, a, ink);
            for (final p in [a, b, c]) {
              canvas.drawCircle(p, 2.4, dot);
            }
          default: // small antenna
            canvas
              ..drawLine(Offset(cx, cy), Offset(cx, cy + 16), ink)
              ..drawLine(Offset(cx - 6, cy + 16), Offset(cx + 6, cy + 16), ink)
              ..drawCircle(Offset(cx, cy), 2, dot);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_PatternPainter old) => old.dark != dark;
}

class _StatusIcon extends StatelessWidget {
  const _StatusIcon({required this.message, required this.color});
  final MeshMessage message;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final (IconData icon, String label, Color c) = switch (message.status) {
      MessageStatus.queued => (Icons.schedule_rounded, 'En attente', color),
      MessageStatus.sent => (Icons.done_rounded, 'Envoyé à la radio', color),
      MessageStatus.relayed => (Icons.done_all_rounded, 'Relayé par le maillage', color),
      MessageStatus.delivered => (Icons.done_all_rounded, 'Reçu par le destinataire', UpTokens.accent),
      MessageStatus.failed => (Icons.error_outline_rounded, 'Échec', UpTokens.danger),
      MessageStatus.received => (Icons.done_rounded, 'Reçu', color),
    };
    return Semantics(
      label: label,
      child: Tooltip(message: label, child: Icon(icon, size: 16, color: c, key: Key('status-${message.status.name}'))),
    );
  }
}
