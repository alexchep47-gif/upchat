import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../phone_mesh/phone_mesh.dart';
import '../phone_mesh/phone_mesh_controller.dart';
import 'activate.dart';
import 'design/widgets.dart';
import 'format.dart';
import 'phone_chat_screen.dart';
import 'theme.dart';

/// The phones around: in range now, then those met before.
class PeersScreen extends StatelessWidget {
  const PeersScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.watch<PhoneMeshController>();
    final active = p.peers;
    final activeIds = {for (final x in active) x.id};
    final others = [for (final x in p.knownPeers) if (!activeIds.contains(x.id)) x];
    final me = p.mesh?.myPosition;
    return UpPage(
      title: 'Proches',
      slivers: [
        SliverList.list(children: [
          if (!p.running)
            EmptyState(
              icon: Icons.people_alt_rounded,
              title: 'UpChat est éteint',
              message: 'Active-le pour trouver les téléphones proches en Bluetooth, sur le même Wi‑Fi ou le même point d’accès.',
              action: FilledButton.icon(
                key: const Key('peers-start'),
                onPressed: p.starting ? null : () => activatePhones(context, p),
                icon: const Icon(Icons.power_settings_new_rounded),
                label: Text(p.starting ? 'Activation…' : 'Activer'),
              ),
            )
          else if (active.isEmpty)
            const EmptyState(
              icon: Icons.radar_rounded,
              title: 'Recherche de téléphones…',
              message: 'Les autres téléphones doivent avoir UpChat ouvert ou actif en arrière-plan, '
                  'à quelques dizaines de mètres ou sur le même Wi‑Fi.',
            ),
          if (active.isNotEmpty)
            InsetGroup(
              header: 'À portée',
              footer: 'Touche un téléphone pour lui écrire en privé, chiffré de bout en bout.',
              children: [for (final x in active) _PeerRow(p: p, peer: x, me: me, live: true)],
            ),
          if (others.isNotEmpty)
            InsetGroup(
              header: 'Déjà croisés',
              footer: 'Tu peux leur écrire : le message leur parviendra quand un téléphone les croisera.',
              children: [for (final x in others) _PeerRow(p: p, peer: x, me: me, live: false)],
            ),
        ]),
      ],
    );
  }
}

class _PeerRow extends StatelessWidget {
  const _PeerRow({required this.p, required this.peer, required this.me, required this.live});
  final PhoneMeshController p;
  final MeshPeer peer;
  final PeerPosition? me;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final pos = peer.position;
    final parts = [
      if (live) peer.direct ? 'En direct · ${wayLabel(peer.via)}' : 'Par relais',
      if (!live) 'Vu ${relativeTime(peer.lastSeen)}',
      if (pos != null && me != null) distanceLabel(haversine(me!.latitude, me!.longitude, pos.latitude, pos.longitude)),
    ];
    return InsetRow(
      key: Key('phone-peer-${peer.id}'),
      title: peer.nickname,
      subtitle: parts.join(' · '),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if ((p.privateUnread[peer.id] ?? 0) > 0) CountPill(p.privateUnread[peer.id]!),
          const SizedBox(width: 6),
          Icon(Icons.lock_outline_rounded, size: 18, color: t.textSecondary),
        ],
      ),
      leading: Stack(
        clipBehavior: Clip.none,
        children: [
          Avatar(label: peer.nickname.isEmpty ? '?' : peer.nickname.substring(0, 1).toUpperCase(), seed: peer.id.hashCode, size: 36),
          if (live)
            Positioned(
              right: -1,
              bottom: -1,
              child: Container(
                width: 11,
                height: 11,
                decoration: BoxDecoration(
                  color: const Color(0xFF30A46C),
                  shape: BoxShape.circle,
                  border: Border.all(color: t.surface, width: 2),
                ),
              ),
            ),
        ],
      ),
      onTap: () => openPhoneChat(Navigator.of(context), p, peer: peer.id),
    );
  }
}
