// The app's API: POST /v1/key returns a short-lived Soniox key and where to stream with it. The app keeps the key
// until shortly before it expires and uses it for each label in that time (one label each, when KEY_SINGLE_USE).
import { keyLimits, limits } from "./limits.js";
import { MODEL, WEBSOCKET_URL, mintKey } from "./soniox.js";
import { INSTALL_PATTERN, failure, json, keyedHash, network } from "./util.js";

/** Keys need the Soniox secret, and the keyed hashes a secret of their own; without them nothing is handed out. */
export const isConfigured = (env) =>
  typeof env.HASH_SALT === "string" && env.HASH_SALT.length >= 16 && typeof env.SONIOX_API_KEY === "string" && env.SONIOX_API_KEY.length > 0;

export async function handleAPI(request, env, url) {
  if (url.pathname !== "/v1/key") return failure(404, "not_found", "No such endpoint.");
  if (request.method !== "POST") return failure(405, "method_not_allowed", "Use POST.");
  return createKey(request, env);
}

async function createKey(request, env) {
  if (env.VOICE_ENABLED === "false") return failure(503, "paused", "Spoken labels are paused. Try again later.", { retryAfter: 3600 });
  if (!isConfigured(env)) return failure(503, "not_configured", "Spoken labels aren't set up yet.");
  const install = request.headers.get("X-NeatShot-Install") || "";
  if (!INSTALL_PATTERN.test(install)) return failure(400, "invalid_install", "The request has no install ID.");

  const limit = limits(env);
  const now = Date.now();
  const who = {
    install: await keyedHash(env.HASH_SALT, "install:" + install),
    address: await keyedHash(env.HASH_SALT, "address:" + network(request.headers.get("CF-Connecting-IP"))),
  };
  const counter = keyLimits(env);
  const { refusal } = await counter.take({ ...who, limit, now });
  if (refusal) return failure(refusal.status, refusal.code, refusal.message, { retryAfter: refusal.retryAfter });

  let key;
  try {
    key = await mintKey(env.SONIOX_API_KEY, limit);
  } catch (error) {
    // Not handed out, so not counted.
    await counter.giveBack({ ...who, now });
    console.error("key not made:", error?.message ?? "error");
    return failure(502, "unavailable", "Spoken labels aren't available right now. Try again later.", { retryAfter: error?.status === 429 ? 60 : undefined });
  }
  const left = Math.floor((Date.parse(key.expiresAt) - Date.now()) / 1000);
  return json({
    api_key: key.apiKey,
    expires_at: key.expiresAt,
    // Seconds from now, for a Mac whose clock is off.
    expires_in: Math.max(0, Math.min(limit.ttl, left)),
    websocket_url: WEBSOCKET_URL,
    model: MODEL,
    max_session_seconds: limit.session,
    single_use: limit.singleUse,
  });
}
