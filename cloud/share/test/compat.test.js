// NeatShot 1.2.0 (released 2026-10-26) talks to whichever Worker is live. These replay its requests as its ShareClient
// and ShareUpload make them (Sources/ShareCloud.swift at bdbabe8), against the database after every migration, and
// check that each answer has what 1.2.0 reads from it. 1.2.0 copies a link only once its upload has finished.
import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { HOUR, MB } from "../src/formats.js";
import { ORIGIN, call, gif, mp4, png, sizedJPEG } from "./helpers.js";

/** One 1.2.0 install, on a network of its own. Its install ID is a UUID's uppercase string. */
function app() {
  const word = () => Math.floor(Math.random() * 0xffff).toString(16);
  return { install: crypto.randomUUID().toUpperCase(), ip: `2001:db8:${word()}:${word()}::${word()}` };
}

/** What JSONSerialization writes: it escapes "/". */
const serialized = (object) => JSON.stringify(object).replaceAll("/", "\\/");

/** A request as ShareClient.request(_:method:token:json:) makes it, with its session's User-Agent; an upload sets
 *  its own Content-Type, and the create adds the install ID. */
function send(who, path, { method, token, json, type, body, install, vars } = {}) {
  const headers = { "User-Agent": "NeatShot/1.2.0" };
  if (token) headers.Authorization = "Bearer " + token;
  if (json) {
    headers["Content-Type"] = "application/json";
    body = serialized(json);
  }
  if (type) headers["Content-Type"] = type;
  if (install) headers["X-NeatShot-Install"] = install;
  return call("/api/v1/" + path, { method, headers, body, ip: who.ip, vars });
}

/** An answer as ShareClient.decode reads it: any 2xx with its JSON object (or none), else the refusal it explains. */
async function decoded(response) {
  let body = {};
  try {
    const value = JSON.parse(await response.text());
    if (value && typeof value === "object" && !Array.isArray(value)) body = value;
  } catch {}
  const ok = response.status >= 200 && response.status < 300;
  const retryAfter = Number.isInteger(body.retryAfter) ? body.retryAfter : Number(response.headers.get("Retry-After")) || null;
  return ok ? { ok, status: response.status, body }
    : { ok, status: response.status, code: body.error ?? `http_${response.status}`, retryAfter, limit: Number.isInteger(body.limit) ? body.limit : null };
}

/** POST shares, with the details ShareUpload.start sends: always 1 day (86400 s) as 1.2.0 asks. */
function createShare(who, file, { width, height, density, duration, poster, vars } = {}) {
  const details = { type: file.type, size: file.bytes.byteLength, expiresIn: 86400 };
  if (width !== undefined) details.width = width;
  if (height !== undefined) details.height = height;
  if (density !== undefined) details.density = density;
  if (duration !== undefined) details.duration = duration;
  if (poster) details.poster = { type: "image/jpeg", size: poster.byteLength };
  return send(who, "shares", { method: "POST", json: details, install: who.install, vars });
}

/** One share sent as 1.2.0's ShareUpload sends it: the create, the poster, then the file in one PUT, or in parts and
 *  a complete. Every answer must be one 1.2.0 goes on from; returns the share's details and the file's answer. */
async function share120(who, file, options = {}) {
  const { poster, vars } = options;
  const created = await decoded(await createShare(who, file, options));
  expect(created.status).toBe(201);
  // What ShareUpload.start needs, or it fails the share as an answer it doesn't understand.
  const { id, token, url, expiresAt, upload } = created.body;
  expect(typeof id).toBe("string");
  expect(typeof token).toBe("string");
  expect(url).toBe(`${ORIGIN}/${id}`);
  // ISO8601DateFormatter reads it with fractional seconds, or without.
  expect(expiresAt).toMatch(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{3})?Z$/);
  expect(upload).toBeTypeOf("object");

  if (poster) {
    const sent = await decoded(await send(who, `shares/${id}/poster`, { method: "PUT", token, type: "image/jpeg", body: poster, vars }));
    expect(sent.ok).toBe(true);
  }
  let finished;
  if (upload.method === "multipart") {
    expect(Number.isInteger(upload.partSize) && upload.partSize > 0).toBe(true);
    expect(Number.isInteger(upload.parts) && upload.parts > 0).toBe(true);
    const etags = [];
    for (let number = 1; number <= upload.parts; number++) {
      const part = file.bytes.subarray((number - 1) * upload.partSize, number * upload.partSize);
      const sent = await decoded(await send(who, `shares/${id}/parts/${number}`, { method: "PUT", token, type: "application/octet-stream", body: part, vars }));
      expect(sent.ok).toBe(true);
      expect(typeof sent.body.etag).toBe("string");
      etags.push({ partNumber: number, etag: sent.body.etag });
    }
    finished = await decoded(await send(who, `shares/${id}/complete`, { method: "POST", token, json: { parts: etags }, vars }));
  } else {
    finished = await decoded(await send(who, `shares/${id}/file`, { method: "PUT", token, type: file.type, body: file.bytes, vars }));
  }
  expect(finished.ok).toBe(true);
  return { id, token, url, upload, finished };
}

/** ShareClient.delete: a share the server no longer has (404) counts as deleted too. */
async function delete120(who, id, token) {
  const answer = await decoded(await send(who, `shares/${id}`, { method: "DELETE", token }));
  return answer.ok || answer.status === 404;
}

describe("the 1.2.0 app, after migrations 0003 and 0004", () => {
  it("shares a screenshot in one PUT, and deletes it", async () => {
    const who = app(), bytes = png(4096);
    const share = await share120(who, { type: "image/png", bytes }, { width: 2880, height: 1800, density: 2 });
    expect(share.upload.method).toBe("single");
    expect(share.finished.status).toBe(200);
    expect(share.finished.body.url).toBe(share.url);

    const page = await call(`/${share.id}`);
    expect(page.status).toBe(200);
    expect(await page.text()).toContain(`<img class="media" src="/${share.id}/raw"`);
    const raw = await call(`/${share.id}/raw`);
    expect(raw.headers.get("Content-Type")).toBe("image/png");
    expect(new Uint8Array(await raw.arrayBuffer())).toEqual(bytes);

    // From Settings › Sharing; a second try (its first answer lost) still counts as deleted.
    const deleted = await decoded(await send(who, `shares/${share.id}`, { method: "DELETE", token: share.token }));
    expect(deleted.status).toBe(204);
    expect(await delete120(who, share.id, share.token)).toBe(true);
    expect((await call(`/${share.id}`)).status).toBe(410);
    expect((await call(`/${share.id}/raw`)).status).toBe(410);
  });

  it("shares a big screenshot with its poster first", async () => {
    const who = app();
    const share = await share120(who, { type: "image/png", bytes: png(8192) }, { width: 5120, height: 2880, density: 2, poster: sizedJPEG(2400, 1350) });
    const page = await (await call(`/${share.id}`)).text();
    expect(page).toContain(`<meta property="og:image" content="${ORIGIN}/${share.id}/poster">`);
    expect(page).toContain(`<meta property="og:image:width" content="2400">\n<meta property="og:image:height" content="1350">`);
    expect((await call(`/${share.id}/poster`)).headers.get("Content-Type")).toBe("image/jpeg");
  });

  it("shares a GIF with its poster", async () => {
    const who = app();
    const share = await share120(who, { type: "image/gif", bytes: gif(4096) }, { width: 800, height: 500, poster: sizedJPEG(800, 500) });
    expect(share.upload.method).toBe("single");
    const page = await call(`/${share.id}`);
    expect(page.status).toBe(200);
    expect(await page.text()).toContain(`<img class="media" src="/${share.id}/raw"`);
  });

  it("shares a recording in parts, with its poster", async () => {
    const who = app(), vars = { SINGLE_UPLOAD_MB: "1", PART_MB: "5" }, bytes = mp4(11 * MB);
    const share = await share120(who, { type: "video/mp4", bytes }, { width: 1920, height: 1080, duration: 12.5, poster: sizedJPEG(1920, 1080), vars });
    expect(share.upload).toMatchObject({ method: "multipart", partSize: 5 * MB, parts: 3 });
    expect(share.finished.status).toBe(200);
    expect(share.finished.body.url).toBe(share.url);
    const page = await (await call(`/${share.id}`)).text();
    expect(page).toContain(`<video class="media" src="/${share.id}/raw" controls playsinline preload="metadata" poster="/${share.id}/poster"`);
    expect((await call(`/${share.id}/raw`)).headers.get("Content-Length")).toBe(String(11 * MB));
  });

  it("takes a try whose first answer was lost as done", async () => {
    // ShareUpload.run goes on when a later try of the file or the complete hears "already_uploaded".
    const who = app(), bytes = png();
    const single = await share120(who, { type: "image/png", bytes });
    const again = await decoded(await send(who, `shares/${single.id}/file`, { method: "PUT", token: single.token, type: "image/png", body: bytes }));
    expect(again).toMatchObject({ status: 409, code: "already_uploaded" });

    const vars = { SINGLE_UPLOAD_MB: "1", PART_MB: "5" };
    const parts = await share120(who, { type: "video/mp4", bytes: mp4(6 * MB) }, { vars });
    const complete = await decoded(await send(who, `shares/${parts.id}/complete`, { method: "POST", token: parts.token, json: { parts: [] }, vars }));
    expect(complete).toMatchObject({ status: 409, code: "already_uploaded" });
  });

  it("deletes a share whose upload failed", async () => {
    // ShareUpload.finish deletes what it made when the upload fails or is cancelled, here after the poster.
    const who = app(), poster = sizedJPEG(1920, 1080);
    const created = await decoded(await createShare(who, { type: "video/mp4", bytes: mp4(8192) }, { width: 1920, height: 1080, duration: 4, poster }));
    const { id, token } = created.body;
    expect((await decoded(await send(who, `shares/${id}/poster`, { method: "PUT", token, type: "image/jpeg", body: poster }))).ok).toBe(true);
    expect(await delete120(who, id, token)).toBe(true);
    expect(await env.DB.prepare("SELECT id FROM shares WHERE id = ?").bind(id).first()).toBeNull();
    expect((await env.FILES.head(`p/${id}`))).toBeNull();
  });

  it("gets the refusals it explains, with what it reads from them", async () => {
    const who = app();
    const tooBig = await decoded(await createShare(who, { type: "image/png", bytes: { byteLength: 25 * MB + 1 } }));
    expect(tooBig).toMatchObject({ status: 413, code: "too_large", limit: 25 * MB });
    const posterTooBig = await decoded(await createShare(who, { type: "video/mp4", bytes: mp4() }, { poster: { byteLength: 2 * MB + 1 } }));
    expect(posterTooBig).toMatchObject({ status: 413, code: "poster_too_large", limit: 2 * MB });
    expect(await decoded(await createShare(who, { type: "image/heic", bytes: png() }))).toMatchObject({ status: 415, code: "unsupported_type" });

    const paused = await decoded(await createShare(who, { type: "image/png", bytes: png() }, { vars: { UPLOADS_ENABLED: "false" } }));
    expect(paused).toMatchObject({ status: 503, code: "paused", retryAfter: 3600 });

    const vars = { INSTALL_UPLOADS_PER_HOUR: "1" }, busy = app();
    expect((await decoded(await createShare(busy, { type: "image/png", bytes: png() }, { vars }))).status).toBe(201);
    const limited = await decoded(await createShare(busy, { type: "image/png", bytes: png() }, { vars }));
    expect(limited.code).toBe("rate_limited");
    expect(limited.retryAfter).toBeGreaterThan(0);

    const share = await share120(who, { type: "image/png", bytes: png() });
    expect(await decoded(await send(who, `shares/${share.id}`, { method: "DELETE", token: "not-its-token" }))).toMatchObject({ status: 403, code: "forbidden" });
  });

  it("finishes the shares it began with the live Worker, and those show as they did", async () => {
    // A share made before the deploy: the live Worker doesn't read a poster's size, so 0003's columns stay empty.
    const who = app();
    const before = await share120(who, { type: "image/png", bytes: png(8192) }, { width: 5120, height: 2880, poster: sizedJPEG(2400, 1350) });
    await env.DB.prepare("UPDATE shares SET poster_width = NULL, poster_height = NULL WHERE id = ?").bind(before.id).run();
    const page = await call(`/${before.id}`);
    expect(page.status).toBe(200);
    const html = await page.text();
    expect(html).toContain(`<meta property="og:image" content="${ORIGIN}/${before.id}/poster">`);
    expect(html).not.toContain("og:image:width");

    // One still uploading at the deploy, begun an hour before: its file is still taken.
    const bytes = png();
    const created = await decoded(await createShare(who, { type: "image/png", bytes }));
    await env.DB.prepare("UPDATE shares SET created_at = created_at - ? WHERE id = ?").bind(HOUR, created.body.id).run();
    const sent = await decoded(await send(who, `shares/${created.body.id}/file`, { method: "PUT", token: created.body.token, type: "image/png", body: bytes }));
    expect(sent.status).toBe(200);
    expect((await call(`/${created.body.id}`)).status).toBe(200);
  });
});
