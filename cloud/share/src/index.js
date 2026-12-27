// NeatShot Cloud share links: the app's Share action uploads a screenshot or a recording here and copies the link.
// Uploads are anonymous (a random install ID, kept only as a keyed hash, sets the limits), links can't be guessed,
// expire after 1 day and are then deleted, or sooner with the share's token. Nothing about the people
// who open a link is recorded. See api.js for the app's API and viewer.js for the pages.
import { handleAPI } from "./api.js";
import { cleanUp } from "./store.js";
import { failure } from "./util.js";
import { handlePage } from "./viewer.js";

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    try {
      if (url.pathname.startsWith("/api/v1/")) return await handleAPI(request, env, url);
      return await handlePage(request, env, url);
    } catch (error) {
      console.error("request failed:", error?.message ?? error);
      if (url.pathname.startsWith("/api/")) return failure(500, "server_error", "Something went wrong. Try again.");
      return new Response("Something went wrong. Try again.", { status: 500, headers: { "Content-Type": "text/plain; charset=utf-8" } });
    }
  },

  // Every 10 minutes: expired links and abandoned uploads are deleted, with the counters and reports nothing needs any more.
  async scheduled(controller, env, ctx) {
    ctx.waitUntil(cleanUp(env));
  },
};
