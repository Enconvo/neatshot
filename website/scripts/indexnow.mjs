// Tells Bing, Yandex, Seznam and other IndexNow engines about every URL in the built sitemap.
// Run after a deploy to the production domain: SITE_URL=https://example.com npm run indexnow
import { readFileSync, readdirSync } from "node:fs";
import config from "../src/site.config.mjs";

const KEY = "86b3dfded32d155e0625ab19472da4ea";
const HOST = new URL(config.site).host;

const urls = readdirSync("dist")
  .filter((f) => /^sitemap-\d+\.xml$/.test(f))
  .flatMap((f) => [...readFileSync(`dist/${f}`, "utf8").matchAll(/<loc>([^<]+)<\/loc>/g)].map((m) => m[1]));
if (!urls.length) throw new Error("No URLs found. Run npm run build first.");

const res = await fetch("https://api.indexnow.org/indexnow", {
  method: "POST",
  headers: { "content-type": "application/json; charset=utf-8" },
  body: JSON.stringify({ host: HOST, key: KEY, keyLocation: `https://${HOST}/${KEY}.txt`, urlList: urls }),
});
console.log(`IndexNow: ${res.status} ${res.statusText} for ${urls.length} URLs`);
if (!res.ok && res.status !== 202) process.exit(1);
