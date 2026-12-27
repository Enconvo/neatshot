// NeatShot spoken labels: after a shape is drawn, the app listens and turns what is said into a label beside it. The
// app streams the microphone straight to Soniox with a short-lived key from here (api.js); audio and words never pass
// through this Worker. Requests are anonymous: a random install ID and the network, kept only as keyed hashes, set
// the limits (limits.js). Nothing is logged about who asked.
import { handleAPI } from "./api.js";
import { failure } from "./util.js";

export { KeyLimits } from "./limits.js";

export default {
  async fetch(request, env) {
    try {
      return await handleAPI(request, env, new URL(request.url));
    } catch (error) {
      console.error("request failed:", error?.message ?? error);
      return failure(500, "server_error", "Something went wrong. Try again.");
    }
  },
};
