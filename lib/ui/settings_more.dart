import 'package:flutter/material.dart';

import '../app/sos.dart';
import '../phone_mesh/phone_mesh_controller.dart';
import '../platform/safety.dart';
import 'chat_extras.dart';
import 'design/wallpapers.dart';
import 'design/widgets.dart';
import 'photo_tools.dart';
import 'theme.dart';

/// This phone's picture: tap to choose or remove it.
class MyAvatarButton extends StatelessWidget {
  const MyAvatarButton({super.key, required this.p, this.size = 52});
  final PhoneMeshController p;
  final double size;

  Future<void> _choose(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('avatar-gallery'),
              leading: const Icon(Icons.photo_library_rounded),
              title: const Text('Choisir une photo'),
              onTap: () => Navigator.pop(c, 'gallery'),
            ),
            ListTile(
              key: const Key('avatar-camera'),
              leading: const Icon(Icons.photo_camera_rounded),
              title: const Text('Prendre une photo'),
              onTap: () => Navigator.pop(c, 'camera'),
            ),
            ListTile(
              key: const Key('avatar-remove'),
              leading: const Icon(Icons.delete_outline_rounded, color: UpTokens.danger),
              title: const Text('Retirer la photo'),
              onTap: () => Navigator.pop(c, 'remove'),
            ),
          ],
        ),
      ),
    );
    if (choice == null) return;
    try {
      if (choice == 'remove') {
        await p.setAvatar(null);
        return;
      }
      final photo = await pickPhoto(camera: choice == 'camera', avatar: true);
      if (photo != null) await p.setAvatar(photo.jpeg);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Photo impossible : $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const Key('my-avatar'),
      onTap: () => _choose(context),
      child: Stack(
        children: [
          PeerAvatar(phones: p, peer: p.myId, name: p.nickname, size: size),
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
              child: const Icon(Icons.photo_camera_rounded, size: 13, color: UpTokens.accent),
            ),
          ),
        ],
      ),
    );
  }
}

/// Background of the conversations: gradients or one's own picture.
class WallpaperGroup extends StatelessWidget {
  const WallpaperGroup({super.key});

  Future<void> _photo(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final picked = await pickWallpaper();
      if (picked != null) await setChatWallpaper(photoWallpaper, photo: picked);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Photo impossible : $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([chatWallpaper, chatWallpaperPhoto]),
      builder: (context, _) => InsetGroup(
        header: 'Fond d’écran des discussions',
        children: [
          SizedBox(
            height: 112,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
              children: [
                for (var i = 0; i < chatBackgrounds.length; i++)
                  _Thumb(
                    key: Key('wallpaper-$i'),
                    selected: chatWallpaper.value == i,
                    label: chatBackgrounds[i].name,
                    onTap: () => setChatWallpaper(i),
                    child: ChatWallpaper(style: chatBackgrounds[i]),
                  ),
                _Thumb(
                  key: const Key('wallpaper-photo'),
                  selected: chatWallpaper.value == photoWallpaper,
                  label: 'Ma photo',
                  onTap: () => _photo(context),
                  child: chatWallpaperPhoto.value != null
                      ? Image.memory(chatWallpaperPhoto.value!, fit: BoxFit.cover)
                      : ColoredBox(color: t.surfaceElevated, child: Icon(Icons.add_photo_alternate_rounded, color: t.textSecondary)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({super.key, required this.selected, required this.label, required this.onTap, required this.child});
  final bool selected;
  final String label;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: GestureDetector(
        onTap: onTap,
        child: Column(
          children: [
            Container(
              width: 56,
              height: 74,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: selected ? UpTokens.accent : t.separator, width: selected ? 2.5 : 1),
              ),
              child: ClipRRect(borderRadius: BorderRadius.circular(10), child: SizedBox.expand(child: child)),
            ),
            const SizedBox(height: 4),
            Text(label, style: TextStyle(fontSize: 12, color: selected ? UpTokens.accent : t.textSecondary)),
          ],
        ),
      ),
    );
  }
}

/// The invitation text: no link, UpChat is not in the stores yet.
const inviteText = 'Rejoins-moi sur UpChat : on peut s’écrire, s’envoyer des vocaux et des photos sans Internet, '
    'par Bluetooth ou Wi‑Fi. L’application n’est pas encore disponible dans les stores : je te l’envoie directement.';

/// Invite friends: send them the app itself, or a text by SMS.
class InviteGroup extends StatelessWidget {
  const InviteGroup({super.key});

  @override
  Widget build(BuildContext context) {
    final messenger = ScaffoldMessenger.of(context);
    return InsetGroup(
      header: 'Inviter',
      footer: 'Tes amis reçoivent l’application elle‑même (Bluetooth, Quick Share, messagerie) : '
          'pas besoin d’Internet ni de store.',
      children: [
        InsetRow(
          key: const Key('invite-share'),
          icon: Icons.ios_share_rounded,
          iconColor: UpTokens.accent,
          title: 'Envoyer UpChat à un ami',
          onTap: () async {
            if (!await Safety.shareApp(inviteText)) {
              messenger.showSnackBar(const SnackBar(content: Text('Partage indisponible sur cet appareil.')));
            }
          },
        ),
        InsetRow(
          key: const Key('invite-contact'),
          icon: Icons.sms_rounded,
          iconColor: const Color(0xFF34C759),
          title: 'Inviter un contact par SMS',
          onTap: () async {
            final c = await Safety.pickContact();
            if (c == null || c.phone.isEmpty) return;
            if (!await Safety.composeSms(c.phone, inviteText)) {
              messenger.showSnackBar(const SnackBar(content: Text('Application SMS introuvable.')));
            }
          },
        ),
      ],
    );
  }
}

/// SOS: emergency numbers, locking, alerts by Internet.
class SosSettingsGroup extends StatelessWidget {
  const SosSettingsGroup({super.key, required this.sos});
  final SosController sos;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: sos,
      builder: (context, _) {
        final t = UpTokens.of(context);
        return InsetGroup(
          header: 'SOS',
          footer: 'Le SOS prévient tous les téléphones UpChat à portée (et plus loin par relais). Si aucun n’est à portée, '
              'il part par SMS à tes numéros d’urgence. Avec Internet, les utilisateurs d’UpChat hors de portée sont aussi prévenus. '
              'L’alerte n’est pas chiffrée : tout le monde peut la lire et la relayer.',
          children: [
            for (final n in sos.numbers)
              InsetRow(
                key: Key('sos-number-$n'),
                icon: Icons.phone_rounded,
                iconColor: UpTokens.danger,
                title: n,
                trailing: IconButton(
                  tooltip: 'Retirer',
                  icon: Icon(Icons.remove_circle_outline_rounded, color: t.textSecondary),
                  onPressed: () => sos.removeNumber(n),
                ),
              ),
            InsetRow(
              key: const Key('sos-number-add'),
              icon: Icons.add_rounded,
              iconColor: UpTokens.danger,
              title: 'Ajouter un numéro d’urgence',
              onTap: () => _addNumber(context),
            ),
            InsetRow(
              key: const Key('sos-lock'),
              icon: Icons.lock_clock_rounded,
              iconColor: const Color(0xFF6C5CE7),
              title: 'Verrouiller après 10 s',
              subtitle: sos.lockAllowed ? 'Autorisé' : 'Touche pour autoriser UpChat à verrouiller l’écran',
              onTap: sos.allowLock,
            ),
            InsetRow(
              key: const Key('sos-internet'),
              icon: Icons.public_rounded,
              iconColor: UpTokens.accent,
              title: 'Alertes par Internet',
              subtitle: 'Envoyer et recevoir les SOS lointains',
              trailing: Switch.adaptive(value: sos.internet, onChanged: sos.setInternet),
            ),
          ],
        );
      },
    );
  }

  Future<void> _addNumber(BuildContext context) async {
    final c = TextEditingController();
    final n = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Numéro d’urgence'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('sos-number-input'),
              controller: c,
              autofocus: true,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(hintText: '+237 6 99 00 00 00'),
            ),
            TextButton.icon(
              onPressed: () async {
                final picked = await Safety.pickContact();
                if (picked != null && picked.phone.isNotEmpty && d.mounted) Navigator.pop(d, picked.phone);
              },
              icon: const Icon(Icons.contacts_rounded),
              label: const Text('Choisir dans les contacts'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Annuler')),
          FilledButton(key: const Key('sos-number-save'), onPressed: () => Navigator.pop(d, c.text), child: const Text('Ajouter')),
        ],
      ),
    );
    if (n != null) await sos.addNumber(n);
  }
}
