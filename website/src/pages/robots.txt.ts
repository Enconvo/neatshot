import type { APIRoute } from "astro";

// Search engines and AI assistants are welcome: the product facts are meant to be quoted.
const AI_BOTS = [
  "GPTBot", "OAI-SearchBot", "ChatGPT-User", "ClaudeBot", "Claude-SearchBot", "Claude-User", "anthropic-ai",
  "PerplexityBot", "Perplexity-User", "Google-Extended", "Applebot", "Applebot-Extended", "Bingbot",
  "CCBot", "Amazonbot", "meta-externalagent", "DuckAssistBot", "MistralAI-User", "cohere-ai", "Bytespider", "YandexBot", "Baiduspider",
];

export const GET: APIRoute = ({ site }) => {
  const lines = ["User-agent: *", "Allow: /", "Disallow: /download/*.dmg", ""];
  for (const bot of AI_BOTS) lines.push(`User-agent: ${bot}`, "Allow: /", "Disallow: /download/*.dmg", "");
  lines.push(`Sitemap: ${new URL("/sitemap-index.xml", site).href}`, "");
  return new Response(lines.join("\n"), { headers: { "content-type": "text/plain; charset=utf-8" } });
};
