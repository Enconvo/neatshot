import { cloudflareTest, readD1Migrations } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

// The tests run in workerd (Miniflare) with a local R2 bucket and D1 database; nothing reaches Cloudflare.
export default defineConfig(async () => ({
  plugins: [
    cloudflareTest({
      main: "./src/index.js",
      wrangler: { configPath: "./wrangler.toml" },
      miniflare: {
        bindings: {
          TEST_MIGRATIONS: await readD1Migrations("./migrations"),
          HASH_SALT: "test-salt-that-is-long-enough",
          ADMIN_TOKEN: "test-admin-token-0123456789",
        },
      },
    }),
  ],
  test: { setupFiles: ["./test/setup.js"] },
}));
