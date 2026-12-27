/** The app's random install ID (a UUID, or any 16–64 URL-safe characters), the same one share links use. */
export const INSTALL_PATTERN = /^[A-Za-z0-9_-]{16,64}$/;

const hex = (buffer) => [...new Uint8Array(buffer)].map((b) => b.toString(16).padStart(2, "0")).join("");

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
