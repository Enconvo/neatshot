// Title, description, OG card text and breadcrumb trail for every page key in every locale.
import { localeBy, href, pageBy } from "./site.mjs";

export function pageMeta(locale, key) {
  const s = localeBy[locale].strings;
  const page = pageBy[key];
  const home = { name: s.ui.home, url: href(locale) };
  if (key === "home") return { title: s.home.title, description: s.home.description, og: { eyebrow: s.home.badge, title: s.home.h1, sub: s.ui.requirements }, crumbs: [] };
  if (key === "features") return { title: s.featuresIndex.title, description: s.featuresIndex.description, og: { eyebrow: s.ui.nav.features, title: s.featuresIndex.h1, sub: s.featuresIndex.sub }, crumbs: [home, { name: s.ui.nav.features, url: href(locale, key) }] };
  if (key.startsWith("features/")) {
    const f = s.features[page.slug];
    return { title: f.title, description: f.description, og: { eyebrow: f.name, title: f.h1, sub: f.short }, crumbs: [home, { name: s.ui.nav.features, url: href(locale, "features") }, { name: f.name, url: href(locale, key) }] };
  }
  if (key === "compare") return { title: s.compareIndex.title, description: s.compareIndex.description, og: { eyebrow: s.ui.nav.compare, title: s.compareIndex.h1, sub: s.compareIndex.sub }, crumbs: [home, { name: s.ui.nav.compare, url: href(locale, key) }] };
  if (key.startsWith("compare/")) {
    const c = s.compare.items[page.slug];
    return { title: c.title, description: c.description, og: { eyebrow: s.ui.nav.compare, title: c.h1, sub: c.description }, crumbs: [home, { name: s.ui.nav.compare, url: href(locale, "compare") }, { name: c.h1, url: href(locale, key) }] };
  }
  const simple = { download: [s.download, s.ui.nav.download], changelog: [s.changelog, s.ui.nav.changelog], privacy: [s.privacy, s.ui.footer.privacy], press: [s.press, s.ui.footer.press] }[key];
  const [p, label] = simple;
  return { title: p.title, description: p.description, og: { eyebrow: label, title: p.h1, sub: p.sub || p.summary || p.description }, crumbs: [home, { name: label, url: href(locale, key) }] };
}
