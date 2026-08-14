# Multi TV Remote — image du serveur.
#
# Base Alpine : ~60 Mo, et c'est la distribution qui empaquette `adb` seul
# (paquet `android-tools`, ~15 Mo) au lieu de tirer tout le SDK Android.
# Pas de build multi-étages : il n'y a rien à compiler, le frontend est
# statique et le serveur tourne directement en ESM.
FROM node:22-alpine

# Version étiquetée sur l'image. `npm run docker:build` y injecte celle du
# package.json ; un `docker build` nu retombe sur la valeur ci-dessous.
ARG VERSION=1.0.0

# --- Métadonnées OCI ----------------------------------------------------
# Ce que `docker inspect` et Portainer affichent. `licenses` vaut NOASSERTION,
# la valeur SPDX de « aucune licence déclarée » : le dépôt n'a pas encore de
# fichier LICENSE. Le jour où il en aura un, mettre ici son identifiant SPDX
# (MIT, Apache-2.0…) — annoncer une licence inexistante serait pire que rien.
LABEL org.opencontainers.image.title="Multi TV Remote" \
      org.opencontainers.image.description="Télécommande web auto-hébergée : pilote plusieurs TV Android TV / Google TV et Fire TV groupées par pièce, depuis un téléphone." \
      org.opencontainers.image.source="https://github.com/Balgio-ca/multi-tv-remote" \
      org.opencontainers.image.url="https://github.com/Balgio-ca/multi-tv-remote" \
      org.opencontainers.image.documentation="https://github.com/Balgio-ca/multi-tv-remote#readme" \
      org.opencontainers.image.licenses="NOASSERTION" \
      org.opencontainers.image.version="${VERSION}"

# --- adb ----------------------------------------------------------------
# `adb` n'est PAS un confort, c'est le canal de vérité terrain du son :
#   - Fire TV : c'est le SEUL transport (aucun protocole de télécommande) ;
#   - Android TV : c'est ce qui donne le volume ABSOLU (`media volume --set`)
#     et permet de relire l'état réel après écriture. Sans lui, le mute
#     retombe sur une boucle d'événements, voire sur une simple intention
#     mémorisée — c'est-à-dire le bug d'origine : des solos qui s'inversent.
# `adb version` échoue le build si le paquet a été renommé ou vidé en amont :
# mieux vaut casser ici que découvrir en production que le mute est dégradé.
RUN apk add --no-cache android-tools && adb version

WORKDIR /app

# Dépendances d'abord : tant que ces deux fichiers ne bougent pas, Docker
# réutilise la couche npm et le rebuild ne recompile que le code.
COPY package.json package-lock.json ./

# `npm ci` et non `npm install` : installe EXACTEMENT l'arbre du lockfile
# committé (build reproductible d'une machine à l'autre) et ÉCHOUE proprement
# si package.json et package-lock.json ont divergé, au lieu de réécrire
# silencieusement le lockfile dans l'image.
# `--omit=dev` : aucune dépendance de développement embarquée.
# Le cache npm est purgé dans la MÊME instruction, sinon il reste gravé dans
# la couche (~10 Mo pour rien).
RUN npm ci --omit=dev && npm cache clean --force

# Code applicatif. Volontairement explicite : ni `tests/`, ni `extras/`, ni
# les fichiers de dev ne doivent se retrouver dans l'image.
COPY src ./src
COPY public ./public

ENV NODE_ENV=production
ENV PORT=8099
ENV DATA_DIR=/app/data

# Existe pour qu'un `docker run` sans volume démarre quand même. En usage
# normal, ce chemin est un volume : il contient les CERTIFICATS DE PAIRING,
# le registre d'appareils et les scènes. Le perdre = tout ré-appairer.
RUN mkdir -p /app/data

# On reste root, volontairement : le dossier de données est presque toujours
# un montage de l'hôte (NAS), créé par Docker au nom de root. Passer en
# `USER node` obligerait chaque utilisateur à faire un `chown` avant le
# premier démarrage, sous peine d'un crash à l'écriture de devices.json.
# Le conteneur tourne de toute façon en `network_mode: host` : l'isolement
# réseau est déjà abandonné, c'est le prix du pairing mDNS/TLS et d'adb.

# Documentaire seulement : en `network_mode: host`, EXPOSE et la directive
# « ports: » de Compose sont ignorés — c'est la variable PORT qui décide du
# port réellement ouvert sur l'hôte.
EXPOSE 8099

# Sonde intégrée à l'IMAGE : `docker run` sans Compose en bénéficie aussi.
# Forme shell (pas de tableau JSON) pour que `$PORT` soit résolu au démarrage
# par le shell du conteneur : la sonde suit donc le port réellement configuré.
# `wget` vient de busybox, déjà présent dans Alpine — aucune dépendance ajoutée.
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD wget -qO- "http://127.0.0.1:${PORT:-8099}/healthz" > /dev/null 2>&1 || exit 1

# Forme exec : node reçoit directement SIGTERM (PID 1) et exécute son arrêt
# propre — annonce mDNS « goodbye » puis fermeture du serveur (src/server.js).
CMD ["node", "src/server.js"]
