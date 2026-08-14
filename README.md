# Multi TV Remote

Télécommande auto-hébergée pour **plusieurs TV groupées par pièce**. Cas d'usage
central (man cave) : couper le son de toutes les TV sauf celle du match, en un
tap.

| Dossier | Contenu |
|---------|---------|
| [`server/`](server/) | Serveur Node 22 + interface web PWA. Pilote les TV Android TV / Google TV et Fire TV. **C'est le cœur du produit.** |
| [`ios/`](ios/) | Application iOS native (SwiftUI, iOS 26+), cliente de l'API HTTP du serveur. |

## Pourquoi un serveur, et pas une app seule

Les protocoles de contrôle sont **strictement locaux** : Android TV Remote v2
(TLS sur le port 6466) et adb TCP. Aucun back-end distant ne peut piloter les
TV — et adb n'existe pas sur iOS. Le serveur vit donc sur le réseau local (un
NAS, un Raspberry Pi, un Mac allumé), et l'app iOS en est un client.

C'est aussi ce qui garde l'app simple : toute la logique délicate (mute en
boucle fermée, sérialisation adb, scènes) est côté serveur, partagée par
l'interface web et l'app.

## Démarrer

```bash
cd server && npm install && DATA_DIR=./data PORT=8099 npm start
```

L'interface web est alors sur `http://<hôte>:8099` et s'installe sur l'écran
d'accueil. Voir [`server/README.md`](server/README.md) pour Docker, la
découverte réseau et les guides d'activation par marque, et
[`server/CLAUDE.md`](server/CLAUDE.md) pour les décisions structurantes.

## État

Le serveur est complet et testé (24 tests unitaires, contrat d'API vérifié),
mais **le pilotage n'a jamais été validé sur du matériel réel** : c'est la
prochaine étape et elle est bloquante avant de parler de production. Le détail
honnête de ce qui est vérifié ou non est dans [`server/CLAUDE.md`](server/CLAUDE.md).
