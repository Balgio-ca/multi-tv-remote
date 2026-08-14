// Service worker : coquille hors-ligne minimale.
//
// L'app ne sert à rien sans le serveur (l'API pilote les TV en direct), mais
// servir la coquille depuis le cache rend le lancement instantané depuis
// l'écran d'accueil et affiche notre « Serveur injoignable » au lieu de la
// page d'erreur du navigateur quand le NAS redémarre.
//
// Règle d'or : /api/* ne passe JAMAIS par le cache — un état de TV périmé est
// pire qu'une erreur franche (c'est tout le sens du mute en boucle fermée).

const CACHE = 'mancave-shell-v2'; // v2 : refonte liquid glass de la coquille
const SHELL = ['/', '/manifest.webmanifest', '/icon.svg', '/icon-180.png', '/icon-512.png'];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', (event) => {
  const url = new URL(event.request.url);
  if (event.request.method !== 'GET' || url.pathname.startsWith('/api/')) return;

  // Réseau d'abord (le serveur est sur le LAN, donc frais et rapide), cache en
  // secours. Les polices Google sont mises en cache au passage : l'UI garde sa
  // typo même sans Internet, tant que le LAN tient.
  event.respondWith(
    fetch(event.request)
      .then((response) => {
        const copy = response.clone();
        caches.open(CACHE).then((c) => c.put(event.request, copy)).catch(() => {});
        return response;
      })
      .catch(() =>
        caches.match(event.request, { ignoreSearch: true })
          .then((hit) => hit || (event.request.mode === 'navigate' ? caches.match('/') : Response.error()))
      )
  );
});
