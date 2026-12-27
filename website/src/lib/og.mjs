// Open Graph cards (1200×630 PNG), drawn as SVG and rasterised with resvg at build time.
// Geist covers Latin; CJK, Hangul and Cyrillic fall back to macOS system fonts (the site builds on a Mac).
import { createHash } from "node:crypto";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { Resvg } from "@resvg/resvg-js";
import sharp from "sharp";
import { iconPng } from "./icons.mjs";
import config from "../site.config.mjs";

const root = process.cwd();

// Changes whenever the cards' inputs do (this file, the copy, the home card's capture and the icon). It goes on
// og:image URLs as ?v= so CDNs and social networks, which cache by URL for days, fetch a changed card.
const versionInputs = [
  "src/lib/og.mjs", "src/site.config.mjs",
  ...readdirSync(join(root, "src/i18n")).sort().map((f) => `src/i18n/${f}`),
  ...readdirSync(join(root, "src/assets/screens")).filter((f) => f.startsWith("overlay-annotate.")).sort().map((f) => `src/assets/screens/${f}`),
];
export const OG_VERSION = versionInputs
  .reduce((hash, f) => hash.update(f).update(readFileSync(join(root, f))), createHash("sha1"))
  .digest("hex").slice(0, 10);
const SYSTEM = "/System/Library/Fonts";
const fontFiles = [
  ...["Geist-Regular", "Geist-Medium", "Geist-SemiBold", "GeistMono-Regular"].map((f) => join(root, "assets/fonts", `${f}.ttf`)),
  ...["HelveticaNeue.ttc", "ヒラギノ角ゴシック W3.ttc", "ヒラギノ角ゴシック W6.ttc", "Hiragino Sans GB.ttc", "STHeiti Medium.ttc", "AppleSDGothicNeo.ttc"].map((f) => join(SYSTEM, f)),
].filter(existsSync);

// Per-locale font stacks so Han characters get the right regional forms. resvg falls back to any font for
// missing glyphs without regard to the stack, so the CJK face must come first rather than after Geist.
const FAMILY = {
  ja: "'Hiragino Sans', Geist",
  "zh-hans": "'Hiragino Sans GB', 'Heiti SC', Geist",
  "zh-hant": "'Heiti TC', 'Hiragino Sans GB', Geist",
  ko: "'Apple SD Gothic Neo', Geist",
  ru: "Geist, 'Helvetica Neue'",
};
const familyFor = (locale) => FAMILY[locale] || "Geist, 'Helvetica Neue'";
const isCJK = (locale) => ["ja", "zh-hans", "zh-hant", "ko"].includes(locale);
// Chinese and Japanese wrap between words found by Intl.Segmenter (the locale, or null); Korean, like the page
// (keep-all), between spaced words.
const charWrap = (locale) => (["ja", "zh-hans", "zh-hant"].includes(locale) ? locale : null);

const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);

// Estimated advance widths in em: full-width for CJK and Hangul, Geist-ish proportions otherwise.
const WIDE = /[\u1100-\u11ff\u2e80-\u9fff\uac00-\ud7af\uff00-\uffef]/;
const em = (c) => (WIDE.test(c) ? 1 : /[A-Z]/.test(c) ? 0.66 : /[mwMW]/.test(c) ? 0.8 : /[ilj.,:;'’!|]/.test(c) ? 0.28 : c === " " || c === "\u00A0" ? 0.28 : 0.54);
const measure = (s, size) => [...s].reduce((w, c) => w + em(c) * size, 0);

// Kinsoku: what may not begin a line in Chinese and Japanese.
const NO_START_CHARS = "、。，．,.:;：；!?！？)）」』】〉》ー…ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ";
const NO_START = new RegExp(`^[${NO_START_CHARS}]`, "u");
const NO_START_RUN = new RegExp(`^[${NO_START_CHARS}]+`, "u");
// Break points for Chinese and Japanese: between words, never before closing punctuation, a space, a one-kana
// particle (と, の, を…) or after a no-break space ("30\u00A0秒").
const segmenters = {};
function wordsOf(text, locale) {
  const segmenter = (segmenters[locale] ??= new Intl.Segmenter(locale, { granularity: "word" }));
  const out = [];
  for (const { segment } of segmenter.segment(text)) {
    const glue = out.length && (out.at(-1).endsWith("\u00A0") || /^\s+$/u.test(segment) || NO_START.test(segment) || /^[\u3041-\u3096]$/u.test(segment));
    if (glue) out[out.length - 1] += segment; else out.push(segment);
  }
  return out;
}
const tokensOf = (text, byChar) => (byChar ? wordsOf(text, byChar) : text.split(/(?<=[ \t\n])/));
function wrap(text, maxPx, size, maxLines, byChar) {
  const tokens = tokensOf(text, byChar);
  const lines = [];
  let line = "";
  for (const tok of tokens) {
    if (measure((line + tok).trimEnd(), size) > maxPx && line.trim()) {
      lines.push(line.trim());
      line = tok.trimStart();
    } else line += tok;
  }
  if (line.trim()) lines.push(line.trim());
  // CJK lines never start with closing punctuation or a small kana: it hangs at the end of the line before.
  if (byChar) for (let i = 1; i < lines.length; i++) {
    const lead = lines[i].match(NO_START_RUN)?.[0];
    if (lead) { lines[i - 1] += lead; lines[i] = lines[i].slice(lead.length).trimStart(); }
  }
  for (let i = lines.length - 1; i >= 0; i--) if (!lines[i]) lines.splice(i, 1);
  if (lines.length > maxLines) {
    lines.length = maxLines;
    lines[maxLines - 1] = lines[maxLines - 1].replace(/[\s,.;:，。、]*$/, "") + "…";
  }
  return lines;
}

let iconHref;
async function icon() {
  if (!iconHref) {
    const png = await sharp(await iconPng(1024)).resize(440, 440).png().toBuffer();
    iconHref = `data:image/png;base64,${png.toString("base64")}`;
  }
  return iconHref;
}

function render(svg) {
  return new Resvg(svg, { fitTo: { mode: "width", value: 1200 }, font: { fontFiles, loadSystemFonts: false, defaultFontFamily: "Geist" } }).render().asPng();
}

// One card style for every page, dark like the site: eyebrow, title, subtitle, the app icon on the right.
export async function pageOg({ locale, eyebrow, title, sub, host }) {
  const family = familyFor(locale);
  const cjk = isCJK(locale);
  // Text column: x 72 to 760; the icon sits to the right of it.
  const { size, lines: titleLines } = headline(title, 688, locale, [72, 60, 56], 3);
  const step = Math.round(size * 1.12);
  const top = 204;
  const subTop = top + (titleLines.length - 1) * step + 72;
  const subLines = wrap(sub, 688, 28, 2, charWrap(locale));
  const ew = Math.round(measure(eyebrow, 20) + 40);
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="1200" height="630" viewBox="0 0 1200 630">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#050507"/><stop offset="1" stop-color="#0B1026"/></linearGradient>
    <radialGradient id="glow" cx="0.82" cy="0.42" r="0.45"><stop offset="0" stop-color="#3E7BFF" stop-opacity="0.42"/><stop offset="1" stop-color="#3E7BFF" stop-opacity="0"/></radialGradient>
    <radialGradient id="mint" cx="0.98" cy="1" r="0.5"><stop offset="0" stop-color="#3DE0B4" stop-opacity="0.16"/><stop offset="1" stop-color="#3DE0B4" stop-opacity="0"/></radialGradient>
    <filter id="shadow" x="-30%" y="-30%" width="160%" height="170%"><feDropShadow dx="0" dy="26" stdDeviation="28" flood-color="#2F68F5" flood-opacity="0.55"/></filter>
  </defs>
  <rect width="1200" height="630" fill="url(#bg)"/>
  <rect width="1200" height="630" fill="url(#glow)"/>
  <rect width="1200" height="630" fill="url(#mint)"/>
  <rect x="72" y="84" width="${ew}" height="44" rx="22" fill="#FFFFFF" fill-opacity="0.06" stroke="#FFFFFF" stroke-opacity="0.16"/>
  <text x="${72 + ew / 2}" y="113" text-anchor="middle" font-family="${family}" font-weight="500" font-size="20" fill="#8DB0FF">${esc(eyebrow)}</text>
  ${titleLines.map((l, i) => `<text x="72" y="${top + i * step}" font-family="${family}" font-weight="600" font-size="${size}" fill="#F5F6F8" letter-spacing="${cjk ? 0 : -2}">${esc(l)}</text>`).join("\n  ")}
  ${subLines.map((l, i) => `<text x="72" y="${subTop + i * 40}" font-family="${family}" font-size="28" fill="#9499A6">${esc(l)}</text>`).join("\n  ")}
  <g filter="url(#shadow)"><image x="836" y="150" width="292" height="292" xlink:href="${await icon()}"/></g>
  <text x="72" y="562" font-family="Geist" font-weight="600" font-size="30" fill="#F5F6F8" letter-spacing="-0.5">${esc(config.name)}</text>
  <text x="1128" y="562" text-anchor="end" font-family="Geist Mono" font-size="20" fill="#7A7F8D">${esc(host)}</text>
</svg>`;
  return render(svg);
}

// The home card follows the home page's hero: the wordmark, the headline and a real capture rising from the bottom.
// The capture is the app's own dark render in the page's language (English UI where the app has no translation).
const HOME_SCREEN = "overlay-annotate";
const homeScreen = (locale) => [locale, "en"].map((l) => join(root, "src/assets/screens", `${HOME_SCREEN}.${l}.webp`)).find(existsSync);

// Greedy wrap at the narrowest width that needs no more lines, so the last line isn't left with one word.
function balanced(text, maxPx, size, maxLines, byChar) {
  const count = wrap(text, maxPx, size, 99, byChar).length;
  if (count > maxLines) return wrap(text, maxPx, size, maxLines, byChar);
  let width = maxPx;
  while (width > maxPx / 2 && wrap(text, width - 8, size, 99, byChar).length === count) width -= 8;
  return wrap(text, width, size, maxLines, byChar);
}

// Korean bound nouns (할 수, 모든 것을) belong with the word before them.
const KO_BOUND = /^(것|수|데|등|때|줄|뿐)(?=[\s을를이가은는도만으에]|$)/u;

// A headline on one line, or two: the break prefers punctuation (a comma, a dash) and otherwise evens out the
// lines. sizes runs largest first; past two lines it wraps at the smallest.
function headline(title, maxPx, locale, sizes = [64, 56, 50], maxLines = 2) {
  const tokens = tokensOf(title, charWrap(locale));
  const split = (size, punctOnly) => {
    let best;
    for (let i = 1; i < tokens.length; i++) {
      const a = tokens.slice(0, i).join("").trimEnd(), b = tokens.slice(i).join("").trimStart();
      if (!a || !b || NO_START.test(b) || /^[–—-]/u.test(b) || (locale === "ko" && KO_BOUND.test(b))) continue;
      const wa = measure(a, size), wb = measure(b, size);
      // A punctuation break only when it leaves two lines of some length ("Alles, / was NeatShot kann" is not).
      if (punctOnly && (!/[,，、:：–—]$/u.test(a) || Math.min(wa, wb) < Math.max(wa, wb) * 0.4)) continue;
      const score = Math.max(wa, wb);
      if (score <= maxPx && (!best || score < best.score)) best = { score, lines: [a, b] };
    }
    return best && { size, lines: best.lines };
  };
  const [big, mid, small] = sizes;
  for (const size of [big, mid]) if (measure(title, size) <= maxPx) return { size, lines: [title] };
  // A break at punctuation is worth a smaller size; otherwise the largest size whose two lines fit.
  return split(big, true) || split(mid, true) || split(big) || split(mid) || split(small)
    || { size: small, lines: balanced(title, maxPx, small, maxLines, charWrap(locale)) };
}

export async function homeOg({ locale, title, badge, host }) {
  const family = familyFor(locale);
  const cjk = isCJK(locale);
  const { size, lines: titleLines } = headline(title, 1040, locale);
  const step = Math.round(size * 1.12);
  const top = 112 + size;
  const badgeY = top + (titleLines.length - 1) * step + 50;
  // The capture: 960 px wide, cropped from below the menu bar so the annotations show, bleeding off the bottom.
  const shotTop = badgeY + 40;
  const scale = 960 / 2880;
  const shot = await sharp(readFileSync(homeScreen(locale)))
    .extract({ left: 0, top: 300, width: 2880, height: Math.round((630 - shotTop) / scale) })
    .resize(1920).png().toBuffer();
  const markW = 52 + 14 + measure(config.name, 30);
  const markX = (1200 - markW) / 2;
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="1200" height="630" viewBox="0 0 1200 630">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#050507"/><stop offset="1" stop-color="#0A0E22"/></linearGradient>
    <radialGradient id="glow" cx="0.5" cy="0.98" r="0.62"><stop offset="0" stop-color="#3E7BFF" stop-opacity="0.5"/><stop offset="1" stop-color="#3E7BFF" stop-opacity="0"/></radialGradient>
    <radialGradient id="mint" cx="0.92" cy="1" r="0.4"><stop offset="0" stop-color="#3DE0B4" stop-opacity="0.18"/><stop offset="1" stop-color="#3DE0B4" stop-opacity="0"/></radialGradient>
    <clipPath id="frame"><rect x="120" y="${shotTop}" width="960" height="${660 - shotTop}" rx="18"/></clipPath>
    <filter id="lift" x="-20%" y="-40%" width="140%" height="180%"><feDropShadow dx="0" dy="-6" stdDeviation="30" flood-color="#2F68F5" flood-opacity="0.45"/></filter>
  </defs>
  <rect width="1200" height="630" fill="url(#bg)"/>
  <rect width="1200" height="630" fill="url(#glow)"/>
  <rect width="1200" height="630" fill="url(#mint)"/>
  <image x="${markX}" y="40" width="52" height="52" xlink:href="${await icon()}"/>
  <text x="${markX + 66}" y="76" font-family="Geist" font-weight="600" font-size="30" fill="#F5F6F8" letter-spacing="-0.5">${esc(config.name)}</text>
  ${titleLines.map((l, i) => `<text x="600" y="${top + i * step}" text-anchor="middle" font-family="${family}" font-weight="600" font-size="${size}" fill="#F5F6F8" letter-spacing="${cjk ? 0 : -2}">${esc(l)}</text>`).join("\n  ")}
  <text x="600" y="${badgeY}" text-anchor="middle" font-family="${family}" font-size="24" fill="#9499A6">${esc(badge)} · ${esc(host)}</text>
  <rect x="120" y="${shotTop}" width="960" height="${660 - shotTop}" rx="18" fill="#0B0D12" filter="url(#lift)"/>
  <image x="120" y="${shotTop}" width="960" height="${630 - shotTop}" preserveAspectRatio="xMidYMin slice" clip-path="url(#frame)" xlink:href="data:image/png;base64,${shot.toString("base64")}"/>
  <rect x="120.5" y="${shotTop + 0.5}" width="959" height="${660 - shotTop}" rx="18" fill="none" stroke="#FFFFFF" stroke-opacity="0.16"/>
</svg>`;
  return render(svg);
}
