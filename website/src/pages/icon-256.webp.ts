import type { APIRoute } from "astro";
import sharp from "sharp";
import { iconPng } from "../lib/icons.mjs";

// The icon wherever the page shows it (header, hero, CTA, download page at 128 pt): sharp up to 128 pt at 2x,
// and about 5 KB against 36 KB for the 192 px PNG that stays as the favicon and touch icon.
export const GET: APIRoute = async () => new Response(await sharp(await iconPng(256)).webp({ quality: 90 }).toBuffer(), { headers: { "content-type": "image/webp" } });
