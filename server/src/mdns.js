// Répondeur mDNS minimal : annonce le serveur sous « _multitv._tcp.local ».
//
// Pourquoi un répondeur écrit à la main : le projet s'interdit toute
// dépendance hors express et androidtv-remote (cf. CLAUDE.md). Publier UN
// service tient en un encodeur DNS de quelques dizaines de lignes ; importer
// une pile mDNS complète pour ça serait payer une surface de maintenance et
// un arbre de dépendances sans rapport avec le produit.
//
// Ce module ne fait QUE publier : pas de résolution, pas de navigation, et
// pas de sondage de conflit (probing, RFC 6762 §8). Deux serveurs Multi TV
// Remote au même nom sur le même LAN se marcheraient dessus — cas assumé sur
// un réseau domestique, et l'app affiche de toute façon la liste des serveurs
// trouvés.
//
// L'annonce est un CONFORT, jamais une dépendance : l'app iOS sait aussi
// balayer le /24 en repli (ios/ARCHITECTURE.md, ServerDiscovery), justement
// parce que le mDNS traverse mal certains routeurs et les Wi-Fi invités. Tout
// échec ici est donc silencieux — loggué, mais jamais fatal.

import dgram from 'node:dgram';
import os from 'node:os';

export const MDNS_ADDRESS = '224.0.0.251';
export const MDNS_PORT = 5353;

// Type de service attendu par l'app iOS (NSBonjourServices dans Info.plist).
export const SERVICE_TYPE = '_multitv._tcp.local';

// Méta-service DNS-SD : un client qui énumère « quels services existent ici ? »
// interroge ce nom. Y répondre rend le serveur visible dans les navigateurs
// Bonjour génériques (Discovery.app, avahi-browse -a), ce qui est le premier
// outil de diagnostic quand l'app ne trouve rien.
const META_SERVICE = '_services._dns-sd._udp.local';

const TYPE_A = 1;
const TYPE_PTR = 12;
const TYPE_TXT = 16;
const TYPE_SRV = 33;
const TYPE_ANY = 255;
const CLASS_IN = 1;
const CLASS_ANY = 255;
const FLUSH = 0x8000; // bit « cache-flush » sur la classe (RFC 6762 §10.2)

// RFC 6762 §10 : TTL court pour tout ce qui contient un nom d'hôte (A, SRV),
// car une IP DHCP change ; TTL long pour les enregistrements partagés.
const TTL_HOST = 120;
const TTL_SHARED = 4500;

// ---- Encodage / décodage DNS -------------------------------------------

// Coupe un buffer UTF-8 sans jamais scinder un point de code au milieu :
// un label tronqué en plein caractère produit un nom illisible côté client.
function truncateUtf8(buf, max) {
  if (buf.length <= max) return buf;
  let end = max;
  while (end > 0 && (buf[end] & 0xc0) === 0x80) end -= 1;
  return buf.subarray(0, end);
}

function encodeName(name) {
  const labels = String(name).replace(/\.$/, '').split('.').filter((l) => l.length > 0);
  const parts = [];
  for (const label of labels) {
    const raw = truncateUtf8(Buffer.from(label, 'utf8'), 63);
    parts.push(Buffer.from([raw.length]), raw);
  }
  parts.push(Buffer.from([0]));
  return Buffer.concat(parts);
}

// Lit un nom en suivant les pointeurs de compression. Le garde-fou sur le
// nombre de sauts évite qu'un paquet malveillant ou corrompu (pointeur qui
// boucle sur lui-même) fasse tourner le serveur à l'infini.
function readName(buf, offset) {
  const labels = [];
  let pos = offset;
  let end = offset;
  let jumped = false;
  let hops = 0;

  while (pos < buf.length) {
    const len = buf[pos];
    if (len === 0) {
      pos += 1;
      if (!jumped) end = pos;
      return { name: labels.join('.'), offset: end };
    }
    if ((len & 0xc0) === 0xc0) {
      if (pos + 1 >= buf.length) throw new Error('pointeur DNS tronqué');
      const target = ((len & 0x3f) << 8) | buf[pos + 1];
      if (!jumped) {
        end = pos + 2;
        jumped = true;
      }
      if (target >= buf.length || (hops += 1) > 32) throw new Error('pointeur DNS invalide');
      pos = target;
      continue;
    }
    if (pos + 1 + len > buf.length) throw new Error('label DNS tronqué');
    labels.push(buf.toString('utf8', pos + 1, pos + 1 + len));
    pos += 1 + len;
  }
  throw new Error('nom DNS non terminé');
}

function record(name, type, rdata, ttl, flush) {
  const head = Buffer.alloc(10);
  head.writeUInt16BE(type, 0);
  head.writeUInt16BE(flush ? CLASS_IN | FLUSH : CLASS_IN, 2);
  head.writeUInt32BE(ttl, 4);
  head.writeUInt16BE(rdata.length, 8);
  return Buffer.concat([encodeName(name), head, rdata]);
}

function srvRdata(port, target) {
  const head = Buffer.alloc(6);
  head.writeUInt16BE(0, 0); // priorité
  head.writeUInt16BE(0, 2); // poids
  head.writeUInt16BE(port, 4);
  return Buffer.concat([head, encodeName(target)]);
}

function aRdata(ip) {
  return Buffer.from(ip.split('.').map((n) => parseInt(n, 10) & 0xff));
}

// TXT DNS-SD : suite de chaînes « clé=valeur » préfixées de leur longueur.
// Un rdata TXT vide est illégal : on garantit au moins une chaîne nulle.
function txtRdata(pairs) {
  const chunks = [];
  for (const [key, value] of Object.entries(pairs)) {
    if (value === undefined || value === null) continue;
    const raw = truncateUtf8(Buffer.from(`${key}=${value}`, 'utf8'), 255);
    chunks.push(Buffer.from([raw.length]), raw);
  }
  if (chunks.length === 0) chunks.push(Buffer.from([0]));
  return Buffer.concat(chunks);
}

function message({ id = 0, questions = null, questionCount = 0, answers = [], additionals = [] }) {
  const header = Buffer.alloc(12);
  header.writeUInt16BE(id, 0);
  header.writeUInt16BE(0x8400, 2); // QR = réponse, AA = autoritaire
  header.writeUInt16BE(questionCount, 4);
  header.writeUInt16BE(answers.length, 6);
  header.writeUInt16BE(0, 8);
  header.writeUInt16BE(additionals.length, 10);
  const body = questions ? [header, questions, ...answers, ...additionals]
    : [header, ...answers, ...additionals];
  return Buffer.concat(body);
}

// ---- Identité annoncée --------------------------------------------------

// Adresses IPv4 réelles, relues à CHAQUE envoi : sur un NAS l'interface peut
// apparaître après le démarrage (DHCP lent, VPN, bridge Docker recréé) et une
// liste figée annoncerait une IP morte.
function ipv4Addresses() {
  const out = [];
  for (const ifaces of Object.values(os.networkInterfaces())) {
    for (const iface of ifaces || []) {
      if (iface.family === 'IPv4' && !iface.internal) out.push(iface.address);
    }
  }
  return out;
}

// Nom d'hôte annoncé. Volontairement préfixé : revendiquer « <hostname>.local »
// entrerait en conflit avec le répondeur du système (mDNSResponder sur macOS,
// avahi sur le NAS) qui possède déjà ce nom — et sans détection de conflit on
// perdrait la partie en silence.
function hostLabel() {
  const raw = String(os.hostname() || '').split('.')[0];
  const slug = raw
    .toLowerCase()
    .normalize('NFD')
    .replace(/\p{M}/gu, '')
    .replace(/[^a-z0-9-]/g, '-')
    .replace(/^-+|-+$/g, '');
  return `multitv-${slug || 'serveur'}`.slice(0, 63);
}

// Le nom d'instance est un label unique : un point y couperait le nom en deux
// (on encode label par label en découpant sur « . »).
function instanceLabel(name) {
  const cleaned = String(name ?? '').replace(/\./g, ' ').replace(/\s+/g, ' ').trim();
  return truncateUtf8(Buffer.from(cleaned || 'Multi TV Remote', 'utf8'), 63).toString('utf8');
}

// ---- Répondeur ----------------------------------------------------------

/**
 * Démarre l'annonce mDNS. Ne lève jamais : renvoie `null` si l'annonce est
 * impossible (port 5353 déjà pris sans SO_REUSEPORT, réseau sans multicast…),
 * sinon un objet `{ stop() }` idempotent.
 */
export function startMdns({ port, name, txt } = {}) {
  const servicePort = Number(port);
  if (!Number.isInteger(servicePort) || servicePort < 1 || servicePort > 65535) {
    console.warn(`[mdns] Port invalide (${port}) : annonce désactivée.`);
    return null;
  }

  const label = instanceLabel(name);
  const instance = `${label}.${SERVICE_TYPE}`;
  const hostname = `${hostLabel()}.local`;
  const instanceKey = instance.toLowerCase();
  const hostnameKey = hostname.toLowerCase();
  // « path » est la convention DNS-SD pour les services HTTP : le client sait
  // qu'il doit taper la racine, pas un chemin deviné.
  const txtData = txtRdata({ v: '1', path: '/', name: label, ...(txt || {}) });

  let sock;
  try {
    // reuseAddr : sur macOS/BSD libuv pose SO_REUSEPORT, ce qui permet de
    // cohabiter avec le mDNSResponder du système déjà lié à 5353. Sans lui,
    // le bind échouerait sur toute machine faisant déjà du Bonjour.
    sock = dgram.createSocket({ type: 'udp4', reuseAddr: true });
  } catch (err) {
    console.warn(`[mdns] Socket impossible : ${err?.message || err}`);
    return null;
  }

  let bound = false;
  let stopped = false;
  const timers = [];

  function serviceRecords({ goodbye = false, flush = true } = {}) {
    const hostTtl = goodbye ? 0 : TTL_HOST;
    const sharedTtl = goodbye ? 0 : TTL_SHARED;
    return {
      ptr: record(SERVICE_TYPE, TYPE_PTR, encodeName(instance), sharedTtl, false),
      meta: record(META_SERVICE, TYPE_PTR, encodeName(SERVICE_TYPE), sharedTtl, false),
      srv: record(instance, TYPE_SRV, srvRdata(servicePort, hostname), hostTtl, flush),
      txt: record(instance, TYPE_TXT, txtData, sharedTtl, flush),
      a: ipv4Addresses().map((ip) => record(hostname, TYPE_A, aRdata(ip), hostTtl, flush)),
    };
  }

  // Toujours passer un callback à send() : sans lui, une erreur d'envoi
  // (ENETUNREACH sur une interface qui vient de tomber) remonterait en
  // événement 'error' du socket et tuerait l'annonce pour de bon.
  function sendTo(buf, addr, port_) {
    try {
      sock.send(buf, 0, buf.length, port_, addr, () => {});
    } catch {
      /* socket déjà fermé : rien à faire */
    }
  }

  // Émettre une fois par interface : depuis 0.0.0.0 le noyau n'enverrait le
  // multicast que sur la route par défaut, et le NAS de l'auteur est
  // multi-réseaux (LAN + interfaces Docker).
  function sendMulticast(buf) {
    const addrs = ipv4Addresses();
    if (addrs.length === 0) {
      sendTo(buf, MDNS_ADDRESS, MDNS_PORT);
      return;
    }
    for (const addr of addrs) {
      try {
        sock.setMulticastInterface(addr);
      } catch {
        /* interface refusée par le noyau : on tente quand même l'envoi */
      }
      sendTo(buf, MDNS_ADDRESS, MDNS_PORT);
    }
  }

  function announce() {
    if (stopped || !bound) return;
    const r = serviceRecords();
    sendMulticast(message({ answers: [r.ptr, r.meta, r.srv, r.txt, ...r.a] }));
  }

  function handleQuery(msg, rinfo) {
    if (msg.length < 12) return;
    const flags = msg.readUInt16BE(2);
    if ((flags & 0x8000) !== 0) return; // réponse d'un autre hôte
    if (((flags >> 11) & 0x0f) !== 0) return; // opcode ≠ QUERY

    const questionCount = msg.readUInt16BE(4);
    let offset = 12;
    let wantService = false;
    let wantMeta = false;
    let wantInstance = false;
    let wantHost = false;
    let unicast = false;

    for (let i = 0; i < questionCount; i += 1) {
      const parsed = readName(msg, offset);
      offset = parsed.offset;
      if (offset + 4 > msg.length) return;
      const qtype = msg.readUInt16BE(offset);
      const qclass = msg.readUInt16BE(offset + 2);
      offset += 4;

      // Bit de poids fort de la classe = QU, « répondez-moi en unicast ».
      if ((qclass & 0x8000) !== 0) unicast = true;
      const klass = qclass & 0x7fff;
      if (klass !== CLASS_IN && klass !== CLASS_ANY) continue;

      const qname = parsed.name.toLowerCase();
      if (qname === SERVICE_TYPE && (qtype === TYPE_PTR || qtype === TYPE_ANY)) wantService = true;
      else if (qname === META_SERVICE && (qtype === TYPE_PTR || qtype === TYPE_ANY)) wantMeta = true;
      else if (qname === instanceKey && (qtype === TYPE_SRV || qtype === TYPE_TXT || qtype === TYPE_ANY)) wantInstance = true;
      else if (qname === hostnameKey && (qtype === TYPE_A || qtype === TYPE_ANY)) wantHost = true;
    }

    if (!wantService && !wantMeta && !wantInstance && !wantHost) return;

    // Un client « legacy » interroge depuis un port éphémère (dig, nslookup) :
    // il attend l'ID d'origine, la question recopiée et pas de bit cache-flush.
    const legacy = rinfo.port !== MDNS_PORT;
    const r = serviceRecords({ flush: !legacy });

    const answers = [];
    const additionals = [];
    if (wantService) {
      answers.push(r.ptr);
      // Joindre SRV/TXT/A évite au client un aller-retour de résolution :
      // l'app affiche le serveur trouvé immédiatement.
      additionals.push(r.srv, r.txt, ...r.a);
    }
    if (wantMeta) answers.push(r.meta);
    if (wantInstance) {
      answers.push(r.srv, r.txt);
      if (!wantService) additionals.push(...r.a);
    }
    if (wantHost && !wantService && !wantInstance) answers.push(...r.a);

    const reply = legacy
      ? message({
        id: msg.readUInt16BE(0),
        questions: msg.subarray(12, offset),
        questionCount,
        answers,
        additionals,
      })
      : message({ answers, additionals });

    if (legacy || unicast) sendTo(reply, rinfo.address, rinfo.port);
    if (!legacy) sendMulticast(reply);
  }

  function stop() {
    if (stopped) return;
    stopped = true;
    for (const t of timers) clearTimeout(t);
    timers.length = 0;
    if (!bound) {
      try {
        sock.close();
      } catch {
        /* jamais lié : rien à fermer */
      }
      return;
    }
    // « Goodbye » : les mêmes enregistrements à TTL 0, pour que l'app retire
    // le serveur de sa liste tout de suite au lieu d'afficher pendant 75 min
    // une entrée qui ne répond plus.
    try {
      const r = serviceRecords({ goodbye: true });
      sendMulticast(message({ answers: [r.ptr, r.meta, r.srv, r.txt, ...r.a] }));
    } catch {
      /* best-effort */
    }
    bound = false;
    try {
      sock.close();
    } catch {
      /* déjà fermé */
    }
  }

  sock.on('error', (err) => {
    // EADDRINUSE (répondeur système sans SO_REUSEPORT) ou réseau sans
    // multicast : on renonce à l'annonce, jamais au serveur.
    console.warn(`[mdns] Annonce indisponible : ${err?.message || err}`);
    stop();
  });

  sock.on('message', (msg, rinfo) => {
    if (stopped) return;
    try {
      handleQuery(msg, rinfo);
    } catch {
      /* paquet malformé : le réseau en est plein, on l'ignore */
    }
  });

  sock.on('listening', () => {
    bound = true;
    try {
      sock.setMulticastTTL(255); // RFC 6762 : 255 obligatoire
      sock.setMulticastLoopback(true);
      for (const addr of ipv4Addresses()) {
        try {
          sock.addMembership(MDNS_ADDRESS, addr);
        } catch {
          /* interface sans multicast : les autres suffisent */
        }
      }
    } catch (err) {
      console.warn(`[mdns] Multicast indisponible : ${err?.message || err}`);
      stop();
      return;
    }
    console.log(`[mdns] Annonce « ${label} » sur ${SERVICE_TYPE} (${hostname}:${servicePort})`);
    // RFC 6762 §8.3 : plusieurs annonces espacées, un paquet UDP se perd.
    // unref() pour que ces minuteries ne retiennent jamais le processus.
    announce();
    for (const delay of [1000, 3000]) {
      timers.push(setTimeout(announce, delay).unref());
    }
  });

  try {
    sock.bind(MDNS_PORT);
  } catch (err) {
    console.warn(`[mdns] Écoute impossible sur ${MDNS_PORT} : ${err?.message || err}`);
    stop();
    return null;
  }

  return { stop };
}
