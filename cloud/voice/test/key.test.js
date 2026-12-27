import { afterEach, describe, expect, it, vi } from "vitest";
import { SECRET, call, client, key, mockSoniox } from "./helpers.js";

afterEach(() => vi.restoreAllMocks());

/** What the Worker sent Soniox in its `index`th request. */
function sent(soniox, index = 0) {
  const [input, init] = soniox.mock.calls[index];
  return { request: new Request(input, init), body: JSON.parse(init.body) };
}

describe("a key", () => {
  it("is a short-lived Soniox key for real-time streams, with where and how to stream", async () => {
    const soniox = mockSoniox();
    const before = Date.now();
    const { response, body } = await key(client());
    expect(response.status).toBe(200);
    expect(response.headers.get("Cache-Control")).toBe("no-store");
    expect(body).toMatchObject({
      websocket_url: "wss://stt-rt.soniox.com/transcribe-websocket", model: "stt-rt-v5", max_session_seconds: 60, single_use: true,
    });
    expect(body.api_key).toMatch(/^snx_temp_test\d+$/);
    expect(body.expires_in).toBeGreaterThanOrEqual(58);
    expect(body.expires_in).toBeLessThanOrEqual(60);
    expect(Date.parse(body.expires_at) - before).toBeLessThanOrEqual(61_000);

    expect(soniox).toHaveBeenCalledTimes(1);
    const { request, body: asked } = sent(soniox);
    expect(request.method).toBe("POST");
    expect(request.headers.get("Authorization")).toBe(`Bearer ${SECRET}`);
    expect(asked).toMatchObject({ usage_type: "transcribe_websocket", expires_in_seconds: 60, max_session_duration_seconds: 60, single_use: true });
  });

  it("tells Soniox nothing about who asked", async () => {
    const soniox = mockSoniox();
    const who = client();
    await key(who);
    await key(who);
    const first = sent(soniox, 0), second = sent(soniox, 1);
    expect(first.body.client_reference_id).toMatch(/^neatshot:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/);
    // A new reference every time, so two keys of one Mac can't be told to belong together.
    expect(second.body.client_reference_id).not.toBe(first.body.client_reference_id);
    for (const { request, body } of [first, second]) {
      const everything = JSON.stringify(body) + JSON.stringify([...request.headers]);
      expect(everything).not.toContain(who.install);
      expect(everything).not.toContain(who.ip.split("::")[0]);
    }
  });

  it("follows the [vars] for its lifetime, its streams and single use", async () => {
    const soniox = mockSoniox();
    const vars = { KEY_TTL_SECONDS: "30", MAX_SESSION_SECONDS: "45", KEY_SINGLE_USE: "false" };
    const { body } = await key(client(), { vars });
    expect(body).toMatchObject({ max_session_seconds: 45, single_use: false });
    expect(body.expires_in).toBeLessThanOrEqual(30);
    expect(sent(soniox).body).toMatchObject({ expires_in_seconds: 30, max_session_duration_seconds: 45, single_use: false });
    // Values Soniox wouldn't take fall back to the defaults.
    await key(client(), { vars: { KEY_TTL_SECONDS: "7200", MAX_SESSION_SECONDS: "0" } });
    expect(sent(soniox, 1).body).toMatchObject({ expires_in_seconds: 60, max_session_duration_seconds: 60 });
  });

  it("needs an install ID", async () => {
    const soniox = mockSoniox();
    for (const install of [undefined, "short", "has spaces in it, so no", "x".repeat(65)]) {
      const headers = install === undefined ? {} : { "X-NeatShot-Install": install };
      const response = await call("/v1/key", { method: "POST", headers });
      expect(response.status).toBe(400);
      expect((await response.json()).error).toBe("invalid_install");
    }
    expect(soniox).not.toHaveBeenCalled();
  });

  it("is only made by POST /v1/key", async () => {
    const soniox = mockSoniox();
    const who = client();
    const get = await call("/v1/key", { headers: { "X-NeatShot-Install": who.install } });
    expect(get.status).toBe(405);
    expect((await get.json()).error).toBe("method_not_allowed");
    for (const path of ["/", "/v1/keys", "/v1/key/extra", "/api/v1/key"]) {
      const response = await call(path, { method: "POST", headers: { "X-NeatShot-Install": who.install } });
      expect(response.status).toBe(404);
      expect((await response.json()).error).toBe("not_found");
    }
    expect(soniox).not.toHaveBeenCalled();
  });
});

describe("no key", () => {
  it("while the kill switch is off", async () => {
    const soniox = mockSoniox();
    const { response, body } = await key(client(), { vars: { VOICE_ENABLED: "false" } });
    expect(response.status).toBe(503);
    expect(body.error).toBe("paused");
    expect(response.headers.get("Retry-After")).toBe("3600");
    expect(soniox).not.toHaveBeenCalled();
  });

  it("until both secrets are set", async () => {
    const soniox = mockSoniox();
    for (const vars of [{ SONIOX_API_KEY: undefined }, { SONIOX_API_KEY: "" }, { HASH_SALT: undefined }, { HASH_SALT: "too-short" }]) {
      const { response, body } = await key(client(), { vars });
      expect(response.status).toBe(503);
      expect(body.error).toBe("not_configured");
    }
    expect(soniox).not.toHaveBeenCalled();
  });

  it("when Soniox refuses or can't be reached, and the secret never shows", async () => {
    const errors = vi.spyOn(console, "error").mockImplementation(() => {});
    const answers = [
      () => Response.json({ error_type: "unauthenticated", message: `Invalid key ${SECRET}` }, { status: 401 }),
      () => Response.json({ error_type: "internal_error" }, { status: 500 }),
      () => Response.json({ expires_at: new Date().toISOString() }, { status: 201 }),
      () => new Response("not json", { status: 201 }),
      () => { throw new TypeError(`connect failed with ${SECRET}`); },
    ];
    for (const answer of answers) {
      mockSoniox(answer);
      const { response, body } = await key(client());
      expect(response.status).toBe(502);
      expect(body.error).toBe("unavailable");
      expect(response.headers.get("Retry-After")).toBe(null);
      expect(JSON.stringify(body)).not.toContain(SECRET);
    }
    expect(JSON.stringify(errors.mock.calls)).not.toContain(SECRET);
  });

  it("when Soniox is over its own limit: try again in a minute", async () => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    mockSoniox(() => Response.json({ error_type: "limit_exceeded" }, { status: 429 }));
    const { response, body } = await key(client());
    expect(response.status).toBe(502);
    expect(body).toMatchObject({ error: "unavailable", retryAfter: 60 });
    expect(response.headers.get("Retry-After")).toBe("60");
  });

  it("counted for a key Soniox didn't make", async () => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    const vars = { INSTALL_KEYS_PER_HOUR: "1" };
    const who = client();
    mockSoniox(() => new Response(null, { status: 503 }));
    expect((await key(who, { vars })).response.status).toBe(502);
    vi.restoreAllMocks();
    mockSoniox();
    expect((await key(who, { vars })).response.status).toBe(200);
    expect((await key(who, { vars })).response.status).toBe(429);
  });
});
