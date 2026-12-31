// Structured data shared by several pages.
import { localeBy, href, FEATURE_SLUGS, SITE_NAME, ICON_1024, REPO_URL } from "./site.mjs";
import { latest } from "./appcast.mjs";

export function appLd(locale, site, screenshots = []) {
  const s = localeBy[locale].strings;
  const abs = (p) => new URL(p, site).href;
  const release = latest();
  return {
    "@type": "SoftwareApplication",
    "@id": abs("/#app"),
    name: SITE_NAME,
    description: s.meta.siteDescription,
    url: abs(href(locale)),
    sameAs: [REPO_URL],
    image: abs(ICON_1024),
    applicationCategory: "UtilitiesApplication",
    applicationSubCategory: "Screenshot and screen recording",
    operatingSystem: "macOS 14.0 or later",
    processorRequirements: "Apple silicon or Intel (Universal)",
    isAccessibleForFree: true,
    inLanguage: ["en", "zh-Hans", "zh-Hant", "ja"],
    featureList: FEATURE_SLUGS.map((slug) => s.features[slug].name),
    ...(release ? { softwareVersion: release.version, datePublished: release.date.slice(0, 10) } : {}),
    ...(release?.available ? { downloadUrl: abs(release.path), fileSize: `${Math.round(release.length / 1024 / 1024)} MB` } : {}),
    releaseNotes: abs(href(locale, "changelog")),
    screenshot: screenshots,
    offers: { "@type": "Offer", price: "0", priceCurrency: "USD", availability: "https://schema.org/InStock", url: abs(href(locale, "download")) },
    publisher: { "@id": abs("/#org") },
  };
}

export const faqLd = (items) => ({
  "@type": "FAQPage",
  mainEntity: items.map((f) => ({ "@type": "Question", name: f.q, acceptedAnswer: { "@type": "Answer", text: f.a } })),
});

export const howToLd = (name, steps, image) => ({
  "@type": "HowTo",
  name,
  ...(image ? { image } : {}),
  step: steps.map((text, i) => ({ "@type": "HowToStep", position: i + 1, text })),
});
