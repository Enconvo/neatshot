import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { DAY, MB } from "../src/formats.js";
import worker from "../src/index.js";
import { ORIGIN, auth, call, client, create, jpeg, mp4, png, shareFile, sizedJPEG, text } from "./helpers.js";

describe("creating a share", () => {
  it("returns an unguessable link, a token and a single upload for a screenshot", async () => {
    const before = Date.now();
    const { response, body } = await create(client(), { type: "image/png", size: 2048, width: 2880, height: 1800, density: 2 });
    expect(response.status).toBe(201);
    expect(body.id).toMatch(/^[0-9A-Za-z]{12}$/);
    expect(body.url).toBe(`https://share.neatshot.app/${body.id}`);
    expect(body.token).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(body.upload).toEqual({ method: "single", url: `https://share.neatshot.app/api/v1/shares/${body.id}/file` });
    // Its page says it's uploading until the file is in, so the app may copy the link now.
    expect(body.pendingPage).toBe(true);
    // Always 1 day.
    const expires = Date.parse(body.expiresAt);
    expect(expires - before).toBeGreaterThanOrEqual(86400000);
    expect(expires - Date.now()).toBeLessThanOrEqual(86400000);
    const row = await env.DB.prepare("SELECT * FROM shares WHERE id = ?").bind(body.id).first();
    expect(row.state).toBe("pending");
    expect(row.width).toBe(2880);
    expect(row.density).toBe(2);
    // Only hashes are kept: not the token, the install ID or the address.
    expect(row.token_hash).not.toContain(body.token);
    expect(JSON.stringify(row)).not.toMatch(/2001:db8/);
  });

  it("keeps a link 1 day, even when an older app asks for 7, 30 or 365 days", async () => {
    for (const days of [1, 7, 30, 365]) {
      const { response, body } = await create(client(), { type: "image/png", size: 100, expiresIn: days * 86400 });
      expect(response.status).toBe(201);
      expect(Date.parse(body.expiresAt) - Date.now()).toBeLessThanOrEqual(86400000);
      expect(Date.parse(body.expiresAt) - Date.now()).toBeGreaterThan(86400000 - 60000);
      const row = await env.DB.prepare("SELECT created_at, expires_at FROM shares WHERE id = ?").bind(body.id).first();
      expect(row.expires_at - row.created_at).toBe(86400000);
    }
    for (const expiresIn of [3600, 0, -86400, "86400", 86400.5]) {
      const { response, body } = await create(client(), { type: "image/png", size: 100, expiresIn });
      expect(response.status).toBe(400);
      expect(body.error).toBe("invalid_expiry");
    }
  });

  it("needs an install ID", async () => {
    const { response, body } = await create({ install: "short", ip: "203.0.113.1" }, { type: "image/png", size: 100 });
    expect(response.status).toBe(400);
    expect(body.error).toBe("invalid_install");
  });

  it("only takes the allowed types", async () => {
    for (const type of ["image/svg+xml", "text/html", "application/pdf", "image/heic", "constructor", "toString", "__proto__", ["image/png"], undefined]) {
      const { response, body } = await create(client(), { type, size: 100 });
      expect(response.status).toBe(415);
      expect(body.error).toBe("unsupported_type");
    }
  });

  it("refuses files over the size limit for their kind", async () => {
    const image = await create(client(), { type: "image/jpeg", size: 25 * MB + 1 });
    expect(image.response.status).toBe(413);
    expect(image.body).toMatchObject({ error: "too_large", limit: 25 * MB });
    const video = await create(client(), { type: "video/mp4", size: 500 * MB + 1 });
    expect(video.response.status).toBe(413);
    expect((await create(client(), { type: "video/mp4", size: 500 * MB })).response.status).toBe(201);
    expect((await create(client(), { type: "image/png", size: 0 })).response.status).toBe(400);
    expect((await create(client(), { type: "image/png", size: 1.5 })).response.status).toBe(400);
  });

  it("refuses requests that aren't JSON", async () => {
    const who = client();
    const response = await call("/api/v1/shares", { method: "POST", headers: { "X-NeatShot-Install": who.install }, body: "type=image/png", ip: who.ip });
    expect(response.status).toBe(400);
    expect((await response.json()).error).toBe("invalid_request");
  });

  it("enforces JSON body byte limits while streaming without buffering the whole stream", async () => {
    const who = client();
    let chunksRead = 0;
    const stream = new ReadableStream({
      pull(controller) {
        chunksRead += 1;
        if (chunksRead > 20) { controller.close(); return; }
        controller.enqueue(new Uint8Array(1024).fill(0x61));
      },
    });
    const oversize = await worker.fetch(new Request(ORIGIN + "/api/v1/shares", {
      method: "POST",
      headers: { "CF-Connecting-IP": who.ip, "X-NeatShot-Install": who.install, "Content-Type": "application/json" },
      body: stream,
      duplex: "half",
    }), env);
    expect(oversize.status).toBe(413);
    expect((await oversize.json()).error).toBe("request_too_large");
    // Stopped as soon as 4096 bytes were exceeded, without draining all 20 chunks.
    expect(chunksRead).toBeLessThanOrEqual(6);

    // Multi-byte UTF-8 body under 4096 code units but over 4096 bytes must still be refused.
    const multiByte = JSON.stringify({ type: "image/png", size: 100, note: "😀".repeat(1200) });
    expect(multiByte.length).toBeLessThan(4096);
    expect(new TextEncoder().encode(multiByte).byteLength).toBeGreaterThan(4096);
    const utf8 = await call("/api/v1/shares", {
      method: "POST",
      headers: { "X-NeatShot-Install": who.install, "Content-Type": "application/json" },
      body: multiByte,
      ip: who.ip,
    });
    expect(utf8.status).toBe(413);
  });

  it("uploads nothing while sharing is paused or has no hash secret", async () => {
    const paused = await create(client(), { type: "image/png", size: 100 }, { vars: { UPLOADS_ENABLED: "false" } });
    expect(paused.response.status).toBe(503);
    expect(paused.body.error).toBe("paused");
    const unconfigured = await create(client(), { type: "image/png", size: 100 }, { vars: { HASH_SALT: undefined } });
    expect(unconfigured.response.status).toBe(503);
    expect(unconfigured.body.error).toBe("not_configured");
    const limits = await (await call("/api/v1/limits", { vars: { UPLOADS_ENABLED: "false" } })).json();
    expect(limits.enabled).toBe(false);
  });

  it("describes its limits to the app", async () => {
    const limits = await (await call("/api/v1/limits")).json();
    expect(limits.enabled).toBe(true);
    expect(limits.types["image/png"]).toBe(25 * MB);
    expect(limits.types["video/mp4"]).toBe(500 * MB);
    expect(limits.expiryOptions).toEqual([86400]);
    expect(limits.defaultExpiry).toBe(86400);
  });
});

describe("uploading in one request", () => {
  it("makes the link work once the file is stored", async () => {
    const bytes = png(4096);
    const share = await shareFile(bytes, "image/png");
    const stored = await env.FILES.get(`f/${share.id}`);
    expect(new Uint8Array(await stored.arrayBuffer())).toEqual(bytes);
    expect(stored.httpMetadata.contentType).toBe("image/png");
    expect((await env.DB.prepare("SELECT state FROM shares WHERE id = ?").bind(share.id).first()).state).toBe("ready");
    expect((await call(`/${share.id}`)).status).toBe(200);
  });

  it("needs the share's token", async () => {
    const who = client();
    const { body } = await create(who, { type: "image/png", size: 2048 });
    const other = await create(client(), { type: "image/png", size: 2048 });
    for (const headers of [{}, auth("wrong"), auth(other.body.token)]) {
      const response = await call(`/api/v1/shares/${body.id}/file`, { method: "PUT", headers, body: png(2048), ip: who.ip });
      expect(response.status).toBe(403);
    }
    expect(await env.FILES.head(`f/${body.id}`)).toBe(null);
  });

  it("must be exactly the declared size", async () => {
    const who = client();
    const { body } = await create(who, { type: "image/png", size: 2048 });
    const response = await call(`/api/v1/shares/${body.id}/file`, { method: "PUT", headers: auth(body.token), body: png(4096), ip: who.ip });
    expect(response.status).toBe(400);
    expect((await response.json()).error).toBe("wrong_length");
  });

  it("removes a file that isn't the type it was shared as", async () => {
    for (const [bytes, type] of [[text(2048), "image/png"], [jpeg(2048), "image/png"], [png(2048), "video/mp4"]]) {
      const who = client();
      const { body } = await create(who, { type, size: 2048 });
      const response = await call(`/api/v1/shares/${body.id}/file`, { method: "PUT", headers: auth(body.token), body: bytes, ip: who.ip });
      expect(response.status).toBe(415);
      expect((await response.json()).error).toBe("content_mismatch");
      expect(await env.FILES.head(`f/${body.id}`)).toBe(null);
      expect(await env.DB.prepare("SELECT id FROM shares WHERE id = ?").bind(body.id).first()).toBe(null);
      const page = await call(`/${body.id}`);
      expect(page.status).toBe(410);
      expect(await page.text()).toContain("This upload didn&#39;t finish");
    }
  });

  it("can't replace the file once it is uploaded", async () => {
    const who = client();
    const { body } = await create(who, { type: "image/png", size: 2048 });
    const first = await call(`/api/v1/shares/${body.id}/file`, { method: "PUT", headers: auth(body.token), body: png(2048), ip: who.ip });
    expect(first.status).toBe(200);
    const again = await call(`/api/v1/shares/${body.id}/file`, { method: "PUT", headers: auth(body.token), body: png(2048), ip: who.ip });
    expect(again.status).toBe(409);
  });

  it("keeps the published file when overlapping PUTs race in finish()", async () => {
    const who = client();
    const bytes = png(2048);
    const { body } = await create(who, { type: "image/png", size: bytes.byteLength });

    // Interleave two concurrent PUTs so both pass pendingUpload before either updates state to ready.
    let firstPutStarted;
    const putStarted = new Promise((resolve) => { firstPutStarted = resolve; });
    let releaseFirst;
    const firstCanFinish = new Promise((resolve) => { releaseFirst = resolve; });
    let putCount = 0;
    const customEnv = {
      ...env,
      FILES: new Proxy(env.FILES, {
        get(target, prop) {
          if (prop === "put") {
            return async (...args) => {
              putCount += 1;
              const n = putCount;
              const result = await target.put(...args);
              if (n === 1) {
                firstPutStarted();
                await firstCanFinish;
              }
              return result;
            };
          }
          const value = target[prop];
          return typeof value === "function" ? value.bind(target) : value;
        },
      }),
    };

    const makePut = () => worker.fetch(new Request(`${ORIGIN}/api/v1/shares/${body.id}/file`, {
      method: "PUT",
      headers: { "CF-Connecting-IP": who.ip, ...auth(body.token), "Content-Length": String(bytes.byteLength) },
      body: bytes,
    }), customEnv);

    const firstPromise = makePut();
    await putStarted;
    const secondPromise = makePut();
    const second = await secondPromise;
    releaseFirst();
    const first = await firstPromise;

    const statuses = [first.status, second.status].sort((a, b) => a - b);
    expect(statuses).toEqual([200, 409]);
    const loser = first.status === 409 ? first : second;
    expect((await loser.json()).error).toBe("already_uploaded");

    // The published file and share must remain intact and downloadable.
    const stored = await env.FILES.get(`f/${body.id}`);
    expect(stored).not.toBe(null);
    expect(new Uint8Array(await stored.arrayBuffer())).toEqual(bytes);
    const row = await env.DB.prepare("SELECT state FROM shares WHERE id = ?").bind(body.id).first();
    expect(row.state).toBe("ready");
    const raw = await call(`/${body.id}/raw`);
    expect(raw.status).toBe(200);
    expect(new Uint8Array(await raw.arrayBuffer())).toEqual(bytes);
  });

  it("reports the share's state to its owner", async () => {
    const share = await shareFile(png(), "image/png");
    const response = await call(`/api/v1/shares/${share.id}`, { headers: auth(share.token) });
    expect(await response.json()).toMatchObject({ id: share.id, state: "ready", type: "image/png", size: 2048 });
    expect((await call(`/api/v1/shares/${share.id}`, { headers: auth("nope") })).status).toBe(403);
  });
});

describe("uploading in parts", () => {
  // 5 MiB parts (R2's smallest) for anything over 1 MiB, so the test sends 11 MiB in 3 parts.
  const vars = { SINGLE_UPLOAD_MB: "1", PART_MB: "5" };
  const size = 11 * MB;

  async function start(who = client()) {
    const { response, body } = await create(who, { type: "video/mp4", size, width: 1920, height: 1080, duration: 12.5 }, { vars });
    expect(response.status).toBe(201);
    return { who, share: body };
  }

  async function sendParts(who, share, bytes) {
    const parts = [];
    for (let n = 1; n <= share.upload.parts; n++) {
      const chunk = bytes.subarray((n - 1) * share.upload.partSize, n * share.upload.partSize);
      const response = await call(`/api/v1/shares/${share.id}/parts/${n}`, { method: "PUT", headers: auth(share.token), body: chunk, ip: who.ip, vars });
      expect(response.status).toBe(200);
      parts.push(await response.json());
    }
    return parts;
  }

  it("stores a big video sent in parts", async () => {
    const { who, share } = await start();
    expect(share.upload).toMatchObject({ method: "multipart", partSize: 5 * MB, parts: 3 });
    const bytes = mp4(size);
    const parts = await sendParts(who, share, bytes);
    expect(parts.map((part) => part.partNumber)).toEqual([1, 2, 3]);
    // Not shown until it's complete: its link says it's still uploading.
    const waiting = await (await call(`/${share.id}`)).text();
    expect(waiting).toContain("Still uploading");
    expect(waiting).not.toContain("/raw");
    const complete = await call(`/api/v1/shares/${share.id}/complete`, {
      method: "POST", headers: { ...auth(share.token), "Content-Type": "application/json" }, body: JSON.stringify({ parts: [...parts].reverse() }), ip: who.ip, vars,
    });
    expect(complete.status).toBe(200);
    expect((await complete.json()).url).toBe(`https://share.neatshot.app/${share.id}`);
    const stored = await env.FILES.head(`f/${share.id}`);
    expect(stored.size).toBe(size);
    const row = await env.DB.prepare("SELECT state, upload_id FROM shares WHERE id = ?").bind(share.id).first();
    expect(row).toEqual({ state: "ready", upload_id: null });
    const page = await (await call(`/${share.id}`)).text();
    expect(page).toContain("<video");
    expect(page).toContain(`<meta property="og:video" content="https://share.neatshot.app/${share.id}/raw">`);
  });

  it("needs every part but the last to be the part size", async () => {
    const { who, share } = await start();
    const short = await call(`/api/v1/shares/${share.id}/parts/1`, { method: "PUT", headers: auth(share.token), body: mp4(MB), ip: who.ip, vars });
    expect(short.status).toBe(400);
    expect((await short.json()).expected).toBe(5 * MB);
    const last = await call(`/api/v1/shares/${share.id}/parts/3`, { method: "PUT", headers: auth(share.token), body: mp4(5 * MB), ip: who.ip, vars });
    expect((await last.json()).expected).toBe(MB);
    for (const number of ["0", "4", "x"]) {
      const response = await call(`/api/v1/shares/${share.id}/parts/${number}`, { method: "PUT", headers: auth(share.token), body: mp4(MB), ip: who.ip, vars });
      expect(response.status).toBe(400);
    }
  });

  it("doesn't complete without every part", async () => {
    const { who, share } = await start();
    const parts = await sendParts(who, share, mp4(size));
    for (const list of [parts.slice(0, 2), [parts[0], parts[0], parts[2]], [parts[0], parts[1], { partNumber: 3, etag: "made-up" }]]) {
      const response = await call(`/api/v1/shares/${share.id}/complete`, {
        method: "POST", headers: auth(share.token), body: JSON.stringify({ parts: list }), ip: who.ip, vars,
      });
      expect(response.status).toBe(400);
      expect((await response.json()).error).toBe("invalid_parts");
    }
  });

  it("removes a video that isn't one", async () => {
    const { who, share } = await start();
    const bytes = text(size);
    const parts = await sendParts(who, share, bytes);
    const response = await call(`/api/v1/shares/${share.id}/complete`, {
      method: "POST", headers: auth(share.token), body: JSON.stringify({ parts }), ip: who.ip, vars,
    });
    expect(response.status).toBe(415);
    expect(await env.FILES.head(`f/${share.id}`)).toBe(null);
  });

  it("won't take a single upload for a file sent in parts, or parts for a small one", async () => {
    const { who, share } = await start();
    const single = await call(`/api/v1/shares/${share.id}/file`, { method: "PUT", headers: auth(share.token), body: mp4(size), ip: who.ip, vars });
    expect(single.status).toBe(409);
    const small = await create(who, { type: "image/png", size: 2048 });
    const part = await call(`/api/v1/shares/${small.body.id}/parts/1`, { method: "PUT", headers: auth(small.body.token), body: png(2048), ip: who.ip });
    expect(part.status).toBe(409);
  });

  it("deletes an upload that is still in progress", async () => {
    const { who, share } = await start();
    await sendParts(who, share, mp4(size));
    const response = await call(`/api/v1/shares/${share.id}`, { method: "DELETE", headers: auth(share.token), ip: who.ip });
    expect(response.status).toBe(204);
    expect(await env.DB.prepare("SELECT id FROM shares WHERE id = ?").bind(share.id).first()).toBe(null);
  });
});

describe("posters", () => {
  it("is the image link previews show", async () => {
    const who = client();
    const poster = jpeg(1024);
    const { body } = await create(who, { type: "video/mp4", size: 4096, poster: { type: "image/jpeg", size: poster.byteLength } });
    expect(body.poster).toBe(`https://share.neatshot.app/api/v1/shares/${body.id}/poster`);
    const sent = await call(`/api/v1/shares/${body.id}/poster`, { method: "PUT", headers: auth(body.token), body: poster, ip: who.ip });
    expect(sent.status).toBe(204);
    await call(`/api/v1/shares/${body.id}/file`, { method: "PUT", headers: auth(body.token), body: mp4(4096), ip: who.ip });
    const page = await (await call(`/${body.id}`)).text();
    expect(page).toContain(`<meta property="og:image" content="https://share.neatshot.app/${body.id}/poster">`);
    expect(page).toContain(`poster="/${body.id}/poster"`);
    const served = await call(`/${body.id}/poster`);
    expect(served.headers.get("Content-Type")).toBe("image/jpeg");
    expect(new Uint8Array(await served.arrayBuffer())).toEqual(poster);
  });

  it("must be a small JPEG, PNG or WebP of the declared type", async () => {
    expect((await create(client(), { type: "video/mp4", size: 4096, poster: { type: "image/gif", size: 100 } })).response.status).toBe(400);
    expect((await create(client(), { type: "video/mp4", size: 4096, poster: { type: "image/jpeg", size: 3 * MB } })).response.status).toBe(413);
    const who = client();
    const { body } = await create(who, { type: "video/mp4", size: 4096, poster: { type: "image/jpeg", size: 1024 } });
    const wrong = await call(`/api/v1/shares/${body.id}/poster`, { method: "PUT", headers: auth(body.token), body: png(1024), ip: who.ip });
    expect(wrong.status).toBe(415);
    expect(await env.FILES.head(`p/${body.id}`)).toBe(null);
    const none = await create(who, { type: "image/png", size: 2048 });
    const unexpected = await call(`/api/v1/shares/${none.body.id}/poster`, { method: "PUT", headers: auth(none.body.token), body: jpeg(1024), ip: who.ip });
    expect(unexpected.status).toBe(409);
  });

  it("can't replace a poster once the share is ready", async () => {
    const who = client();
    const original = sizedJPEG(800, 600, 1024);
    const replacement = sizedJPEG(1600, 900, 1024);
    const { body } = await create(who, { type: "video/mp4", size: 4096, poster: { type: "image/jpeg", size: original.byteLength } });
    expect((await call(`/api/v1/shares/${body.id}/poster`, { method: "PUT", headers: auth(body.token), body: original, ip: who.ip })).status).toBe(204);
    expect((await call(`/api/v1/shares/${body.id}/file`, { method: "PUT", headers: auth(body.token), body: mp4(4096), ip: who.ip })).status).toBe(200);

    const replace = await call(`/api/v1/shares/${body.id}/poster`, { method: "PUT", headers: auth(body.token), body: replacement, ip: who.ip });
    expect(replace.status).toBe(409);
    expect((await replace.json()).error).toBe("already_uploaded");
    const served = await call(`/${body.id}/poster`);
    expect(new Uint8Array(await served.arrayBuffer())).toEqual(original);
  });

  it("doesn't leave an orphaned poster when the share is deleted while uploading", async () => {
    const who = client();
    const poster = sizedJPEG(800, 600, 1024);
    const { body } = await create(who, { type: "video/mp4", size: 4096, poster: { type: "image/jpeg", size: poster.byteLength } });

    // Delete the share right before R2 stores the poster, simulating a concurrent DELETE.
    const customEnv = {
      ...env,
      FILES: new Proxy(env.FILES, {
        get(target, prop) {
          if (prop === "put") {
            return async (...args) => {
              await call(`/api/v1/shares/${body.id}`, { method: "DELETE", headers: auth(body.token), ip: who.ip });
              return target.put(...args);
            };
          }
          const value = target[prop];
          return typeof value === "function" ? value.bind(target) : value;
        },
      }),
    };

    const response = await worker.fetch(new Request(`${ORIGIN}/api/v1/shares/${body.id}/poster`, {
      method: "PUT",
      headers: { "CF-Connecting-IP": who.ip, ...auth(body.token), "Content-Length": String(poster.byteLength) },
      body: poster,
    }), customEnv);
    expect(response.status).toBe(410);
    expect(await env.FILES.head(`p/${body.id}`)).toBe(null);
  });
});

describe("changing the expiry", () => {
  const patch = (share, body) => call(`/api/v1/shares/${share.id}`, {
    method: "PATCH", headers: { ...auth(share.token), "Content-Type": "application/json" }, body: JSON.stringify(body),
  });

  it("counts from when the link was shared", async () => {
    const share = await shareFile(png(), "image/png");
    const { created_at: created } = await env.DB.prepare("SELECT created_at FROM shares WHERE id = ?").bind(share.id).first();
    const response = await patch(share, { expiresIn: 86400 });
    expect(response.status).toBe(200);
    expect(Date.parse((await response.json()).expiresAt)).toBe(created + 86400000);
    expect((await env.DB.prepare("SELECT expires_at FROM shares WHERE id = ?").bind(share.id).first()).expires_at).toBe(created + 86400000);
    expect((await (await call(`/${share.id}`)).text())).toContain("Expires in 24 hours");
  });

  it("needs the token and an allowed expiry", async () => {
    const share = await shareFile(png(), "image/png");
    expect((await patch({ ...share, token: "nope" }, { expiresIn: 86400 })).status).toBe(403);
    expect((await patch(share, { expiresIn: 3600 })).status).toBe(400);
    expect((await patch(share, {})).status).toBe(400);
  });

  it("won't make a link expire at once", async () => {
    const share = await shareFile(png(), "image/png");
    await env.DB.prepare("UPDATE shares SET created_at = ? WHERE id = ?").bind(Date.now() - 2 * 86400000, share.id).run();
    const response = await patch(share, { expiresIn: 86400 });
    expect(response.status).toBe(400);
    expect((await response.json()).error).toBe("would_expire");
  });
});

describe("deleting", () => {
  it("takes the link down with the token, and only with it", async () => {
    const share = await shareFile(png(), "image/png");
    expect((await call(`/api/v1/shares/${share.id}`, { method: "DELETE", headers: auth("wrong") })).status).toBe(403);
    expect((await call(`/api/v1/shares/${share.id}`, { method: "DELETE" })).status).toBe(403);
    expect((await call(`/${share.id}`)).status).toBe(200);
    expect((await call(`/api/v1/shares/${share.id}`, { method: "DELETE", headers: auth(share.token) })).status).toBe(204);
    const page = await call(`/${share.id}`);
    expect(page.status).toBe(410);
    expect(await page.text()).toContain("This link was deleted");
    expect((await call(`/${share.id}/raw`)).status).toBe(410);
    expect(await env.FILES.head(`f/${share.id}`)).toBe(null);
    // Deleting again: it's gone either way.
    expect((await call(`/api/v1/shares/${share.id}`, { method: "DELETE", headers: auth(share.token) })).status).toBe(404);
  });
});

describe("limits", () => {
  it("allows a number of shares per install per hour", async () => {
    const vars = { INSTALL_UPLOADS_PER_HOUR: "2" };
    const who = client();
    expect((await create(who, { type: "image/png", size: 100 }, { vars })).response.status).toBe(201);
    expect((await create(who, { type: "image/png", size: 100 }, { vars })).response.status).toBe(201);
    const third = await create(who, { type: "image/png", size: 100 }, { vars });
    expect(third.response.status).toBe(429);
    expect(third.body.error).toBe("rate_limited");
    const wait = Number(third.response.headers.get("Retry-After"));
    expect(wait).toBeGreaterThan(0);
    expect(wait).toBeLessThanOrEqual(3600);
    // Another install on another network isn't affected.
    expect((await create(client(), { type: "image/png", size: 100 }, { vars })).response.status).toBe(201);
  });

  it("limits a network however many installs it claims, including across one IPv6 /64", async () => {
    const vars = { ADDRESS_UPLOADS_PER_HOUR: "3" };
    const prefix = `2001:db8:${Math.floor(Math.random() * 0xffff).toString(16)}:${Math.floor(Math.random() * 0xffff).toString(16)}`;
    for (let i = 1; i <= 3; i++) {
      expect((await create({ ...client(), ip: `${prefix}::${i}` }, { type: "image/png", size: 100 }, { vars })).response.status).toBe(201);
    }
    const next = await create({ ...client(), ip: `${prefix}:cafe:babe::99` }, { type: "image/png", size: 100 }, { vars });
    expect(next.response.status).toBe(429);
    expect(next.body.error).toBe("rate_limited");
  });

  it("admits at most one simultaneous request at the last free slot for per-install, per-network and global limits", async () => {
    // Per-install hourly last slot.
    const who = client();
    const hourVars = { INSTALL_UPLOADS_PER_HOUR: "2" };
    expect((await create(who, { type: "image/png", size: 100 }, { vars: hourVars })).response.status).toBe(201);
    const hourRace = await Promise.all(Array.from({ length: 6 }, () => create(who, { type: "image/png", size: 100 }, { vars: hourVars })));
    expect(hourRace.filter((r) => r.response.status === 201)).toHaveLength(1);
    expect(hourRace.filter((r) => r.response.status === 429 && r.body.error === "rate_limited")).toHaveLength(5);

    // Global daily byte cap last slot across independent clients.
    const dayPeriod = "d" + Math.floor(Date.now() / DAY);
    const globalBefore = (await env.DB.prepare("SELECT bytes FROM counters WHERE key = 'g' AND period = ?").bind(dayPeriod).first())?.bytes ?? 0;
    const capGB = String((globalBefore + 6 * MB) / (1024 * MB));
    const globalVars = { GLOBAL_GB_PER_DAY: capGB };
    const globalRace = await Promise.all(Array.from({ length: 5 }, () => create(client(), { type: "image/png", size: 5 * MB }, { vars: globalVars })));
    expect(globalRace.filter((r) => r.response.status === 201)).toHaveLength(1);
    expect(globalRace.filter((r) => r.response.status === 503 && r.body.error === "busy")).toHaveLength(4);
    const globalAfter = (await env.DB.prepare("SELECT bytes FROM counters WHERE key = 'g' AND period = ?").bind(dayPeriod).first())?.bytes ?? 0;
    expect(globalAfter).toBe(globalBefore + 5 * MB);
  });

  it("never creates a multipart upload when admission fails, and aborts and refunds if insert fails", async () => {
    const who = client();
    let multipartCreated = 0;
    const spyingFiles = new Proxy(env.FILES, {
      get(target, prop) {
        if (prop === "createMultipartUpload") {
          return (...args) => {
            multipartCreated += 1;
            return target.createMultipartUpload(...args);
          };
        }
        const value = target[prop];
        return typeof value === "function" ? value.bind(target) : value;
      },
    });
    const vars = { INSTALL_UPLOADS_PER_HOUR: "0", SINGLE_UPLOAD_MB: "1", PART_MB: "5" };
    const denied = await worker.fetch(new Request(ORIGIN + "/api/v1/shares", {
      method: "POST",
      headers: { "CF-Connecting-IP": who.ip, "X-NeatShot-Install": who.install, "Content-Type": "application/json" },
      body: JSON.stringify({ type: "video/mp4", size: 6 * MB }),
    }), { ...env, ...vars, FILES: spyingFiles });
    expect(denied.status).toBe(429);
    expect(multipartCreated).toBe(0);

    // If D1 insert fails after multipart creation, the multipart upload is aborted and quota is refunded.
    let createdUploadID = null;
    let createdKey = null;
    const trackingFiles = new Proxy(env.FILES, {
      get(target, prop) {
        if (prop === "createMultipartUpload") {
          return async (key, options) => {
            const up = await target.createMultipartUpload(key, options);
            createdKey = key;
            createdUploadID = up.uploadId;
            return up;
          };
        }
        const value = target[prop];
        return typeof value === "function" ? value.bind(target) : value;
      },
    });
    const failingDB = new Proxy(env.DB, {
      get(target, prop) {
        if (prop === "prepare") {
          return (sql) => {
            const stmt = target.prepare(sql);
            if (sql.includes("INSERT INTO shares")) {
              return new Proxy(stmt, {
                get(sTarget, sProp) {
                  if (sProp === "bind") {
                    return (...bindArgs) => ({
                      run: async () => { throw new Error("injected insert failure"); },
                    });
                  }
                  const v = sTarget[sProp];
                  return typeof v === "function" ? v.bind(sTarget) : v;
                },
              });
            }
            return stmt;
          };
        }
        const value = target[prop];
        return typeof value === "function" ? value.bind(target) : value;
      },
    });
    const whoFail = client();
    const failVars = { INSTALL_UPLOADS_PER_HOUR: "1", SINGLE_UPLOAD_MB: "1", PART_MB: "5" };
    const failed = await worker.fetch(new Request(ORIGIN + "/api/v1/shares", {
      method: "POST",
      headers: { "CF-Connecting-IP": whoFail.ip, "X-NeatShot-Install": whoFail.install, "Content-Type": "application/json" },
      body: JSON.stringify({ type: "video/mp4", size: 6 * MB }),
    }), { ...env, ...failVars, FILES: trackingFiles, DB: failingDB });
    expect(failed.status).toBe(500);
    expect(createdUploadID).toBeTruthy();
    // Multipart upload was aborted so uploading a part to it must fail.
    await expect(env.FILES.resumeMultipartUpload(createdKey, createdUploadID).uploadPart(1, mp4(5 * MB))).rejects.toThrow();
    // Quota was refunded so the next request succeeds within INSTALL_UPLOADS_PER_HOUR=1.
    expect((await create(whoFail, { type: "image/png", size: 100 }, { vars: failVars })).response.status).toBe(201);
  });

  it("sets daily counter expiry to the end of the current day, not an extra day later", async () => {
    const before = Date.now();
    const who = client();
    expect((await create(who, { type: "image/png", size: 100 })).response.status).toBe(201);
    const period = "d" + Math.floor(before / DAY);
    const row = await env.DB.prepare("SELECT expires_at FROM counters WHERE key = 'g' AND period = ?").bind(period).first();
    expect(row.expires_at % DAY).toBe(0);
    expect(row.expires_at - before).toBeGreaterThan(0);
    expect(row.expires_at - before).toBeLessThanOrEqual(DAY);
  });

  it("limits the bytes an install shares a day", async () => {
    const vars = { INSTALL_MB_PER_DAY: "30" };
    const who = client();
    expect((await create(who, { type: "image/png", size: 20 * MB }, { vars })).response.status).toBe(201);
    const over = await create(who, { type: "image/png", size: 20 * MB }, { vars });
    expect(over.response.status).toBe(429);
    expect(over.body.error).toBe("quota_exceeded");
    expect((await create(who, { type: "image/png", size: 5 * MB }, { vars })).response.status).toBe(201);
  });

  it("caps what everyone together uploads in a day", async () => {
    const response = await create(client(), { type: "image/png", size: 2 * MB }, { vars: { GLOBAL_GB_PER_DAY: "0.001" } });
    expect(response.response.status).toBe(503);
    expect(response.body.error).toBe("busy");
  });
});

describe("moderation", () => {
  const admin = { Authorization: "Bearer test-admin-token-0123456789" };

  it("needs the admin token, and is off without one", async () => {
    expect((await call("/api/v1/admin/reports")).status).toBe(403);
    expect((await call("/api/v1/admin/reports", { headers: { Authorization: "Bearer test-admin-token-wrong" } })).status).toBe(403);
    expect((await call("/api/v1/admin/reports", { headers: admin, vars: { ADMIN_TOKEN: undefined } })).status).toBe(404);
    expect((await call("/api/v1/admin/reports", { headers: admin })).status).toBe(200);
  });

  it("removes a share, or restores a hidden one", async () => {
    const share = await shareFile(png(), "image/png");
    await env.DB.prepare("UPDATE shares SET state = 'hidden' WHERE id = ?").bind(share.id).run();
    expect((await call(`/api/v1/admin/shares/${share.id}/restore`, { method: "POST", headers: admin })).status).toBe(204);
    expect((await call(`/${share.id}`)).status).toBe(200);
    expect((await call(`/api/v1/admin/shares/${share.id}/remove`, { method: "POST", headers: admin })).status).toBe(204);
    const page = await call(`/${share.id}`);
    expect(page.status).toBe(410);
    expect(await page.text()).toContain("This link was removed");
    expect(await env.FILES.head(`f/${share.id}`)).toBe(null);
  });

  it("refuses to restore a hidden share that never finished uploading", async () => {
    const who = client();
    const { body } = await create(who, { type: "video/mp4", size: 4096 });
    const reported = await call(`/${body.id}/report`, {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: "reason=csam",
      ip: client().ip,
    });
    expect(reported.status).toBe(200);
    const restore = await call(`/api/v1/admin/shares/${body.id}/restore`, { method: "POST", headers: admin });
    expect(restore.status).toBe(409);
    expect((await restore.json()).error).toBe("not_uploaded");
    const row = await env.DB.prepare("SELECT state FROM shares WHERE id = ?").bind(body.id).first();
    expect(row.state).toBe("hidden");
    expect((await call(`/${body.id}`)).status).toBe(404);
  });
});
