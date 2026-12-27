# NeatShot Share Worker (`cloud/share`)

Cloudflare Worker + R2 + D1 service behind NeatShot's Copy Link feature. Self-builds of NeatShot keep link sharing off until you deploy your own Worker and pass its origin via `ENSHOT_SHARE_SERVER`.

## Prerequisites

- Node.js 22+ and `npm`
- A Cloudflare account with Workers, R2, and D1 enabled
- A custom domain managed by Cloudflare DNS (for example `share.example.com`)

## Configure `wrangler.toml` for Your Own Instance

Update `cloud/share/wrangler.toml` so it points at your own Cloudflare resources instead of the official `share.neatshot.app` deployment:

- `routes`: replace `share.neatshot.app` with your own custom domain (e.g. `share.example.com`).
- `[[r2_buckets]]` `bucket_name`: pick your own R2 bucket name (e.g. `neatshot-share`).
- `[[d1_databases]]` `database_name` and `database_id`: replace with the D1 database you create below.

## First Deploy

Run from `cloud/share/`:

```zsh
npm ci
npx wrangler login

# 1. Create the R2 bucket and add a 2-day backstop lifecycle rule (1-day links + abort stale multipart uploads)
npx wrangler r2 bucket create <your-bucket-name>
npx wrangler r2 bucket lifecycle add <your-bucket-name> backstop --expire-days 2 --abort-multipart-days 1 -y

# 2. Create the D1 database, paste the printed database_id into wrangler.toml, then apply migrations
npx wrangler d1 create <your-db-name> --location apac
npx wrangler d1 migrations apply <your-db-name> --remote

# 3. Deploy the Worker (also configures the custom domain route and TLS certificate)
npx wrangler deploy

# 4. Set required secrets (uploads and reports answer 503 until HASH_SALT is set)
openssl rand -base64 32 | npx wrangler secret put HASH_SALT

# 5. Optional: enable moderation endpoints (stay off without ADMIN_TOKEN). The token is kept in your Keychain, since Cloudflare never shows it again
security add-generic-password -a neatshot-share -s neatshot-share-admin -w "$(openssl rand -hex 24)"
security find-generic-password -s neatshot-share-admin -w | npx wrangler secret put ADMIN_TOKEN
```

For later deploys, apply any new migrations first, then redeploy:

```zsh
npx wrangler d1 migrations apply <your-db-name> --remote
npx wrangler deploy
```

## Point a NeatShot Build at Your Worker

Pass your Worker's `https://` origin (scheme and host only — no trailing slash, path, query, or credentials) via `ENSHOT_SHARE_SERVER`:

```zsh
ENSHOT_SHARE_SERVER=https://share.example.com ENSHOT_SIGNING_IDENTITY=- ./build.sh
# or for a local Debug build:
ENSHOT_SHARE_SERVER=https://share.example.com ENSHOT_SIGNING_IDENTITY=- zsh scripts/build-debug.sh
```

## Local Tests

Runs the Worker test suite locally inside Cloudflare's `workerd` runtime without deploying or contacting Cloudflare:

```zsh
npm ci && npm test
```
