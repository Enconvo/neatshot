import { env } from "cloudflare:test";
import { vi } from "vitest";
import worker from "../src/index.js";

export const ORIGIN = "https://voice.neatshot.app";
export const SECRET = env.SONIOX_API_KEY;

/** A new app install on a new network, so one test's limits never count another's keys. */
export function client() {
  const word = () => Math.floor(Math.random() * 0xffff).toString(16);
  return { install: crypto.randomUUID(), ip: `2001:db8:${word()}:${word()}::${word()}` };
}

/** Calls the Worker as Cloudflare would, with `vars` replacing wrangler.toml's [vars]. */
export async function call(path, { method = "GET", headers = {}, body, vars = {}, ip = "203.0.113.9" } = {}) {
  const init = { method, headers: { "CF-Connecting-IP": ip, ...headers } };
  if (body !== undefined) init.body = body;
  return worker.fetch(new Request(ORIGIN + path, init), { ...env, ...vars });
}

/** POST /v1/key for `who`; returns the response and its JSON. */
export async function key(who, { vars } = {}) {
  const response = await call("/v1/key", { method: "POST", headers: { "X-NeatShot-Install": who.install }, ip: who.ip, vars });
  return { response, body: await response.json() };
}

/**
 * Stands in for Soniox's temporary key endpoint. `answer` gets the request's JSON and returns a Response; by default
 * every key is made, valid for the seconds asked. Returns the spy, whose calls are the requests Soniox got.
 */
export function mockSoniox(answer = defaultAnswer) {
  return vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
    const request = new Request(input, init);
    if (request.url !== "https://api.soniox.com/v1/auth/temporary-api-key") throw new Error("unexpected fetch: " + request.url);
    return answer(await request.json(), request);
  });
}

let minted = 0;
function defaultAnswer(body) {
  minted += 1;
  const expiresAt = new Date(Date.now() + body.expires_in_seconds * 1000).toISOString();
  return Response.json({ api_key: `snx_temp_test${minted}`, expires_at: expiresAt }, { status: 201 });
}
