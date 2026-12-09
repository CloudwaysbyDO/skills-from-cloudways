# Deploying on Cloudways Velocity

Source: Cloudways KB, "How to Launch an Application on Cloudways Velocity".

## What the Agent Does

1. Confirm `npm run build` passes on Node 22 with no errors.
2. Confirm `.env` is in `.gitignore` and no secrets are committed.
3. Push the final code to the branch the user will deploy (default `main`).
4. Hand the user the settings table below, filled in.

## What the User Does in the Cloudways UI

The agent cannot do these steps. Connecting GitHub needs an OAuth sign in by the user.

1. Cloudways Platform, Velocity, Get Started (or Applications, Add Application).
2. Choose a plan. Each plan has an application limit and fixed resources.
3. Enter server name and region, then Continue.
4. Select Git provider GitHub and click Connect.
5. Sign in to GitHub and install **Cloudways Deploy**. Choose **Only select repositories** and pick the migration repo.
6. Select the repository, then Continue.
7. Review build settings (table below).
8. Add environment variables if any. Mark secrets as Sensitive. Sensitive values cannot be viewed after saving.
9. Skip the custom domain for now and use the temporary domain for testing.
10. Pick the location and click Deploy Now. Wait for "Setting up your Velocity Server" and "Building your application" to finish.

## Settings to Hand the User

| Setting | Value |
|---|---|
| Plan | Starter for small sites, Professional or higher for large media heavy sites |
| Region | Closest to most visitors |
| Repository | `<owner>/<repo>` |
| Branch | `main` |
| Framework Preset | Astro |
| Node version | Node 22 LTS |
| Root Directory | `/` |
| Build command | `npm run build` (keep the preset default unless it differs) |
| Output directory | `dist` (keep the preset default unless it differs) |
| Environment variables | None needed for a static build, unless analytics or forms need keys |

## Plan Reference (from the KB)

| Plan | Price | Apps | vCPU | RAM | CDN bandwidth |
|---|---|---|---|---|---|
| Starter | $20/mo | 5 | 2 | 2 GB | 250 GB |
| Professional | $30/mo | 8 | 2 | 4 GB | 400 GB |
| Growth | $50/mo | 14 | 4 | 8 GB | 700 GB |
| Scale | $100/mo | 30 | 8 | 16 GB | 1200 GB |

Extra charges per the KB are $0.033 per GB for offsite backups and $0.02 per GB for CDN bandwidth over the plan allowance. Prices may change, so check the Cloudways platform before quoting.

## Deploying Through the Cloudways MCP (no UI needed)

When the account's GitHub connection is active (`velocity_tools` > `velocity_vcs_connections_get`), the agent can do the whole launch itself after the user approves the paid plan:

1. Push the repo, then confirm Velocity can see it: `velocity_vcs_namespaces_list` (refresh) > `velocity_vcs_repos_list` with that namespace_id.
2. `velocity_vcs_repo_inspect` should detect `astro-csr` (catalog_id 6), npm and `dist`.
3. `velocity_plan_activate` with plan_id, cloud `do`, region, repo, branch, platform `github`, namespace_id, framework_id 6, node_runtime_version_id (the id, not "22"), app_mode `csr`, build_config, server_label, app_label and **`server_storage` (required, otherwise 422)**. Poll both returned operations (`add_server` and `node_build`), which take about 6 minutes.
4. `velocity_app_overview_get` returns the temporary domain (`nodejs-<server>-<app>.cloudwaysnodeapps.com`). Auto-deploy on push is on by default (trigger `webhook` in `velocity_deployment_history_list`).

Velocity behaviours to plan for:
- **Env vars don't reach the build.** `SITE_URL` set with `velocity_env_vars_upsert` was ignored by `astro build`. Put the site URL default in the project's `astro.config.mjs` (the temporary domain until cutover), then change it and push at cutover.
- **Unknown URLs get `index.html` with HTTP 200** (SPA fallback in CSR mode). `dist/404.html` isn't used. Mitigation: a small script on the home page swaps in `/404.html` (noindex) when the path isn't `/`. The status code stays 200, so tell the user.
- **Web rules work for Velocity apps** (`apps` > `app_web_rules_update`, which replaces the whole list per type). `/feed/` > `/feed.xml` as `internal` and `/feed` > `/feed/` as `permanent` fixed the RSS URL.
- **Static assets (css, images, txt) are edge-cached for a year** on the temporary domain, and `cloudflare_purge_domain` refuses because no CDN domain exists yet. HTML, xml and the feed are not cached. Give changed CSS a new filename instead of editing it in place.
- `app_purge_cache` and some overview calls can return "access token is invalid" while other calls work. Retry with a different read call before assuming the token is dead.

## Deploy-retry loop (mandatory, automatic)

After `velocity_plan_activate` (or `velocity_app_create`), never assume the first build worked. Loop
without asking, at most **3 automatic attempts**. Never retry endlessly:

1. Poll `operation_status` of the `add_server` operation until `is_completed: 1`. Do not push or redeploy
   before that: builds started during provisioning get `cancelled` or `failed` with no build log.
2. Read `velocity_deployment_history_list`. Wait while the latest deployment is `pending`.
3. `success`: check the temporary domain (`/` and one inner page return 200 with their own titles). Done.
4. `failed` or `cancelled`: find the cause.
   - No `build_log` and `started_at: null`: the server was not ready (infrastructure). No repo change needed.
   - Build log present: read it (`velocity_deployment_get` gives a signed log URL). Fix the repo (dependency,
     Node version, build error), reproduce with `npm run build` locally, commit and push.
5. Redeploy: `velocity_build_config_get`, then `velocity_build_config_update` with that build config,
   `deploy: true`. Poll the returned operation id. Go to 2.

Record every attempt in a table and include it in the final report and in `migration/COMPARISON.md`:

| # | Deployment id | Trigger | Commit | Result | Cause | Fix |
|---|---|---|---|---|---|---|
| 1 | `<id>` | build (plan activation) | `<sha1>` | cancelled | server still provisioning | waited for add_server |
| 2 | `<id>` | webhook (push) | `<sha2>` | failed, no log | pushed while add_server was running | none needed in repo |
| 3 | `<id>` | rebuild | `<sha2>` | success (66 s) | | |

(Example from a real run.)

If attempt 3 fails: stop. Ask with `clarify` in the prompt box (wait the full 5 minutes, never re-ask on
timeout) for approval to make **2 more attempts**, showing the attempts table and the last failure cause.
Yes: retry up to 2 more times. No or timeout: stop. After attempt 5 (the hard cap), stop and report the
table and the last build log. Never go beyond 5, and never create a second paid server as a retry.

## After Deploy

- Run the Verification list in `SKILL.md` against the temporary domain. Crawl every old URL and compare titles, not only status codes: Velocity answers unknown paths with the home page and HTTP 200.
- Confirm auto-deploy works: push a commit and check that `velocity_deployment_history_list` shows a `webhook` deployment of that SHA with status `success`.
- Custom domain is added later from the application overview. DNS points to the Cloudways Cloudflare zone with an A or CNAME record as shown in the UI. At cutover, change the site URL in `astro.config.mjs`, push, and recheck canonical, sitemap, RSS and `robots.txt`.
