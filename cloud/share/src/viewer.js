// What a link's recipients see: /<id> is the viewer page, /<id>/raw the file, /<id>/download the file to save,
// /<id>/poster the still that link previews use, /<id>/report the Report form, and /<id>/embed the player that
// /oembed offers sites that embed links. None of it is counted or logged, and nothing on it loads from anywhere else.
import { addressHash, isConfigured } from "./api.js";
import { FORMATS, formatOf, limits } from "./formats.js";
import { REASONS, strings } from "./i18n.js";
import { countReport, findEnded, findShare, isLive, uploadGaveUp } from "./store.js";
import { ID_PATTERN, escapeHTML, fileKey, posterKey, readBodyBytes } from "./util.js";

const NOINDEX = "noindex, nofollow, noarchive, noimageindex";
const SITE = "https://neatshot.app/";

const PAGE_HEADERS = {
  "Content-Type": "text/html; charset=utf-8",
  "Cache-Control": "no-cache",
  "X-Robots-Tag": NOINDEX,
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
  "Content-Security-Policy": "default-src 'none'; img-src 'self' data:; media-src 'self'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
};
// The player any site may frame; it has nothing to click but the video and a link to the page.
const EMBED_HEADERS = {
  ...PAGE_HEADERS,
  "Content-Security-Policy": "default-src 'none'; img-src 'self' data:; media-src 'self'; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'; frame-ancestors *",
};

export async function handlePage(request, env, url) {
  const t = strings(request.headers.get("Accept-Language"));
  if (url.pathname === "/") return Response.redirect(SITE, 302);
  if (url.pathname === "/robots.txt") {
    // Crawlers may fetch pages, so they see the noindex; the API is off limits.
    return new Response("User-agent: *\nDisallow: /api/\n", { headers: { "Content-Type": "text/plain; charset=utf-8" } });
  }
  if (url.pathname === "/oembed") return oembed(request, env, url);
  const segments = url.pathname.split("/").filter(Boolean);
  const [id, action = ""] = segments;
  const method = request.method;
  if (segments.length > 2 || !ID_PATTERN.test(id)) return message(t, request, 404, t.missingTitle, t.missingBody);
  if (action === "report" && method === "POST") return submitReport(request, env, url, t, id);
  if (method !== "GET" && method !== "HEAD") return new Response(null, { status: 405, headers: { Allow: "GET, HEAD" } });
  const share = await findShare(env, id);
  const now = Date.now();
  // A framed player says it in the frame, which the full page wouldn't fit.
  const say = action === "embed" ? embedMessage : message;
  if (!share) {
    // Deleted: why it ended, for a while, or nothing (never a link, or ended long ago).
    const ending = ENDINGS[await findEnded(env, id)];
    if (!ending) return say(t, request, 404, t.missingTitle, t.missingBody);
    return say(t, request, 410, t[ending.title], t[ending.body], ending.glyph);
  }
  if (share.expires_at <= now) return say(t, request, 410, t.expiredTitle, t.expiredBody, "clock");
  if (share.state === "pending") {
    // A link handed out while its file uploads: it waits for the file, though not forever.
    if (uploadGaveUp(env, share, now)) return say(t, request, 410, t.unfinishedTitle, t.unfinishedBody, "alert");
    if (action === "") return uploadingPage(t, request, env, url, share, now);
    if (action === "embed") return embedUploading(t, request, share, now);
    // Its poster shows already, so it can be reported already.
    if (action === "report") return reportPage(t, request, id);
    if (action === "poster" && share.poster_ready) {
      return serveFile(request, env, share, now, { key: posterKey(id), type: share.poster_type, size: share.poster_size, etag: null, disposition: "inline" });
    }
    return Response.redirect(`${url.origin}/${id}`, 302);
  }
  if (share.state === "hidden") return say(t, request, 404, t.hiddenTitle, t.hiddenBody, "shield");
  if (!isLive(share, now)) return say(t, request, 404, t.missingTitle, t.missingBody);
  const name = `neatshot-${id}.${formatOf(share.type)?.ext ?? "bin"}`;
  switch (action) {
    case "": return viewerPage(t, request, env, url, share, now);
    case "embed": return embedPage(t, request, share);
    case "raw": return serveFile(request, env, share, now, { key: fileKey(id), type: share.type, size: share.size, etag: share.etag, disposition: `inline; filename="${name}"` });
    case "download": return serveFile(request, env, share, now, { key: fileKey(id), type: share.type, size: share.size, etag: share.etag, disposition: `attachment; filename="${name}"` });
    case "poster":
      if (!share.poster_ready) break;
      return serveFile(request, env, share, now, { key: posterKey(id), type: share.poster_type, size: share.poster_size, etag: null, disposition: "inline" });
    case "report": return reportPage(t, request, id);
  }
  return message(t, request, 404, t.missingTitle, t.missingBody);
}

/** A single byte range ("bytes=0-1023", "bytes=1024-", "bytes=-500"), as players ask for to seek in a video. */
export function parseRange(header, size) {
  if (!header) return null;
  const match = /^bytes=(\d*)-(\d*)$/.exec(header.trim());
  // Several ranges, or something else: the whole file, which a server may always send instead.
  if (!match || (match[1] === "" && match[2] === "")) return null;
  if (match[1] === "") {
    const suffix = Number(match[2]);
    return suffix === 0 ? "unsatisfiable" : { start: Math.max(0, size - suffix), end: size - 1 };
  }
  const start = Number(match[1]);
  if (match[2] !== "" && Number(match[2]) < start) return null;
  if (start >= size) return "unsatisfiable";
  return { start, end: match[2] === "" ? size - 1 : Math.min(Number(match[2]), size - 1) };
}

async function serveFile(request, env, share, now, { key, type, size, etag, disposition }) {
  const headers = new Headers({
    "Content-Type": type,
    "Content-Disposition": disposition,
    "Accept-Ranges": "bytes",
    // Never kept past the link's expiry.
    "Cache-Control": `public, max-age=${Math.max(0, Math.min(3600, Math.floor((share.expires_at - now) / 1000)))}`,
    "X-Robots-Tag": NOINDEX,
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
    "Content-Security-Policy": "default-src 'none'; sandbox",
  });
  if (etag) {
    headers.set("ETag", etag);
    const candidates = (request.headers.get("If-None-Match") || "").split(",").map((tag) => tag.trim().replace(/^W\//, ""));
    if (candidates.includes(etag)) return new Response(null, { status: 304, headers });
  }
  let range = parseRange(request.headers.get("Range"), size);
  const ifRange = request.headers.get("If-Range");
  if (ifRange && ifRange !== etag) range = null;
  if (range === "unsatisfiable") {
    headers.set("Content-Range", `bytes */${size}`);
    return new Response(null, { status: 416, headers });
  }
  const length = range ? range.end - range.start + 1 : size;
  headers.set("Content-Length", String(length));
  if (range) headers.set("Content-Range", `bytes ${range.start}-${range.end}/${size}`);
  const status = range ? 206 : 200;
  if (request.method === "HEAD") return new Response(null, { status, headers });
  const object = await env.FILES.get(key, range ? { range: { offset: range.start, length } } : undefined);
  if (!object) return new Response("Not found", { status: 404, headers: { "Content-Type": "text/plain; charset=utf-8", "X-Robots-Tag": NOINDEX } });
  return new Response(object.body, { status, headers });
}

// The app icon at 64 px (WebP, from the site's icon-256.webp), inline because the page loads nothing from elsewhere.
const ICON = "data:image/webp;base64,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";

// The site's colors (neatshot.app is dark), with a light version for browsers set to light. The page uses the
// system font: the site's Geist would be a download, or tens of KB inlined into every page.
const STYLE = `
:root{color-scheme:dark;--bg:#050507;--panel:#121419;--line:rgba(255,255,255,.08);--line-2:rgba(255,255,255,.14);--ink:#F5F6F8;--ink-2:#D3D6DE;--muted:#9499A6;--accent:#3E7BFF;--accent-btn:#2F68F5;--accent-btn-hover:#346CF7;--accent-ink:#8DB0FF;--tint:rgba(62,123,255,.14);--no:#F08A8A;--ghost:rgba(255,255,255,.06);--ghost-hover:rgba(255,255,255,.1);--bar:rgba(5,5,7,.72);--glow:rgba(62,123,255,.12);--shadow:drop-shadow(0 0 1px rgba(255,255,255,.16)) drop-shadow(0 22px 48px rgba(0,0,0,.6));--box-shadow:0 0 0 1px rgba(255,255,255,.08),0 22px 48px rgba(0,0,0,.6);--chrome:184px;--font:-apple-system,BlinkMacSystemFont,"Helvetica Neue",system-ui,sans-serif}
@media (prefers-color-scheme:light){:root{color-scheme:light;--bg:#F6F7F9;--panel:#fff;--line:rgba(11,12,16,.08);--line-2:rgba(11,12,16,.14);--ink:#0B0C10;--ink-2:#2A2D35;--muted:#5F6472;--accent:#2F68F5;--accent-btn:#2F68F5;--accent-btn-hover:#2A5FE0;--accent-ink:#2457D6;--tint:rgba(47,104,245,.1);--no:#C23B3B;--ghost:rgba(11,12,16,.04);--ghost-hover:rgba(11,12,16,.08);--bar:rgba(246,247,249,.78);--glow:rgba(47,104,245,.08);--shadow:drop-shadow(0 0 1px rgba(11,12,16,.2)) drop-shadow(0 14px 32px rgba(16,24,40,.16));--box-shadow:0 0 0 1px rgba(11,12,16,.06),0 14px 32px rgba(16,24,40,.16)}}
:lang(ja){--font:-apple-system,BlinkMacSystemFont,"Hiragino Sans","Hiragino Kaku Gothic ProN","Yu Gothic","Noto Sans JP",sans-serif}
:lang(zh-Hans){--font:-apple-system,BlinkMacSystemFont,"PingFang SC","Hiragino Sans GB","Microsoft YaHei","Noto Sans SC",sans-serif}
:lang(zh-Hant){--font:-apple-system,BlinkMacSystemFont,"PingFang TC","Heiti TC","Microsoft JhengHei","Noto Sans TC",sans-serif}
:lang(ko){--font:-apple-system,BlinkMacSystemFont,"Apple SD Gothic Neo","Malgun Gothic","Noto Sans KR",sans-serif;word-break:keep-all;overflow-wrap:anywhere}
*,*::before,*::after{box-sizing:border-box}
html{background:var(--bg);-webkit-text-size-adjust:100%}
body{margin:0;min-height:100vh;min-height:100dvh;display:flex;flex-direction:column;background:radial-gradient(1100px 420px at 50% -160px,var(--glow),transparent 70%) no-repeat,var(--bg);color:var(--ink);font:15px/1.5 var(--font);-webkit-font-smoothing:antialiased}
a{color:var(--accent-ink);text-decoration:none}
:focus-visible{outline:2px solid var(--accent);outline-offset:3px;border-radius:8px}
h1{margin:0;text-wrap:balance}
p{margin:0;text-wrap:pretty}
svg{flex:none;width:16px;height:16px}
.logo{display:inline-block;flex:none;width:30px;height:30px;background:url("${ICON}") center/contain no-repeat}
.bar{position:sticky;top:0;z-index:1;display:flex;flex-wrap:wrap;align-items:center;gap:8px 20px;min-height:64px;padding:12px 24px;background:var(--bar);border-bottom:1px solid var(--line);-webkit-backdrop-filter:saturate(160%) blur(18px);backdrop-filter:saturate(160%) blur(18px)}
.brand{display:flex;align-items:center;gap:10px;color:var(--ink);font-weight:650;font-size:17px;letter-spacing:-.02em}
.meta{display:flex;flex-wrap:wrap;align-items:center;gap:0 8px;min-width:0;padding-left:20px;border-left:1px solid var(--line-2);color:var(--muted);font-size:13.5px;line-height:20px}
.meta h1{color:var(--ink-2);font-size:inherit;font-weight:600}
.actions{display:flex;gap:8px;margin-left:auto}
.btn{display:inline-flex;align-items:center;justify-content:center;gap:8px;height:36px;padding:0 14px;border-radius:10px;border:0;font:inherit;font-size:14px;font-weight:600;line-height:1;white-space:nowrap;cursor:pointer;transition:background-color .15s,box-shadow .15s,transform .15s}
.btn:active{transform:translateY(1px)}
.primary{background:var(--accent-btn);color:#fff;box-shadow:inset 0 1px 0 rgba(255,255,255,.22),0 10px 30px -10px rgba(47,104,245,.75)}
.primary:hover{background:var(--accent-btn-hover);color:#fff;box-shadow:inset 0 1px 0 rgba(255,255,255,.3),0 14px 36px -10px rgba(62,123,255,.95)}
.ghost{background:var(--ghost);color:var(--ink);box-shadow:inset 0 0 0 1px var(--line-2)}
.ghost:hover{background:var(--ghost-hover);color:var(--ink)}
.stage{flex:1;display:flex;flex-direction:column;align-items:center;justify-content:center;padding:28px 24px;min-width:0}
.stage>*{max-width:100%}
.frame{display:block;border-radius:12px}
.frame:focus-visible{outline-offset:4px;border-radius:14px}
.media{display:block;max-width:100%;height:auto;border-radius:12px}
img.media{filter:var(--shadow)}
.frame .media[width]{width:100%}
.media:not([width]){width:auto;max-height:calc(100vh - var(--chrome));max-height:calc(100dvh - var(--chrome))}
video.media{background:#000;box-shadow:var(--box-shadow)}
.tall img.media{filter:none;box-shadow:var(--box-shadow)}
.card{width:440px;padding:32px;border-radius:20px;background:var(--panel);border:1px solid var(--line);box-shadow:0 24px 60px -28px rgba(0,0,0,.45);text-align:center}
.card h1{font-size:21px;line-height:1.25;font-weight:640;letter-spacing:-.015em;margin-bottom:8px}
.card p{color:var(--muted)}
.card .note{margin-top:20px;padding-top:18px;border-top:1px solid var(--line);font-size:13.5px}
.card .btn{margin-top:22px}
.glyph{display:inline-flex;align-items:center;justify-content:center;width:44px;height:44px;margin-bottom:16px;border-radius:12px;background:var(--tint);color:var(--accent-ink)}
.glyph svg{width:22px;height:22px}
.form{width:520px;text-align:left}
.form .glyph{margin-bottom:14px}
form{display:grid;gap:18px;margin-top:22px}
fieldset{display:grid;gap:6px;margin:0;padding:0;border:0}
legend{padding:0}
legend,.title{display:block;margin-bottom:6px;color:var(--ink);font-size:14px;font-weight:600}
.choice{display:flex;align-items:center;gap:10px;padding:9px 12px;border-radius:10px;background:var(--ghost);box-shadow:inset 0 0 0 1px var(--line);color:var(--ink-2);font-size:14.5px;cursor:pointer}
.choice:hover{box-shadow:inset 0 0 0 1px var(--line-2)}
.choice:has(:checked){background:var(--tint);box-shadow:inset 0 0 0 1px var(--accent);color:var(--ink)}
.choice:has(:focus-visible){outline:2px solid var(--accent);outline-offset:2px}
.choice input{flex:none;width:16px;height:16px;margin:0;accent-color:var(--accent)}
.choice input:focus-visible{outline:0}
textarea,input[type=email]{display:block;width:100%;padding:10px 12px;border:1px solid var(--line-2);border-radius:10px;background:var(--bg);color:var(--ink);font:inherit;font-size:14.5px}
textarea:focus,input[type=email]:focus{outline:0;border-color:var(--accent);box-shadow:0 0 0 3px var(--tint)}
textarea{min-height:92px;resize:vertical}
.buttons{display:flex;flex-wrap:wrap;gap:10px}
.form .buttons .btn{margin:0}
.card .error{margin-top:14px;color:var(--no);font-weight:550}
.hint{margin-top:14px;color:var(--muted);font-size:12.5px;line-height:18px;text-align:center}
.peek{display:block;max-width:100%;max-height:200px;width:auto;height:auto;margin:0 auto 18px;border-radius:10px;box-shadow:var(--box-shadow)}
.waiting .glyph,.waiting .peek{animation:waiting 1.6s ease-in-out infinite alternate}
@keyframes waiting{from{opacity:1}to{opacity:.55}}
.made{display:flex;justify-content:center;padding:0 16px 24px}
.made a{display:inline-flex;flex-wrap:wrap;align-items:center;justify-content:center;gap:2px 8px;max-width:100%;min-height:34px;padding:6px 14px 6px 8px;border-radius:17px;background:var(--panel);box-shadow:inset 0 0 0 1px var(--line);color:var(--muted);font-size:13px;font-weight:500}
.made a:hover{color:var(--ink);box-shadow:inset 0 0 0 1px var(--line-2)}
.made a:focus-visible{border-radius:17px}
.made b{color:var(--accent-ink);font-weight:600}
.made .logo{width:20px;height:20px}
@media (max-width:640px){
:root{--chrome:196px}
.bar{gap:8px 12px;padding:10px 16px}
.meta{order:3;flex-basis:100%;padding-left:0;border-left:0}
.btn{height:40px}
.actions .ghost{width:40px;padding:0}
.actions .ghost span{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap}
.stage{padding:20px 16px}
.card{padding:26px 20px}
}
@media (prefers-reduced-motion:reduce){.btn{transition:none}.waiting .glyph,.waiting .peek{animation:none}}
`;

const ICONS = {
  download: '<path d="M12 4v11m-4.5-4.5L12 15l4.5-4.5M5 19.5h14"/>',
  flag: '<path d="M5.5 21V4.5m0 0h11l-2.25 4.25L16.5 13h-11"/>',
  clock: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
  link: '<path d="M10.5 13.5a3.75 3.75 0 0 0 5.3 0l2.9-2.9a3.75 3.75 0 0 0-5.3-5.3l-1 1m-1.9 4.2a3.75 3.75 0 0 0-5.3 0l-2.9 2.9a3.75 3.75 0 0 0 5.3 5.3l1-1"/>',
  shield: '<path d="M12 3.5 19 6v5.5c0 4.2-2.9 7.6-7 9-4.1-1.4-7-4.8-7-9V6z"/>',
  alert: '<circle cx="12" cy="12" r="8.5"/><path d="M12 8v4.5m0 3.5h.01"/>',
  check: '<path d="m5 12.5 4.5 4.5L19 7.5"/>',
  upload: '<path d="M12 15.5v-11M7.5 9 12 4.5 16.5 9M5 19.5h14"/>',
};
/** The page for each way a link ends once its share is deleted (store.js `ended`). */
const ENDINGS = {
  expired: { title: "expiredTitle", body: "expiredBody", glyph: "clock" },
  deleted: { title: "deletedTitle", body: "deletedBody", glyph: "link" },
  removed: { title: "removedTitle", body: "removedBody", glyph: "shield" },
  unfinished: { title: "unfinishedTitle", body: "unfinishedBody", glyph: "alert" },
};

const icon = (name) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${ICONS[name]}</svg>`;

/** The site in the viewer's language; `ref` tells the site the visit came from a shared link. */
const home = (t) => `${SITE}${t.site}?ref=share`;

const meta = (property, content) => (content == null ? "" : `<meta property="${property}" content="${escapeHTML(content)}">\n`);
const twitter = (name, content) => (content == null ? "" : `<meta name="twitter:${name}" content="${escapeHTML(content)}">\n`);

function page(t, request, status, { title, head = "", style = "", bar = "", main }) {
  const html = `<!doctype html>
<html lang="${t.lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="${NOINDEX}">
<meta name="referrer" content="no-referrer">
<meta name="color-scheme" content="dark light">
<meta name="theme-color" content="#050507" media="(prefers-color-scheme: dark)">
<meta name="theme-color" content="#F6F7F9" media="(prefers-color-scheme: light)">
<title>${escapeHTML(title)}</title>
${head}<link rel="icon" type="image/webp" href="${ICON}">
<style>${STYLE}${style}</style>
</head>
<body>
<header class="bar"><a class="brand" href="${home(t)}"><span class="logo" aria-hidden="true"></span>NeatShot</a>${bar}</header>
<main class="stage">${main}</main>
<footer class="made"><a href="${home(t)}"><span class="logo" aria-hidden="true"></span>${escapeHTML(t.madeWith)}<span aria-hidden="true">·</span><b>${escapeHTML(t.getIt)}</b></a></footer>
</body>
</html>
`;
  return new Response(request.method === "HEAD" ? null : html, { status, headers: PAGE_HEADERS });
}

const card = (glyph, title, inner, kind = "card") => `<div class="${kind}"><span class="glyph">${icon(glyph)}</span><h1>${escapeHTML(title)}</h1>${inner}</div>`;

function message(t, request, status, title, text, glyph = "link") {
  // A link pasted in a chat once it has expired or gone previews as just that, with no image.
  const head = meta("og:site_name", "NeatShot") + meta("og:type", "website") + meta("og:title", title) + meta("og:description", text)
    + twitter("card", "summary");
  return page(t, request, status, {
    title: `${title} · NeatShot`,
    head,
    main: card(glyph, title, `<p>${escapeHTML(text)}</p><p class="note">${escapeHTML(t.about)}</p>`),
  });
}

/** 1:05, or 1:02:05 past an hour. */
function duration(seconds) {
  const total = Math.round(seconds), h = Math.floor(total / 3600), m = Math.floor(total / 60) % 60, s = String(total % 60).padStart(2, "0");
  return h ? `${h}:${String(m).padStart(2, "0")}:${s}` : `${m}:${s}`;
}

/** 2.4 MB, as Finder counts (1 MB is 1,000,000 bytes), in the viewer's language. */
function bytes(t, size) {
  const [value, unit] = size < 1e6 ? [Math.max(1, Math.round(size / 1e3)), "kilobyte"] : [size / 1e6, "megabyte"];
  return new Intl.NumberFormat(t.lang, { style: "unit", unit, maximumFractionDigits: value < 100 ? 1 : 0 }).format(value);
}

/** The size a share shows at: a Retina screenshot at the size it had on screen. Null when the app didn't say. */
function displaySize(share) {
  const density = share.density || 1;
  return share.width && share.height ? { width: Math.round(share.width / density), height: Math.round(share.height / density) } : null;
}

/** The image link previews show: the poster, or an image small enough to be its own. Null for a video without one. */
function previewImage(env, origin, share) {
  if (share.poster_ready) {
    return { url: `${origin}/${share.id}/poster`, type: share.poster_type, width: share.poster_width ?? null, height: share.poster_height ?? null };
  }
  if (share.state !== "ready" || FORMATS[share.type].kind === "video" || share.size > limits(env).previewBytes) return null;
  return { url: `${origin}/${share.id}/raw`, type: share.type, width: share.width ?? null, height: share.height ?? null };
}

const oembedLink = (origin, link, title) => `<link rel="alternate" type="application/json+oembed" href="${escapeHTML(`${origin}/oembed?url=${encodeURIComponent(link)}&format=json`)}" title="${escapeHTML(title)}">\n`;

function viewerPage(t, request, env, url, share, now) {
  const kind = FORMATS[share.type].kind;
  const title = t[kind];
  const link = `${url.origin}/${share.id}`, raw = `${link}/raw`;
  const shown = displaySize(share);
  const width = shown?.width, height = shown?.height;
  const size = shown ? ` width="${width}" height="${height}"` : "";
  // Anything else fits the window; a scrolling capture is read at its width, down the page.
  const tall = Boolean(size) && height > width * 2.5;
  const fit = (vh) => `width:min(${width}px,100%,calc((${vh} - var(--chrome)) * ${(width / height).toFixed(4)}))`;
  const style = !size ? "" : tall ? `.stage>*{width:min(${width}px,100%)}` : `.stage>*{${fit("100vh")};${fit("100dvh")}}`;
  const length = kind === "video" && share.duration ? duration(share.duration) : null;
  let head = previewMeta(t, env, url, share);
  let media, hint = "";
  if (kind === "video") {
    head += meta("og:type", "video.other") + meta("og:video", raw) + meta("og:video:secure_url", raw) + meta("og:video:type", share.type)
      + meta("og:video:width", share.width) + meta("og:video:height", share.height)
      + meta("video:duration", share.duration ? Math.max(1, Math.round(share.duration)) : null);
    media = `<video class="media" src="/${share.id}/raw" controls playsinline preload="metadata"${share.poster_ready ? ` poster="/${share.id}/poster"` : ""}${size}>`
      + `<a href="/${share.id}/download">${escapeHTML(t.noVideo)}</a></video>`;
  } else {
    head += meta("og:type", "website");
    media = `<a class="frame" href="/${share.id}/raw"><img class="media" src="/${share.id}/raw" alt="${escapeHTML(title)}"${size} fetchpriority="high"></a>`;
    // The browser's own Copy Image does it; the page runs no script for it.
    hint = `<p class="hint">${escapeHTML(t.copyHint)}</p>`;
  }
  head += oembedLink(url.origin, link, title);
  // The still shows before the video's first frame has loaded; it is asked for with the page, not after the player.
  if (kind === "video" && share.poster_ready) head += `<link rel="preload" as="image" href="/${share.id}/poster" fetchpriority="high">\n`;
  const details = [length, bytes(t, share.size), t.expires(share.expires_at - now)].filter(Boolean)
    .map((text) => `<span aria-hidden="true">·</span><span>${escapeHTML(text)}</span>`).join("");
  return page(t, request, 200, {
    title: `${title} · NeatShot`,
    head,
    // The hint's line is left out of the height an image may fill.
    style: style + (hint ? ":root{--chrome:216px}@media (max-width:640px){:root{--chrome:228px}}" : ""),
    bar: `<div class="meta"><h1>${escapeHTML(title)}</h1>${details}</div>`
      + `<div class="actions"><a class="btn ghost" href="/${share.id}/report">${icon("flag")}<span>${escapeHTML(t.report)}</span></a>`
      + `<a class="btn primary" href="/${share.id}/download">${icon("download")}<span>${escapeHTML(t.download)}</span></a></div>`,
    main: (tall ? `<div class="tall">${media}</div>` : media) + hint,
  });
}

/** What chats show when the link is pasted: what it is, and its preview image. The expiry is left out: a preview is
 *  kept long after it. The same while the file still uploads, so a link handed out early previews as it will be. */
function previewMeta(t, env, url, share) {
  const kind = FORMATS[share.type].kind, title = t[kind];
  const length = kind === "video" && share.duration ? duration(share.duration) : null;
  const preview = previewImage(env, url.origin, share);
  let head = meta("og:site_name", "NeatShot") + meta("og:title", title) + meta("og:url", `${url.origin}/${share.id}`)
    + meta("og:description", length ? `${length} · ${t.sharedWith}` : t.sharedWith);
  if (preview) {
    head += meta("og:image", preview.url) + meta("og:image:type", preview.type) + meta("og:image:width", preview.width)
      + meta("og:image:height", preview.height) + meta("og:image:alt", title);
  }
  return head + twitter("card", preview ? "summary_large_image" : "summary") + twitter("image", preview?.url) + twitter("image:alt", preview ? title : null);
}

/** How often a page waiting for its file loads itself again (no script): soon at first, then less often. */
const refreshEvery = (share, now) => { const age = now - share.created_at; return age < 2 * 60000 ? 3 : age < 15 * 60000 ? 10 : 30; };

/** A link handed out while its file uploads: says so, with its poster when there is one, and loads itself again
 *  until the file is there, or the upload gave up. */
function uploadingPage(t, request, env, url, share, now) {
  const title = t[FORMATS[share.type].kind];
  const hours = Math.round(limits(env).uploadWindow / 3600000);
  const head = `<meta http-equiv="refresh" content="${refreshEvery(share, now)}">\n` + previewMeta(t, env, url, share);
  const size = share.poster_width && share.poster_height ? ` width="${share.poster_width}" height="${share.poster_height}"` : "";
  const peek = share.poster_ready ? `<img class="peek" src="/${share.id}/poster" alt="${escapeHTML(title)}"${size}>` : `<span class="glyph">${icon("upload")}</span>`;
  return page(t, request, 200, {
    title: `${t.uploadingTitle} · NeatShot`,
    head,
    bar: share.poster_ready ? `<div class="actions"><a class="btn ghost" href="/${share.id}/report">${icon("flag")}<span>${escapeHTML(t.report)}</span></a></div>` : "",
    main: `<div class="card waiting" role="status">${peek}<h1>${escapeHTML(t.uploadingTitle)}</h1><p>${escapeHTML(t.uploadingBody)}</p>`
      + `<p class="note">${escapeHTML(t.uploadingNote(hours))}</p></div>`,
  });
}

// The framed player: the media filling the frame, and the site's mark linking to the page (Download, Report).
const EMBED_STYLE = `
html,body{height:100%;margin:0;overflow:hidden;background:#000;color:#F5F6F8;font:14px/1.45 -apple-system,BlinkMacSystemFont,"Helvetica Neue",system-ui,sans-serif;-webkit-font-smoothing:antialiased}
.media{display:block;width:100%;height:100%;object-fit:contain}
.open{position:absolute;top:10px;left:10px;display:flex;align-items:center;gap:6px;height:28px;padding:0 11px 0 5px;border-radius:14px;background:rgba(5,5,7,.6);color:#F5F6F8;font-size:12.5px;font-weight:600;text-decoration:none;opacity:.85;-webkit-backdrop-filter:blur(14px);backdrop-filter:blur(14px)}
.open:hover,.open:focus-visible{opacity:1}
.open:focus-visible{outline:2px solid #3E7BFF;outline-offset:2px}
.open i{width:20px;height:20px;background:url("${ICON}") center/contain no-repeat}
.said{display:flex;flex-direction:column;align-items:center;justify-content:center;gap:6px;height:100%;padding:16px;box-sizing:border-box;text-align:center}
.said b{font-size:16px;font-weight:640}
.said span{max-width:440px;color:#9499A6;font-size:13px}
`;

function framed(t, request, status, title, body, head = "") {
  const html = `<!doctype html>
<html lang="${t.lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="${NOINDEX}">
<meta name="referrer" content="no-referrer">
<title>${escapeHTML(title)}</title>
${head}<style>${EMBED_STYLE}</style>
</head>
<body>${body}</body>
</html>
`;
  return new Response(request.method === "HEAD" ? null : html, { status, headers: EMBED_HEADERS });
}

function embedPage(t, request, share) {
  const kind = FORMATS[share.type].kind, title = t[kind];
  const media = kind === "video"
    ? `<video class="media" src="/${share.id}/raw" controls playsinline preload="metadata"${share.poster_ready ? ` poster="/${share.id}/poster"` : ""}>`
      + `<a href="/${share.id}/download" target="_blank" rel="noopener">${escapeHTML(t.noVideo)}</a></video>`
    : `<img class="media" src="/${share.id}/raw" alt="${escapeHTML(title)}">`;
  return framed(t, request, 200, `${title} · NeatShot`,
    `${media}<a class="open" href="/${share.id}" target="_blank" rel="noopener" title="${escapeHTML(t.sharedWith)}"><i aria-hidden="true"></i>NeatShot</a>`);
}

function embedMessage(t, request, status, title, text) {
  return framed(t, request, status, `${title} · NeatShot`, `<div class="said"><b>${escapeHTML(title)}</b><span>${escapeHTML(text)}</span></div>`);
}

function embedUploading(t, request, share, now) {
  return framed(t, request, 200, `${t.uploadingTitle} · NeatShot`,
    `<div class="said" role="status"><b>${escapeHTML(t.uploadingTitle)}</b><span>${escapeHTML(t.uploadingBody)}</span></div>`,
    `<meta http-equiv="refresh" content="${refreshEvery(share, now)}">\n`);
}

/**
 * oEmbed (oembed.com), for sites that embed a pasted link (Notion, Discord, WordPress…): a recording plays in the
 * framed player, a screenshot shows as its picture. JSON only. A link that isn't live is "not found".
 */
async function oembed(request, env, url) {
  const plain = (status, text) => new Response(text, { status, headers: { "Content-Type": "text/plain; charset=utf-8", "X-Robots-Tag": NOINDEX } });
  if (request.method !== "GET" && request.method !== "HEAD") return new Response(null, { status: 405, headers: { Allow: "GET, HEAD" } });
  const format = url.searchParams.get("format");
  if (format && format !== "json") return plain(501, "Only JSON is offered.");
  let target;
  try { target = new URL(url.searchParams.get("url") || ""); } catch { return plain(404, "Not found"); }
  const [id, ...rest] = target.pathname.split("/").filter(Boolean);
  if (target.host !== url.host || rest.length || !ID_PATTERN.test(id ?? "")) return plain(404, "Not found");
  const share = await findShare(env, id);
  const now = Date.now();
  if (!share || !isLive(share, now)) return plain(404, "Not found");
  const t = strings(request.headers.get("Accept-Language"));
  const kind = FORMATS[share.type].kind, title = t[kind], link = `${url.origin}/${id}`;
  const maxAge = Math.max(0, Math.min(3600, Math.floor((share.expires_at - now) / 1000)));
  // Within maxwidth and maxheight, when the site asks.
  const bound = (name) => { const value = Number(url.searchParams.get(name)); return Number.isFinite(value) && value > 0 ? value : Infinity; };
  const fit = ({ width, height }) => {
    const scale = Math.min(1, bound("maxwidth") / width, bound("maxheight") / height);
    return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
  };
  const preview = previewImage(env, url.origin, share);
  const previewSize = preview?.width && preview?.height ? { width: preview.width, height: preview.height } : null;
  const shown = displaySize(share);
  const answer = { version: "1.0", type: "link", title, provider_name: "NeatShot", provider_url: SITE, cache_age: maxAge };
  if (kind === "video" && shown) {
    const { width, height } = fit(shown);
    Object.assign(answer, { type: "video", width, height, html: `<iframe src="${link}/embed" width="${width}" height="${height}" frameborder="0" allow="fullscreen; picture-in-picture" allowfullscreen title="${escapeHTML(title)}"></iframe>` });
  } else if (kind !== "video" && previewSize) {
    Object.assign(answer, { type: "photo", url: preview.url, ...fit(previewSize) });
  }
  if (previewSize) Object.assign(answer, { thumbnail_url: preview.url, thumbnail_width: previewSize.width, thumbnail_height: previewSize.height });
  return new Response(request.method === "HEAD" ? null : JSON.stringify(answer), {
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": `public, max-age=${maxAge}`,
      "Access-Control-Allow-Origin": "*",
      "X-Robots-Tag": NOINDEX,
      "X-Content-Type-Options": "nosniff",
    },
  });
}

function reportPage(t, request, id, { status = 200, error = "" } = {}) {
  const reasons = REASONS.map((reason) => `<label class="choice"><input type="radio" name="reason" value="${reason}" required> ${escapeHTML(t.reasons[reason])}</label>`).join("");
  return page(t, request, status, {
    title: `${t.reportTitle} · NeatShot`,
    main: card("flag", t.reportTitle, `<p>${escapeHTML(t.reportIntro)}</p>`
      + (error ? `<p class="error" role="alert">${escapeHTML(error)}</p>` : "")
      + `<form method="post" action="/${id}/report"><fieldset><legend>${escapeHTML(t.reasonLabel)}</legend>${reasons}</fieldset>`
      + `<div><label class="title" for="details">${escapeHTML(t.details)}</label><textarea id="details" name="details" maxlength="2000"></textarea></div>`
      + `<div><label class="title" for="contact">${escapeHTML(t.contact)}</label><input id="contact" type="email" name="contact" maxlength="200" autocomplete="email"></div>`
      + `<div class="buttons"><button class="btn primary" type="submit">${escapeHTML(t.send)}</button><a class="btn ghost" href="/${id}">${escapeHTML(t.back)}</a></div></form>`, "card form"),
  });
}

function isCrossOrigin(request, url) {
  // Pages are sent with Referrer-Policy: no-referrer, so browsers send Origin: null on their own same-origin form POST.
  const fetchSite = request.headers.get("Sec-Fetch-Site");
  if (fetchSite !== null) return fetchSite.trim().toLowerCase() !== "same-origin";
  const origin = request.headers.get("Origin");
  if (origin === null) return false;
  const trimmed = origin.trim();
  return trimmed !== "null" && trimmed !== url.origin;
}

async function submitReport(request, env, url, t, id) {
  if (isCrossOrigin(request, url)) {
    return new Response("Forbidden", { status: 403, headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store", "X-Robots-Tag": NOINDEX } });
  }
  const share = await findShare(env, id);
  if (!share) return message(t, request, 404, t.missingTitle, t.missingBody);
  const raw = await readBodyBytes(request, 16384);
  if (raw.tooLarge) return reportPage(t, request, id, { status: 413, error: t.chooseReason });
  let form;
  try {
    const contentType = request.headers.get("Content-Type") || "";
    form = await new Response(raw.bytes, { headers: { "Content-Type": contentType } }).formData();
  } catch {
    return reportPage(t, request, id, { status: 400, error: t.chooseReason });
  }
  const rawReason = form.get("reason");
  const reason = typeof rawReason === "string" ? rawReason : "";
  if (!REASONS.includes(reason)) return reportPage(t, request, id, { status: 400, error: t.chooseReason });
  if (!isConfigured(env)) return message(t, request, 503, t.reportTitle, t.unavailable, "alert");
  const now = Date.now(), limit = limits(env), reporter = await addressHash(env, request);
  if (!(await countReport(env, limit, reporter, now))) return message(t, request, 429, t.reportTitle, t.tooManyReports, "alert");
  const text = (name, max) => {
    const value = form.get(name);
    return typeof value === "string" ? value.trim().slice(0, max) || null : null;
  };
  await env.DB.prepare("INSERT INTO reports (share_id, reason, details, contact, reporter_hash, created_at) VALUES (?, ?, ?, ?, ?, ?)")
    .bind(id, reason, text("details", 2000), text("contact", 200), reporter, now).run();
  // One still uploading is hidden too: its poster shows meanwhile.
  if (share.state === "ready" || share.state === "pending") {
    const { reporters } = await env.DB.prepare("SELECT COUNT(DISTINCT reporter_hash) AS reporters FROM reports WHERE share_id = ?").bind(id).first();
    // Sexual content involving a minor is hidden at the first report; anything else once enough networks report it.
    if (reason === "csam" || (limit.hideAfterReports > 0 && reporters >= limit.hideAfterReports)) {
      await env.DB.prepare("UPDATE shares SET state = 'hidden' WHERE id = ? AND state IN ('ready', 'pending')").bind(id).run();
    }
  }
  return page(t, request, 200, {
    title: `${t.thanksTitle} · NeatShot`,
    main: card("check", t.thanksTitle, `<p>${escapeHTML(t.thanksBody)}</p><a class="btn ghost" href="/${id}">${escapeHTML(t.back)}</a>`),
  });
}
