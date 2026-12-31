// Site-wide constants, locales, routes and the language-neutral data behind the pages.
import en from "../i18n/en.mjs";
import zhHans from "../i18n/zh-hans.mjs";
import zhHant from "../i18n/zh-hant.mjs";
import ja from "../i18n/ja.mjs";
import ko from "../i18n/ko.mjs";
import es from "../i18n/es.mjs";
import fr from "../i18n/fr.mjs";
import de from "../i18n/de.mjs";
import ptBr from "../i18n/pt-br.mjs";
import ru from "../i18n/ru.mjs";
import config, { SOURCE_NAME } from "../site.config.mjs";

export const SITE_NAME = config.name;
export const SLUG = config.slug;
export const PUBLISHER = config.publisher;
// The organization behind the site: the publisher, at this site's own address.
export const ORG = { name: PUBLISHER, url: `${config.site}/` };
// The NeatShot Discord server's permanent invite: questions, bug reports and feature requests.
export const DISCORD_URL = "https://discord.gg/7dHQNgUmgc";
// The public source, under the MIT license.
export const REPO_URL = "https://github.com/Enconvo/neatshot";
export const ICON_1024 = `/media/${SLUG}-icon-1024.png`;

// Strings are written with the source name; swap in the configured one.
const rename = (v) =>
  typeof v === "string" ? v.replaceAll(SOURCE_NAME, SITE_NAME)
  : Array.isArray(v) ? v.map(rename)
  : v && typeof v === "object" ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, rename(x)]))
  : v;

// The day the comparison facts were last checked against each vendor's own site; COMPARE_CHECKED_FOR overrides it per page.
export const COMPARE_CHECKED = "2026-10-23";
export const COMPARE_CHECKED_FOR = { "cleanshot-x": "2026-10-26", "screen-studio": "2026-10-26" };
export const compareChecked = (slug) => COMPARE_CHECKED_FOR[slug] ?? COMPARE_CHECKED;
export const PRIVACY_UPDATED = "2026-12-31";

// `code` is the URL prefix; `hreflang` doubles as the html lang attribute.
export const LOCALES = [
  { code: "en", hreflang: "en", og: "en_US", name: "English", strings: rename(en) },
  { code: "zh-hans", hreflang: "zh-Hans", og: "zh_CN", name: "简体中文", strings: rename(zhHans) },
  { code: "zh-hant", hreflang: "zh-Hant", og: "zh_TW", name: "繁體中文", strings: rename(zhHant) },
  { code: "ja", hreflang: "ja", og: "ja_JP", name: "日本語", strings: rename(ja) },
  { code: "ko", hreflang: "ko", og: "ko_KR", name: "한국어", strings: rename(ko) },
  { code: "es", hreflang: "es", og: "es_ES", name: "Español", strings: rename(es) },
  { code: "fr", hreflang: "fr", og: "fr_FR", name: "Français", strings: rename(fr) },
  { code: "de", hreflang: "de", og: "de_DE", name: "Deutsch", strings: rename(de) },
  { code: "pt-br", hreflang: "pt-BR", og: "pt_BR", name: "Português (Brasil)", strings: rename(ptBr) },
  { code: "ru", hreflang: "ru", og: "ru_RU", name: "Русский", strings: rename(ru) },
];
export const DEFAULT_LOCALE = "en";
export const localeBy = Object.fromEntries(LOCALES.map((l) => [l.code, l]));

export const FEATURE_SLUGS = ["screenshot-annotate", "scrolling-capture", "ocr-text-recognition", "screen-recording-gif", "step-by-step-guides", "pins-pixel-inspector", "iphone-android-capture", "mcp-server-cli"];
export const COMPARE_SLUGS = ["cleanshot-x", "screen-studio", "shottr", "snipaste", "macos-screenshot"];

// Every page that exists in every locale, by key. The key doubles as the OG image path.
export const PAGES = [
  { key: "home", path: "" },
  { key: "features", path: "features/" },
  ...FEATURE_SLUGS.map((slug) => ({ key: `features/${slug}`, path: `features/${slug}/`, slug })),
  { key: "download", path: "download/" },
  { key: "changelog", path: "changelog/" },
  { key: "privacy", path: "privacy/" },
  { key: "press", path: "press/" },
  { key: "compare", path: "compare/" },
  ...COMPARE_SLUGS.map((slug) => ({ key: `compare/${slug}`, path: `compare/${SLUG}-vs-${slug}/`, slug })),
];
export const pageBy = Object.fromEntries(PAGES.map((p) => [p.key, p]));

export const href = (locale, key = "home") => {
  const path = pageBy[key]?.path ?? key;
  return locale === DEFAULT_LOCALE ? `/${path}` : `/${locale}/${path}`;
};
export const ogPath = (locale, key) => `/og/${locale}/${key}.png`;

// "{name} is {n}" templating; unknown keys are left as written.
export const fmt = (s, vars = {}) => String(s).replace(/\{(\w+)\}/g, (m, k) => (k in vars ? String(vars[k]) : m));

export const formatDate = (iso, hreflang) =>
  new Intl.DateTimeFormat(hreflang, { year: "numeric", month: "long", day: "numeric", timeZone: "UTC" }).format(new Date(iso));

export const formatBytes = (n, hreflang) => {
  if (!n) return "";
  const mb = n / 1024 / 1024;
  return `${new Intl.NumberFormat(hreflang, { maximumFractionDigits: 1 }).format(mb)} MB`;
};

// Default global shortcuts (Sources/HotKeyManager.swift).
export const SHORTCUTS = [
  ["captureArea", "⌥Z"],
  ["captureWindow", "⌥⇧Z"],
  ["captureFullscreen", "⌥⌘Z"],
  ["captureScrolling", "⌃⌥S"],
  ["captureText", "⌃⌥T"],
  ["recordScreen", "⌃⌥M"],
  ["recordSteps", "⌃⌥R"],
  ["pickColor", "⌃⌥C"],
  ["pinClipboard", "⌃⌥V"],
  ["phoneCapture", "⌃⌥P"],
];

export const FEATURE_SHORTCUT = {
  "screenshot-annotate": "⌥Z",
  "scrolling-capture": "⌃⌥S",
  "ocr-text-recognition": "⌃⌥T",
  "screen-recording-gif": "⌃⌥M",
  "step-by-step-guides": "⌃⌥R",
  "pins-pixel-inspector": "⌃⌥V",
  "iphone-android-capture": "⌃⌥P",
};
// Shown instead of a shortcut on features that have none.
export const FEATURE_TAG = { "mcp-server-cli": "MCP · CLI" };

// Comparison table. v: yes | no | partial | unclear | notListed; n: key in compare.values; t: literal text.
const Y = { v: "yes" }, N = { v: "no" }, P = { v: "partial" }, U = { v: "unclear" }, NL = { v: "notListed" };
const n = (v, key) => ({ v, n: key });
const t = (text) => ({ v: "text", t: text });
export const COMPARE_ROWS = ["price", "account", "platforms", "areaWindow", "scrolling", "annotate", "stepNumbers", "beautify", "quickOverlay", "history", "pins", "ocr", "qr", "colorPicker", "ruler", "video", "gif", "mic", "systemAudio", "camera", "clicksKeys", "guides", "cloud", "minOS"];
// A page's table in groups of rows; a group's title is a key in compare.groups. Pages not listed get COMPARE_ROWS.
// NeatShot's editor rows (zooms to exportFormats) describe the editor in 1.2 (Sources/VideoEditor*.swift, Sources/VideoScene.swift).
const EDITING_ROWS = ["zooms", "pointer", "videoLook", "aspects", "cutsTrim", "speedUp", "motionBlur"];
export const COMPARE_TABLES = {
  "cleanshot-x": [
    { rows: ["price", "account", "platforms", "minOS", "cloud"] },
    { title: "screenshots", rows: ["areaWindow", "scrolling", "annotate", "stepNumbers", "beautify", "quickOverlay", "history", "pins", "ocr", "qr", "colorPicker", "ruler", "guides"] },
    { title: "recording", rows: ["video", "gif", "mic", "systemAudio", "camera", "clicksKeys"] },
    { title: "editing", rows: [...EDITING_ROWS, "captions", "exportFormats"] },
  ],
  "screen-studio": [
    { rows: ["price", "platforms", "minOS", "screenshots"] },
    { title: "recording", rows: ["camera", "mic", "systemAudio", "clicksKeys", "phones"] },
    { title: "editing", rows: [...EDITING_ROWS, "cameraLayouts", "captions"] },
    { title: "sharing", rows: ["exportFormats", "cloud"] },
  ],
};
export const compareTable = (slug) => COMPARE_TABLES[slug] ?? [{ rows: COMPARE_ROWS }];
const EDITOR = { zooms: n("yes", "zoomClicks"), pointer: n("yes", "enshotPointer"), videoLook: n("yes", "enshotLook"), aspects: n("text", "enshotAspects"), cutsTrim: Y, speedUp: n("yes", "enshotSpeed"), motionBlur: n("yes", "adjustable"), cameraLayouts: n("yes", "cameraAfter"), captions: N, exportFormats: n("text", "enshotExport"), phones: n("yes", "enshotPhones"), screenshots: Y };
export const COMPARE = {
  enshot: { price: n("text", "free"), account: N, platforms: n("text", "enshotPlatforms"), areaWindow: Y, scrolling: Y, annotate: Y, stepNumbers: Y, beautify: Y, quickOverlay: Y, history: Y, pins: Y, ocr: Y, qr: Y, colorPicker: Y, ruler: Y, video: Y, gif: Y, mic: Y, systemAudio: Y, camera: Y, clicksKeys: Y, guides: Y, cloud: n("yes", "enshotLinks"), minOS: t("14"), ...EDITOR },
  "cleanshot-x": { price: n("text", "cleanshotPrice"), account: N, platforms: n("text", "macOnly"), areaWindow: Y, scrolling: Y, annotate: Y, stepNumbers: Y, beautify: Y, quickOverlay: Y, history: Y, pins: Y, ocr: Y, qr: Y, colorPicker: Y, ruler: NL, video: Y, gif: Y, mic: Y, systemAudio: Y, camera: Y, clicksKeys: Y, guides: NL, cloud: n("yes", "optional"), minOS: t("13"),
    zooms: n("yes", "smartZooms"), pointer: n("yes", "cleanshotPointer"), videoLook: Y, aspects: n("text", "cleanshotAspects"), cutsTrim: n("partial", "trimListed"), speedUp: NL, motionBlur: n("yes", "adjustable"), captions: n("partial", "cloudTranscripts"), exportFormats: n("text", "cleanshotExport") },
  "screen-studio": { price: n("text", "screenStudioPrice"), platforms: n("text", "macOnly"), minOS: t("13.1"), screenshots: NL, camera: Y, mic: Y, systemAudio: Y, clicksKeys: Y, phones: n("yes", "iosFramed"),
    zooms: n("yes", "zoomClicks"), pointer: n("yes", "screenStudioPointer"), videoLook: n("yes", "imageBackgrounds"), aspects: n("text", "screenStudioAspects"), cutsTrim: Y, speedUp: Y, motionBlur: Y, cameraLayouts: n("yes", "cameraLayouts"), captions: n("yes", "localCaptions"), exportFormats: n("text", "screenStudioExport"), cloud: n("yes", "shareLinks") },
  shottr: { price: n("text", "shottrPrice"), account: U, platforms: n("text", "macOnly"), areaWindow: Y, scrolling: Y, annotate: Y, stepNumbers: Y, beautify: Y, quickOverlay: U, history: NL, pins: Y, ocr: Y, qr: Y, colorPicker: Y, ruler: Y, video: NL, gif: n("partial", "twoFrame"), mic: NL, systemAudio: NL, camera: NL, clicksKeys: NL, guides: NL, cloud: n("partial", "ownS3"), minOS: t("10.15") },
  snipaste: { price: n("text", "snipastePrice"), account: U, platforms: n("text", "macWinLinux"), areaWindow: Y, scrolling: NL, annotate: Y, stepNumbers: NL, beautify: NL, quickOverlay: NL, history: U, pins: Y, ocr: NL, qr: NL, colorPicker: Y, ruler: NL, video: NL, gif: NL, mic: NL, systemAudio: NL, camera: NL, clicksKeys: NL, guides: NL, cloud: NL, minOS: U },
  "macos-screenshot": { price: n("text", "builtIn"), account: N, platforms: n("text", "macOnly"), areaWindow: Y, scrolling: NL, annotate: P, stepNumbers: NL, beautify: NL, quickOverlay: P, history: N, pins: NL, ocr: U, qr: NL, colorPicker: NL, ruler: NL, video: Y, gif: NL, mic: Y, systemAudio: n("partial", "macos27"), camera: NL, clicksKeys: n("partial", "clicksOnly"), guides: NL, cloud: N, minOS: t("—") },
};
export const COMPARE_SOURCES = {
  "cleanshot-x": ["https://cleanshot.com/features", "https://cleanshot.com/pricing", "https://cleanshot.com/changelog"],
  "screen-studio": ["https://screen.studio/", "https://screen.studio/guide/system-requirements", "https://screen.studio/guide/aspect-ratio", "https://screen.studio/guide/captions", "https://screen.studio/guide/shareable-links", "https://screen.studio/guide/recording-iphone-ipad"],
  shottr: ["https://shottr.cc/"],
  snipaste: ["https://www.snipaste.com/"],
  "macos-screenshot": ["https://support.apple.com/en-us/102646", "https://support.apple.com/en-us/102618"],
};

// Light screenshots under src/assets/shots, named <key>.<locale>.png; English is the fallback.
// They come from marketing/screens/<locale>/light and are offered in the press kit.
const shotFiles = import.meta.glob("../assets/shots/*.png", { eager: true, import: "default" });
export function shot(key, locale) {
  return shotFiles[`../assets/shots/${key}.${locale}.png`] || shotFiles[`../assets/shots/${key}.en.png`];
}

// The site itself shows the dark renders (marketing/screens/<locale>/dark, saved as lossless WebP in
// src/assets/screens/<name>.<locale>.webp). Copy refers to shots by their light key; SCREEN maps it to the dark render.
const screenFiles = import.meta.glob("../assets/screens/*.webp", { eager: true, import: "default" });
export const SCREEN = {
  overlay: "overlay-annotate", select: "overlay-select", beautify: "editor-beautify", scroll: "scroll", ocr: "ocr",
  "video-editor": "video-editor", guide: "tutorial-editor", inspector: "inspector", pins: "pins", history: "history-search",
  "rec-setup": "record-setup", "rec-hud": "record-hud", editor: "editor-annotate", "rec-settings": "settings-recording",
};
// Renders of a single window (transparent around it) rather than a whole desktop; they sit on a wallpaper.
export const WINDOW_SCREENS = new Set(["editor-beautify", "editor-annotate", "ocr", "video-editor", "tutorial-editor", "inspector", "pins", "history-search", "settings-recording"]);
export function screen(key, locale) {
  const name = SCREEN[key] || key;
  return screenFiles[`../assets/screens/${name}.${locale}.webp`] || screenFiles[`../assets/screens/${name}.en.webp`];
}
export const isWindowShot = (key) => WINDOW_SCREENS.has(SCREEN[key] || key);
// Where to look on a small screen, as CSS object-position / transform-origin, and how far to zoom a desktop render.
export const FOCUS = {
  overlay: ["38% 62%", 1.45], select: ["42% 30%", 1.4], "rec-setup": ["40% 92%", 1.5], "rec-hud": ["46% 70%", 1.45], scroll: ["40% 45%", 1.35],
  beautify: ["0 0"], editor: ["0 0"], ocr: ["0 0"], "video-editor": ["0 0"], guide: ["0 0"], inspector: ["0 0"], pins: ["0 0"], history: ["0 0"], "rec-settings": ["0 0"],
};

// Escapes text and sets shortcuts such as ⌃⌥M or ⌘L in <kbd>.
export const kbdify = (text) =>
  String(text).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c])
    .replace(/[⌃⌥⇧⌘]+(?:[A-Z0-9,]|Tab)/g, (k) => `<kbd>${k}</kbd>`);

// kbdify plus **bold** (rendered <b>), for subheads that pick out a few words.
export const rich = (text) => kbdify(text).replace(/\*\*(.+?)\*\*/g, "<b>$1</b>");

// Which screenshot illustrates each feature card.
export const FEATURE_SHOT = {
  "screenshot-annotate": "overlay",
  "scrolling-capture": "scroll",
  "ocr-text-recognition": "ocr",
  "screen-recording-gif": "video-editor",
  "step-by-step-guides": "guide",
  "pins-pixel-inspector": "inspector",
};
