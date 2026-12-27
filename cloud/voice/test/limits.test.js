import { env, runInDurableObject } from "cloudflare:test";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { keyLimits } from "../src/limits.js";
import { network } from "../src/util.js";
import { client, key, mockSoniox } from "./helpers.js";

// A block, not an arrow returning the spy: vitest would call what beforeEach returns as its cleanup.
beforeEach(() => { mockSoniox(); });
afterEach(() => vi.restoreAllMocks());

const counters = () => runInDurableObject(keyLimits(env), (instance, state) =>
  state.storage.sql.exec("SELECT key, period, keys, expires_at FROM counters").toArray());
const globalToday = async () => (await counters()).find((row) => row.key === "g" && row.period === "d" + Math.floor(Date.now() / 86400000))?.keys ?? 0;

/** Asks for a key `count` times; returns the statuses. */
async function keys(who, count, vars) {
  const statuses = [];
  for (let i = 0; i < count; i++) statuses.push((await key(typeof who === "function" ? who(i) : who, { vars })).response.status);
  return statuses;
}

describe("per install", () => {
  it("allows so many keys an hour, then says when to come back", async () => {
    const vars = { INSTALL_KEYS_PER_HOUR: "2" };
    const who = client();
    expect(await keys(who, 2, vars)).toEqual([200, 200]);
    const { response, body } = await key(who, { vars });
    expect(response.status).toBe(429);
    expect(body.error).toBe("rate_limited");
    const wait = Number(response.headers.get("Retry-After"));
    expect(wait).toBeGreaterThan(0);
    expect(wait).toBeLessThanOrEqual(3600);
    expect(body.retryAfter).toBe(wait);
    // From another network the install is still over; another install on its network isn't.
    expect((await key({ install: who.install, ip: "198.51.100.77" }, { vars })).response.status).toBe(429);
    expect((await key({ install: client().install, ip: who.ip }, { vars })).response.status).toBe(200);
  });

  it("allows so many keys a day", async () => {
    const vars = { INSTALL_KEYS_PER_DAY: "2" };
    const who = client();
    expect(await keys(who, 2, vars)).toEqual([200, 200]);
    const { response, body } = await key(who, { vars });
    expect(response.status).toBe(429);
    expect(body.error).toBe("quota_exceeded");
    expect(Number(response.headers.get("Retry-After"))).toBeLessThanOrEqual(86400);
  });

  it("can't get more than its limit by asking all at once", async () => {
    const vars = { INSTALL_KEYS_PER_HOUR: "3" };
    const who = client();
    const responses = await Promise.all(Array.from({ length: 8 }, () => key(who, { vars })));
    const statuses = responses.map(({ response }) => response.status).sort();
    expect(statuses).toEqual([200, 200, 200, 429, 429, 429, 429, 429]);
  });
});

describe("per network", () => {
  it("allows so many keys an hour and a day across installs", async () => {
    const ip = client().ip;
    const fresh = () => ({ install: client().install, ip });
    expect(await keys(fresh, 3, { ADDRESS_KEYS_PER_HOUR: "2" })).toEqual([200, 200, 429]);
    const other = client().ip;
    expect(await keys(() => ({ install: client().install, ip: other }), 3, { ADDRESS_KEYS_PER_DAY: "2" })).toEqual([200, 200, 429]);
  });

  it("counts an IPv6 network by its /64", async () => {
    const vars = { ADDRESS_KEYS_PER_HOUR: "2" };
    const prefix = client().ip.split("::")[0];
    expect((await key({ install: client().install, ip: `${prefix}::1` }, { vars })).response.status).toBe(200);
    expect((await key({ install: client().install, ip: `${prefix}:ffff:ffff:ffff:ffff` }, { vars })).response.status).toBe(200);
    expect((await key({ install: client().install, ip: `${prefix}::abcd` }, { vars })).response.status).toBe(429);
    expect((await key({ install: client().install, ip: `${prefix.replace("2001:db8", "2001:db9")}::1` }, { vars })).response.status).toBe(200);
  });

  it("reads the network an address is in", () => {
    expect(network("203.0.113.9")).toBe("203.0.113.9");
    expect(network("2001:db8:1:2:3:4:5:6")).toBe("2001:db8:1:2::/64");
    expect(network("2001:0DB8:0001:0002::7")).toBe("2001:db8:1:2::/64");
    expect(network("2001:db8::1")).toBe("2001:db8:0:0::/64");
    expect(network("::1")).toBe("0:0:0:0::/64");
    expect(network("::ffff:203.0.113.9")).toBe("203.0.113.9");
    expect(network("")).toBe("unknown");
    expect(network(null)).toBe("unknown");
  });
});

describe("all keys together", () => {
  it("stop at the daily cap, which a refused request doesn't count toward", async () => {
    const vars = { GLOBAL_KEYS_PER_DAY: String((await globalToday()) + 2), INSTALL_KEYS_PER_HOUR: "1" };
    const hog = client();
    expect(await keys(hog, 3, vars)).toEqual([200, 429, 429]);
    // The hog's refusals left the second key for someone else.
    expect((await key(client(), { vars })).response.status).toBe(200);
    const { response, body } = await key(client(), { vars });
    expect(response.status).toBe(429);
    expect(body.error).toBe("busy");
    expect(Number(response.headers.get("Retry-After"))).toBeLessThanOrEqual(86400);
    // 0 turns the cap off.
    expect((await key(client(), { vars: { GLOBAL_KEYS_PER_DAY: "0" } })).response.status).toBe(200);
  });
});

describe("what is kept", () => {
  it("is keyed hashes and counts, never an install ID or an address", async () => {
    const who = client();
    await key(who);
    await key({ install: client().install, ip: "198.51.100.23" });
    const rows = await counters();
    const stored = JSON.stringify(rows);
    expect(stored).not.toContain(who.install);
    expect(stored).not.toContain(who.ip.split("::")[0]);
    expect(stored).not.toContain("198.51.100");
    for (const row of rows) expect(row.key).toMatch(/^(g|[ia]:[0-9a-f]{32})$/);
  });

  it("only until its window ends", async () => {
    await runInDurableObject(keyLimits(env), (instance, state) => {
      state.storage.sql.exec("INSERT INTO counters (key, period, keys, expires_at) VALUES ('i:old', 'h1', 5, ?)", Date.now() - 1);
    });
    await key(client());
    expect((await counters()).some((row) => row.key === "i:old")).toBe(false);
    for (const row of await counters()) expect(row.expires_at).toBeGreaterThan(Date.now());
  });
});
