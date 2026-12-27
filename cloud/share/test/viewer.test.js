import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import worker from "../src/index.js";
import { cleanUp } from "../src/store.js";
import { ORIGIN, auth, call, client, create, jpeg, mp4, png, shareFile, sizedJPEG } from "./helpers.js";

const expire = (id) => env.DB.prepare("UPDATE shares SET expires_at = ? WHERE id = ?").bind(Date.now() - 1000, id).run();
const hide = (id) => env.DB.prepare("UPDATE shares SET state = 'hidden' WHERE id = ?").bind(id).run();

/** A share made as the app makes one with a poster: the poster is sent before the file. */
async function shareWithPoster(type, bytes, poster, extra = {}) {
  const who = client();
  const { body } = await create(who, { type, size: bytes.byteLength, ...extra, poster: { type: "image/jpeg", size: poster.byteLength } });
  await call(`/api/v1/shares/${body.id}/poster`, { method: "PUT", headers: auth(body.token), body: poster, ip: who.ip });
  await call(`/api/v1/shares/${body.id}/file`, { method: "PUT", headers: auth(body.token), body: bytes, ip: who.ip });
  return body;
}

describe("the viewer page", () => {
  it("shows a screenshot at its on-screen size, with download and report", async () => {
    const share = await shareFile(png(), "image/png", { width: 2880, height: 1800, density: 2 });
    const response = await call(`/${share.id}`);
    expect(response.status).toBe(200);
    expect(response.headers.get("Content-Type")).toBe("text/html; charset=utf-8");
    const page = await response.text();
    expect(page).toContain(`<img class="media" src="/${share.id}/raw" alt="Screenshot" width="1440" height="900" fetchpriority="high">`);
    expect(page).toContain(`href="/${share.id}/download"`);
    expect(page).toContain(`href="/${share.id}/report"`);
    expect(page).toContain("<span>2 kB</span>");
    expect(page).toContain("Expires in 24 hours");
    // Copying is the browser's own, with a word on how; no script.
    expect(page).toContain(`fetchpriority="high"></a><p class="hint">Right-click or long-press to copy</p>`);
    expect(page).toContain(":root{--chrome:216px}");
  });

  it("isn't indexed", async () => {
    const share = await shareFile(png(), "image/png");
    for (const path of [`/${share.id}`, `/${share.id}/raw`, `/${share.id}/download`, "/AAAAAAAAAAAA"]) {
      expect((await call(path)).headers.get("X-Robots-Tag")).toContain("noindex");
    }
    expect(await (await call(`/${share.id}`)).text()).toContain(`<meta name="robots" content="noindex`);
  });

  it("previews in chats", async () => {
    const share = await shareFile(png(), "image/png", { width: 1200, height: 630 });
    const page = await (await call(`/${share.id}`)).text();
    expect(page).toContain(`<meta property="og:image" content="https://share.neatshot.app/${share.id}/raw">\n<meta property="og:image:type" content="image/png">`);
    expect(page).toContain(`<meta property="og:image:width" content="1200">\n<meta property="og:image:height" content="630">`);
    expect(page).toContain(`<meta property="og:description" content="Shared with NeatShot">`);
    expect(page).toContain(`<meta property="og:title" content="Screenshot">`);
    expect(page).toContain(`<meta property="og:site_name" content="NeatShot">`);
    expect(page).toContain(`<meta property="og:image:alt" content="Screenshot">`);
    expect(page).toContain(`<meta name="twitter:card" content="summary_large_image">`);
    expect(page).toContain(`<meta name="twitter:image" content="https://share.neatshot.app/${share.id}/raw">`);
    // Before the icon and the style, for previewers that read only the start of a page.
    expect(page.indexOf("og:image")).toBeLessThan(page.indexOf(`<link rel="icon"`));
  });

  it("previews a big screenshot by its poster, at the poster's size, not the file", async () => {
    const body = await shareWithPoster("image/png", png(4096), sizedJPEG(1600, 1000), { width: 2880, height: 1800, density: 2 });
    const page = await (await call(`/${body.id}`)).text();
    expect(page).toContain(`<meta property="og:image" content="https://share.neatshot.app/${body.id}/poster">\n<meta property="og:image:type" content="image/jpeg">\n`
      + `<meta property="og:image:width" content="1600">\n<meta property="og:image:height" content="1000">`);
    expect(page).toContain(`<meta name="twitter:image" content="https://share.neatshot.app/${body.id}/poster">`);
    expect(page).not.toContain(`og:image" content="https://share.neatshot.app/${body.id}/raw"`);
    // The page itself still shows the file.
    expect(page).toContain(`<img class="media" src="/${body.id}/raw"`);
  });

  it("doesn't offer previews a file too big for them to fetch", async () => {
    const share = await shareFile(png(4096), "image/png", { width: 1200, height: 630 });
    const page = await (await call(`/${share.id}`, { vars: { MAX_PREVIEW_MB: "0.002" } })).text();
    expect(page).not.toContain("og:image");
    expect(page).toContain(`<meta name="twitter:card" content="summary">`);
    expect(page).toContain(`<meta property="og:title" content="Screenshot">`);
  });

  it("previews a recording by its poster, and shows the poster until it plays", async () => {
    const body = await shareWithPoster("video/mp4", mp4(4096), sizedJPEG(1600, 900), { width: 1920, height: 1080, density: 2, duration: 75 });
    const page = await (await call(`/${body.id}`)).text();
    expect(page).toContain(`<video class="media" src="/${body.id}/raw" controls playsinline preload="metadata" poster="/${body.id}/poster" width="960" height="540">`);
    expect(page).toContain(`<meta property="og:image" content="https://share.neatshot.app/${body.id}/poster">\n<meta property="og:image:type" content="image/jpeg">\n`
      + `<meta property="og:image:width" content="1600">\n<meta property="og:image:height" content="900">`);
    expect(page).toContain(`<meta property="og:video" content="https://share.neatshot.app/${body.id}/raw">`);
    expect(page).toContain(`<meta property="og:video:width" content="1920">\n<meta property="og:video:height" content="1080">\n<meta property="video:duration" content="75">`);
    expect(page).toContain(`<meta property="og:description" content="1:15 · Shared with NeatShot">`);
    expect(page).toContain(`<meta name="twitter:card" content="summary_large_image">`);
    expect(page).toContain(`<meta name="twitter:image" content="https://share.neatshot.app/${body.id}/poster">`);
    // Asked for with the page, so the still is there before the player would ask for it.
    expect(page).toContain(`<link rel="preload" as="image" href="/${body.id}/poster" fetchpriority="high">`);
    expect(page).toContain("<span>1:15</span>");
  });

  it("previews a poster it couldn't read the size of without a size", async () => {
    const body = await shareWithPoster("video/mp4", mp4(4096), jpeg(1024), { width: 1920, height: 1080 });
    const page = await (await call(`/${body.id}`)).text();
    expect(page).toContain(`<meta property="og:image" content="https://share.neatshot.app/${body.id}/poster">`);
    expect(page).not.toContain("og:image:width");
  });

  it("previews a recording without a poster as a summary card", async () => {
    const share = await shareFile(mp4(), "video/mp4", { width: 1920, height: 1080 });
    const page = await (await call(`/${share.id}`)).text();
    expect(page).not.toContain("og:image");
    expect(page).not.toContain(`rel="preload"`);
    expect(page).toContain(`<meta name="twitter:card" content="summary">`);
  });

  it("fits a screenshot in the window, and lets a scrolling capture run down the page", async () => {
    const wide = await shareFile(png(), "image/png", { width: 2880, height: 1800, density: 2 });
    const page = await (await call(`/${wide.id}`)).text();
    expect(page).toContain(".stage>*{width:min(1440px,100%,calc((100vh - var(--chrome)) * 1.6000))");
    expect(page).not.toContain(`<div class="tall">`);
    const tall = await shareFile(png(), "image/png", { width: 1600, height: 9000, density: 2 });
    const scroll = await (await call(`/${tall.id}`)).text();
    expect(scroll).toContain(".stage>*{width:min(800px,100%)}");
    expect(scroll).toContain(`<div class="tall"><a class="frame" href="/${tall.id}/raw"><img class="media" src="/${tall.id}/raw" alt="Screenshot" width="800" height="4500" fetchpriority="high"></a></div>`);
  });

  it("loads nothing from elsewhere and runs no script", async () => {
    const share = await shareFile(png(), "image/png");
    const response = await call(`/${share.id}`);
    const policy = response.headers.get("Content-Security-Policy");
    expect(policy).toContain("default-src 'none'");
    // The icon is inline; nothing else is an image but the share's own file and poster.
    expect(policy).toContain("img-src 'self' data:;");
    expect(response.headers.get("Referrer-Policy")).toBe("no-referrer");
    const page = await response.text();
    expect(page).not.toContain("<script");
    expect(page).not.toContain("url(http");
    const links = page.match(/(?:src|href)="https?:\/\/[^"]+"/g) ?? [];
    expect(links.length).toBeGreaterThan(0);
    // The site, and the oEmbed address only sites that embed links read.
    for (const link of links) expect(link === 'href="https://neatshot.app/?ref=share"' || link.startsWith(`href="${ORIGIN}/oembed?`)).toBe(true);
  });

  it("says it was made with NeatShot, and links to the site in the viewer's language", async () => {
    const share = await shareFile(png(), "image/png");
    const page = await (await call(`/${share.id}`)).text();
    expect(page).toContain(`<footer class="made"><a href="https://neatshot.app/?ref=share">`);
    expect(page).toContain("Made with NeatShot");
    expect(page).toContain("Get it free");
    const japanese = await (await call(`/${share.id}`, { headers: { "Accept-Language": "ja" } })).text();
    expect(japanese).toContain(`href="https://neatshot.app/ja/?ref=share"`);
    const missing = await (await call("/AAAAAAAAAAAA", { headers: { "Accept-Language": "pt-BR" } })).text();
    expect(missing).toContain(`href="https://neatshot.app/pt-br/?ref=share"`);
    expect(missing).toContain("Feito com o NeatShot");
  });

  it("plays a recording", async () => {
    const share = await shareFile(mp4(), "video/mp4", { width: 1920, height: 1080, density: 2 });
    const page = await (await call(`/${share.id}`)).text();
    expect(page).toContain(`<video class="media" src="/${share.id}/raw" controls playsinline preload="metadata" width="960" height="540">`);
    expect(page).toContain(`<meta property="og:video:type" content="video/mp4">`);
    expect(page).toContain("Screen recording");
    expect(page).not.toContain(`class="hint"`);
  });

  it("speaks the viewer's language", async () => {
    const share = await shareFile(png(), "image/png");
    const page = await (await call(`/${share.id}`, { headers: { "Accept-Language": "ja-JP,ja;q=0.9" } })).text();
    expect(page).toContain(`<html lang="ja">`);
    expect(page).toContain("ダウンロード");
    const chinese = await (await call(`/${share.id}`, { headers: { "Accept-Language": "zh-TW" } })).text();
    expect(chinese).toContain("下載");
    const french = await (await call(`/${share.id}`, { headers: { "Accept-Language": "fr-CA,fr;q=0.9" } })).text();
    expect(french).toContain(`<html lang="fr">`);
    expect(french).toContain("Télécharger");
    const korean = await (await call(`/${share.id}/report`, { headers: { "Accept-Language": "ko-KR" } })).text();
    expect(korean).toContain(`<html lang="ko">`);
    expect(korean).toContain("신고 보내기");
  });

  it("says when a link expired, and serves its file no more", async () => {
    const share = await shareFile(png(), "image/png");
    await expire(share.id);
    const response = await call(`/${share.id}`);
    expect(response.status).toBe(410);
    expect(await response.text()).toContain("This link has expired");
    expect((await call(`/${share.id}/raw`)).status).toBe(410);
  });

  it("previews a link that expired, was hidden or is gone as just that, with no image", async () => {
    const expired = await shareWithPoster("image/png", png(4096), sizedJPEG(1600, 1000), { width: 2880, height: 1800 });
    await expire(expired.id);
    const hidden = await shareFile(png(), "image/png", { width: 1200, height: 630 });
    await hide(hidden.id);
    const cases = [
      [`/${expired.id}`, 410, "This link has expired"],
      [`/${hidden.id}`, 404, "This link is unavailable"],
      ["/AAAAAAAAAAAA", 404, "This link doesn&#39;t exist"],
    ];
    for (const [path, status, title] of cases) {
      const response = await call(path);
      expect(response.status).toBe(status);
      const page = await response.text();
      expect(page).toContain(`<meta property="og:title" content="${title}">`);
      expect(page).toContain(`<meta property="og:site_name" content="NeatShot">`);
      expect(page).toContain(`<meta name="twitter:card" content="summary">`);
      expect(page).not.toContain("og:image");
      expect(page).not.toContain("twitter:image");
      expect(page).not.toContain("oembed");
      expect(page).toContain(`<meta name="robots" content="noindex`);
    }
    expect((await call(`/${expired.id}/poster`)).status).toBe(410);
    expect((await call(`/${hidden.id}/poster`)).status).toBe(404);
  });

  it("records nothing about who opens a link, people or link previewers", async () => {
    const body = await shareWithPoster("video/mp4", mp4(4096), sizedJPEG(1600, 900), { width: 1920, height: 1080 });
    const snapshot = async () => ({
      share: await env.DB.prepare("SELECT * FROM shares WHERE id = ?").bind(body.id).first(),
      counters: (await env.DB.prepare("SELECT key, period, uploads, bytes FROM counters ORDER BY key, period").all()).results,
      reports: (await env.DB.prepare("SELECT COUNT(*) AS count FROM reports").first()).count,
    });
    const before = await snapshot();
    const agents = ["Slackbot-LinkExpanding 1.0 (+https://api.slack.com/robots)", "Twitterbot/1.0", "Mozilla/5.0 (compatible; Discordbot/2.0; +https://discordapp.com)",
      "facebookexternalhit/1.1", "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"];
    for (const agent of agents) {
      for (const path of [`/${body.id}`, `/${body.id}/poster`, `/${body.id}/raw`, `/${body.id}/embed`, `/oembed?url=${encodeURIComponent(`${ORIGIN}/${body.id}`)}`]) {
        const response = await call(path, { headers: { "User-Agent": agent } });
        expect(response.status).toBe(200);
        await response.arrayBuffer();
      }
    }
    expect(await snapshot()).toEqual(before);
  });

  it("says when a link doesn't exist", async () => {
    for (const path of ["/AAAAAAAAAAAA", "/short", "/AAAAAAAAAAAA/raw", "/AAAAAAAAAAAA/x/y", "/AAAAAAAAAAA-"]) {
      const response = await call(path);
      expect(response.status).toBe(404);
      expect(await response.text()).toContain("This link doesn&#39;t exist");
    }
  });

  it("sends visitors of the bare domain to the site", async () => {
    const response = await call("/");
    expect(response.status).toBe(302);
    expect(response.headers.get("Location")).toBe("https://neatshot.app/");
    expect(await (await call("/robots.txt")).text()).toContain("Disallow: /api/");
  });
});

describe("a link handed out while its file uploads", () => {
  /** A share whose poster is sent and whose file isn't yet, as the app hands out its link. */
  async function uploading({ poster = sizedJPEG(1600, 900), type = "video/mp4", size = 4096 } = {}) {
    const who = client();
    const { body } = await create(who, { type, size, width: 1920, height: 1080, duration: 30, ...(poster ? { poster: { type: "image/jpeg", size: poster.byteLength } } : {}) });
    if (poster) await call(`/api/v1/shares/${body.id}/poster`, { method: "PUT", headers: auth(body.token), body: poster, ip: who.ip });
    return { who, body };
  }

  it("says it's still uploading, previews as it will be, and loads itself again", async () => {
    const { who, body } = await uploading();
    const response = await call(`/${body.id}`);
    expect(response.status).toBe(200);
    expect(response.headers.get("X-Robots-Tag")).toContain("noindex");
    const page = await response.text();
    expect(page).toContain(`<meta http-equiv="refresh" content="3">`);
    expect(page).toContain("<h1>Still uploading</h1>");
    expect(page).toContain("If it hasn&#39;t arrived within 2 hours of being shared, the link stops waiting.");
    expect(page).toContain(`<img class="peek" src="/${body.id}/poster" alt="Screen recording" width="1600" height="900">`);
    expect(page).toContain(`<meta property="og:title" content="Screen recording">`);
    expect(page).toContain(`<meta property="og:image" content="${ORIGIN}/${body.id}/poster">`);
    expect(page).toContain(`<meta name="twitter:card" content="summary_large_image">`);
    expect(page).not.toContain("og:video");
    expect(page).not.toContain("oembed");
    expect(page).not.toContain("<script");
    // The poster is there for previews; the file isn't yet.
    expect((await call(`/${body.id}/poster`)).status).toBe(200);
    const raw = await call(`/${body.id}/raw`);
    expect(raw.status).toBe(302);
    expect(raw.headers.get("Location")).toBe(`${ORIGIN}/${body.id}`);
    expect((await call(`/oembed?url=${encodeURIComponent(`${ORIGIN}/${body.id}`)}`)).status).toBe(404);
    const player = await call(`/${body.id}/embed`);
    expect(player.status).toBe(200);
    expect(await player.text()).toContain(`<meta http-equiv="refresh" content="3">`);
    // Once the file is there, the same link shows it.
    await call(`/api/v1/shares/${body.id}/file`, { method: "PUT", headers: auth(body.token), body: mp4(4096), ip: who.ip });
    const ready = await (await call(`/${body.id}`)).text();
    expect(ready).toContain(`<video class="media" src="/${body.id}/raw"`);
    expect(ready).not.toContain("http-equiv");
  });

  it("asks less often as the upload goes on", async () => {
    const { body } = await uploading();
    await env.DB.prepare("UPDATE shares SET created_at = ? WHERE id = ?").bind(Date.now() - 5 * 60000, body.id).run();
    expect(await (await call(`/${body.id}`)).text()).toContain(`<meta http-equiv="refresh" content="10">`);
    await env.DB.prepare("UPDATE shares SET created_at = ? WHERE id = ?").bind(Date.now() - 30 * 60000, body.id).run();
    expect(await (await call(`/${body.id}`)).text()).toContain(`<meta http-equiv="refresh" content="30">`);
  });

  it("shows no image for a file without a poster until it's there", async () => {
    const { body } = await uploading({ poster: null, type: "image/png", size: 2048 });
    const page = await (await call(`/${body.id}`)).text();
    expect(page).toContain("<h1>Still uploading</h1>");
    expect(page).toContain(`<span class="glyph">`);
    expect(page).not.toContain("og:image");
    expect(page).toContain(`<meta name="twitter:card" content="summary">`);
  });

  it("stops waiting after the upload window, refusing the file, and says it didn't finish", async () => {
    const { who, body } = await uploading();
    await env.DB.prepare("UPDATE shares SET created_at = ? WHERE id = ?").bind(Date.now() - 2 * 3600000 - 1000, body.id).run();
    const page = await call(`/${body.id}`);
    expect(page.status).toBe(410);
    expect(await page.text()).toContain("This upload didn&#39;t finish");
    const late = await call(`/api/v1/shares/${body.id}/file`, { method: "PUT", headers: auth(body.token), body: mp4(4096), ip: who.ip });
    expect(late.status).toBe(410);
    expect((await late.json()).error).toBe("upload_expired");
    expect(await env.DB.prepare("SELECT id FROM shares WHERE id = ?").bind(body.id).first()).toBe(null);
    expect(await env.FILES.head(`p/${body.id}`)).toBe(null);
    expect((await call(`/${body.id}`)).status).toBe(410);
    // The window is a var.
    const { body: longer } = await uploading();
    await env.DB.prepare("UPDATE shares SET created_at = ? WHERE id = ?").bind(Date.now() - 3 * 3600000, longer.id).run();
    const waiting = await call(`/${longer.id}`, { vars: { UPLOAD_WINDOW_HOURS: "4" } });
    expect(await waiting.text()).toContain("within 4 hours");
  });

  it("can be reported while it uploads, as its poster shows already", async () => {
    const { who, body } = await uploading();
    const page = await (await call(`/${body.id}`)).text();
    expect(page).toContain(`href="/${body.id}/report"`);
    expect(await (await call(`/${body.id}/report`)).text()).toContain(`<form method="post" action="/${body.id}/report">`);
    const sent = await call(`/${body.id}/report`, { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: "reason=csam" });
    expect(sent.status).toBe(200);
    expect((await call(`/${body.id}`)).status).toBe(404);
    expect((await call(`/${body.id}/poster`)).status).toBe(404);
    // Its upload then makes no link.
    const late = await call(`/api/v1/shares/${body.id}/file`, { method: "PUT", headers: auth(body.token), body: mp4(4096), ip: who.ip });
    expect(late.status).toBe(410);
    expect(await env.FILES.head(`f/${body.id}`)).toBe(null);
    expect((await call(`/${body.id}`)).status).toBe(404);
  });

  it("says an upload the app gave up on didn't finish", async () => {
    const { body } = await uploading();
    expect((await call(`/api/v1/shares/${body.id}`, { method: "DELETE", headers: auth(body.token) })).status).toBe(204);
    const page = await call(`/${body.id}`);
    expect(page.status).toBe(410);
    expect(await page.text()).toContain("This upload didn&#39;t finish");
  });
});

describe("a link that ended", () => {
  it("still says it expired after the cleanup deleted it, for 30 days, keeping only a hash of its ID", async () => {
    const share = await shareFile(png(), "image/png");
    await expire(share.id);
    await cleanUp(env);
    expect(await env.DB.prepare("SELECT id FROM shares WHERE id = ?").bind(share.id).first()).toBe(null);
    const page = await call(`/${share.id}`);
    expect(page.status).toBe(410);
    const text = await page.text();
    expect(text).toContain("This link has expired");
    expect(text).toContain(`<meta property="og:title" content="This link has expired">`);
    expect((await call(`/${share.id}/raw`)).status).toBe(410);
    const { results } = await env.DB.prepare("SELECT * FROM ended").all();
    expect(JSON.stringify(results)).not.toContain(share.id);
    await cleanUp(env, Date.now() + 31 * 86400000);
    const forgotten = await call(`/${share.id}`);
    expect(forgotten.status).toBe(404);
    expect(await forgotten.text()).toContain("It may have expired or been deleted, or the address may be incomplete.");
  });

  it("says why in the viewer's language", async () => {
    const share = await shareFile(png(), "image/png");
    await call(`/api/v1/shares/${share.id}`, { method: "DELETE", headers: auth(share.token) });
    expect(await (await call(`/${share.id}`, { headers: { "Accept-Language": "ja" } })).text()).toContain("このリンクは削除されました");
    expect(await (await call(`/${share.id}/embed`, { headers: { "Accept-Language": "de" } })).text()).toContain("<b>Dieser Link wurde gelöscht</b>");
  });
});

describe("embedding", () => {
  const oembed = (link, query = "") => call(`/oembed?url=${encodeURIComponent(link)}${query}`);

  it("tells sites that embed links where its oEmbed is", async () => {
    const share = await shareFile(png(), "image/png", { width: 1200, height: 630 });
    const page = await (await call(`/${share.id}`)).text();
    expect(page).toContain(`<link rel="alternate" type="application/json+oembed" href="${ORIGIN}/oembed?url=${encodeURIComponent(`${ORIGIN}/${share.id}`)}&amp;format=json" title="Screenshot">`);
  });

  it("embeds a screenshot as its picture", async () => {
    const share = await shareFile(png(), "image/png", { width: 2400, height: 1500, density: 2 });
    const response = await oembed(`${ORIGIN}/${share.id}`, "&format=json");
    expect(response.status).toBe(200);
    expect(response.headers.get("Content-Type")).toBe("application/json; charset=utf-8");
    expect(response.headers.get("X-Robots-Tag")).toContain("noindex");
    expect(response.headers.get("Access-Control-Allow-Origin")).toBe("*");
    expect(Number(/max-age=(\d+)/.exec(response.headers.get("Cache-Control"))[1])).toBeLessThanOrEqual(3600);
    const body = await response.json();
    expect(body).toMatchObject({ version: "1.0", type: "photo", title: "Screenshot", provider_name: "NeatShot", provider_url: "https://neatshot.app/",
      url: `${ORIGIN}/${share.id}/raw`, width: 2400, height: 1500, thumbnail_url: `${ORIGIN}/${share.id}/raw` });
    // Within the size the site asks for.
    expect(await (await oembed(`${ORIGIN}/${share.id}`, "&maxwidth=600")).json()).toMatchObject({ width: 600, height: 375 });
    expect(await (await oembed(`${ORIGIN}/${share.id}`, "&maxwidth=600&maxheight=150")).json()).toMatchObject({ width: 240, height: 150 });
  });

  it("embeds a recording as a player, with its poster", async () => {
    const who = client();
    const poster = sizedJPEG(1600, 900);
    const { body: made } = await create(who, { type: "video/mp4", size: 4096, width: 1920, height: 1080, density: 2, duration: 12, poster: { type: "image/jpeg", size: poster.byteLength } });
    await call(`/api/v1/shares/${made.id}/poster`, { method: "PUT", headers: auth(made.token), body: poster, ip: who.ip });
    await call(`/api/v1/shares/${made.id}/file`, { method: "PUT", headers: auth(made.token), body: mp4(4096), ip: who.ip });
    const body = await (await oembed(`${ORIGIN}/${made.id}`)).json();
    expect(body).toMatchObject({ type: "video", title: "Screen recording", width: 960, height: 540,
      thumbnail_url: `${ORIGIN}/${made.id}/poster`, thumbnail_width: 1600, thumbnail_height: 900 });
    expect(body.html).toBe(`<iframe src="${ORIGIN}/${made.id}/embed" width="960" height="540" frameborder="0" allow="fullscreen; picture-in-picture" allowfullscreen title="Screen recording"></iframe>`);
    const player = await call(`/${made.id}/embed`);
    expect(player.status).toBe(200);
    expect(player.headers.get("Content-Security-Policy")).toContain("frame-ancestors *");
    expect(player.headers.get("Content-Security-Policy")).toContain("default-src 'none'");
    expect(player.headers.get("X-Robots-Tag")).toContain("noindex");
    const html = await player.text();
    expect(html).toContain(`<video class="media" src="/${made.id}/raw" controls playsinline preload="metadata" poster="/${made.id}/poster">`);
    expect(html).toContain(`<a class="open" href="/${made.id}" target="_blank" rel="noopener"`);
    expect(html).not.toContain("<script");
    // The page itself still can't be framed.
    expect((await call(`/${made.id}`)).headers.get("Content-Security-Policy")).toContain("frame-ancestors 'none'");
  });

  it("embeds nothing for a link that isn't live, or isn't one", async () => {
    const share = await shareFile(png(), "image/png", { width: 1200, height: 630 });
    expect((await oembed(`${ORIGIN}/${share.id}`, "&format=xml")).status).toBe(501);
    expect((await oembed(`https://example.com/${share.id}`)).status).toBe(404);
    expect((await oembed(`${ORIGIN}/${share.id}/raw`)).status).toBe(404);
    expect((await oembed("not a link")).status).toBe(404);
    expect((await call("/oembed")).status).toBe(404);
    await expire(share.id);
    expect((await oembed(`${ORIGIN}/${share.id}`)).status).toBe(404);
    const player = await call(`/${share.id}/embed`);
    expect(player.status).toBe(410);
    expect(player.headers.get("Content-Security-Policy")).toContain("frame-ancestors *");
    expect(await player.text()).toContain("<b>This link has expired</b>");
  });
});

describe("the file", () => {
  it("is served as its type, safely", async () => {
    const bytes = png(4096);
    const share = await shareFile(bytes, "image/png");
    const response = await call(`/${share.id}/raw`);
    expect(response.status).toBe(200);
    expect(response.headers.get("Content-Type")).toBe("image/png");
    expect(response.headers.get("X-Content-Type-Options")).toBe("nosniff");
    expect(response.headers.get("Content-Security-Policy")).toContain("sandbox");
    expect(response.headers.get("Content-Disposition")).toBe(`inline; filename="neatshot-${share.id}.png"`);
    expect(new Uint8Array(await response.arrayBuffer())).toEqual(bytes);
    const download = await call(`/${share.id}/download`);
    expect(download.headers.get("Content-Disposition")).toBe(`attachment; filename="neatshot-${share.id}.png"`);
    await download.arrayBuffer();
  });

  it("serves byte ranges, for seeking in a video", async () => {
    const bytes = mp4(10000);
    const share = await shareFile(bytes, "video/mp4");
    const first = await call(`/${share.id}/raw`, { headers: { Range: "bytes=0-1" } });
    expect(first.status).toBe(206);
    expect(first.headers.get("Content-Range")).toBe("bytes 0-1/10000");
    expect(first.headers.get("Content-Length")).toBe("2");
    expect(new Uint8Array(await first.arrayBuffer())).toEqual(bytes.subarray(0, 2));
    const tail = await call(`/${share.id}/raw`, { headers: { Range: "bytes=9000-" } });
    expect(tail.headers.get("Content-Range")).toBe("bytes 9000-9999/10000");
    expect(new Uint8Array(await tail.arrayBuffer())).toEqual(bytes.subarray(9000));
    const past = await call(`/${share.id}/raw`, { headers: { Range: "bytes=20000-" } });
    expect(past.status).toBe(416);
    expect(past.headers.get("Content-Range")).toBe("bytes */10000");
  });

  it("answers revalidation without sending it again", async () => {
    const share = await shareFile(png(), "image/png");
    const response = await call(`/${share.id}/raw`);
    const etag = response.headers.get("ETag");
    await response.arrayBuffer();
    expect(etag).toBeTruthy();
    expect((await call(`/${share.id}/raw`, { headers: { "If-None-Match": etag } })).status).toBe(304);
    const head = await call(`/${share.id}/raw`, { method: "HEAD" });
    expect(head.status).toBe(200);
    expect(head.body).toBe(null);
  });

  it("is never cached past the link's expiry", async () => {
    const share = await shareFile(png(), "image/png", { expiresIn: 86400 });
    await env.DB.prepare("UPDATE shares SET expires_at = ? WHERE id = ?").bind(Date.now() + 120000, share.id).run();
    const response = await call(`/${share.id}/raw`);
    const maxAge = Number(/max-age=(\d+)/.exec(response.headers.get("Cache-Control"))[1]);
    expect(maxAge).toBeLessThanOrEqual(120);
    await response.arrayBuffer();
  });
});

describe("reporting", () => {
  const report = (id, fields, who = client()) => call(`/${id}/report`, {
    method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: new URLSearchParams(fields).toString(), ip: who.ip,
  });

  it("has a form", async () => {
    const share = await shareFile(png(), "image/png");
    const page = await (await call(`/${share.id}/report`)).text();
    expect(page).toContain(`<form method="post" action="/${share.id}/report">`);
    expect(page).toContain(`value="phishing"`);
  });

  it("stores a report", async () => {
    const share = await shareFile(png(), "image/png");
    const response = await report(share.id, { reason: "phishing", details: "A fake bank login", contact: "reporter@example.com" });
    expect(response.status).toBe(200);
    expect(await response.text()).toContain("Thank you");
    const row = await env.DB.prepare("SELECT reason, details, contact FROM reports WHERE share_id = ?").bind(share.id).first();
    expect(row).toEqual({ reason: "phishing", details: "A fake bank login", contact: "reporter@example.com" });
    // One report doesn't hide a link.
    expect((await call(`/${share.id}`)).status).toBe(200);
  });

  it("needs a reason", async () => {
    const share = await shareFile(png(), "image/png");
    expect((await report(share.id, { reason: "boring" })).status).toBe(400);
    expect((await report(share.id, {})).status).toBe(400);
  });

  it("hides a link reported from enough networks until it is reviewed", async () => {
    const share = await shareFile(png(), "image/png");
    const same = client();
    await report(share.id, { reason: "spam" }, same);
    await report(share.id, { reason: "spam" }, same);
    await report(share.id, { reason: "spam" }, client());
    expect((await call(`/${share.id}`)).status).toBe(200);
    await report(share.id, { reason: "spam" }, client());
    const hidden = await call(`/${share.id}`);
    expect(hidden.status).toBe(404);
    expect(await hidden.text()).toContain("This link is unavailable");
    expect((await call(`/${share.id}/raw`)).status).toBe(404);
  });

  it("hides sexual content involving a minor at the first report", async () => {
    const share = await shareFile(png(), "image/png");
    await report(share.id, { reason: "csam" });
    expect((await call(`/${share.id}`)).status).toBe(404);
  });

  it("limits reports from one network, including across one IPv6 /64", async () => {
    const share = await shareFile(png(), "image/png");
    const prefix = `2001:db8:${Math.floor(Math.random() * 0xffff).toString(16)}:${Math.floor(Math.random() * 0xffff).toString(16)}`;
    // Rotating the lower 64 bits within one /64 still counts as one network (doesn't trigger 3-network auto-hide, and hits the per-network cap).
    for (let i = 1; i <= 10; i++) {
      expect((await report(share.id, { reason: "other" }, { ip: `${prefix}::${i}` })).status).toBe(200);
    }
    expect((await call(`/${share.id}`)).status).toBe(200);
    expect((await report(share.id, { reason: "other" }, { ip: `${prefix}:beef::99` })).status).toBe(429);
  });

  it("refuses cross-origin report POSTs while accepting same-origin, null-origin and headerless clients", async () => {
    const share = await shareFile(png(), "image/png");
    expect((await call(`/${share.id}/report`)).headers.get("Referrer-Policy")).toBe("no-referrer");
    const crossOriginCases = [
      { "Sec-Fetch-Site": "cross-site" },
      { "Sec-Fetch-Site": "same-site" },
      { "Sec-Fetch-Site": "cross-site", Origin: ORIGIN },
      { "Sec-Fetch-Site": "cross-site", Origin: "null" },
      { Origin: "https://evil.example" },
    ];
    for (const extra of crossOriginCases) {
      const response = await call(`/${share.id}/report`, {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded", ...extra },
        body: "reason=csam",
        ip: client().ip,
      });
      expect(response.status).toBe(403);
    }
    // Share must still be live and have zero stored reports.
    expect((await call(`/${share.id}`)).status).toBe(200);
    expect((await env.DB.prepare("SELECT COUNT(*) AS count FROM reports WHERE share_id = ?").bind(share.id).first()).count).toBe(0);

    // Real browsers with Referrer-Policy: no-referrer send Origin: null + Sec-Fetch-Site: same-origin
    // (or Origin: null alone on older Safari); same-origin Origin and headerless clients are also accepted.
    const same = client();
    const acceptedCases = [
      { "Sec-Fetch-Site": "same-origin", Origin: "null" },
      { "Sec-Fetch-Site": "same-origin", Origin: ORIGIN },
      { Origin: "null" },
      { Origin: ORIGIN },
      {},
    ];
    for (const extra of acceptedCases) {
      const response = await call(`/${share.id}/report`, {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded", ...extra },
        body: "reason=spam",
        ip: same.ip,
      });
      expect(response.status).toBe(200);
    }
    expect((await env.DB.prepare("SELECT COUNT(*) AS count FROM reports WHERE share_id = ?").bind(share.id).first()).count).toBe(acceptedCases.length);
  });

  it("enforces the report form body limit on bytes read even without Content-Length", async () => {
    const share = await shareFile(png(), "image/png");
    let chunksRead = 0;
    const prefix = new TextEncoder().encode("reason=spam&details=");
    const stream = new ReadableStream({
      pull(controller) {
        chunksRead += 1;
        if (chunksRead === 1) { controller.enqueue(prefix); return; }
        if (chunksRead > 20) { controller.close(); return; }
        controller.enqueue(new Uint8Array(4096).fill(0x61));
      },
    });
    const response = await worker.fetch(new Request(`${ORIGIN}/${share.id}/report`, {
      method: "POST",
      headers: { "CF-Connecting-IP": client().ip, "Content-Type": "application/x-www-form-urlencoded" },
      body: stream,
      duplex: "half",
    }), env);
    expect(response.status).toBe(413);
    expect(chunksRead).toBeLessThanOrEqual(7);
    expect((await env.DB.prepare("SELECT COUNT(*) AS count FROM reports WHERE share_id = ?").bind(share.id).first()).count).toBe(0);
  });
});
