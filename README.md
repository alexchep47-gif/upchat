# UpChat

Messagerie **sans Internet ni réseau mobile** pour Android : ton téléphone pilote une
radio LoRa (modules compatibles avec le protocole maillé ouvert Meshtastic : T‑Beam,
Heltec, RAK, T‑Echo…) en Bluetooth ou en Wi‑Fi, et les radios relaient les messages
de proche en proche sur plusieurs kilomètres.

UpChat est une application indépendante : elle parle le protocole ouvert, avec sa
propre interface et sa propre identité. Elle n’est pas affiliée au projet Meshtastic.

## Ce que fait l’app

| Onglet | Fonctions |
| --- | --- |
| **Messages** | Canaux de groupe chiffrés et messages privés, statut de chaque message (en file, envoyé, relayé, reçu, échec + motif), réessai, réponse en privé, notifications |
| **Nœuds** | Toutes les radios entendues : nom, distance, signal (SNR/RSSI), nombre de sauts, batterie, télémétrie, favoris, traceroute |
| **Carte** | Position des radios sur OpenStreetMap, « me localiser » |
| **Radio** | Connexion Bluetooth (toutes les radios proches, y compris déjà appairées) ou Wi‑Fi (recherche automatique sur le réseau : mDNS + balayage, chaque radio confirmée par le protocole ; ou IP à la main), nom de la radio, région/portée LoRa, canaux (créer, clé privée aléatoire, partage par QR code, import par QR ou lien), position fixe depuis le téléphone, thème, effacement des données |

Mises à jour : l’app lit la dernière release GitHub, télécharge l’APK de l’architecture du
téléphone, vérifie son SHA‑256, puis Android vérifie le paquet, la signature et le numéro de
version avant d’installer.

**Version web (PWA)** : la même app s’ouvre dans Chrome ou Edge, s’installe sur l’écran
d’accueil et démarre sans réseau. Elle se connecte à la radio par Web Bluetooth (pas de Wi‑Fi :
un navigateur ne peut pas ouvrir de connexion directe vers une radio du réseau local). Safari et
Firefox n’ont pas Web Bluetooth.

Les permissions (Bluetooth, position, caméra, notifications) sont demandées au moment
où la fonction sert, avec une explication et une alternative si tu refuses.

L’historique est stocké chiffré (AES, clé dans le Keystore Android) et ne quitte jamais
le téléphone autrement que par la radio. Aucun serveur, aucun compte.

## Architecture

```
lib/mesh/proto/        codec protobuf écrit à la main (vérifié octet par octet contre les bindings officiels)
lib/mesh/transport/    liens radio : TCP (trames 0x94C3) ; Bluetooth LE dans lib/platform/ble_link.dart
lib/mesh/state/        machines à états explicites : connexion radio, statut d’un message
lib/mesh/mesh_client.dart  handshake, nœuds, messages, ACK, admin (canaux, config), traceroute, redémarrages
lib/app/               contrôleur (ChangeNotifier), stockage chiffré, notifications
lib/ui/                écrans Flutter (Material 3, clair/sombre, français)
```

## Vérifications (GitHub Actions)

* **checks** : `dart analyze --fatal-infos`, tests du codec, des machines à états et de l’UI.
* **mesh-live** : deux vrais firmwares radio (`meshtasticd`, PHY LoRa simulé par UDP)
  maillés entre eux ; le client UpChat les pilote sans aucun mock (handshake, renommage
  + redémarrage, découverte, messages dans les deux sens, rafale, traceroute, canal
  privé, limites, reconnexion).
* **android-e2e** : l’APK tourne sur un émulateur Android 11 ; le test pilote l’interface
  (connexion Wi‑Fi à la radio A, liste des nœuds, envoi d’un message reçu réellement par
  la radio B, réception de la réponse de B, déconnexion).
* **pwa** : l’app web tourne dans un vrai Chromium : installable, puis relancée réseau coupé.
* **PWA sur GitHub Pages** (sur `main`) : publie l’app web.
* **Build Android APK** : APK release signé (keystore fournie par les secrets GitHub).

En local :

```bash
pip install meshtastic           # seulement pour configurer le labo
./tool/mesh_lab.sh               # 2 radios : 127.0.0.1:4403 et :4404
MESH_NODE_A=127.0.0.1:4403 MESH_NODE_B=127.0.0.1:4404 flutter test --tags live test/live
```

## Limites connues

* Bluetooth (Android et Web Bluetooth) : impossible à tester en CI sans matériel ; la
  classification des appareils est testée, la liaison radio est à valider avec une vraie radio.
* Messages privés dans le labo simulé : le firmware répond « canal ou clé différents »
  (même avec le client officiel en ligne de commande). Sur vraies radios, les messages
  privés reposent sur l’échange de clés publiques entre radios.
* Pas encore de service en arrière-plan : la connexion radio vit tant que l’app est ouverte.
* La bibliothèque Bluetooth `flutter_blue_plus` est utilisée sous sa licence non commerciale :
  une diffusion commerciale demande une licence payante.
