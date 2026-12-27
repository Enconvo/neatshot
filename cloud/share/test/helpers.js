import { env } from "cloudflare:test";
import worker from "../src/index.js";

export const ORIGIN = "https://share.neatshot.app";

/** A new app install and a new network, so one test's limits never count another's uploads. */
export function client() {
  const word = () => Math.floor(Math.random() * 0xffff).toString(16);
  return { install: crypto.randomUUID(), ip: `2001:db8:${word()}:${word()}::${word()}` };
}

/** Calls the Worker as Cloudflare would, with `vars` replacing wrangler.toml's [vars]. */
export async function call(path, { method = "GET", headers = {}, body, vars = {}, ip = "203.0.113.9" } = {}) {
  const init = { method, headers: { "CF-Connecting-IP": ip, ...headers } };
  if (body !== undefined) {
    init.body = body;
    if (body instanceof Uint8Array && !("Content-Length" in headers)) init.headers["Content-Length"] = String(body.byteLength);
  }
  return worker.fetch(new Request(ORIGIN + path, init), { ...env, ...vars });
}

function file(signature, size) {
  const bytes = new Uint8Array(size);
  bytes.set(signature);
  for (let i = signature.length; i < size; i++) bytes[i] = (i * 31) & 0xff;
  return bytes;
}

const ascii = (text) => [...text].map((c) => c.charCodeAt(0));
export const png = (size = 2048) => file([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, ...ascii("IHDR")], size);
export const jpeg = (size = 2048) => file([0xff, 0xd8, 0xff, 0xe0, 0, 16, ...ascii("JFIF")], size);
export const gif = (size = 2048) => file(ascii("GIF89a"), size);
export const mp4 = (size = 4096) => file([0, 0, 0, 24, ...ascii("ftypisom"), 0, 0, 2, 0], size);
export const text = (size = 2048) => file(ascii("<html><script>alert(1)</script>"), size);

const be16 = (value) => [value >> 8, value & 0xff];
const be32 = (value) => [value >>> 24, (value >> 16) & 0xff, (value >> 8) & 0xff, value & 0xff];
/** A JPEG whose frame header, after a JFIF and an Exif segment, says `width` × `height`, as a poster's does. */
export const sizedJPEG = (width, height, size = 2048) => file([
  0xff, 0xd8, 0xff, 0xe0, 0, 16, ...ascii("JFIF"), 0, 1, 1, 0, 0, 1, 0, 1, 0, 0,
  0xff, 0xe1, 0, 8, ...ascii("Exif"), 0, 0,
  0xff, 0xc0, 0, 17, 8, ...be16(height), ...be16(width), 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1,
], size);
/** A PNG whose header says `width` × `height`. */
export const sizedPNG = (width, height, size = 2048) => file([
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, ...ascii("IHDR"), ...be32(width), ...be32(height), 8, 6, 0, 0, 0,
], size);

/** POST /api/v1/shares; returns the response and its JSON. */
export async function create(who, details, { vars } = {}) {
  const response = await call("/api/v1/shares", {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-NeatShot-Install": who.install },
    body: JSON.stringify(details),
    ip: who.ip,
    vars,
  });
  return { response, body: await response.json() };
}

export const auth = (token) => ({ Authorization: `Bearer ${token}` });

/** A share whose file is uploaded in one request; returns the create response's JSON. */
export async function shareFile(bytes, type, extra = {}, who = client()) {
  const { response, body } = await create(who, { type, size: bytes.byteLength, ...extra });
  if (response.status !== 201) throw new Error(`create failed: ${response.status} ${JSON.stringify(body)}`);
  const upload = await call(`/api/v1/shares/${body.id}/file`, { method: "PUT", headers: auth(body.token), body: bytes, ip: who.ip });
  if (upload.status !== 200) throw new Error(`upload failed: ${upload.status} ${await upload.text()}`);
  return body;
}
