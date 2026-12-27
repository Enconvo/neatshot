import type { APIRoute } from "astro";
import { llmsFullTxt } from "../lib/markdown.mjs";

export const GET: APIRoute = ({ site }) => new Response(llmsFullTxt(site), { headers: { "content-type": "text/plain; charset=utf-8" } });
