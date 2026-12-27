// The product's identity, in one place. Renaming the product = edit this file and SOURCE_NAME below, rebuild,
// and review the translations (src/i18n/*.mjs spell the name out as SOURCE_NAME; it is replaced with `name`
// when loaded, so check grammar that depends on the name, e.g. Korean particles after it).
// Plain Node (no Vite features): astro.config.mjs and scripts import this too.
export default {
  // Product name as written in copy, titles, JSON-LD, OG cards, llms.txt and the DMG file name.
  name: "NeatShot",
  // Lowercase form used in site URLs (/compare/<slug>-vs-…/) and asset file names.
  slug: "neatshot",
  // Legal entity shown as the publisher (the Developer ID team).
  publisher: "THE GREAT LIONHEART PTE. LTD.",
  // Public origin; SITE_URL overrides it at build time.
  site: process.env.SITE_URL || "https://neatshot.app",
};

// The name the source strings are written with; i18n loading replaces it with `name`.
// The app's enshot:// URL scheme and .enshot project files are written literally in the copy: they belong to the
// app (Resources/Info.plist, CaptureStore.swift), so change them there first.
export const SOURCE_NAME = "NeatShot";
// Names the site was published under before; their URLs redirect to the current ones.
export const FORMER_SLUGS = ["enshot"];
