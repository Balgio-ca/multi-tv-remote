# Multi TV Remote

Télécommande auto-hébergée pour **plusieurs TV groupées par pièce**. Cas d'usage
central (man cave) : couper le son de toutes les TV sauf celle du match, en un
tap.

| Dossier | Contenu |
|---------|---------|
| [`ios/`](ios/) | Application iOS native (SwiftUI, iOS 26+). **C'est le produit.** Elle pilote les TV directement, sans rien d'autre à installer. |
| [`server/`](server/) | Serveur Node 22 + interface web PWA. **Optionnel** : il apporte le pilotage depuis un ordinateur, une interface web et un fonctionnement continu même téléphone absent. |
| [`deploy/`](deploy/) | Fichiers prêts à coller et guide pas à pas pour installer le serveur optionnel sur un NAS (Portainer, UGREEN, Synology, QNAP, Unraid) ou un Raspberry Pi. |

## Tout est local, par nature

Les deux protocoles de contrôle ne sortent jamais du réseau : **Android TV
Remote v2** (TLS, ports 6466/6467) et **ADB** (TCP, port 5555). Aucun service
distant ne peut piloter une TV — et c'est une bonne nouvelle : il n'y a **aucun
back-end**, aucun compte, aucune donnée qui quitte la maison.

L'app implémente ces deux protocoles nativement. `adb` n'est pas qu'un
programme : c'est un protocole réseau, et il se parle aussi bien depuis un
iPhone que depuis un ordinateur.

## Deux façons de s'en servir

**Directement depuis l'app** (par défaut) — on installe, on scanne le réseau,
on autorise sur la TV. Rien d'autre. C'est le mode que 95 % des gens veulent.

**Avec le serveur optionnel** — pour piloter depuis un ordinateur, garder une
interface web, ou continuer de fonctionner quand le téléphone est absent :

```bash
cd server && npm install && DATA_DIR=./data PORT=8099 npm start
```

L'interface web est alors sur `http://<hôte>:8099` et s'installe sur l'écran
d'accueil. Pour l'installer durablement sur un NAS, voir [`deploy/`](deploy/).
Les décisions structurantes sont dans [`server/CLAUDE.md`](server/CLAUDE.md) —
notamment le **mute en boucle fermée**, qui vaut d'être lu avant de toucher au
contrôle du son, dans l'app comme dans le serveur.

## État

Le serveur est complet et testé (24 tests unitaires, contrat d'API vérifié),
mais **le pilotage n'a jamais été validé sur du matériel réel** : c'est la
prochaine étape et elle est bloquante avant de parler de production. Le détail
honnête de ce qui est vérifié ou non est dans [`server/CLAUDE.md`](server/CLAUDE.md).
