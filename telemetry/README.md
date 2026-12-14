# Bridge usage endpoint

A Cloudflare Worker with a D1 database that counts how many copies of Bridge are in use. Bridge sends one ping a day (`Sources/Shared/UsagePing.swift`) with a random install id, its version, the macOS version and the CPU architecture. Nothing else is sent or stored: no IP address, no user agent, nothing about the user's repositories. Pings older than about 13 months are deleted daily.

## Deploy (once)

```sh
cd telemetry
npx wrangler login
npx wrangler d1 create bridge-usage          # put the printed database_id in wrangler.toml
npx wrangler d1 execute bridge-usage --remote --file schema.sql
npx wrangler secret put STATS_TOKEN          # a long random string, e.g. from `openssl rand -hex 32`
npx wrangler deploy                          # prints the URL, https://bridge-usage.<account>.workers.dev
```

Then set the endpoint in `build.sh` (`USAGE_PING_URL`, ending in `/ping`) and release a new version. Copies built without it send nothing.

## Feedback

`POST /feedback` takes what testers send from Send feedback… in either tab's ⋯ menu (`Sources/Bridge/Feedback.swift`): the kind (bug, idea, other), the message, an email only if they gave one, and system details (Bridge and macOS version, Mac model, agent, terminal, number of repositories) only while that switch is on. No IP address or install id is stored; the `FEEDBACK_LIMITER` binding allows five a minute per IP address, counted in memory. Each one is kept in the `feedback` table, then filed as an issue in `FEEDBACK_REPO` (`wrangler.toml`, a private repository) labelled `feedback`, its kind and the version. The app sends to the ping's address with `/feedback` in place of `/ping`, so there's nothing more to set in `build.sh`.

Set up once:

```sh
cd telemetry
npx wrangler d1 execute bridge-usage --remote --file schema.sql   # adds the feedback table
gh repo create OLIKAB/bridge-feedback --private
npx wrangler secret put GITHUB_TOKEN   # fine-grained token for bridge-feedback only, Issues: read and write
npx wrangler deploy
```

Without `GITHUB_TOKEN` feedback is still kept in D1; `/stats` counts it, and what wasn't filed as `notFiled`.

## Read the numbers

```sh
BRIDGE_STATS_TOKEN=… ./scripts/usage-stats.sh
```

The script also reads `BRIDGE_STATS_TOKEN` and `BRIDGE_STATS_URL` from `.env` at the repository root. It shows active installs for the day, week and month, total and new installs, and versions, macOS versions and architectures among the installs active in the last 30 days, with a line per day.
