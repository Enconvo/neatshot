import { DAY, ENDED_MEMORY, HOUR, MAX_EXPIRY, limits } from "./formats.js";
import { fileKey, posterKey, sha256 } from "./util.js";

export async function findShare(env, id) {
  return env.DB.prepare("SELECT * FROM shares WHERE id = ?").bind(id).first();
}

/** Why a link ended, once its share is deleted: expired, deleted (by the person who shared it), removed (by a review)
 *  or unfinished (its file never arrived). Kept only as a hash of the ID, for ENDED_MEMORY. */
const endedKey = (id) => sha256("ended:" + id);

export async function findEnded(env, id) {
  return (await env.DB.prepare("SELECT reason FROM ended WHERE id_hash = ?").bind(await endedKey(id)).first())?.reason ?? null;
}

/** Whether a share's file has had its time to arrive: an upload past this is refused, and its link has ended. */
export function uploadGaveUp(env, share, now = Date.now()) {
  return share.state === "pending" && now - share.created_at >= limits(env).uploadWindow;
}

/** Whether a share can be shown now: uploaded, not hidden, not expired. */
export function isLive(share, now = Date.now()) {
  return share?.state === "ready" && share.expires_at > now;
}

const windows = (now) => ({ hour: "h" + Math.floor(now / HOUR), day: "d" + Math.floor(now / DAY) });
const hourEnds = (now) => (Math.floor(now / HOUR) + 1) * HOUR;
const dayEnds = (now) => (Math.floor(now / DAY) + 1) * DAY;
const untilNextHour = (now) => Math.max(1, Math.ceil((hourEnds(now) - now) / 1000));
const untilNextDay = (now) => Math.max(1, Math.ceil((dayEnds(now) - now) / 1000));

/**
 * Atomically checks and reserves an upload of `bytes` against the limits for the install, the network and the whole
 * service. Either all counters are incremented together and `{ reservation }` is returned, or none are touched and
 * `{ refusal }` explains which limit stopped it.
 */
export async function reserveUploadQuota(env, limit, { install, address, bytes, now }) {
  const { hour, day } = windows(now);
  const keys = ["i:" + install, "a:" + address, "g"];
  const hEnd = hourEnds(now), dEnd = dayEnds(now);
  const globalCap = limit.globalDayBytes > 0 ? limit.globalDayBytes : null;

  const [admitted, snapshot] = await env.DB.batch([
    env.DB.prepare(
      `WITH wanted(key, period, bytes, expires_at, max_uploads, max_bytes) AS (
         VALUES
           (?, ?, ?, ?, ?, NULL),
           (?, ?, ?, ?, ?, ?),
           (?, ?, ?, ?, ?, NULL),
           (?, ?, ?, ?, ?, ?),
           ('g', ?, ?, ?, NULL, ?)
       ),
       allowed AS (
         SELECT NOT EXISTS (
           SELECT 1
           FROM wanted w
           LEFT JOIN counters c ON c.key = w.key AND c.period = w.period
           WHERE (w.max_uploads IS NOT NULL AND COALESCE(c.uploads, 0) + 1 > w.max_uploads)
              OR (w.max_bytes IS NOT NULL AND COALESCE(c.bytes, 0) + w.bytes > w.max_bytes)
         ) AS ok
       )
       INSERT INTO counters (key, period, uploads, bytes, expires_at)
       SELECT w.key, w.period, 1, w.bytes, w.expires_at
       FROM wanted w, allowed a
       WHERE a.ok = 1
       ON CONFLICT (key, period) DO UPDATE SET
         uploads = uploads + 1,
         bytes = bytes + excluded.bytes,
         expires_at = excluded.expires_at
       RETURNING key`)
      .bind(
        keys[0], hour, bytes, hEnd, limit.install.hour,
        keys[0], day, bytes, dEnd, limit.install.day, limit.install.dayBytes,
        keys[1], hour, bytes, hEnd, limit.address.hour,
        keys[1], day, bytes, dEnd, limit.address.day, limit.address.dayBytes,
        day, bytes, dEnd, globalCap,
      ),
    env.DB.prepare("SELECT key, period, uploads, bytes FROM counters WHERE key IN (?, ?, ?) AND period IN (?, ?)")
      .bind(...keys, hour, day),
  ]);

  if (admitted.results.length > 0) {
    return { reservation: { keys, hour, day, bytes } };
  }

  const results = snapshot.results;
  const count = (key, period) => results.find((row) => row.key === key && row.period === period) ?? { uploads: 0, bytes: 0 };
  for (const [key, rule] of [[keys[0], limit.install], [keys[1], limit.address]]) {
    if (count(key, hour).uploads >= rule.hour) {
      return { refusal: { status: 429, code: "rate_limited", message: "Too many shares in the last hour. Try again later.", retryAfter: untilNextHour(now) } };
    }
    if (count(key, day).uploads >= rule.day || count(key, day).bytes + bytes > rule.dayBytes) {
      return { refusal: { status: 429, code: "quota_exceeded", message: "The daily sharing limit is reached. Try again tomorrow.", retryAfter: untilNextDay(now) } };
    }
  }
  if (limit.globalDayBytes > 0 && count("g", day).bytes + bytes > limit.globalDayBytes) {
    return { refusal: { status: 503, code: "busy", message: "Sharing is busy right now. Try again later.", retryAfter: untilNextHour(now) } };
  }
  return { refusal: { status: 429, code: "rate_limited", message: "Too many shares in the last hour. Try again later.", retryAfter: untilNextHour(now) } };
}

/** Undoes a quota reservation when creating the share or its multipart upload fails after admission. */
export async function releaseUploadQuota(env, reservation) {
  if (!reservation) return;
  const { keys, hour, day, bytes } = reservation;
  const refund = (key, period) => env.DB.prepare(
    "UPDATE counters SET uploads = MAX(0, uploads - 1), bytes = MAX(0, bytes - ?) WHERE key = ? AND period = ?",
  ).bind(bytes, key, period);
  await env.DB.batch([
    refund(keys[0], hour), refund(keys[0], day),
    refund(keys[1], hour), refund(keys[1], day),
    refund("g", day),
  ]);
}

/** Counts a report from `address`; false once it sent too many this hour. */
export async function countReport(env, limit, address, now) {
  const { hour } = windows(now);
  const row = await env.DB.prepare(
    `INSERT INTO counters (key, period, uploads, bytes, expires_at) VALUES (?, ?, 1, 0, ?)
     ON CONFLICT (key, period) DO UPDATE SET uploads = uploads + 1 RETURNING uploads`)
    .bind("r:" + address, hour, hourEnds(now)).first();
  return row.uploads <= limit.reportsPerHour;
}

/** Removes shares and their files, also an upload still in progress, and notes why each link ended (`reason`, or
 *  `reason(share)`). At most 100 at a time. */
export async function removeShares(env, shares, reason, now = Date.now()) {
  if (!shares.length) return;
  for (const share of shares) {
    if (share.upload_id) {
      try { await env.FILES.resumeMultipartUpload(fileKey(share.id), share.upload_id).abort(); } catch { /* Already completed or aborted. */ }
    }
  }
  await env.FILES.delete(shares.flatMap((share) => [fileKey(share.id), posterKey(share.id)]));
  const ids = shares.map((share) => share.id);
  const ended = await Promise.all(shares.map(async (share) => env.DB.prepare(
    "INSERT INTO ended (id_hash, reason, ended_at) VALUES (?, ?, ?) ON CONFLICT (id_hash) DO UPDATE SET reason = excluded.reason, ended_at = excluded.ended_at")
    .bind(await endedKey(share.id), typeof reason === "function" ? reason(share) : reason, now)));
  await env.DB.batch([env.DB.prepare(`DELETE FROM shares WHERE id IN (${ids.map(() => "?").join(", ")})`).bind(...ids), ...ended]);
}

/** Why a share the cron job removes ended: its file never arrived, or its time was up. */
const lapsed = (share) => (share.state === "pending" || (share.state === "hidden" && !share.etag) ? "unfinished" : "expired");

/** The cron job: removes expired shares and uploads that never finished, then the counters, reports and ended links
 *  nothing needs any more. A share older than the longest lifetime goes too, whatever its expiry says. */
export async function cleanUp(env, now = Date.now()) {
  let removed = 0;
  // A cron run may take minutes; 50 rounds of 100 is plenty for ten minutes of shares.
  for (let round = 0; round < 50; round++) {
    const windowCutoff = now - limits(env).uploadWindow;
    const { results } = await env.DB.prepare(
      `SELECT id, state, upload_id, etag FROM shares
       WHERE expires_at <= ? OR created_at <= ? OR (state = 'pending' AND created_at <= ?) OR (state = 'hidden' AND etag IS NULL AND created_at <= ?)
       LIMIT 100`)
      .bind(now, now - MAX_EXPIRY * 1000, windowCutoff, windowCutoff).all();
    await removeShares(env, results, lapsed, now);
    removed += results.length;
    if (results.length < 100) break;
  }
  await env.DB.batch([
    env.DB.prepare("DELETE FROM counters WHERE expires_at <= ?").bind(now),
    env.DB.prepare("DELETE FROM reports WHERE created_at <= ?").bind(now - 90 * DAY),
    env.DB.prepare("DELETE FROM ended WHERE ended_at <= ?").bind(now - ENDED_MEMORY),
  ]);
  return removed;
}
