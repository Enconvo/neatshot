// How many Soniox keys are handed out, and to whom. Every limit can be changed with a [vars] entry in wrangler.toml.
import { DurableObject } from "cloudflare:workers";

export const HOUR = 3600 * 1000;
export const DAY = 24 * HOUR;

function number(value, fallback, min = 0, max = Number.MAX_SAFE_INTEGER) {
  const parsed = Number(value);
  return value !== undefined && value !== "" && Number.isFinite(parsed) && parsed >= min && parsed <= max ? Math.floor(parsed) : fallback;
}

export function limits(env) {
  return {
    // Soniox takes 1–3600 s for a key and 1–18000 s for a stream.
    ttl: number(env.KEY_TTL_SECONDS, 60, 1, 3600),
    session: number(env.MAX_SESSION_SECONDS, 60, 1, 18000),
    singleUse: env.KEY_SINGLE_USE === "true",
    install: { hour: number(env.INSTALL_KEYS_PER_HOUR, 60), day: number(env.INSTALL_KEYS_PER_DAY, 300) },
    address: { hour: number(env.ADDRESS_KEYS_PER_HOUR, 120), day: number(env.ADDRESS_KEYS_PER_DAY, 600) },
    // All keys together, so a free service can't run up an unbounded bill. 0 turns the cap off.
    globalDay: number(env.GLOBAL_KEYS_PER_DAY, 50000),
  };
}

const windows = (now) => ({ hour: "h" + Math.floor(now / HOUR), day: "d" + Math.floor(now / DAY) });
const untilNextHour = (now) => Math.ceil((HOUR - (now % HOUR)) / 1000);
const untilNextDay = (now) => Math.ceil((DAY - (now % DAY)) / 1000);

/** The counters a key for `install` from `address` adds to: per hour and per day, and the day's total. */
function counters(install, address, now) {
  const { hour, day } = windows(now);
  const hourEnds = now + untilNextHour(now) * 1000, dayEnds = now + untilNextDay(now) * 1000;
  return [
    { key: "i:" + install, period: hour, expires: hourEnds }, { key: "i:" + install, period: day, expires: dayEnds },
    { key: "a:" + address, period: hour, expires: hourEnds }, { key: "a:" + address, period: day, expires: dayEnds },
    { key: "g", period: day, expires: dayEnds },
  ];
}

/**
 * Counts the keys handed out: per install (i:), per network (a:) and in all (g), per hour (h…) and day (d…). One
 * object takes every request in turn, and each call reads and writes its counts without waiting on anything, so two
 * requests at once can't both get the last key. Only keyed hashes are kept, and a window's counts are deleted once it
 * ends. A refused request counts nothing: one install over its limit can't use up everyone's.
 */
export class KeyLimits extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.sql.exec(`CREATE TABLE IF NOT EXISTS counters (
      key TEXT NOT NULL, period TEXT NOT NULL, keys INTEGER NOT NULL, expires_at INTEGER NOT NULL, PRIMARY KEY (key, period))`);
    this.sql.exec("CREATE INDEX IF NOT EXISTS counters_expires ON counters (expires_at)");
  }

  /** Counts one key when every limit allows it. Returns `{}`, or `{ refusal }` with nothing counted. */
  take({ install, address, limit, now = Date.now() }) {
    this.sql.exec("DELETE FROM counters WHERE expires_at <= ?", now);
    const { hour, day } = windows(now);
    const count = (key, period) => this.sql.exec("SELECT keys FROM counters WHERE key = ? AND period = ?", key, period).toArray()[0]?.keys ?? 0;
    for (const [key, rule] of [["i:" + install, limit.install], ["a:" + address, limit.address]]) {
      if (count(key, hour) >= rule.hour) {
        return { refusal: { status: 429, code: "rate_limited", message: "Too many spoken labels in the last hour. Try again later.", retryAfter: untilNextHour(now) } };
      }
      if (count(key, day) >= rule.day) {
        return { refusal: { status: 429, code: "quota_exceeded", message: "Today's spoken labels are used up. Try again tomorrow.", retryAfter: untilNextDay(now) } };
      }
    }
    if (limit.globalDay > 0 && count("g", day) >= limit.globalDay) {
      return { refusal: { status: 429, code: "busy", message: "Spoken labels are busy right now. Try again later.", retryAfter: untilNextDay(now) } };
    }
    for (const { key, period, expires } of counters(install, address, now)) {
      this.sql.exec(`INSERT INTO counters (key, period, keys, expires_at) VALUES (?, ?, 1, ?)
        ON CONFLICT (key, period) DO UPDATE SET keys = keys + 1`, key, period, expires);
    }
    return {};
  }

  /** Takes back a key `take` counted at `now` that Soniox didn't make. */
  giveBack({ install, address, now }) {
    for (const { key, period } of counters(install, address, now)) {
      this.sql.exec("UPDATE counters SET keys = keys - 1 WHERE key = ? AND period = ? AND keys > 0", key, period);
    }
  }
}

/** The one object that counts. */
export const keyLimits = (env) => env.LIMITS.get(env.LIMITS.idFromName("global"));
