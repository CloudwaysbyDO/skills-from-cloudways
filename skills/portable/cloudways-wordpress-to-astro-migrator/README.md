# cloudways-wordpress-to-astro-migrator

A [Hermes Agent](https://hermes-agent.nousresearch.com/docs) skill that moves a content-focused WordPress
site to [Astro](https://astro.build), pushes the project to GitHub and deploys it on
**Cloudways Velocity**.

The agent exports the content through the WordPress REST API, rebuilds the pages in Astro with the original
URLs, checks the result against the live site, and deploys it. WordPress itself is only ever read, never
changed.

## What it produces

- A static Astro site with every post and page at its original permalink
- Category, tag and author archives, a 404 page, an RSS feed at `/feed/`, a sitemap and `robots.txt`
- Media mirrored from `wp-content/uploads` into `public/wp/`
- SEO fields (title, description, canonical, Open Graph image) from Yoast or Rank Math
- A private GitHub repository, and a Velocity app that redeploys on every push to `main`
- A `migration/` folder with the URL inventory, the diff against the old site, and any warnings
- A deployment report: how many deploy attempts were made and why any earlier ones failed
- `migration/COMPARISON.md`: a comparison sheet of the WordPress original vs the migrated Node.js site (parity per page, features, behaviour differences, known approximations, open items), also shared in the final report

## Requirements

| Need | How the skill checks it |
|---|---|
| WordPress Application Password (Editor or Administrator) | Authenticated `users/me` call. Uses the WordPress MCP connection if one exists |
| Cloudways MCP | Read-only Cloudways calls find the app and list Velocity plans |
| GitHub | `gh` is logged in locally, **and** GitHub is connected in Cloudways for the same owner |
| SFTP (default path) | Always tried first. The credential and any IP allowlist change are created only after you approve each one |
| Node 22 or newer | `node -v` |

Credentials stay in the runtime's own store (Hermes: `~/.hermes/.env`. OpenClaw: `skills.entries.<key>.env` or the process environment) or in the WordPress MCP connection. The skill never asks you to paste a
password or token into chat, and none are stored in the skill.

## Install

Works on **Hermes Agent** and **OpenClaw**. The procedure is the same, see `references/runtime-compat.md` for
the tool and path differences.

Hermes:

```bash
git clone https://github.com/<owner>/cloudways-wordpress-to-astro-migrator ~/.hermes/skills/cloudways-wordpress-to-astro-migrator
```

OpenClaw:

```bash
openclaw skills install git:<owner>/cloudways-wordpress-to-astro-migrator          # this workspace
openclaw skills install git:<owner>/cloudways-wordpress-to-astro-migrator --global # all local agents
```

Then ask your agent something like *"Migrate my WordPress site to Astro and deploy it on Velocity."*

## The steps

| Phase | What happens | You decide |
|---|---|---|
| **0. Access check** | Four connection checks (WordPress, Cloudways MCP, SFTP, GitHub), then a short list of questions. Results are shown as a Ready / Missing table | Approve or skip SFTP creation |
| **1. Inventory** | Counts content, detects custom post types, page builder and shortcodes, saves every sitemap URL to `migration/old-urls.txt` | Go ahead |
| **2. Scaffold** | New Astro project, content collections, private GitHub repo | Repo owner and name |
| **3. Export** | `scripts/wp-export.mjs` converts posts and pages to Markdown with frontmatter and downloads referenced media | — |
| **4. Design** | Rebuilds the layout. For sites made with the Cloudways AI builder, captures the rendered pages and turns them into templates (`scripts/build-templates.py`) | Sign off on screenshots |
| **5. SEO and URLs** | Carries over meta tags, diffs old URLs against the build (target: zero missing), keeps the feed at `/feed/` | — |
| **6. Deploy** | Creates the Velocity server and app through the Cloudways MCP (or adds it to an existing Velocity server with free slots), retries failed deployments automatically, sets redirect rules, tests the temporary domain | **Approve the paid plan**, price, region and server name |
| **7. Cutover** | You add the custom domain and update DNS. WordPress stays up as a rollback for 30 days | DNS |

Two actions always wait for an explicit yes, even if you asked for the whole migration at once: creating
SFTP credentials and starting a paid Velocity plan.

## How the migration works

1. **Content export.** The exporter pages through the REST API (read only, GET requests). It converts HTML
   to Markdown with Turndown and writes frontmatter: title, slug, original permalink, dates, author,
   categories, tags, excerpt, featured image, status and SEO fields. Unknown shortcodes are kept as HTML
   comments and listed in `migration/shortcodes-todo.md`. Only media that the content actually uses is
   downloaded.
2. **Routes.** Each entry stores its original permalink, and Astro builds pages from it. URLs stay
   identical whatever permalink structure WordPress used. `trailingSlash: 'always'` matches WordPress.
3. **Design.** Normal themes are rebuilt as Astro layouts. Cloudways AI builder (WVC) sites are captured in a
   browser after their React widgets load, then turned into templates. Post lists fill from the content, so
   a new post shows up on every list after the next build. Each template is checked by refilling it with
   the original posts: it must reproduce the captured page exactly.
4. **Checks before deploy.**
   - Every old WordPress URL exists in the build
   - The build passes on Node 22 with no warnings
   - The page height and visible text match the live site
   - Interactive builder widgets (video dialogs, filters, "load more", mobile menu) work without React
   - The exporter is regression-tested against `scripts/mock-wp-server.mjs`, an offline fake WordPress with
     known edge cases

## How the deployment works

1. Velocity must see the private repo through the Cloudways GitHub connection. If it doesn't, the Cloudways
   Deploy GitHub app needs access to that repo. The agent runs `gh auth setup-git` so later pushes work.
2. The repo is detected as **Astro (static)**, built with npm, output folder `dist`, on Node 22.
3. After your approval, the agent creates the Velocity server and app in one step. This takes about 6
   minutes.
4. Velocity redirect rules map `/feed/` to `/feed.xml` (internal) and `/feed` to `/feed/` (301).
5. The agent tests the temporary domain: every old URL, every linked file, the feed, the sitemap, and the
   phone-width layout.
6. Failed deployments are retried automatically, at most 3 attempts. If the third fails, the agent asks in the
   prompt box for approval to try 2 more (5 at most, never endless). Each failure is
   diagnosed first: a build started while the server is still provisioning is cancelled or fails with no
   log, so the agent waits for provisioning to finish and redeploys; a real build error is fixed in the repo
   first. Every attempt is recorded, and the final report has a **Deployment attempts** table (how many
   attempts, why the earlier ones failed, which one succeeded).
7. Auto-deploy is on, so every push to `main` rebuilds the site (about 25 seconds to a minute for a small site).

Velocity behaviours the skill plans around (details in `references/velocity-deploy.md`):

- Environment variables don't reach the static build, so the public site URL lives in `astro.config.mjs`.
- Unknown URLs get the home page with HTTP 200. A small script shows the real 404 page, but the status code
  stays 200.
- Static files are cached at the edge for a year on the temporary domain, so changed CSS needs a new file
  name.
- The first build runs while the server is still being created and usually doesn't complete. The agent waits
  for provisioning, then redeploys.

## Files

```
SKILL.md                         procedure, rules, pitfalls, verification list
references/access-checklist.md   Phase 0 connection checks, approval gates, report format
references/astro-structure.md    folder layout, content schema, permalink routing, config
references/velocity-deploy.md    Velocity settings, plans, deploying through the Cloudways MCP
references/wvc-builder-sites.md  capturing and templating Cloudways AI builder sites
references/runtime-compat.md     Hermes vs OpenClaw: tool names, paths, credential stores
references/comparison-sheet.md   template for the mandatory WordPress vs Node.js comparison sheet
scripts/wp-export.mjs            REST API to Markdown exporter (read only), `--uploads` copies media from the SFTP mirror
scripts/sftp-access.sh           local SFTP helper: keygen, ssh config, myip, test, pull uploads
scripts/build-templates.py       turns captured builder pages into Astro templates
scripts/mock-wp-server.mjs       offline fake WordPress for testing the exporter
```

## Not covered yet

- **WooCommerce, memberships and courses.** The skill stops and says these need a different approach.
- **Comments, search, newsletter and analytics.** These are left as TODOs unless you name a replacement.
- **Forms.** These need a form service. Until then a mailto fallback is used.
