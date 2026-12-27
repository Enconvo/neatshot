// Reads the Sparkle appcast in public/appcast.xml. The changelog, the download page and the
// /download/latest redirect all come from it, so a release only has to be added in one place.
// Plain Node (no Vite features): astro.config.mjs imports this too.
import { existsSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";

// Relative to website/ (the build runs there); bundling moves this module, so no import.meta.url.
const PUBLIC = join(process.cwd(), "public") + "/";
const FEED = PUBLIC + "appcast.xml";

const decode = (s) => s.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, "&");
const text = (block, tag) => {
  const m = block.match(new RegExp(`<${tag}(?:\\s[^>]*)?>([\\s\\S]*?)</${tag}>`));
  if (!m) return "";
  const cdata = m[1].match(/^\s*<!\[CDATA\[([\s\S]*?)\]\]>\s*$/);
  return cdata ? cdata[1].trim() : decode(m[1].trim());
};
const attr = (tagSrc, name) => {
  const m = tagSrc.match(new RegExp(`\\s${name}="([^"]*)"`));
  return m ? decode(m[1]) : "";
};

// Release notes can be inline (<description>) or a sparkle:releaseNotesLink to a file under public/.
function notesFor(block) {
  const inline = text(block, "description");
  if (inline) return inline;
  const link = text(block, "sparkle:releaseNotesLink");
  if (!link) return "";
  const file = PUBLIC + new URL(link, "https://x.invalid").pathname.replace(/^\//, "");
  if (!existsSync(file)) return "";
  const html = readFileSync(file, "utf8");
  return (html.match(/<body[^>]*>([\s\S]*)<\/body>/i)?.[1] ?? html).trim();
}

export function releases() {
  if (!existsSync(FEED)) return [];
  const xml = readFileSync(FEED, "utf8");
  return [...xml.matchAll(/<item>([\s\S]*?)<\/item>/g)].map(([, block]) => {
    const enclosure = block.match(/<enclosure\b[^>]*>/)?.[0] ?? "";
    const url = attr(enclosure, "url");
    const path = url ? new URL(url, "https://x.invalid").pathname : "";
    const local = path.startsWith("/download/") ? PUBLIC + path.slice(1) : "";
    const available = !!local && existsSync(local) && statSync(local).size > 0;
    const version = text(block, "sparkle:shortVersionString") || attr(enclosure, "sparkle:shortVersionString") || text(block, "title").replace(/^\D+/, "");
    const pub = text(block, "pubDate");
    return {
      title: text(block, "title"),
      version,
      build: text(block, "sparkle:version") || attr(enclosure, "sparkle:version"),
      date: pub ? new Date(pub).toISOString() : "",
      minOS: text(block, "sparkle:minimumSystemVersion") || "14.0",
      notes: notesFor(block),
      url,
      path,
      length: Number(attr(enclosure, "length")) || (available ? statSync(local).size : 0),
      available,
    };
  }).sort((a, b) => (b.date || "").localeCompare(a.date || ""));
}

export const latest = () => releases()[0];
