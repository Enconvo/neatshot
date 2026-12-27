// Web icons from the app icon (../Resources/AppIcon.png), clipped to the macOS rounded square.
// Served by endpoints in src/pages so nothing generated is written into public/.
import { join } from "node:path";
import sharp from "sharp";

// Paths are relative to website/ (the build runs there); bundling moves this module, so no import.meta.url.
const SOURCE = join(process.cwd(), "../Resources/AppIcon.png");
const cache = new Map();

// Apple's icon grid: the shape is 824/1024 of the canvas with a ~22.5% corner radius.
// `inset: false` fills the canvas (favicons are too small for the margin).
export function iconPng(size, { inset = true, square = false } = {}) {
  const key = `${size}-${inset}-${square}`;
  if (!cache.has(key)) cache.set(key, render(size, inset, square));
  return cache.get(key);
}

async function render(size, inset, square) {
  if (square) return sharp(SOURCE).resize(size, size).png().toBuffer();
  const shape = inset ? Math.round(size * 0.8047) : size;
  const pad = Math.round((size - shape) / 2);
  const mask = Buffer.from(`<svg width="${shape}" height="${shape}"><rect width="${shape}" height="${shape}" rx="${shape * 0.225}"/></svg>`);
  const art = await sharp(SOURCE).resize(shape, shape).composite([{ input: mask, blend: "dest-in" }]).png().toBuffer();
  return sharp({ create: { width: size, height: size, channels: 4, background: { r: 0, g: 0, b: 0, alpha: 0 } } })
    .composite([{ input: art, left: pad, top: pad }]).png().toBuffer();
}
