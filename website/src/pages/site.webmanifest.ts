import type { APIRoute } from "astro";
import { SITE_NAME, localeBy } from "../lib/site.mjs";

export const GET: APIRoute = () => new Response(JSON.stringify({
  name: SITE_NAME,
  short_name: SITE_NAME,
  description: localeBy.en.strings.ui.footer.tagline,
  start_url: "/",
  display: "browser",
  background_color: "#050507",
  theme_color: "#050507",
  icons: [
    { src: "/icon-192.png", sizes: "192x192", type: "image/png" },
    { src: "/icon-512.png", sizes: "512x512", type: "image/png" },
  ],
}, null, 2), { headers: { "content-type": "application/manifest+json" } });
