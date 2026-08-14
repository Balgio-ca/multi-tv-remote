// Génère public/icon-180.png et public/icon-512.png (icône « VU-mètre »).
//
// Pourquoi un encodeur PNG maison : iOS ignore les icônes SVG
// (apple-touch-icon exige un PNG) et Chrome/Android veut un PNG « maskable »
// pour l'installation — mais on refuse d'ajouter une dépendance d'image pour
// deux fichiers statiques. zlib suffit : pixels RGBA bruts, filtre 0, deflate.
//
//   node extras/make-icons.mjs
//
// Les PNG générés sont committés ; ne relancer qu'en cas de changement d'icône
// (garder le motif synchronisé avec public/icon.svg).

import zlib from 'node:zlib';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const PUBLIC = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', 'public');

const BG = [0x0a, 0x0b, 0x0d];
const GREEN = [0x38, 0xd6, 0x6b];
const AMBER = [0xf0, 0xa8, 0x3a];

// Mêmes barres que icon.svg, en coordonnées 0..512.
const BARS = [
  { x: 88, y: 266, w: 48, h: 110, color: GREEN },
  { x: 160, y: 206, w: 48, h: 170, color: GREEN },
  { x: 232, y: 146, w: 48, h: 230, color: GREEN },
  { x: 304, y: 86, w: 48, h: 290, color: GREEN },
  { x: 376, y: 146, w: 48, h: 230, color: AMBER },
];

// ---- Rendu -------------------------------------------------------------

function render(size) {
  const px = Buffer.alloc(size * size * 4);
  const k = size / 512;
  const put = (x, y, [r, g, b]) => {
    const i = (y * size + x) * 4;
    px[i] = r; px[i + 1] = g; px[i + 2] = b; px[i + 3] = 255;
  };
  for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) put(x, y, BG);
  for (const bar of BARS) {
    const x0 = Math.round(bar.x * k), x1 = Math.round((bar.x + bar.w) * k);
    const y0 = Math.round(bar.y * k), y1 = Math.round((bar.y + bar.h) * k);
    for (let y = y0; y < y1; y++) for (let x = x0; x < x1; x++) put(x, y, bar.color);
  }
  return px;
}

// ---- Encodage PNG ------------------------------------------------------

const CRC_TABLE = Array.from({ length: 256 }, (_, n) => {
  let c = n;
  for (let i = 0; i < 8; i++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});

function crc32(buf) {
  let c = 0xffffffff;
  for (const byte of buf) c = CRC_TABLE[(c ^ byte) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function chunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length);
  const body = Buffer.concat([Buffer.from(type, 'latin1'), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(body));
  return Buffer.concat([len, body, crc]);
}

function encodePng(size, px) {
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(size, 0);          // largeur
  ihdr.writeUInt32BE(size, 4);          // hauteur
  ihdr[8] = 8;                          // 8 bits par canal
  ihdr[9] = 6;                          // couleur RGBA
  // Chaque ligne est préfixée du filtre 0 (aucun) — le plus simple à encoder.
  const raw = Buffer.alloc(size * (size * 4 + 1));
  for (let y = 0; y < size; y++) {
    px.copy(raw, y * (size * 4 + 1) + 1, y * size * 4, (y + 1) * size * 4);
  }
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', ihdr),
    chunk('IDAT', zlib.deflateSync(raw, { level: 9 })),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

for (const size of [180, 512]) {
  const file = path.join(PUBLIC, `icon-${size}.png`);
  fs.writeFileSync(file, encodePng(size, render(size)));
  console.log(`écrit ${file}`);
}
