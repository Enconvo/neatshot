import type { APIRoute } from "astro";
import { iconPng } from "../../lib/icons.mjs";
import { SLUG } from "../../lib/site.mjs";

// /media/<slug>-icon-1024.png, the press-kit icon.
export const getStaticPaths = () => [{ params: { icon: `${SLUG}-icon-1024` } }];

export const GET: APIRoute = async () => new Response(await iconPng(1024), { headers: { "content-type": "image/png" } });
