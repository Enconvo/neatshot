// Plain-text summaries for language models (llms.txt and llms-full.txt), written from the English strings.
import { SITE_NAME, LOCALES, href, FEATURE_SLUGS, COMPARE_SLUGS, COMPARE, SHORTCUTS, DISCORD_URL, REPO_URL, localeBy, fmt, compareTable, compareChecked } from "./site.mjs";
import { releases } from "./appcast.mjs";

const s = localeBy.en.strings;
const url = (site, key) => new URL(href("en", key), site).href;

export function llmsTxt(site) {
  const lines = [
    `# ${SITE_NAME}`,
    "",
    `> ${s.meta.siteDescription}`,
    "",
    `${SITE_NAME} is a free, open-source (MIT) menu-bar app for macOS 14 Sonoma and later (Universal: Apple silicon and Intel), built natively with Swift, AppKit, ScreenCaptureKit and Vision. It has no account. Optional PostHog usage statistics and Sentry crash/error reports are off by default, including after upgrades, with separate switches in Settings › General › Privacy & Diagnostics. These diagnostics exclude captures, recordings, OCR text, file paths and arbitrary error descriptions. It goes online for the Sparkle updater (a daily check of the appcast, and downloading an update when the user installs it; both can be turned off in Settings › General › Updates) and, only when the user chooses Copy Link, to upload that file to NeatShot Cloud (share.neatshot.app) for a link that expires after 1 day. Share… hands the file to the macOS share sheet. Spoken labels (Speak After Each Shape) are off until the user allows the microphone; versions 1.2.0 to 1.2.3 stream what is said from the Mac straight to Soniox with a one-minute key from voice.neatshot.app, sending it the random ID for the Mac; later versions run on-device on macOS 26 with an installed speech model, or stream straight to Soniox if the user enters their own Soniox API key in Settings › Annotation › Spoken Labels (stored in the Keychain), and never contact voice.neatshot.app. NeatShot stores no audio. App languages: English, Simplified Chinese, Traditional Chinese, Japanese. This website is available in English, 简体中文, 繁體中文, 日本語, 한국어, Español, Français, Deutsch, Português (Brasil) and Русский.`,
    "",
    "## Features",
    ...FEATURE_SLUGS.map((slug) => `- [${s.features[slug].name}](${url(site, `features/${slug}`)}): ${s.features[slug].short}`),
    "",
    "## Get it",
    `- [Download](${url(site, "download")}): free DMG, signed and notarized`,
    `- [Changelog](${url(site, "changelog")}): release notes from the Sparkle feed`,
    `- [Update feed](${new URL("/appcast.xml", site).href}): Sparkle appcast (RSS)`,
    "",
    "## Comparisons",
    ...COMPARE_SLUGS.map((slug) => `- [${s.compare.items[slug].h1}](${url(site, `compare/${slug}`)}): ${s.compare.items[slug].lead}`),
    "",
    "## Policies",
    `- [Privacy policy](${url(site, "privacy")}): ${s.privacy.summary}`,
    `- [Press kit](${url(site, "press")}): fact sheet, descriptions, icon and screenshots`,
    `- [Source code](${REPO_URL}): GitHub repository, MIT license`,
    `- [Discord](${DISCORD_URL}): questions, bug reports and feature requests`,
    "",
    "## Optional",
    `- [Full product facts in one file](${new URL("/llms-full.txt", site).href})`,
    ...LOCALES.filter((l) => l.code !== "en").map((l) => `- [${l.name}](${new URL(href(l.code), site).href})`),
    "",
  ];
  return lines.join("\n");
}

const valueText = (x) => {
  const label = x.v === "text" ? "" : s.compare.legend[x.v];
  const note = x.n ? s.compare.values[x.n] : x.t;
  return [label, note].filter(Boolean).join(" — ");
};

export function llmsFullTxt(site) {
  const out = [llmsTxt(site).trimEnd(), "", "---", ""];
  out.push("## Global keyboard shortcuts (defaults, all re-recordable)", ...SHORTCUTS.map(([k, combo]) => `- ${combo}: ${s.shortcuts[k]}`), "");
  for (const slug of FEATURE_SLUGS) {
    const f = s.features[slug];
    out.push(`## ${f.name}`, `URL: ${url(site, `features/${slug}`)}`, "", f.lead, "");
    out.push(...f.bullets.map((b) => `- **${b.t}**: ${b.d}`), "", "How to:", ...f.how.map((h, i) => `${i + 1}. ${h}`), "");
    out.push(...f.faq.flatMap((q) => [`Q: ${q.q}`, `A: ${q.a}`, ""]));
  }
  // The home page's "And plenty more" items that the features index doesn't already list.
  const covered = new Set(["history", "save", "link", "menubar"]);
  const more = s.home.more.items.filter((x) => !covered.has(x.icon));
  out.push("## More features", ...[...s.featuresIndex.extras, ...more].map((x) => `- **${x.t}**: ${x.d}`), "");
  out.push("## System requirements", ...s.download.requirements.map((r) => `- ${r.k}: ${r.v}`), "");
  out.push("## Permissions", ...s.download.permissions.map((r) => `- ${r.k}: ${r.v}`), "");
  out.push("## Privacy", s.privacy.summary, "", ...s.privacy.sections.flatMap((x) => [`### ${x.h}`, fmt(x.p, { appcast: new URL("/appcast.xml", site).href }), ""]));
  out.push("## Frequently asked questions", ...s.home.faq.flatMap((q) => [`Q: ${q.q}`, `A: ${q.a}`, ""]));
  out.push("## Comparisons (competitor facts from vendor websites)", "");
  for (const slug of COMPARE_SLUGS) {
    const c = s.compare.items[slug];
    out.push(`### ${c.h1}`, c.lead, "", `Competitor facts checked ${compareChecked(slug)}.`, "", `| Feature | ${SITE_NAME} | ${c.name} |`, "| --- | --- | --- |");
    for (const group of compareTable(slug)) {
      if (group.title) out.push(`| **${s.compare.groups[group.title]}** | | |`);
      out.push(...group.rows.map((row) => `| ${s.compare.rows[row]} | ${valueText(COMPARE.enshot[row])} | ${valueText(COMPARE[slug][row])} |`));
    }
    out.push("");
  }
  out.push("## Releases");
  for (const r of releases()) {
    const notes = r.notes.replace(/<li>/g, "- ").replace(/<[^>]+>/g, "").replace(/\n\s+/g, "\n").trim();
    out.push(`### ${r.version}${r.date ? ` (${r.date.slice(0, 10)})` : ""}`, notes, "");
  }
  return out.join("\n");
}
