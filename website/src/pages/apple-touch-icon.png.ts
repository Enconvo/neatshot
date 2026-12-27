import type { APIRoute } from "astro";
import { iconPng } from "../lib/icons.mjs";

export const GET: APIRoute = async () => new Response(await iconPng(180, { square: true }), { headers: { "content-type": "image/png" } });
