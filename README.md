# UpChat

Messagerie **sans Internet ni réseau mobile** pour Android, de téléphone à téléphone :

* **Bluetooth** : les téléphones proches (quelques dizaines de mètres) se trouvent seuls ;
* **même Wi‑Fi** : tous les téléphones connectés au même réseau se trouvent seuls ;
* **point d’accès mobile** : un téléphone partage sa connexion, les autres s’y connectent —
  pas besoin d’Internet, le point d’accès sert seulement de réseau local.

Les téléphones se relaient les messages (jusqu’à 7 téléphones de distance). Aucun serveur,
aucun compte, aucune radio.

## Ce que fait l’app

| Onglet | Fonctions |
| --- | --- |
| **Messages** | Salon public des téléphones proches et conversations privées, messages vocaux, photos, contacts, réactions, appels vocaux et vidéo, statut (en attente, envoyé, reçu, lu), notifications |
| **Proches** | Téléphones à portée (Bluetooth ou Wi‑Fi, en direct ou par relais, distance), téléphones déjà croisés |
| **Carte** | Position des téléphones qui la partagent (OpenStreetMap, zones vues gardées hors‑ligne), points partagés (23 catégories : eau, hôpital, pharmacie, boulangerie, station, abri, danger…), alertes SOS, bouton SOS |
| **Réglages** | Photo de profil, nom, empreinte, numéros d’urgence, invitations, liaisons Bluetooth / Wi‑Fi et point d’accès, adresses saisies à la main, relais chiffré, position, arrière‑plan, apparence, mises à jour |

**Messages vocaux** : enregistrés en AAC mono 16 kHz à 20 kb/s (environ 2,5 Ko par seconde,
15 s au plus), envoyés en fragments sur le maillage ; privés, ils sont chiffrés de bout en bout.

**SOS** : le bouton alerte tous les téléphones (alerte signée, relayée en clair pour aller le
plus loin possible, et remise aux téléphones croisés plus tard), prend une photo, enregistre
10 s de son, joint position et batterie, puis verrouille l’écran après 10 s ; il s’annule à
tout moment. Si aucun téléphone n’est à portée, un SMS part vers les numéros d’urgence choisis.
Avec Internet, l’alerte passe aussi par ntfy.sh aux utilisateurs d’UpChat hors de portée
(contenu public, non chiffré).

**Appels** : vocaux ou vidéo (WebRTC) entre téléphones du même Wi‑Fi ou point d’accès ; la mise
en relation passe par le canal chiffré du maillage, sans serveur.

**Chiffrement** : chaque téléphone a une identité (Ed25519 pour signer, X25519 pour chiffrer).
Les conversations privées utilisent une session Noise XX ; l’empreinte se compare de vive voix.

**Relais chiffré** : un message privé pour un téléphone absent est scellé pour lui seul
(X25519 + ChaCha20‑Poly1305) ; les téléphones qui le croisent le gardent jusqu’à 24 h et le
lui remettent quand ils le rencontrent, sans pouvoir le lire.

**Notifications** : à la réception d’un message (public, privé ou vocal) quand l’écran de la
conversation n’est pas ouvert, et quand une nouvelle version d’UpChat est disponible. Avec
l’option arrière‑plan, UpChat reçoit et relaie même app fermée.

**Mises à jour** : l’app lit la dernière version publiée, télécharge l’APK de l’architecture du
téléphone, vérifie son SHA‑256, puis Android vérifie le paquet, la signature et la version.

Les permissions (Bluetooth, micro, position, notifications) sont demandées au moment où la
fonction sert, avec une explication et une alternative si tu refuses.

L’historique est stocké chiffré (AES, clé dans le Keystore Android).

## Architecture

```
lib/phone_mesh/phone_mesh.dart      maillage : annonces, relais, fragments, vocaux, privés, positions, relais scellé
lib/phone_mesh/ble_transport.dart   liaison Bluetooth LE (Android)
lib/phone_mesh/lan_transport.dart   liaison Wi‑Fi / point d’accès : annonce UDP 47851, liens TCP 47852
lib/phone_mesh/multi_transport.dart Bluetooth et Wi‑Fi en même temps
lib/phone_mesh/noise.dart, sealed.dart, identity.dart   chiffrement
lib/app/                            stockage chiffré, notifications, enregistrement et lecture des vocaux
lib/ui/                             écrans Flutter (clair/sombre, français)
```

## Vérifications (GitHub Actions)

* **checks** : `dart analyze --fatal-infos` et tous les tests : maillage, chiffrement, relais
  scellé, vocaux, positions, liaison Wi‑Fi sur de vrais sockets (découverte, adresse à la main,
  reconnexion), interface.
* **android-e2e** : l’APK tourne sur un émulateur Android 11 ; un autre téléphone (même code
  de maillage) tourne sur la machine de CI. L’app le joint par le réseau de l’émulateur, puis
  échange texte, message vocal AAC réel dans les deux sens (lecture comprise) et message
  privé chiffré, photo, contact, réaction, point de carte, SOS dans les deux sens (photo prise
  par la caméra virtuelle, annulation), appel WebRTC réel et verrouillage de l’écran ;
  captures de l’écran et des notifications.
* **pwa** : l’app web tourne dans un vrai Chromium : installable, puis relancée réseau coupé.
* **Pages** (sur `main`) : publie l’app web et la page d’essai à deux téléphones (`twin.html`).
* **Build Android APK** : APK release signé.

## Limites connues

* Bluetooth : impossible à tester en CI sans téléphones ; la logique est testée, la liaison
  elle‑même se valide sur de vrais téléphones.
* Point d’accès : certains téléphones isolent les appareils connectés à leur point d’accès ;
  l’adresse saisie à la main (Réglages › Adresses) contourne une découverte bloquée, pas
  une isolation complète.
* L’émulateur n’a pas de micro : en CI, le vocal envoyé par l’app est un vrai fichier AAC
  préparé sur la machine ; l’enregistrement au micro se vérifie sur un vrai téléphone.
* SMS d’urgence, appel entre deux vrais téléphones et alerte reçue app fermée : la logique est
  testée, le résultat final se vérifie sur de vrais téléphones (l’émulateur n’a ni carte SIM ni
  second appareil).
