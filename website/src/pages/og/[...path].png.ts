import type { APIRoute } from "astro";
import { LOCALES, PAGES } from "../../lib/site.mjs";
import { pageMeta } from "../../lib/pages.mjs";
import { pageOg, homeOg } from "../../lib/og.mjs";

export function getStaticPaths() {
  return LOCALES.flatMap(({ code }) => PAGES.map((p) => ({ params: { path: `${code}/${p.key}` }, props: { locale: code, key: p.key } })));
}

export const GET: APIRoute = async ({ props, site }) => {
  const { og } = pageMeta(props.locale, props.key);
  const host = new URL(site!).host;
  const png = props.key === "home"
    ? await homeOg({ locale: props.locale, title: og.title, badge: og.eyebrow, host })
    : await pageOg({ locale: props.locale, ...og, host });
  return new Response(png, { headers: { "content-type": "image/png" } });
};
