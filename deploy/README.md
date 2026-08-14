# Installer Multi TV Remote — guide pas à pas

Ce dossier contient les fichiers à **copier-coller** pour faire tourner Multi TV
Remote sur un NAS, un Raspberry Pi ou n'importe quelle machine allumée en
permanence sur ton réseau. Aucune ligne de code à écrire.

Une fois installé, tu ouvres `http://IP-DE-TA-MACHINE:8099` depuis ton téléphone
et tu pilotes toutes tes TV.

| Fichier | Quand l'utiliser |
|---------|------------------|
| [`portainer-stack.yml`](portainer-stack.yml) | **Le cas normal.** Utilise l'image déjà construite : rien ne se compile chez toi, le déploiement prend moins d'une minute. |
| [`docker-compose.build.yml`](docker-compose.build.yml) | Si l'image publiée n'est pas disponible pour toi (paquet privé, architecture non couverte) ou si tu veux faire tourner ta propre version du code. |

---

## Sommaire

1. [Ce qu'il te faut avant de commencer](#1-ce-quil-te-faut-avant-de-commencer)
2. [Étape 0 — rendre l'image GHCR publique](#2-étape-0--rendre-limage-ghcr-publique)
3. [Portainer — le chemin principal](#3-portainer--le-chemin-principal)
4. [NAS UGREEN — application Docker native](#4-nas-ugreen--application-docker-native)
5. [Synology — Container Manager](#5-synology--container-manager)
6. [QNAP — Container Station](#6-qnap--container-station)
7. [Unraid](#7-unraid)
8. [Raspberry Pi / mini-PC Linux](#8-raspberry-pi--mini-pc-linux)
9. [macOS — pour tester](#9-macos--pour-tester)
10. [Après l'installation](#10-après-linstallation)
11. [Le volume de données — à ne surtout pas supprimer](#11-le-volume-de-données--à-ne-surtout-pas-supprimer)
12. [Mettre à jour](#12-mettre-à-jour)
13. [Dépannage](#13-dépannage)
14. [Ce qui n'a pas été testé](#14-ce-qui-na-pas-été-testé)

---

## 1. Ce qu'il te faut avant de commencer

- **Une machine allumée en permanence** sur ton réseau local : NAS, Raspberry Pi,
  mini-PC. C'est elle qui parlera aux TV.
- **Docker** dessus — via Portainer, via l'app Docker du NAS, ou en ligne de
  commande.
- **Tes TV sur le même réseau que cette machine.** Même box, même sous-réseau.
  Un Wi-Fi « invité », un VLAN IoT séparé ou l'isolation des clients (*AP
  isolation*) sur le routeur empêchent tout : c'est la cause n°1 des scans qui
  ne trouvent rien.
- **Des TV Android TV / Google TV** (Nvidia Shield, Chromecast avec Google TV,
  Sony, Philips, TCL, Hisense, Sharp, Xiaomi, boîtiers et projecteurs
  XGIMI/Nebula) **ou Fire TV** (Amazon, Insignia, Toshiba, TCL Fire TV).
- **Fortement conseillé** : réserver une **IP fixe** (bail DHCP statique) pour
  chaque TV dans ton routeur. Si l'IP d'une TV change, elle apparaîtra « hors
  ligne » jusqu'à ce que tu corriges son adresse dans l'app.

Tu auras aussi besoin de **l'adresse IP de ta machine**. Sur un NAS, elle est
affichée dans le panneau réseau des réglages ; en ligne de commande :
`ip a | grep inet` (Linux) ou `ipconfig getifaddr en0` (macOS).

Dans tout ce guide, remplace `IP-DU-NAS` par cette adresse (par exemple
`192.168.0.191`).

---

## 2. Étape 0 — rendre l'image GHCR publique

**À faire une seule fois, par le propriétaire du dépôt GitHub.** Si l'image est
déjà publique, saute cette étape.

GitHub crée les paquets (*packages*) en **privé par défaut**. Tant que le paquet
est privé, ton NAS n'a aucun moyen de le télécharger sans identifiants, et le
déploiement échoue avec un message du genre `denied` ou `unauthorized`.

Pour le basculer en public :

1. Ouvre `https://github.com/Balgio-ca/multi-tv-remote`.
2. Dans la colonne de droite de la page d'accueil du dépôt, section
   **Packages**, clique sur **multi-tv-remote**.
   (Sinon : `https://github.com/orgs/Balgio-ca/packages` ou l'onglet
   **Packages** de ton profil.)
3. Sur la page du paquet, colonne de droite : **Package settings**.
4. Descends jusqu'à **Danger Zone** → **Change package visibility** →
   coche **Public** → tape le nom du paquet pour confirmer.

**Vérifier que ça marche**, depuis n'importe quelle machine ayant Docker :

```bash
docker pull ghcr.io/balgio-ca/multi-tv-remote:latest
```

| Ce que tu vois | Ce que ça veut dire |
|----------------|---------------------|
| `Status: Downloaded newer image` | Parfait, continue. |
| `denied` / `unauthorized` | Le paquet est encore privé : refais les étapes ci-dessus. |
| `manifest unknown` / `not found` | L'image n'a **jamais été publiée** : la CI n'a pas encore tourné. Regarde l'onglet **Actions** du dépôt. En attendant, utilise [`docker-compose.build.yml`](docker-compose.build.yml). |
| `no matching manifest for linux/arm64` | L'image existe mais pas pour ton processeur. Utilise [`docker-compose.build.yml`](docker-compose.build.yml). |

> **Honnêteté** : le dépôt contient bien un workflow de publication
> (`.github/workflows/docker-publish.yml`) qui construit et pousse l'image à
> chaque push sur `main`. Mais tant qu'il n'a pas tourné au moins une fois **et**
> que le paquet n'a pas été basculé en public, l'image reste introuvable :
> vérifie l'onglet **Actions** avant de conclure à un problème de ton côté.

---

## 3. Portainer — le chemin principal

C'est la voie recommandée, et celle du NAS UGREEN de l'auteur (Portainer
détecté sur le port **9443**).

### 3.1 Ouvrir Portainer

Dans un navigateur, sur un ordinateur du même réseau :

```
https://IP-DU-NAS:9443
```

Note bien le **`https`** et le port **9443**. Le navigateur affichera un
avertissement de sécurité (« La connexion n'est pas privée ») : c'est normal,
Portainer utilise un certificat auto-signé. Clique **Avancé** → **Continuer
vers…**.

Connecte-toi avec ton compte Portainer.

### 3.2 Choisir l'environnement

Sur la page d'accueil (**Home**), clique sur l'environnement **local** (la carte
qui affiche le nombre de conteneurs). Le menu de gauche se déplie alors avec
Dashboard, App Templates, Stacks, Containers, Images, Volumes…

### 3.3 Créer la stack

1. Menu de gauche → **Stacks**.
2. Bouton **+ Add stack** (en haut à droite).
3. **Name** : `multi-tv-remote`
   *(minuscules, sans espace ni accent — ce nom sert de préfixe au volume de
   données)*.
4. **Build method** : laisse **Web editor** (sélectionné par défaut).
5. Dans le grand éditeur noir, **colle l'intégralité** du fichier
   [`portainer-stack.yml`](portainer-stack.yml).
6. Facultatif, directement dans l'éditeur : change `BRAND_NAME`, `TAGLINE`.
7. Laisse **Access control** sur son réglage par défaut.
8. Descends tout en bas → bouton **Deploy the stack**.

Le déploiement prend de 10 à 60 secondes (le temps de télécharger l'image).

### 3.4 Ce que tu dois voir

- Portainer te ramène à la liste **Stacks** avec une ligne `multi-tv-remote`,
  statut **active**, 1 conteneur.
- Menu de gauche → **Containers** : une ligne `multi-tv-remote`, état
  **running**, puis **healthy** au bout d'une trentaine de secondes (c'est la
  sonde `/healthz` qui répond).
- Menu de gauche → **Volumes** : un volume nommé `multi-tv-remote_donnees`.

Ouvre maintenant :

```
http://IP-DU-NAS:8099
```

en **http** cette fois, et sans le 9443 — c'est l'app, pas Portainer.

> **Pourquoi pas de « ports » à configurer ?** La pile tourne en
> `network_mode: host` : le conteneur partage directement la carte réseau du
> NAS. En mode host, Docker **ignore** complètement la directive `ports:` — le
> port d'écoute est celui de la variable `PORT` (8099 par défaut). C'est
> obligatoire ici : en réseau `bridge`, l'appairage Android TV, adb, le scan
> réseau et l'annonce mDNS échouent tous.

### 3.5 Voir les journaux (utile pour le dépannage)

**Containers** → clique sur `multi-tv-remote` → bouton **Logs** (icône
« fichier » dans la barre d'actions en haut). Tu dois y lire une ligne du type :

```
MANCAVE à l'écoute sur http://0.0.0.0:8099
[mdns] Annonce « MANCAVE » sur _multitv._tcp.local (nas.local:8099)
```

---

## 4. NAS UGREEN — application Docker native

Si tu préfères ne pas passer par Portainer, l'application **Docker** d'UGOS
suffit. Les libellés varient selon la version d'UGOS — le principe, lui, ne
change pas.

**Si ton UGOS propose « Projet » / « Project » (collage d'un fichier compose)** :
c'est le plus simple, colle [`portainer-stack.yml`](portainer-stack.yml) tel
quel, en remplaçant simplement le volume nommé par un dossier (voir la variante
commentée en bas du fichier, chemin `/volume1/docker/multi-tv-remote`) pour
pouvoir sauvegarder ce dossier avec les outils du NAS.

**Sinon, création manuelle du conteneur** — les quatre réglages qui comptent :

1. **Image** : `ghcr.io/balgio-ca/multi-tv-remote:latest`.
   Attention : beaucoup d'interfaces NAS ne cherchent que sur Docker Hub. Si
   l'image reste introuvable, colle l'adresse complète dans le champ de
   recherche ; si l'interface refuse toujours, passe par Portainer (section 3)
   ou par SSH (`docker pull ghcr.io/balgio-ca/multi-tv-remote:latest`).
2. **Réseau** : choisis **host** (parfois écrit « Utiliser le même réseau que
   l'hôte Docker »). **Ce réglage n'est pas optionnel.** Ne mappe aucun port :
   ils sont ignorés en mode host.
3. **Variables d'environnement** : ajoute-les une par une —
   `PORT` = `8099`, `DATA_DIR` = `/app/data`, `BRAND_NAME` = `MANCAVE`,
   `TAGLINE` = `multi tv universal remote`.
4. **Dossiers / volumes** : crée d'abord un dossier sur le NAS, par exemple
   `/volume1/docker/multi-tv-remote`, puis monte-le sur `/app/data` en
   **lecture-écriture**. C'est là que vivront les certificats d'appairage.

Puis **Redémarrage automatique** : activé.

---

## 5. Synology — Container Manager

Sur DSM 7.2 et suivants (paquet **Container Manager**) :

1. **File Station** → crée le dossier `docker/multi-tv-remote`.
2. Ouvre **Container Manager** → onglet **Projet** → **Créer**.
3. **Nom du projet** : `multi-tv-remote`.
4. **Chemin** : sélectionne `/docker/multi-tv-remote`.
5. **Source** : *Créer docker-compose.yml* → colle
   [`portainer-stack.yml`](portainer-stack.yml).
6. **Modifie le bloc `volumes:`** : commente `- donnees:/app/data`, décommente
   la ligne bind et mets `- /volume1/docker/multi-tv-remote/data:/app/data`
   (crée ce sous-dossier `data` au préalable). Sur Synology, un dossier visible
   est bien plus simple à sauvegarder avec Hyper Backup qu'un volume nommé.
7. **Suivant** → ignore la page « Paramètres du portail web » → **Terminé**.

Le projet se construit puis démarre. L'app est sur `http://IP-DU-NAS:8099`.

> Sur les DSM plus anciens (paquet **Docker**, sans onglet Projet), il n'y a pas
> d'éditeur compose : il faut créer le conteneur à la main, en cochant
> **Utiliser le même réseau que l'hôte Docker**, ou passer par SSH.

---

## 6. QNAP — Container Station

1. Ouvre **Container Station** → **Applications** (selon la version :
   *Créer* → *Application*).
2. **Nom** : `multi-tv-remote`.
3. Colle [`portainer-stack.yml`](portainer-stack.yml) dans la zone YAML.
4. Remplace le volume nommé par un dossier QNAP si tu veux le sauvegarder
   facilement : `- /share/Container/multi-tv-remote:/app/data`.
5. **Créer**.

> Si Container Station refuse le fichier en réclamant une version, ajoute cette
> ligne **tout en haut** du YAML :
> ```yaml
> version: "3.8"
> ```
> C'est une clause obsolète dans Docker moderne, mais certaines versions de
> Container Station l'exigent encore. Elle ne change rien au comportement.

---

## 7. Unraid

Unraid n'a pas d'éditeur compose natif. Deux options :

**Option A — plugin Docker Compose Manager** (le plus proche des autres NAS) :
*Apps* (Community Applications) → installe **Docker Compose Manager** →
onglet **Docker** → **Add New Stack** → nom `multi-tv-remote` → icône crayon →
**Edit Stack** → **Compose File** → colle
[`portainer-stack.yml`](portainer-stack.yml) → **Save Changes** → **Compose Up**.

**Option B — conteneur manuel** : onglet **Docker** → **Add Container** →
bascule en **Advanced View** :

| Champ | Valeur |
|-------|--------|
| Name | `multi-tv-remote` |
| Repository | `ghcr.io/balgio-ca/multi-tv-remote:latest` |
| Network Type | **Host** |
| Path (Container) | `/app/data` |
| Path (Host) | `/mnt/user/appdata/multi-tv-remote` |
| Variable | `PORT` = `8099` |
| Variable | `DATA_DIR` = `/app/data` |
| Variable | `BRAND_NAME` = `MANCAVE` |

---

## 8. Raspberry Pi / mini-PC Linux

Sur une machine Debian / Ubuntu / Raspberry Pi OS :

```bash
# 1. Docker, si ce n'est pas déjà fait
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker "$USER"      # puis déconnecte/reconnecte la session

# 2. Récupérer la pile
mkdir -p ~/multi-tv-remote && cd ~/multi-tv-remote
curl -fsSLO https://raw.githubusercontent.com/Balgio-ca/multi-tv-remote/main/deploy/portainer-stack.yml

# 3. Démarrer
docker compose -f portainer-stack.yml up -d

# 4. Vérifier
docker compose -f portainer-stack.yml ps
docker compose -f portainer-stack.yml logs -f      # Ctrl+C pour quitter
```

L'app est sur `http://IP-DU-PI:8099`.

> **Raspberry Pi (ARM)** : si le démarrage échoue sur
> `no matching manifest for linux/arm64`, l'image publiée ne couvre pas ton
> processeur. Construis-la localement :
> ```bash
> git clone https://github.com/Balgio-ca/multi-tv-remote.git
> cd multi-tv-remote
> docker compose -f deploy/docker-compose.build.yml up -d --build
> ```
> Compte plusieurs minutes sur un Pi.

Le Pi doit être **sur le même réseau que les TV**, en Ethernet ou en Wi-Fi — pas
derrière un second routeur.

---

## 9. macOS — pour tester

**Ne compte pas sur Docker Desktop pour macOS pour ce projet.** Les conteneurs y
tournent dans une machine virtuelle Linux : `network_mode: host` désigne l'hôte
*de la VM*, pas ton Mac. Le scan réseau, l'appairage et l'annonce mDNS n'ont
donc pas le comportement attendu.

Pour essayer le produit sur un Mac, fais tourner le serveur **directement** :

```bash
git clone https://github.com/Balgio-ca/multi-tv-remote.git
cd multi-tv-remote/server
npm install
brew install android-platform-tools      # fournit adb, requis pour le mute fiable
DATA_DIR=./data PORT=8099 npm start
```

Puis ouvre `http://localhost:8099` (ou `http://IP-DU-MAC:8099` depuis ton
téléphone). Node 22 ou plus est requis.

---

## 10. Après l'installation

### 10.1 Ouvrir l'app

Depuis un téléphone ou un ordinateur **sur le même Wi-Fi** :

```
http://IP-DU-NAS:8099
```

Tu dois voir l'en-tête avec le nom de marque et un écran encore vide
d'appareils.

### 10.2 Ajouter tes TV

1. Déplie **Réglages** → **Appareils, pièces & marque**.
2. Renseigne le champ **Pièce** (ex. `Man Cave`) — il détermine la pièce des
   appareils que tu ajouteras ensuite.
3. Clique **Scanner le réseau**. Le scan dure une dizaine de secondes.
   **Les TV doivent être allumées** : une TV en veille profonde ne répond pas
   et n'apparaîtra pas.
4. Pour chaque TV trouvée : donne-lui un **Nom**, puis **Ajouter**.
5. Une TV qui n'apparaît pas peut toujours être **ajoutée à la main** : nom,
   type, IP, pièce. Le bouton **Guide** à côté du sélecteur de type explique
   comment préparer ce modèle précis.

Les appareils sont pris en compte **à chaud** : aucun redémarrage du conteneur.

### 10.3 Activer le débogage réseau / ADB sur chaque TV

C'est ce qui donne à l'app le **contrôle du volume absolu** et l'état réel du
son. Sans lui, le mute retombe sur un mode moins fiable — et sur Fire TV, rien
ne fonctionne du tout.

**La marche à suivre exacte pour ton modèle est dans l'app** : bouton **Guide
d'installation** sur le bandeau de chaque TV. Les deux cas les plus courants :

- **Nvidia Shield** : Paramètres → *Préférences de l'appareil* → *À propos* →
  appuie **7 fois** sur *Build* / *Version* → reviens en arrière → *Options pour
  les développeurs* → active **Débogage réseau**.
- **Fire TV** : Paramètres → *My Fire TV* → *Options pour les développeurs* →
  **Débogage ADB** = Activé. (Sur certains modèles : Paramètres → *Appareil et
  logiciel* → *À propos* → 7 appuis sur le nom de l'appareil pour faire
  apparaître le menu développeur.)

### 10.4 Connecter

Sur le bandeau de chaque TV, bouton **Connecter**. **Regarde la TV** : à la
première connexion, elle affiche « Autoriser le débogage USB ? ». Coche
**Toujours autoriser depuis cet ordinateur**, puis **OK**.

L'état du bandeau doit passer à **adb connecté**.

### 10.5 Appairer les Android TV (code PIN)

Pour une Android TV / Google TV, l'app ouvre en plus une fenêtre **Pairing** et
la TV affiche un **code à 6 caractères hexadécimaux** — chiffres **et** lettres
A à F. Saisis-le, valide. Le certificat est enregistré et survit aux
redémarrages : tu ne le referas pas.

Si tu as fermé la fenêtre par erreur, le bouton **Saisir le code** la rouvre.

### 10.6 Installer sur l'écran d'accueil

Sur iPhone : ouvre l'app dans **Safari** → **Partager** → **Sur l'écran
d'accueil**. Sur Android : menu de Chrome → **Installer l'application**.

> **Honnêteté sur le mode hors ligne** : la « coquille hors-ligne » (service
> worker) exige une connexion sécurisée. En `http://` sur une IP locale, le
> navigateur refuse de l'enregistrer — l'app fonctionne parfaitement, mais elle
> a besoin du serveur à chaque ouverture. Pour l'avoir vraiment, il faut servir
> l'app en HTTPS (reverse proxy ou Cloudflare Tunnel, voir
> `server/README.md`).

---

## 11. Le volume de données — à ne surtout pas supprimer

> ### ⚠️ Le volume de données contient les CERTIFICATS D'APPAIRAGE de tes TV.
> Le supprimer t'oblige à **ré-appairer chaque Android TV** (code PIN à ressaisir
> sur chaque TV) et à **tout reconfigurer** : appareils, pièces, scènes, niveaux
> de volume mémorisés.

Ce qui vit dans `/app/data` :

| Fichier | Contenu |
|---------|---------|
| `cert-<id>.json` | **Certificat d'appairage** d'une Android TV. Irremplaçable sans ré-appairage. |
| `devices.json` | Tes appareils, leurs IP, leurs pièces. |
| `scenes.json` | Tes scènes personnalisées. |
| `settings.json` | Marque, sous-titre et réglages faits dans l'app. |

**Ce qui est sans danger** : arrêter, redémarrer, recréer le conteneur ; mettre
à jour l'image ; supprimer la *stack* dans Portainer (les volumes nommés
survivent).

**Ce qui détruit tout** : Portainer → **Volumes** → sélectionner
`multi-tv-remote_donnees` → **Remove**. Ou `docker volume rm`. Ou supprimer le
dossier si tu as choisi la variante bind.

### Sauvegarder

Depuis un terminal sur la machine (SSH sur le NAS). Vérifie d'abord le nom exact
du volume :

```bash
docker volume ls | grep multi-tv-remote
```

Puis, en remplaçant le nom si besoin :

```bash
docker run --rm \
  -v multi-tv-remote_donnees:/data:ro \
  -v "$PWD":/sauvegarde \
  alpine tar czf /sauvegarde/multi-tv-remote-data.tgz -C /data .
```

Tu obtiens `multi-tv-remote-data.tgz` dans le dossier courant. Mets-le à l'abri.

### Restaurer

```bash
docker stop multi-tv-remote
docker run --rm \
  -v multi-tv-remote_donnees:/data \
  -v "$PWD":/sauvegarde \
  alpine sh -c "rm -rf /data/* && tar xzf /sauvegarde/multi-tv-remote-data.tgz -C /data"
docker start multi-tv-remote
```

Si tu as choisi la variante **bind** (dossier visible sur le NAS), sauvegarde
simplement ce dossier avec les outils habituels du NAS — c'est justement
l'intérêt de cette variante.

---

## 12. Mettre à jour

**Portainer, image pré-construite** : **Stacks** → `multi-tv-remote` →
**Update the stack** → active l'interrupteur **Re-pull image** → **Update**.
Portainer retélécharge l'image et recrée le conteneur. **Tes données sont
conservées** : elles sont dans le volume, pas dans le conteneur.

**Portainer, stack depuis le dépôt Git** : **Stacks** → `multi-tv-remote` →
**Pull and redeploy**.

**Ligne de commande** :

```bash
# image pré-construite
docker compose -f portainer-stack.yml pull
docker compose -f portainer-stack.yml up -d

# construction locale
git pull
docker compose -f deploy/docker-compose.build.yml up -d --build
```

---

## 13. Dépannage

### « Mes TV n'apparaissent pas au scan »

Dans cet ordre :

1. **Le mode host est-il vraiment actif ?** C'est la cause la plus fréquente
   quand on est passé par une interface NAS qui a « nettoyé » le fichier.
   En SSH :
   ```bash
   docker inspect -f '{{.HostConfig.NetworkMode}}' multi-tv-remote
   ```
   La réponse doit être exactement `host`. Si tu lis `bridge` ou
   `multi-tv-remote_default`, le scan ne verra jamais tes TV : recrée le
   conteneur avec le bon réseau.
2. **Les TV sont-elles allumées ?** Une TV en veille profonde coupe son réseau.
   Allume-les avant de scanner.
3. **Même sous-réseau ?** Le NAS en `192.168.0.x` et les TV en `192.168.1.x`
   (ou sur un VLAN IoT, ou sur le Wi-Fi invité) ne se voient pas. Vérifie l'IP
   affichée par chaque TV : Paramètres → Réseau.
4. **Isolation des clients** sur le routeur (*AP isolation*, *client
   isolation*, « isoler les appareils du Wi-Fi ») : à désactiver, sinon rien ne
   peut se parler.
5. **Le débogage n'est pas encore activé.** Le scan sonde les ports **6466**
   (service Android TV Remote) et **5555** (adb). Une Android TV répond sur 6466
   même sans débogage, donc elle apparaît. Une **Fire TV sans débogage ADB
   n'ouvre aucun de ces ports** : elle est invisible tant que tu ne l'as pas
   activé (section 10.3).
6. **Repli qui marche toujours** : ajoute la TV **manuellement** par son IP
   (Réglages → ajout manuel). Le scan n'est qu'un raccourci.

### « Le pairing (code PIN) ne s'affiche pas »

- Le type de l'appareil doit être **Android TV / Google TV**. Une **Fire TV
  n'utilise pas de code PIN** — elle passe uniquement par adb, avec la fenêtre
  « Autoriser le débogage USB ? » affichée sur la TV.
- L'appareil doit être **en ligne** : un appareil hors ligne n'ouvre pas de
  session d'appairage.
- Une TV **déjà appairée** ne redemande rien : c'est le comportement normal, le
  certificat est conservé.
- Tu as fermé la fenêtre ? Bouton **Saisir le code** sur le bandeau.
- Le code fait **6 caractères hexadécimaux** : chiffres **et** lettres A–F. Un
  `0` n'est pas un `O`.
- **Forcer un ré-appairage** : supprime le fichier `cert-<id>.json` du volume de
  données, puis redémarre le conteneur. En dernier recours, supprime l'appareil
  dans l'app (confirmation en deux taps, justement parce que **ça détruit le
  certificat**) et rajoute-le.

### « adb hors ligne » / « à autoriser sur la TV » / « adb absent »

| Message | Quoi faire |
|---------|-----------|
| `adb hors ligne` | Bouton **Connecter** : il force un `disconnect` puis un `connect`, seul moyen de récupérer une session adb décrochée. Un simple `connect` ne suffit jamais. |
| `à autoriser sur la TV` | La fenêtre « Autoriser le débogage USB ? » **attend sur l'écran de la TV**. Va la valider, coche « Toujours autoriser ». |
| La fenêtre d'autorisation ne revient jamais | Sur la TV : Options pour les développeurs → **Révoquer les autorisations de débogage USB**, puis **Connecter** de nouveau. |
| `adb absent` | L'image Docker embarque `adb` : ce message signifie que tu fais tourner le serveur **hors Docker**, sans adb installé. Installe-le (`brew install android-platform-tools`, `apt install adb`, `apk add android-tools`). |

**Un piège propre au mode host** : le serveur adb se lie à `127.0.0.1:5037` sur
la machine hôte. Si un autre conteneur ou un autre paquet fait tourner son
propre serveur adb, ils se marchent dessus. **Ne lance pas deux instances de
Multi TV Remote sur la même machine.**

### « Le port 8099 est déjà pris »

Symptôme : le conteneur redémarre en boucle, et les journaux affichent
`EADDRINUSE`. Vérifie qui occupe le port :

```bash
sudo ss -lntp | grep 8099        # ou : sudo netstat -tulpn | grep 8099
```

Solution : dans la stack, change **deux** valeurs et redéploie —

```yaml
      PORT: "8199"
...
      test: ["CMD", "wget", "-qO-", "http://127.0.0.1:8199/healthz"]
```

L'app est alors sur `http://IP-DU-NAS:8199`.

> **Non, tu ne peux pas remapper le port « de l'extérieur »** avec
> `ports: - 8199:8099`. En mode host, cette directive est ignorée. Seule la
> variable `PORT` compte.

### « Le conteneur est unhealthy mais l'app répond »

Tu as changé `PORT` sans changer le port de la ligne `healthcheck`. Aligne les
deux et redéploie.

### « L'app iOS ne trouve pas le serveur »

Le serveur s'annonce en **mDNS/Bonjour** (`_multitv._tcp`) pour que l'app le
trouve toute seule. Cette annonce est un **confort, pas une dépendance** : elle
traverse mal beaucoup de routeurs.

1. **Le téléphone est-il sur le même Wi-Fi ?** Pas le réseau invité, pas la 5G.
   Un Wi-Fi invité bloque presque toujours le multicast.
2. **iOS demande une autorisation « Réseau local »** à la première recherche. Si
   tu l'as refusée : Réglages iOS → l'application → **Réseau local** → activer.
3. **Regarde les journaux du conteneur** (Portainer → Containers → Logs) :
   - `[mdns] Annonce « … » sur _multitv._tcp.local` → l'annonce fonctionne, le
     problème est sur le chemin réseau ou côté téléphone ;
   - `[mdns] Annonce indisponible : …` ou `[mdns] Multicast indisponible` → le
     port 5353 est occupé (Avahi / Bonjour du NAS) ou le réseau ne route pas le
     multicast.
4. **Le mode host est-il actif ?** Sans lui, aucune annonce mDNS ne sort du
   conteneur (voir plus haut la commande `docker inspect`).
5. **Repli, et il fonctionne parfaitement** : **saisis l'adresse du serveur à la
   main** dans l'app — `http://IP-DU-NAS:8099`. Tout marche à l'identique ;
   seule la détection automatique est perdue. C'est aussi pour ça que
   l'installation d'une IP fixe pour le NAS est une bonne idée.

### « Portainer refuse mon YAML »

- Le YAML n'accepte **que des espaces**, jamais de tabulations. Si tu as édité
  le fichier à la main, recolle-le depuis le dépôt.
- Certaines interfaces anciennes réclament une ligne `version: "3.8"` en tête :
  ajoute-la, elle est inoffensive.
- Colle le fichier **entier**, commentaires compris — un bloc `services:` amputé
  produit des erreurs peu lisibles.

### « denied », « unauthorized », « manifest unknown » au déploiement

C'est l'image GHCR : elle est privée, ou elle n'a jamais été publiée, ou elle
n'existe pas pour ton processeur. Voir la [section 2](#2-étape-0--rendre-limage-ghcr-publique).

### Tout redémarrer proprement

```bash
docker restart multi-tv-remote
docker logs --tail 100 multi-tv-remote
```

Ou dans Portainer : **Containers** → coche `multi-tv-remote` → **Restart**.

---

## 14. Ce qui n'a pas été testé

Par honnêteté, et pour que tu saches où poser ton scepticisme :

- **Le pilotage des TV n'a jamais été validé sur du matériel réel.** Le serveur
  est testé unitairement et son API est vérifiée, mais la refonte du contrôle du
  son n'a pas encore tourné contre de vraies TV. Le détail est dans
  [`server/CLAUDE.md`](../server/CLAUDE.md).
- **Ce déploiement n'a pas été rejoué sur chaque interface de NAS.** Les
  parcours Portainer, UGOS, Synology, QNAP et Unraid décrits ici s'appuient sur
  les menus de ces produits, mais les libellés changent d'une version à l'autre.
  Le fond ne change pas : image, **réseau host**, variables, volume sur
  `/app/data`.
- **L'image GHCR** dépend d'une CI de publication ; vérifie l'onglet **Actions**
  du dépôt avant de conclure à une erreur de configuration de ton côté. La
  variante [`docker-compose.build.yml`](docker-compose.build.yml) ne dépend, elle,
  que du code source.

---

## Aller plus loin

- [`../server/README.md`](../server/README.md) — fonctionnement de l'app,
  guides par marque, référence de l'API, exposition via Cloudflare Tunnel.
- [`../server/CLAUDE.md`](../server/CLAUDE.md) — décisions techniques et état de
  vérification réel.
