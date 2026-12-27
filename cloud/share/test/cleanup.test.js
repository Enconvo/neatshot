import { createExecutionContext, createScheduledController, env, waitOnExecutionContext } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { MB } from "../src/formats.js";
import worker from "../src/index.js";
import { auth, call, create, client, jpeg, mp4, png, shareFile } from "./helpers.js";

async function runCron() {
  const ctx = createExecutionContext();
  await worker.scheduled(createScheduledController({ cron: "*/10 * * * *" }), env, ctx);
  await waitOnExecutionContext(ctx);
}

const row = (id) => env.DB.prepare("SELECT id FROM shares WHERE id = ?").bind(id).first();

describe("the cleanup every 10 minutes", () => {
  it("deletes expired links and their files, and keeps the rest", async () => {
    const who = client();
    const poster = jpeg(512);
    const { body: expired } = await create(who, { type: "video/mp4", size: 4096, poster: { type: "image/jpeg", size: 512 } });
    await call(`/api/v1/shares/${expired.id}/poster`, { method: "PUT", headers: auth(expired.token), body: poster, ip: who.ip });
    await call(`/api/v1/shares/${expired.id}/file`, { method: "PUT", headers: auth(expired.token), body: mp4(4096), ip: who.ip });
    const live = await shareFile(png(), "image/png");
    await env.DB.prepare("UPDATE shares SET expires_at = ? WHERE id = ?").bind(Date.now() - 1, expired.id).run();
    expect(await env.FILES.head(`p/${expired.id}`)).not.toBe(null);

    await runCron();
    expect(await row(expired.id)).toBe(null);
    expect(await env.FILES.head(`f/${expired.id}`)).toBe(null);
    expect(await env.FILES.head(`p/${expired.id}`)).toBe(null);
    expect(await row(live.id)).not.toBe(null);
    expect(await env.FILES.head(`f/${live.id}`)).not.toBe(null);
  });

  it("deletes a link older than a day, whatever its expiry says", async () => {
    const old = await shareFile(png(), "image/png");
    const live = await shareFile(png(), "image/png");
    // A link made when 30 days were offered, 25 hours ago.
    const now = Date.now();
    await env.DB.prepare("UPDATE shares SET created_at = ?, expires_at = ? WHERE id = ?").bind(now - 25 * 3600000, now + 29 * 86400000, old.id).run();
    await runCron();
    expect(await row(old.id)).toBe(null);
    expect(await env.FILES.head(`f/${old.id}`)).toBe(null);
    expect(await row(live.id)).not.toBe(null);
  });

  it("the 1-day migration ends older links 1 day after they were made", async () => {
    const long = await shareFile(png(), "image/png");
    const short = await shareFile(png(), "image/png");
    const { created_at } = await env.DB.prepare("SELECT created_at FROM shares WHERE id = ?").bind(long.id).first();
    await env.DB.prepare("UPDATE shares SET expires_at = ? WHERE id = ?").bind(created_at + 30 * 86400000, long.id).run();
    await env.DB.prepare("UPDATE shares SET expires_at = created_at + 3600000 WHERE id = ?").bind(short.id).run();
    const migration = env.TEST_MIGRATIONS.find((m) => m.name.startsWith("0002"));
    for (const query of migration.queries) await env.DB.prepare(query).run();
    const expiry = async (id) => (await env.DB.prepare("SELECT created_at, expires_at FROM shares WHERE id = ?").bind(id).first());
    const longRow = await expiry(long.id), shortRow = await expiry(short.id);
    expect(longRow.expires_at - longRow.created_at).toBe(86400000);
    expect(shortRow.expires_at - shortRow.created_at).toBe(3600000);
  });

  it("aborts uploads that never finished", async () => {
    const vars = { SINGLE_UPLOAD_MB: "1", PART_MB: "5" };
    const who = client();
    const { body: share } = await create(who, { type: "video/mp4", size: 6 * MB }, { vars });
    const part = await call(`/api/v1/shares/${share.id}/parts/1`, { method: "PUT", headers: auth(share.token), body: mp4(5 * MB), ip: who.ip, vars });
    expect(part.status).toBe(200);
    const { body: recent } = await create(who, { type: "image/png", size: 2048 });
    await env.DB.prepare("UPDATE shares SET created_at = ? WHERE id = ?").bind(Date.now() - 25 * 3600000, share.id).run();
    const { upload_id: uploadID } = await env.DB.prepare("SELECT upload_id FROM shares WHERE id = ?").bind(share.id).first();

    await runCron();
    expect(await row(share.id)).toBe(null);
    // The upload can't be completed any more.
    await expect(env.FILES.resumeMultipartUpload(`f/${share.id}`, uploadID).complete([{ partNumber: 1, etag: (await part.json()).etag }])).rejects.toThrow();
    // A share being uploaded right now is left alone.
    expect(await row(recent.id)).not.toBe(null);
    // The link says the upload didn't finish.
    const page = await call(`/${share.id}`);
    expect(page.status).toBe(410);
    expect(await page.text()).toContain("This upload didn&#39;t finish");
  });

  it("gives up on an upload once its window has passed, not before", async () => {
    const who = client();
    const { body: slow } = await create(who, { type: "image/png", size: 2048 });
    const { body: due } = await create(who, { type: "image/png", size: 2048 });
    const now = Date.now();
    await env.DB.prepare("UPDATE shares SET created_at = ? WHERE id = ?").bind(now - 2 * 3600000 + 60000, slow.id).run();
    await env.DB.prepare("UPDATE shares SET created_at = ? WHERE id = ?").bind(now - 2 * 3600000 - 1000, due.id).run();
    await runCron();
    expect(await row(slow.id)).not.toBe(null);
    expect(await row(due.id)).toBe(null);
  });

  it("cleans up hidden pending shares and aborts their multipart uploads", async () => {
    const vars = { SINGLE_UPLOAD_MB: "1", PART_MB: "5" };
    const who = client();
    const { body: share } = await create(who, { type: "video/mp4", size: 6 * MB }, { vars });
    const part = await call(`/api/v1/shares/${share.id}/parts/1`, { method: "PUT", headers: auth(share.token), body: mp4(5 * MB), ip: who.ip, vars });
    expect(part.status).toBe(200);
    const { upload_id: uploadID } = await env.DB.prepare("SELECT upload_id FROM shares WHERE id = ?").bind(share.id).first();
    // Hide the pending share via report, then age it past the 2-hour upload window (still well before 24h expiry).
    const reported = await call(`/${share.id}/report`, {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: "reason=csam",
      ip: client().ip,
    });
    expect(reported.status).toBe(200);
    await env.DB.prepare("UPDATE shares SET created_at = ? WHERE id = ?").bind(Date.now() - 2 * 3600000 - 1000, share.id).run();

    await runCron();
    expect(await row(share.id)).toBe(null);
    await expect(env.FILES.resumeMultipartUpload(`f/${share.id}`, uploadID).complete([{ partNumber: 1, etag: (await part.json()).etag }])).rejects.toThrow();
    const page = await call(`/${share.id}`);
    expect(page.status).toBe(410);
    expect(await page.text()).toContain("This upload didn&#39;t finish");
  });

  it("forgets counters whose window ended, and old reports", async () => {
    const now = Date.now();
    await env.DB.batch([
      env.DB.prepare("INSERT INTO counters (key, period, uploads, bytes, expires_at) VALUES ('i:old', 'h1', 1, 1, ?)").bind(now - 1),
      env.DB.prepare("INSERT INTO counters (key, period, uploads, bytes, expires_at) VALUES ('i:new', 'h2', 1, 1, ?)").bind(now + 3600000),
      env.DB.prepare("INSERT INTO reports (share_id, reason, reporter_hash, created_at) VALUES ('AAAAAAAAAAAA', 'spam', 'x', ?)").bind(now - 91 * 86400000),
      env.DB.prepare("INSERT INTO reports (share_id, reason, reporter_hash, created_at) VALUES ('BBBBBBBBBBBB', 'spam', 'x', ?)").bind(now),
    ]);
    await runCron();
    const keys = (await env.DB.prepare("SELECT key FROM counters WHERE key IN ('i:old', 'i:new')").all()).results.map((r) => r.key);
    expect(keys).toEqual(["i:new"]);
    const reports = (await env.DB.prepare("SELECT share_id FROM reports WHERE share_id IN ('AAAAAAAAAAAA', 'BBBBBBBBBBBB')").all()).results;
    expect(reports.map((r) => r.share_id)).toEqual(["BBBBBBBBBBBB"]);
  });
});
