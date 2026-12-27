const ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
/** 12 base62 characters: 71 random bits, so links can't be guessed or enumerated. */
export const ID_LENGTH = 12;
export const ID_PATTERN = /^[0-9A-Za-z]{12}$/;
/** The app's random install ID (a UUID, or any 16–64 URL-safe characters). */
export const INSTALL_PATTERN = /^[A-Za-z0-9_-]{16,64}$/;

export function newID() {
  let id = "";
  while (id.length < ID_LENGTH) {
    for (const byte of crypto.getRandomValues(new Uint8Array(ID_LENGTH * 2))) {
      // 248 is 4 × 62: skipping the bytes above it keeps every character equally likely.
      if (byte < 248 && id.length < ID_LENGTH) id += ALPHABET[byte % 62];
    }
  }
  return id;
}

/** The secret that uploads and deletes a share. Only its SHA-256 is kept. */
export function newToken() {
  return base64url(crypto.getRandomValues(new Uint8Array(32)));
}

function base64url(bytes) {
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

const hex = (buffer) => [...new Uint8Array(buffer)].map((b) => b.toString(16).padStart(2, "0")).join("");

export async function sha256(text) {
  return hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
}

/** A keyed hash, so a stored install ID or address can't be reversed by trying every value. */
export async function keyedHash(secret, text) {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(text))).slice(0, 32);
}

/**
 * The network a request comes from: an IPv4 address, or the /64 an IPv6 address is in. A home or an office gets a
 * whole /64, so counting single IPv6 addresses would let one Mac hand itself endless new ones.
 */
export function network(ip) {
  const address = (ip || "").trim().toLowerCase();
  if (!address.includes(":")) return address || "unknown";
  // An IPv4 address written as IPv6 (::ffff:203.0.113.9) is that IPv4 address.
  const mapped = /^::ffff:(\d{1,3}(?:\.\d{1,3}){3})$/.exec(address);
  if (mapped) return mapped[1];
  const [head, tail] = address.split("::");
  const left = head ? head.split(":") : [];
  const right = tail ? tail.split(":") : [];
  const groups = tail === undefined ? left : [...left, ...Array(Math.max(0, 8 - left.length - right.length)).fill("0"), ...right];
  return groups.slice(0, 4).map((group) => group.replace(/^0+(?=.)/, "")).join(":") + "::/64";
}

/**
 * Reads a request body up to `maxBytes` bytes without buffering past the limit.
 * Returns `{ bytes }` (a Uint8Array), or `{ tooLarge: true }` as soon as the limit is exceeded.
 */
export async function readBodyBytes(request, maxBytes) {
  const declared = request.headers.get("Content-Length");
  if (declared !== null) {
    const length = Number(declared);
    if (Number.isFinite(length) && length > maxBytes) return { tooLarge: true };
  }
  if (!request.body) return { bytes: new Uint8Array(0) };
  const reader = request.body.getReader();
  const chunks = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel().catch(() => {});
        return { tooLarge: true };
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return { bytes };
}

export async function tokenMatches(token, expectedHash) {
  if (!token || !expectedHash) return false;
  const a = new TextEncoder().encode(await sha256(token)), b = new TextEncoder().encode(expectedHash);
  return a.byteLength === b.byteLength && crypto.subtle.timingSafeEqual(a, b);
}

export function bearer(request) {
  const match = /^Bearer\s+(\S+)$/i.exec(request.headers.get("Authorization") || "");
  return match ? match[1] : null;
}

export function json(body, status = 200, headers = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", "X-Robots-Tag": "noindex", ...headers },
  });
}

/** An API error: `code` is for the app, `message` for a person reading it. */
export function failure(status, code, message, extra = {}) {
  const headers = extra.retryAfter ? { "Retry-After": String(extra.retryAfter) } : {};
  return json({ error: code, message, ...extra }, status, headers);
}

export const fileKey = (id) => `f/${id}`;
export const posterKey = (id) => `p/${id}`;

export function escapeHTML(text) {
  return String(text).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
}
