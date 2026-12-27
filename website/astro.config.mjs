import { appendFileSync, existsSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { defineConfig } from "astro/config";
import sitemap from "@astrojs/sitemap";
import { latest, releases } from "./src/lib/appcast.mjs";
import config, { FORMER_SLUGS } from "./src/site.config.mjs";

// The public origin (src/site.config.mjs, overridden by SITE_URL); everything absolute derives from it.
const site = config.site;

const locales = { en: "en", "zh-hans": "zh-Hans", "zh-hant": "zh-Hant", ja: "ja", ko: "ko", es: "es", fr: "fr", de: "de", "pt-br": "pt-BR", ru: "ru" };

// /download/latest and /download/<Name>-latest.dmg always point at the newest DMG in the appcast; the download counter
// (functions/_middleware.js) serves them from download/releases.json. Until a DMG is published they fall back to the download page.
// Comparison pages and the press icon carry the slug in their URL; keep links made under a former name working.
function formerUrls(dir) {
  const lines = ["\n# URLs from former product names.\n"];
  const prefixes = ["", ...Object.keys(locales).filter((l) => l !== "en").map((l) => `/${l}`)];
  for (const old of FORMER_SLUGS) {
    lines.push(`/media/${old}-icon-1024.png /media/${config.slug}-icon-1024.png 301\n`);
    for (const prefix of prefixes) {
      const compare = new URL(`.${prefix}/compare/`, dir);
      if (!existsSync(compare)) continue;
      for (const page of readdirSync(compare).filter((d) => d.startsWith(`${config.slug}-vs-`))) {
        lines.push(`${prefix}/compare/${old}-vs-${page.slice(config.slug.length + 4)}/ ${prefix}/compare/${page}/ 301\n`);
      }
    }
  }
  return lines;
}

const latestRedirects = {
  name: "latest-download-redirects",
  hooks: {
    "astro:build:done": ({ dir }) => {
      const release = latest();
            // DMGs that were served once but aren't (or aren't yet) approved: send their URLs to the download page so
      // edge caches can't keep handing them out. The current approved release is never redirected.
      const withdrawn = existsSync("withdrawn-downloads.txt")
        ? readFileSync("withdrawn-downloads.txt", "utf8").split("\n").map((l) => l.trim()).filter((l) => l.endsWith(".dmg"))
          .filter((f) => !(release?.available && release.path === `/download/${f}`))
        : [];
      // The download counter serves only these files; any other DMG URL goes to the download page.
      const files = releases().filter((r) => r.available && r.path.endsWith(".dmg") && !withdrawn.includes(r.path.slice(10)))
        .map((r) => ({ file: r.path.slice("/download/".length), version: r.version }));
      writeFileSync(fileURLToPath(new URL("download/releases.json", dir)), JSON.stringify({
        name: config.name,
        latest: release?.available && files.find((f) => `/download/${f.file}` === release.path) || null,
        files,
        withdrawn,
      }, null, 2));
      appendFileSync(fileURLToPath(new URL("_redirects", dir)),
        "\n# Generated from public/appcast.xml at build time.\n" +
        withdrawn.map((f) => `/download/${f} /download/ 302\n`).join("") + formerUrls(dir).join(""));
    },
  },
};

export default defineConfig({
  site,
  trailingSlash: "always",
  build: { format: "directory", inlineStylesheets: "always" },
  compressHTML: true,
  integrations: [
    sitemap({
      filter: (page) => !/\/404\/?$/.test(page),
      i18n: { defaultLocale: "en", locales },
    }),
    latestRedirects,
  ],
});
