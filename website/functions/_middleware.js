// Download and update-check counter. public/_routes.json limits it to /download/* and /appcast.xml, so every
// other page is plain static hosting.
//
// - /download/latest (and /download/<Name>-latest.dmg) redirect to the newest approved DMG, keeping the query string.
// - /download/<file>.dmg is served only if the build listed it in download/releases.json (an approved release that
//   isn't withdrawn); anything else goes to the download page, so an unapproved DMG is never served from here.
// - Each download and each Sparkle appcast request is stored in D1 (binding STATS, schema in migrations/).
//   No IP address or user agent string is stored: only the country Cloudflare derives and a coarse client class.
//   The zone's edge cache serves repeat .dmg requests without running this function, so browser downloads are
//   counted at /download/latest (every Download button links there; it isn't cached), and the redirect carries
//   via=latest so the .dmg request that follows isn't counted again. Direct .dmg requests, including Sparkle
//   update downloads, are counted only when they miss the cache: a lower bound.

const CAMPAIGN = ["utm_source", "utm_medium", "utm_campaign", "utm_content", "ref", "entry_ref", "placement", "locale"];
const DMG = /^\/download\/([A-Za-z0-9._-]+\.dmg)$/;

export async function onRequest(context) {
  const { request, env, next } = context;
  const url = new URL(request.url);
  if (url.pathname === "/appcast.xml") {
    const response = await next();
    if (request.method === "GET" && response.ok) context.waitUntil(recordCheck(env, request));
    return withHeaders(response, { "Content-Type": "application/xml; charset=utf-8", "Cache-Control": "public, max-age=300" });
  }
  if (!url.pathname.startsWith("/download/") || url.pathname === "/download/" || url.pathname === "/download/releases.json") return next();

  const manifest = await releases(env, url);
  const latestPaths = ["/download/latest", "/download/latest/", `/download/${manifest.name}-latest.dmg`];
  if (latestPaths.includes(url.pathname)) {
    if (!manifest.latest) return redirect(new URL("/download/", url));
    if (request.method === "GET") context.waitUntil(recordDownload(env, request, url, manifest.latest));
    const target = new URL(`/download/${manifest.latest.file}${url.search}`, url);
    target.searchParams.set("via", "latest");
    return redirect(target);
  }
  const match = url.pathname.match(DMG);
  if (!match) return next();
  const entry = manifest.files.find((f) => f.file === match[1]);
  if (!entry) return redirect(new URL("/download/", url));
  const response = await next();
  if (request.method === "GET" && response.ok && isFirstRange(request) && url.searchParams.get("via") !== "latest") context.waitUntil(recordDownload(env, request, url, entry));
  return withHeaders(response, { "Content-Type": "application/x-apple-diskimage", "Cache-Control": "public, max-age=3600", "X-Robots-Tag": "noindex" });
}

async function releases(env, url) {
  try {
    const res = await env.ASSETS.fetch(new URL("/download/releases.json", url));
    if (res.ok) return await res.json();
  } catch {}
  return { name: "NeatShot", latest: null, files: [] };
}

const redirect = (to) => new Response(null, { status: 302, headers: { Location: to.pathname + to.search, "Cache-Control": "no-store" } });

function withHeaders(response, headers) {
  const out = new Response(response.body, response);
  for (const [k, v] of Object.entries(headers)) out.headers.set(k, v);
  return out;
}

// Resumed downloads ask for a later byte range; count only the request that starts the file.
function isFirstRange(request) {
  const range = request.headers.get("Range");
  return !range || /^bytes=0-/.test(range);
}

function clientClass(ua) {
  if (/Sparkle\//.test(ua)) return "sparkle";
  if (/Macintosh|Mac OS X/.test(ua)) return "mac";
  return "other";
}

const short = (v, n = 100) => (v ? String(v).slice(0, n) : null);

function refererHost(request) {
  try { return new URL(request.headers.get("Referer")).hostname; } catch { return null; }
}

async function recordDownload(env, request, url, entry) {
  if (!env.STATS) return;
  const p = Object.fromEntries(CAMPAIGN.map((k) => [k, short(url.searchParams.get(k))]));
  const ts = new Date().toISOString();
  try {
    await env.STATS.prepare(
      `INSERT INTO downloads (ts, day, file, version, country, referer_host, entry_ref, utm_source, utm_medium, utm_campaign, utm_content, ref, placement, locale, client)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    ).bind(ts, ts.slice(0, 10), entry.file, entry.version, request.cf?.country ?? null, refererHost(request), p.entry_ref,
      p.utm_source, p.utm_medium, p.utm_campaign, p.utm_content, p.ref, p.placement, p.locale,
      clientClass(request.headers.get("User-Agent") || "")).run();
  } catch (e) {
    console.error("download not recorded", e);
  }
}

// Sparkle sends "NeatShot/1.0.0 Sparkle/2.6.4" (app name/version); other clients are ignored.
async function recordCheck(env, request) {
  if (!env.STATS) return;
  const m = (request.headers.get("User-Agent") || "").match(/^([A-Za-z]+)\/([0-9][0-9A-Za-z.\-]*) Sparkle\/([0-9][0-9A-Za-z.\-]*)/);
  if (!m) return;
  const ts = new Date().toISOString();
  try {
    await env.STATS.prepare("INSERT INTO appcast_checks (ts, day, app, app_version, sparkle_version, country) VALUES (?, ?, ?, ?, ?, ?)")
      .bind(ts, ts.slice(0, 10), short(m[1], 32), short(m[2], 32), short(m[3], 32), request.cf?.country ?? null).run();
  } catch (e) {
    console.error("update check not recorded", e);
  }
}
