// The app's API. A share is made in steps: POST /api/v1/shares says what will be sent and returns the link, the
// share's token and how to upload; the file follows in one PUT, or in parts and a complete call when it is bigger
// than one Worker request can carry; an optional poster (the still that link previews show) is a PUT of its own.
// Until the file is complete, the link's page says it's still uploading. The create's `pendingPage: true` says so,
// and only then may an app hand the link out early: an older Worker answered "not found" until the file was in.
// The token (sent as "Authorization: Bearer …") uploads the share, changes how long it stays up (PATCH) and
// deletes it; nothing else can.
import { DEFAULT_EXPIRY, EXPIRY_OPTIONS, FORMATS, MAX_EXPIRY, MB, POSTER_TYPES, formatOf, imageSize, limits, matchesType, maxBytes } from "./formats.js";
import { findShare, releaseUploadQuota, removeShares, reserveUploadQuota, uploadGaveUp } from "./store.js";
import { ID_PATTERN, INSTALL_PATTERN, bearer, failure, fileKey, json, keyedHash, network, newID, newToken, posterKey, readBodyBytes, sha256, tokenMatches } from "./util.js";

/** The keyed hashes need a secret; without one nothing is uploaded. */
export const isConfigured = (env) => typeof env.HASH_SALT === "string" && env.HASH_SALT.length >= 16;

export const addressHash = (env, request) => keyedHash(env.HASH_SALT, "address:" + network(request.headers.get("CF-Connecting-IP")));

export async function handleAPI(request, env, url) {
  const path = url.pathname.split("/").filter(Boolean).slice(2);
  const method = request.method;
  if (path.length === 1 && path[0] === "limits" && method === "GET") return describeLimits(env);
  if (path[0] === "admin") return handleAdmin(request, env, path.slice(1));
  if (path[0] !== "shares") return failure(404, "not_found", "No such endpoint.");
  if (path.length === 1) return method === "POST" ? createShare(request, env, url) : failure(405, "method_not_allowed", "Use POST.");
  const id = path[1];
  if (!ID_PATTERN.test(id)) return failure(404, "not_found", "This share doesn't exist, or it expired.");
  const route = path.slice(2).join("/");
  if (route === "" && method === "GET") return describeShare(request, env, url, id);
  if (route === "" && method === "DELETE") return deleteShare(request, env, id);
  if (route === "" && method === "PATCH") return changeExpiry(request, env, url, id);
  if (route === "file" && method === "PUT") return uploadFile(request, env, url, id);
  if (route === "poster" && method === "PUT") return uploadPoster(request, env, id);
  if (path[2] === "parts" && path.length === 4 && method === "PUT") return uploadPart(request, env, id, path[3]);
  if (route === "complete" && method === "POST") return completeUpload(request, env, url, id);
  return failure(404, "not_found", "No such endpoint.");
}

function describeLimits(env) {
  const limit = limits(env);
  return json({
    enabled: env.UPLOADS_ENABLED !== "false" && isConfigured(env),
    types: Object.fromEntries(Object.keys(FORMATS).map((type) => [type, maxBytes(type, limit)])),
    posterTypes: POSTER_TYPES,
    posterBytes: limit.posterBytes,
    singleBytes: limit.singleBytes,
    partBytes: limit.partBytes,
    expiryOptions: EXPIRY_OPTIONS,
    defaultExpiry: DEFAULT_EXPIRY,
  });
}

const positiveInteger = (value, max) => (Number.isSafeInteger(value) && value > 0 && value <= max ? value : null);
const between = (value, min, max) => (typeof value === "number" && Number.isFinite(value) && value >= min && value <= max ? value : null);

async function readJSON(request, maxLength) {
  const raw = await readBodyBytes(request, maxLength);
  if (raw.tooLarge) return { refusal: failure(413, "request_too_large", "The request body is too large.") };
  try {
    const value = JSON.parse(new TextDecoder().decode(raw.bytes));
    return value && typeof value === "object" && !Array.isArray(value) ? { value } : { value: null };
  } catch {
    return { value: null };
  }
}

async function createShare(request, env, url) {
  if (env.UPLOADS_ENABLED === "false") return failure(503, "paused", "Sharing is paused. Try again later.", { retryAfter: 3600 });
  if (!isConfigured(env)) return failure(503, "not_configured", "Sharing isn't set up yet.");
  const install = request.headers.get("X-NeatShot-Install") || "";
  if (!INSTALL_PATTERN.test(install)) return failure(400, "invalid_install", "The request has no install ID.");
  const parsed = await readJSON(request, 4096);
  if (parsed.refusal) return parsed.refusal;
  const body = parsed.value;
  if (!body) return failure(400, "invalid_request", "The request isn't valid JSON.");
  const limit = limits(env);
  if (!formatOf(body.type)) {
    return failure(415, "unsupported_type", "Only PNG, JPEG, WebP and GIF images and MP4 and MOV videos can be shared.", { types: Object.keys(FORMATS) });
  }
  if (!Number.isSafeInteger(body.size) || body.size <= 0) return failure(400, "invalid_size", "The file size is missing.");
  const max = maxBytes(body.type, limit);
  if (body.size > max) return failure(413, "too_large", `Files of this type can be at most ${Math.floor(max / MB)} MB.`, { limit: max });
  const asked = body.expiresIn ?? DEFAULT_EXPIRY;
  if (!Number.isSafeInteger(asked) || asked < MAX_EXPIRY) return failure(400, "invalid_expiry", "Links stay up for 1 day.", { options: EXPIRY_OPTIONS });
  const expiresIn = Math.min(asked, MAX_EXPIRY);
  const poster = body.poster ?? null;
  if (poster !== null) {
    if (typeof poster !== "object" || !POSTER_TYPES.includes(poster.type) || !Number.isSafeInteger(poster.size) || poster.size <= 0) {
      return failure(400, "invalid_poster", "A poster is a JPEG, PNG or WebP image.");
    }
    if (poster.size > limit.posterBytes) return failure(413, "poster_too_large", "The poster is too big.", { limit: limit.posterBytes });
  }

  const now = Date.now();
  const installHash = await keyedHash(env.HASH_SALT, "install:" + install);
  const quota = await reserveUploadQuota(env, limit, {
    install: installHash, address: await addressHash(env, request), bytes: body.size + (poster?.size ?? 0), now,
  });
  if (quota.refusal) {
    const { status, code, message, retryAfter } = quota.refusal;
    return failure(status, code, message, { retryAfter });
  }

  const id = newID(), token = newToken();
  const multipart = body.size > limit.singleBytes;
  const expiresAt = now + expiresIn * 1000;
  let uploadID = null;
  try {
    if (multipart) {
      uploadID = (await env.FILES.createMultipartUpload(fileKey(id), { httpMetadata: { contentType: body.type } })).uploadId;
    }
    await env.DB.prepare(
      `INSERT INTO shares (id, token_hash, install_hash, type, size, width, height, density, duration, poster_type, poster_size,
         upload_id, part_size, state, created_at, expires_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?)`)
      .bind(id, await sha256(token), installHash, body.type, body.size,
        positiveInteger(body.width, 100000), positiveInteger(body.height, 100000), between(body.density, 1, 4), between(body.duration, 0, 86400),
        poster?.type ?? null, poster?.size ?? null, uploadID, multipart ? limit.partBytes : null, now, expiresAt).run();
  } catch (error) {
    if (uploadID) {
      try { await env.FILES.resumeMultipartUpload(fileKey(id), uploadID).abort(); } catch {}
    }
    try { await releaseUploadQuota(env, quota.reservation); } catch {}
    throw error;
  }
  const api = `${url.origin}/api/v1/shares/${id}`;
  return json({
    id, url: `${url.origin}/${id}`, token, expiresAt: new Date(expiresAt).toISOString(),
    upload: multipart
      ? { method: "multipart", partSize: limit.partBytes, parts: Math.ceil(body.size / limit.partBytes), url: `${api}/parts/{n}`, complete: `${api}/complete` }
      : { method: "single", url: `${api}/file` },
    ...(poster ? { poster: `${api}/poster` } : {}),
    pendingPage: true,
  }, 201);
}

/** The share, when the request carries its token. */
async function authorized(request, env, id) {
  const share = await findShare(env, id);
  if (!share) return { refusal: failure(404, "not_found", "This share doesn't exist, or it expired.") };
  if (!(await tokenMatches(bearer(request), share.token_hash))) return { refusal: failure(403, "forbidden", "The token doesn't match this share.") };
  return { share };
}

function stateOf(share, now = Date.now()) {
  return share.expires_at <= now ? "expired" : share.state;
}

async function describeShare(request, env, url, id) {
  const { share, refusal } = await authorized(request, env, id);
  if (refusal) return refusal;
  return json({ id, url: `${url.origin}/${id}`, state: stateOf(share), type: share.type, size: share.size, expiresAt: new Date(share.expires_at).toISOString() });
}

/** A link's lifetime set again after it was shared, from when it was shared: only 1 day is allowed now. */
async function changeExpiry(request, env, url, id) {
  const { share, refusal } = await authorized(request, env, id);
  if (refusal) return refusal;
  const parsed = await readJSON(request, 1024);
  if (parsed.refusal) return parsed.refusal;
  const body = parsed.value;
  if (!EXPIRY_OPTIONS.includes(body?.expiresIn)) return failure(400, "invalid_expiry", "Links stay up for 1 day.", { options: EXPIRY_OPTIONS });
  const now = Date.now();
  if (share.expires_at <= now) return failure(404, "not_found", "This share doesn't exist, or it expired.");
  const expiresAt = share.created_at + body.expiresIn * 1000;
  if (expiresAt <= now) return failure(400, "would_expire", "The link is older than that, so it would expire at once. Delete it instead.");
  await env.DB.prepare("UPDATE shares SET expires_at = ? WHERE id = ?").bind(expiresAt, id).run();
  return json({ id, url: `${url.origin}/${id}`, state: share.state, expiresAt: new Date(expiresAt).toISOString() });
}

async function deleteShare(request, env, id) {
  const { share, refusal } = await authorized(request, env, id);
  if (refusal) return refusal;
  // The app deletes a share whose upload failed: its link, perhaps handed out already, says it didn't finish.
  const reason = share.state === "pending" || (share.state === "hidden" && !share.etag) ? "unfinished" : "deleted";
  await removeShares(env, [share], reason);
  return new Response(null, { status: 204 });
}

/** A share whose file didn't arrive in time is removed, and its upload refused. */
async function gaveUp(env, share) {
  await removeShares(env, [share], "unfinished");
  return failure(410, "upload_expired", `The file didn't arrive within ${Math.round(limits(env).uploadWindow / 3600000)} hours of the share being made, so it was removed.`);
}

/** The request's body as exactly `expected` bytes, which R2 needs to know before it stores a stream. */
function received(request, expected) {
  const declared = request.headers.get("Content-Length");
  if (declared === null || !request.body) return { refusal: failure(411, "length_required", "The upload needs a Content-Length.") };
  if (Number(declared) !== expected) return { refusal: failure(400, "wrong_length", `This upload must be exactly ${expected} bytes.`, { expected }) };
  return { body: request.body.pipeThrough(new FixedLengthStream(expected)) };
}

/** Whether the start of a stored object (its first `length` bytes) is what its type says: the object and those bytes,
 *  or null. One that isn't is removed. */
async function storedMatches(env, key, type, length = 16) {
  try {
    const object = await env.FILES.get(key, { range: { offset: 0, length } });
    if (!object) return null;
    const head = new Uint8Array(await object.arrayBuffer());
    return matchesType(head, type) ? { object, head } : null;
  } catch {
    // Shorter than the range: no allowed format is.
    return null;
  }
}

/** Makes the link work once the whole file is stored and is the type it was declared as. */
async function finish(env, url, share) {
  const object = (await storedMatches(env, fileKey(share.id), share.type))?.object;
  if (!object || object.size !== share.size) {
    const current = await findShare(env, share.id);
    if (current?.state === "ready") return failure(409, "already_uploaded", "This share's file is already uploaded.");
    if (current?.state === "hidden") {
      if (!current.etag) await env.FILES.delete(fileKey(share.id));
      return failure(410, "hidden", "This share was reported, and is hidden until it is reviewed.");
    }
    if (!current) {
      await env.FILES.delete([fileKey(share.id), posterKey(share.id)]);
      return failure(410, "upload_expired", "The share was removed while its file was uploading.");
    }
    await removeShares(env, [{ ...current, upload_id: null }], "unfinished");
    return failure(415, "content_mismatch", "The file isn't the type it was shared as, so the share was removed.");
  }
  // An upload that ran past the window is too late, as its link already says.
  if (uploadGaveUp(env, share)) {
    const current = await findShare(env, share.id);
    if (current?.state === "ready") return failure(409, "already_uploaded", "This share's file is already uploaded.");
    if (current?.state === "hidden") {
      if (!current.etag) await env.FILES.delete(fileKey(share.id));
      return failure(410, "hidden", "This share was reported, and is hidden until it is reviewed.");
    }
    if (!current) {
      await env.FILES.delete([fileKey(share.id), posterKey(share.id)]);
      return failure(410, "upload_expired", "The share was removed while its file was uploading.");
    }
    return gaveUp(env, { ...current, upload_id: null });
  }
  const { meta } = await env.DB.prepare("UPDATE shares SET state = 'ready', etag = ?, upload_id = NULL WHERE id = ? AND state = 'pending'")
    .bind(object.httpEtag, share.id).run();
  if (meta.changes !== 1) {
    // Another request finished, hid, or deleted the share meanwhile: never delete a published file.
    const current = await findShare(env, share.id);
    if (current?.state === "ready") return failure(409, "already_uploaded", "This share's file is already uploaded.");
    if (current?.state === "hidden") {
      if (!current.etag) await env.FILES.delete(fileKey(share.id));
      return failure(410, "hidden", "This share was reported, and is hidden until it is reviewed.");
    }
    await env.FILES.delete([fileKey(share.id), posterKey(share.id)]);
    return failure(410, "upload_expired", "The share was removed while its file was uploading.");
  }
  return json({ id: share.id, url: `${url.origin}/${share.id}`, expiresAt: new Date(share.expires_at).toISOString() });
}

async function pendingUpload(request, env, id, multipart) {
  const { share, refusal } = await authorized(request, env, id);
  if (refusal) return { refusal };
  // Reported while it uploaded: its file isn't taken.
  if (share.state === "hidden") return { refusal: failure(410, "hidden", "This share was reported, and is hidden until it is reviewed.") };
  if (share.state !== "pending") return { refusal: failure(409, "already_uploaded", "This share's file is already uploaded.") };
  if (uploadGaveUp(env, share)) return { refusal: await gaveUp(env, share) };
  if (multipart && !share.upload_id) return { refusal: failure(409, "single_upload", "This file is sent in one request, not in parts.") };
  if (!multipart && share.upload_id) return { refusal: failure(409, "multipart_upload", "This file is sent in parts.") };
  return { share };
}

async function uploadFile(request, env, url, id) {
  const { share, refusal } = await pendingUpload(request, env, id, false);
  if (refusal) return refusal;
  const upload = received(request, share.size);
  if (upload.refusal) return upload.refusal;
  await env.FILES.put(fileKey(id), upload.body, { httpMetadata: { contentType: share.type }, onlyIf: { etagDoesNotMatch: "*" } });
  return finish(env, url, share);
}

async function uploadPart(request, env, id, number) {
  const { share, refusal } = await pendingUpload(request, env, id, true);
  if (refusal) return refusal;
  const count = Math.ceil(share.size / share.part_size), part = Number(number);
  if (!/^\d+$/.test(number) || part < 1 || part > count) return failure(400, "invalid_part", `Parts are numbered 1 to ${count}.`);
  // R2 needs every part but the last to be the same size.
  const upload = received(request, part < count ? share.part_size : share.size - share.part_size * (count - 1));
  if (upload.refusal) return upload.refusal;
  const uploaded = await env.FILES.resumeMultipartUpload(fileKey(id), share.upload_id).uploadPart(part, upload.body);
  return json({ partNumber: uploaded.partNumber, etag: uploaded.etag });
}

async function completeUpload(request, env, url, id) {
  const { share, refusal } = await pendingUpload(request, env, id, true);
  if (refusal) return refusal;
  const parsed = await readJSON(request, 65536);
  if (parsed.refusal) return parsed.refusal;
  const body = parsed.value;
  const count = Math.ceil(share.size / share.part_size);
  const parts = Array.isArray(body?.parts) ? body.parts : [];
  const valid = parts.length === count && parts.every((part) => Number.isSafeInteger(part?.partNumber) && typeof part.etag === "string" && part.etag.length <= 200)
    && new Set(parts.map((part) => part.partNumber)).size === count && parts.every((part) => part.partNumber >= 1 && part.partNumber <= count);
  if (!valid) return failure(400, "invalid_parts", `List all ${count} parts, each with the etag its upload returned.`);
  try {
    await env.FILES.resumeMultipartUpload(fileKey(id), share.upload_id)
      .complete([...parts].sort((a, b) => a.partNumber - b.partNumber).map(({ partNumber, etag }) => ({ partNumber, etag })));
  } catch {
    const current = await findShare(env, id);
    if (current?.state === "ready") return failure(409, "already_uploaded", "This share's file is already uploaded.");
    if (current?.state === "hidden") return failure(410, "hidden", "This share was reported, and is hidden until it is reviewed.");
    if (!current) return failure(410, "upload_expired", "The share was removed while its file was uploading.");
    return failure(400, "invalid_parts", "Some parts are missing or changed. Upload them again.");
  }
  return finish(env, url, { ...share, upload_id: null });
}

async function uploadPoster(request, env, id) {
  const { share, refusal } = await authorized(request, env, id);
  if (refusal) return refusal;
  if (!share.poster_type) return failure(409, "no_poster", "This share was made without a poster.");
  if (share.state === "hidden") return failure(409, "hidden", "This share is being reviewed.");
  if (share.state !== "pending") return failure(409, "already_uploaded", "This share's file is already uploaded.");
  if (share.expires_at <= Date.now() || uploadGaveUp(env, share)) return gaveUp(env, share);
  const upload = received(request, share.poster_size);
  if (upload.refusal) return upload.refusal;
  const storedPut = await env.FILES.put(posterKey(id), upload.body, {
    httpMetadata: { contentType: share.poster_type },
    onlyIf: { etagDoesNotMatch: "*" },
  });
  // Enough of it to find the pixel size after a JPEG's metadata, which link previews are told.
  const stored = await storedMatches(env, posterKey(id), share.poster_type, Math.min(share.poster_size, 65536));
  if (!stored) {
    if (storedPut !== null) await env.FILES.delete(posterKey(id));
    return failure(415, "content_mismatch", "The poster isn't the type it was declared as.");
  }
  const size = imageSize(stored.head, share.poster_type);
  const { meta } = await env.DB.prepare("UPDATE shares SET poster_ready = 1, poster_width = ?, poster_height = ? WHERE id = ? AND state = 'pending'")
    .bind(size?.width ?? null, size?.height ?? null, id).run();
  if (meta.changes !== 1) {
    const current = await findShare(env, id);
    if (!current) {
      await env.FILES.delete(posterKey(id));
      return failure(410, "upload_expired", "The share was removed while its poster was uploading.");
    }
    if (!current.poster_ready && storedPut !== null) await env.FILES.delete(posterKey(id));
    if (current.state === "hidden") return failure(409, "hidden", "This share is being reviewed.");
    return failure(409, "already_uploaded", "This share's file is already uploaded.");
  }
  return new Response(null, { status: 204 });
}

// Moderation, with the ADMIN_TOKEN secret: GET admin/reports, POST admin/shares/<id>/remove, POST admin/shares/<id>/restore.
async function handleAdmin(request, env, path) {
  if (typeof env.ADMIN_TOKEN !== "string" || env.ADMIN_TOKEN.length < 16) return failure(404, "not_found", "No such endpoint.");
  if (!(await tokenMatches(bearer(request), await sha256(env.ADMIN_TOKEN)))) return failure(403, "forbidden", "Not allowed.");
  if (path.length === 1 && path[0] === "reports" && request.method === "GET") {
    const { results } = await env.DB.prepare(
      `SELECT reports.id, reports.share_id, reports.reason, reports.details, reports.contact, reports.created_at,
              shares.state, shares.type, shares.expires_at
       FROM reports LEFT JOIN shares ON shares.id = reports.share_id ORDER BY reports.created_at DESC LIMIT 200`).all();
    return json({ reports: results });
  }
  if (path.length === 3 && path[0] === "shares" && ID_PATTERN.test(path[1]) && request.method === "POST") {
    const share = await findShare(env, path[1]);
    if (!share) return failure(404, "not_found", "No such share.");
    if (path[2] === "remove") {
      await removeShares(env, [share], "removed");
      return new Response(null, { status: 204 });
    }
    if (path[2] === "restore") {
      if (share.state !== "hidden") return failure(409, "not_hidden", "This share isn't hidden.");
      if (share.expires_at <= Date.now()) return failure(409, "expired", "This share has expired.");
      if (!share.etag || !(await env.FILES.head(fileKey(share.id)))) {
        return failure(409, "not_uploaded", "This share has no uploaded file to restore.");
      }
      const { meta } = await env.DB.prepare("UPDATE shares SET state = 'ready' WHERE id = ? AND state = 'hidden' AND etag IS NOT NULL")
        .bind(share.id).run();
      if (meta.changes !== 1) return failure(409, "not_hidden", "This share isn't hidden.");
      return new Response(null, { status: 204 });
    }
  }
  return failure(404, "not_found", "No such endpoint.");
}
