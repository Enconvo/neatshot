import { cloudflareTest } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

// The tests run in workerd (Miniflare) with a local Durable Object; Soniox is mocked, and nothing reaches Cloudflare.
export default defineConfig({
  plugins: [
    cloudflareTest({
      main: "./src/index.js",
      wrangler: { configPath: "./wrangler.toml" },
      miniflare: {
        bindings: {
          HASH_SALT: "test-salt-that-is-long-enough",
          SONIOX_API_KEY: "test-soniox-secret-0123456789",
        },
      },
    }),
  ],
});
