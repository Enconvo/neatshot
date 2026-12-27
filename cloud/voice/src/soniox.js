// Soniox's side: the temporary keys the app streams with (soniox.com/docs, Temporary API keys).

export const SONIOX_API = "https://api.soniox.com/v1";
/** Where the app streams audio, and the real-time model it asks for. */
export const WEBSOCKET_URL = "wss://stt-rt.soniox.com/transcribe-websocket";
export const MODEL = "stt-rt-v5";

/** Soniox didn't make a key: its status (0 when it couldn't be reached). The message never holds a secret. */
export class MintError extends Error {
  constructor(status) {
    super(`Soniox refused the temporary key (status ${status})`);
    this.status = status;
  }
}

/**
 * Makes a key that opens real-time streams for `ttl` seconds, each at most `session` seconds long. Soniox only
 * learns a random reference per key: nothing about the app, the person or the address that asked.
 */
export async function mintKey(secret, { ttl, session, singleUse }) {
  let response;
  try {
    response = await fetch(`${SONIOX_API}/auth/temporary-api-key`, {
      method: "POST",
      headers: { Authorization: `Bearer ${secret}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        usage_type: "transcribe_websocket",
        expires_in_seconds: ttl,
        max_session_duration_seconds: session,
        single_use: singleUse,
        client_reference_id: "neatshot:" + crypto.randomUUID(),
      }),
      signal: AbortSignal.timeout(10_000),
    });
  } catch {
    throw new MintError(0);
  }
  if (!response.ok) throw new MintError(response.status);
  const body = await response.json().catch(() => null);
  if (typeof body?.api_key !== "string" || !body.api_key || typeof body.expires_at !== "string" || Number.isNaN(Date.parse(body.expires_at))) {
    throw new MintError(response.status);
  }
  return { apiKey: body.api_key, expiresAt: body.expires_at };
}
