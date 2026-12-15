---
name: cloudways-wordpress-to-astro-migrator
description: Use when moving WordPress to Astro on Cloudways Velocity.
version: 0.6.0
author: Cloudways
platforms: [macos, linux]
metadata:
  hermes:
    tags: [wordpress, astro, migration, github, cloudways, velocity]
    category: devops
    requires_toolsets: [terminal]
  openclaw:
    requires:
      bins: [node, git, curl]
    envVars:
      - name: WP_SITE_URL
        required: false
        description: WordPress site URL. Not needed when the site is connected through the WordPress MCP.
      - name: WP_USERNAME
        required: false
        description: WordPress user with Editor or Administrator role (plain-variable fallback).
      - name: WP_APP_PASSWORD
        required: false
        description: WordPress Application Password (plain-variable fallback). Never the main login password.
      - name: GITHUB_TOKEN
        required: false
        description: Optional. Not needed when `gh auth login` was done.
required_environment_variables:
  - name: WP_SITE_URL
    prompt: WordPress site URL (for example https://example.com)
    help: The public URL of the live WordPress site you are migrating
    required_for: content export
  - name: WP_USERNAME
    prompt: WordPress username with Editor or Administrator role
    help: Needed to read drafts, private pages and media metadata through the REST API
    required_for: content export
  - name: WP_APP_PASSWORD
    prompt: WordPress Application Password
    help: Create one in wp-admin under Users, Profile, Application Passwords. Never use the main login password.
    required_for: content export
  - name: GITHUB_TOKEN
    prompt: GitHub fine grained personal access token
    help: Scope it to repository creation plus Contents read and write on the new repo only
    required_for: repo creation and pushes
---

# WordPress to Astro Migration

Moves the content and design of a WordPress site into a fresh Astro project, pushes it to a new GitHub repository and prepares it for deployment on Cloudways Velocity.

## Runtimes: Hermes and OpenClaw

This skill runs on both **Hermes Agent** and **OpenClaw** (AgentSkills format). The procedure is the same. Only
the tool names, where credentials live and where the skill is installed differ. Load
`references/runtime-compat.md` at the start and use its mapping for: asking the user a question, calling the
Cloudways MCP, finding credentials, and running the scripts. Wherever this file says `clarify`, `~/.hermes/.env`
or `execute_tool`, read it as the Hermes name for that step.

This skill does not copy WordPress code into GitHub. WordPress PHP, themes and plugins are not reused. Astro only needs the content (exported through the REST API) and the design (rebuilt as Astro components).

## When to Use

- The user wants to move a WordPress blog, publication, docs or marketing site to Astro
- The site is mostly content (posts, pages, categories, tags, authors, media)
- The target host is Cloudways Velocity, or any Git based host that supports Astro

Do not use this skill as is for WooCommerce stores, membership sites or LMS sites. Stop and tell the user those need a headless or hybrid approach instead.

## Golden Rules

1. Phase 0 (access check) runs first, every time. Do not export, create repos or write files until the user has confirmed every required item.
2. Never ask the user to paste secrets in a messaging chat. Ask them to set them locally (Hermes: `hermes setup` or `~/.hermes/.env`. OpenClaw: `skills.entries.<key>.env` or the process environment, see `references/runtime-compat.md`).
3. Never change the live WordPress site. All WordPress access is read only.
4. Convert content with the script in `scripts/`, not with the LLM post by post. The LLM writes and fixes the converter, then spot checks the output. This keeps cost low and stops silent rewording of content.
5. Never change DNS. The user does the cutover.
6. Account changes are approval gates. Creating SFTP/SSH credentials and starting a paid Velocity plan each need an explicit yes for that specific action, even if the user asked for the whole migration up front.
7. Never hard-code a site URL, server or app ID, username or credential into this skill or its scripts. Find them at run time (MCP calls, the credential store of the runtime, e.g. `~/.hermes/.env`, `src/data/wp.json`) and keep them in the project or `.env`.
8. Every migration ends with a comparison sheet of WordPress original vs migrated Node.js site (Phase 6b). Share it with the user in the final report, always, even when the sites look identical. Never ship a migration without it.
9. Paid Velocity plan: always ask which plan to deploy with `clarify`, listing every plan with its monthly price from `velocity_plans_list`, and wait for the answer (at least 5 minutes) before `velocity_plan_activate`. Never pick the plan for the user.
10. Phase 0 always starts with the MCP setup question (Phase 0, Step 0): has the user added the Cloudways MCP and connected the site through the WordPress MCP? If not, guide them with the AI Agent, MCP paths. Ask it in the prompt box and never skip it, even when the tools already appear to be there.
11. Every approval gate (SFTP user, allowlist change, paid plan, anything else needing a yes) is asked in the prompt box, waits the full 5 minutes (`approvals.timeout: 300`), and is never retried or rephrased on timeout. If a messaging channel is connected, say in the prompt that the same request was sent there. Check which channels are connected before claiming it was sent. Timeouts happened often in practice: if the user says "I'm here now", re-run the same step.
12. Failed deployments are retried automatically, without asking (the paid-plan approval already covers redeploys of the same app). Diagnose each failure first (`velocity_deployment_history_list`, `velocity_deployment_get` build log, `operation_status` of `add_server`), fix the cause if it is in the repo, then redeploy with `velocity_build_config_update` (`deploy: true`). At most 3 automatic attempts. If the third fails, stop and ask with `clarify` in the prompt box (wait the full 5 minutes, rule 11) for approval to make 2 more attempts, showing the attempts table and the last failure cause. Only with a yes, retry up to 2 more times (5 in total, never more). On no or timeout, stop and report. Keep a log of every attempt (deployment id, trigger, commit, status, cause, fix) and put a **Deployment attempts** table in the final report and in `migration/COMPARISON.md`: total attempts, which failed and why, which one succeeded. Never create a second paid server as a retry.

## Procedure

### Phase 0. Access check (mandatory, ask before anything else)

**Step 0. MCP setup question (always, first, in the prompt box).** Before any other call, ask with `clarify` (wait the full 5 minutes, see rule 11) whether the user has already done both:

1. Added the **Cloudways MCP**: Cloudways platform, **AI Agent, MCP, Cloudways MCP**.
2. Connected the website through the **WordPress MCP**: Cloudways platform, **AI Agent, MCP, WordPress MCP**, then pick the site.

Options: both done / only Cloudways MCP / only WordPress MCP / neither. If the answer is anything but "both done", guide the user through the missing step(s) with the paths above, then ask again. Do not continue until they say both are done. Never rely on the answer alone: confirm with the real checks below (`mcp__cloudways__*` tools listed, `app_list` returns the app, `WP_SITES` / `WP_URL_<name>` / `WP_BASIC_AUTH_<name>` present in `~/.hermes/.env`, `users/me?context=edit` returns an Editor or Administrator). If the user says yes but a check fails, say which check failed and what it returned, and guide them again.

Load `references/access-checklist.md`. Start with the four **connection checks**. Each one is a real call, and you report what it returned:

1. **WordPress Application Password connected.** An authenticated `users/me?context=edit` returns an Editor or Administrator. Look for credentials from the WordPress MCP connection first (`WP_SITES` / `WP_URL_<name>` / `WP_BASIC_AUTH_<name>`), then `WP_SITE_URL` + `WP_USERNAME` + `WP_APP_PASSWORD`.
2. **Cloudways MCP connected.** `mcp__cloudways__*` tools exist, and `app_list` finds the app (note its `server_id` and `app_id`). `velocity_plans_list` answers.
3. **SFTP access: the default path, always try it (approval gate for the credential).** Check existing credentials (`app_credentials`, `app_ssh_access_get`) and reuse a usable one. Otherwise **ask with `clarify`** (5 minute wait) to create one, showing the app, the username and exactly what will change, then create it, attach a local key, enable SSH, and **allowlist this machine's public IP** if port 22 is blocked (second approval, it replaces the whole list). Verify with `scripts/sftp-access.sh test`. This is the access used for the media (`sftp-access.sh pull`, then `wp-export.mjs --uploads`) and it is what lets the agent reach a site whose REST API sits behind a bot challenge. Only if the user declines, mark it Optional skipped and continue with the REST API and HTTP media.
4. **GitHub connected and authenticated.** Locally, `gh auth status` and `gh api user` work. Otherwise run the device flow in the background so it keeps polling: `(gh auth login --hostname github.com --git-protocol https --web -s repo,workflow > gh-login.log 2>&1 < /dev/null &)`, read the one-time code from the log, and give the user the code plus https://github.com/login/device. The code expires after about 15 minutes. Do other Phase 0 work meanwhile, then re-check `gh auth status`. If the process has exited without logging in, start a new code. In Cloudways, `velocity_vcs_connections_get` shows GitHub connected and active for the same owner.

Then ask only what the checks can't answer, in this order, and wait for answers. Put the independent questions (SFTP credential approval, GitHub auth method, repo name, replacements, temp domain) in **one** `clarify` form rather than a chain of prompts. Ask the allowlist change separately, only after port 22 actually times out. If the user doesn't know which features the site uses, detect them during the Phase 1 inventory (forms, comments, search markup, plugin REST namespaces) and report back, rather than asking again:

1. **Site basics.** Roughly how many posts and pages? Which theme and page builder (Gutenberg, Elementor, Divi, WPBakery, Cloudways AI builder, other)? Detect what you can from the REST API first.
2. **GitHub repo.** Which account or org should own the new repo, and what should it be called? Suggest `<login>/<site>-astro`, private.
3. **Cloudways Velocity.** Which plan and region? Quote the price from `velocity_plans_list`. Creating the server is an approval gate.
4. **Domain and DNS.** Who controls DNS for the domain? Do you want to test on the Velocity temporary domain first? (Recommended.)
5. **Replacements.** Which of these does the site use today: contact forms, comments, site search, newsletter signup, analytics, multilingual? Tell me what to use instead or I will leave a TODO.

Then run the preflight in `references/access-checklist.md` (REST API reachability, content totals, Node). Report one table back to the user with each item marked **Ready**, **Missing**, **Optional skipped** or **Waiting for approval**, with the evidence from each call. Do not continue until every required item is Ready, every approval gate is answered, and the user says go.

### Phase 1. Inventory

1. Count posts, pages, categories, tags, authors and media through the REST API (read the `X-WP-Total` header).
2. Detect custom post types from `/wp-json/wp/v2/types`.
3. Fetch the sitemap (`/wp-sitemap.xml` or the SEO plugin sitemap) and save every URL to `migration/old-urls.txt`.
4. Look for shortcodes and page builder markup in a sample of 20 posts (`[`, `et_pb_`, `vc_`, `elementor`).
5. Report the inventory and any risks to the user. Get a go ahead.

### Phase 2. Scaffold the Astro project

1. `npm create astro@latest <repo-name> -- --template minimal --install --git --yes`
2. Add `@astrojs/sitemap`, `@astrojs/rss` and `@astrojs/mdx`.
3. Set `site` in `astro.config.mjs` to the final domain.
4. Define Content Collections in `src/content.config.ts` for `posts` and `pages` (and one per custom post type). Use the schema in `references/astro-structure.md`.
5. Create the GitHub repo with `gh repo create <owner>/<repo> --private --source . --push` (or the API with `GITHUB_TOKEN`), and push the scaffold. Before the first push, scan the staged files for secrets (`git grep --cached` for tokens and auth headers).

### Phase 3. Export and convert content

1. Run `scripts/wp-export.mjs` (see the script header for flags). It pages through the REST API, converts HTML to Markdown with Turndown, writes frontmatter and downloads referenced media into `public/wp/`. If the site is connected through the Cloudways WordPress MCP (`WP_SITES`, `WP_URL_<name>`, `WP_BASIC_AUTH_<name>` in `~/.hermes/.env`, see the `wordpress-mcp-auth` skill), pass `--site <name>` and skip asking for `WP_USERNAME`/`WP_APP_PASSWORD`. That connection counts as checklist rows 2 and 3, so confirm the role with `users/me?context=edit`.
2. **Use SFTP for media (default).** `scripts/sftp-access.sh pull <alias> <dir>` copies `public_html/wp-content/uploads` to a local folder, then pass `--uploads <dir>/uploads` to `wp-export.mjs`: media is copied from the mirror and only fetched over HTTP when missing (tested: 19 of 19 from the mirror, 0 failed). If a shell with WP-CLI exists, `wp export` is an alternative for content.
3. Handle shortcodes. WordPress already renders core ones (`[gallery]`, `[caption]`, `[embed]`, `[audio]`, `[video]`) in `content.rendered`. Shortcodes from inactive or unregistered plugins stay raw: the script turns them into HTML comments (on the HTML, before Turndown, so Markdown links are safe and `<pre>`/`<code>` is skipped) and lists them in `migration/shortcodes-todo.md`. Bare bracket words like `[sic]` are kept as text and listed in `migration/warnings.txt`. Map recurring ones to Astro components.
4. Read `migration/warnings.txt` and `migration/media-failed.txt` and report them to the user.
5. Spot check 10 random posts against the live site (title, date, headings, images, links). Fix the converter and rerun if anything is off. Never hand edit hundreds of files.
6. Commit in batches (for example per year) so diffs stay reviewable.

Whenever you change `scripts/wp-export.mjs` or the schema, regression test offline before rerunning on the live site: start `scripts/mock-wp-server.mjs` in the background, run the exporter against it in a scratch dir, then build the output in a throwaway Astro project with the reference schema and route. The header of the mock lists the expected counts. A clean export is not enough: Astro drops colliding entries with only a WARN, so always check the built route count.

### Phase 4. Rebuild the design

1. Screenshot the home page, a post, a page, an archive and the 404 on the live site.
2. Build `BaseLayout`, `PostLayout`, `Header`, `Footer` and archive pages in Astro to match. Use plain CSS or the user's preferred framework.
3. Recreate routes so URLs match WordPress permalinks exactly. Archive and pagination routes are covered in `references/astro-structure.md`.
4. Show the user screenshots of the Astro version next to the original and ask for sign off. Page builder layouts are approximations, so say so.

### Phase 5. SEO and redirects

1. Carry over title, meta description, canonical and Open Graph image. Yoast exposes `yoast_head_json` in the REST response by default. Rank Math does not: the user must enable Rank Math, General Settings, Others, Headless CMS Support, and the script then reads `/wp-json/rankmath/v1/getHead`. Use `--seo yoast|rankmath|none` to force a source.
2. Build the site, generate the list of new URLs from `dist/` and diff it against `migration/old-urls.txt`. `migration/exported-permalinks.txt` from the script is a quick cross check (every published permalink must appear in the build).
3. Every old URL that does not exist in the new build goes into `redirects` in `astro.config.mjs`. Target zero unmatched URLs.
4. Keep the RSS feed at `/feed/` so subscribers do not break. Do not use an Astro `redirects` entry for this (see Pitfalls). Verify with `curl -sI <temp-domain>/feed/` that it returns 200 or a real 301 and XML.

### Phase 6. Deploy to Cloudways Velocity

Load `references/velocity-deploy.md`. Make sure the repo builds cleanly with `npm run build` on Node 22 before handing over.

If the Cloudways MCP and the Cloudways GitHub connection both passed Phase 0, deploy through the MCP yourself (see "Deploying Through the Cloudways MCP" in `references/velocity-deploy.md`). Ask for explicit approval of the plan, price, region and server name first, because it starts a paid plan. Offer an existing Velocity server with free app slots (`velocity_server_list`, `allowed_apps` vs `app_count`) as a no-cost option next to the plans. Then follow the deploy-retry loop in `references/velocity-deploy.md` (Golden Rule 12): wait for `add_server` to finish, check the deployment status, retry failed deployments automatically, and record every attempt. Otherwise give the user the exact settings to enter. The user does these steps in the Cloudways UI:

1. Velocity, Applications, Add Application, choose plan and region.
2. Connect GitHub, install Cloudways Deploy on **only the selected repository**.
3. Pick the repo and branch, check the Framework Preset is Astro, Node 22 LTS, root `/`.
4. Add any environment variables (marked Sensitive where needed).
5. Deploy Now, then test on the temporary domain.

After the user confirms the app is live, run the verification below against the temporary domain.

### Phase 6b. Comparison sheet (mandatory, always)

After the deployed site passes verification, load `references/comparison-sheet.md` and build
`migration/COMPARISON.md` from its template: at a glance, page-by-page parity (desktop and phone), features,
behaviour differences, known approximations, not checked, open items. Fill it with real evidence (parity-check
output, counts, crawl results, headers), commit and push it, and paste the same tables into the final report.
If a row was not measured, write **Not checked**. Do not hide differences: a short, honest sheet beats a long
reassuring one.

### Phase 7. Cutover (user led)

1. User adds the custom domain in Velocity and updates DNS as shown in the Cloudways UI.
2. Keep the WordPress site running, unindexed, for at least 30 days as a rollback.
3. Resubmit the sitemap in Google Search Console.

## Pitfalls

- **REST API blocked.** Security plugins (Wordfence, iThemes) or Cloudflare rules often block `/wp-json/`. Ask the user to allowlist the agent IP or switch to WP-CLI export over SSH.
- **Application Passwords disabled.** Some hosts or plugins turn them off. The user must re enable them or use WP-CLI.
- **Page builder content.** Elementor and Divi store layout in post meta and shortcodes, so the REST `content.rendered` field may look empty or broken. Expect to rebuild those pages by hand.
- **Huge media libraries.** Downloading thousands of images over HTTP is slow. Use rsync over SSH when available, and only download images actually referenced by content.
- **Build memory.** Large builds with image optimization can exceed 2 GB RAM. Test the build locally with `NODE_OPTIONS=--max-old-space-size=1536`, and suggest the Professional plan or higher if it fails.
- **Trailing slashes.** WordPress URLs end in `/`. Set `trailingSlash: 'always'` in Astro or redirects will double up.
- **Velocity is the Node runtime.** If the Astro preset expects a server entry, add the `@astrojs/node` adapter in standalone mode. Confirm against the build log rather than guessing.
- **Editor role and users.** `users?context=edit` returns 403 for Editors. The script falls back to embedded author names, so only Administrators get full user data. Not a blocker.
- **Duplicate slugs drop entries.** The Astro glob loader uses frontmatter `slug` as the entry id by default, so child pages like `/a/faq/` and `/b/faq/` collide and one silently disappears (only a WARN in the build log). Keep the `generateId: pathId` in `references/astro-structure.md`, and compare the built route count with the export count.
- **`/feed/` redirect is not a real redirect.** On a static build, `redirects: { '/feed/': '/feed.xml' }` produces an HTML meta refresh page, which feed readers do not follow, and with `trailingSlash: 'always'` it points to `/feed.xml/`. Use a server level 301 if Velocity supports one, otherwise ask the user before choosing a workaround. Check the result with curl.
- **Lazy loaded images.** Lazy load plugins put the real URL in `data-src`. The script promotes it to `src`. Check spot checked posts for placeholder images anyway.
- **Masked values in file views.** Secret-looking code (`Authorization: AUTH`, `Bearer $GITHUB_TOKEN`) can show up as `***` when files are read through tools. Check the bytes on disk (`sed -n Np file | od -c`) before reporting it as a syntax error, and copy unchanged reference files with `cp` instead of retyping them, so the masked text doesn't get written into the file.
- **Cloudways server access via MCP.** Create a dedicated credential (`apps` toolset `app_credentials_create`), then attach a locally generated ed25519 key to it (`ssh_keys` toolset `ssh_key_create` with `app_creds_id`) and connect with the key only. Save host, user and password to `~/.hermes/.env` (chmod 600) and add a `Host` entry to `~/.ssh/config`. SFTP works right away, chrooted to the app root (`public_html/` is relative). `app_ssh_access_update enable` can report "Operation completed" while shell stays off (`Shell access is disabled !`). Retry once at most, then ask the user to enable SSH for that credential in the Cloudways UI (Application, Access Details). Do not claim shell works because the user says SSH is on: check `app_ssh_access_get` and an actual `ssh host 'echo ok'`. The AI Agent's MCP screen is not the app's SSH toggle. Without a shell there is no WP-CLI, so you can't create an Application Password from the server.
- **Cloudways WP AI Builder sites.** A `wvc-theme` theme, `wvc_template` post type and `wvc/v1` REST namespace mean the site was made with the Cloudways AI builder. Don't rebuild the design by hand: capture the hydrated DOM, template it with `scripts/build-templates.py` and round-trip check it. See `references/wvc-builder-sites.md`.
- **Hermes only: `write_file` is limited to `~/.hermes`** (HERMES_WRITE_SAFE_ROOT). Write project files in the scratch dir and `cp` them into the project with the terminal.
- **Visual parity checks.** Run `scripts/parity-check.mjs` with local puppeteer rather than the shared browser, which can drop the connection on long full-page captures. If `npx puppeteer browsers install` leaves an empty folder, unzip the downloaded zip with Python `zipfile` (keeping file modes), then pass the binary as `CHROME`.
- **Node 22 check.** Velocity builds on Node 22. Download the official `node-v22.x-linux-x64.tar.gz` (the `.xz` needs `xz`, which may be missing), check the SHA256, then run `npm install && npm run build` in a clean copy.
- **Bot challenge on `/wp-json/`.** Cloudways bot protection can answer the REST API with HTTP 200 and an HTML "One moment, please..." page for the default curl/Node/Python User-Agent. Authentication is not the problem. Send a normal browser `User-Agent` on every request (the exporter wraps `fetch` to do this, media downloads included) before asking the user to allowlist anything.
- **SFTP port 22 times out.** Check `security_get_whitelisted_ips` and this machine's public IP (`curl -s https://api.ipify.org`). If the policy is `block_all` with other IPs, or `allow_all` but still timing out, call `security_update_whitelisted_ips` (`type: sftp`, `ipPolicy: block_all`) with **every IP already listed plus this machine's IP**. The call replaces the whole list and is server-wide, so dropping an existing IP locks out the user's other tools on every app on that server. Show the exact old and new list in the approval prompt. Port 22 opens within about 30 to 40 seconds, and SFTP then works with the key. Shell can stay "disabled", which is fine.
- **Non-default Cloudways tools** (`app_credentials_create`, `ssh_key_create`, `security_*`, `velocity_*`, `app_web_rules_update`) are called through `mcp__cloudways__execute_tool` with `toolset`, `tool_name`, `arguments`. `tool_call` on them directly fails. `get_toolset_tools` takes `toolset`. The Velocity toolset id is `velocity_tools` (not `velocity`, which fails enum validation).
- **Read single WordPress MCP keys, never the whole credential file.** Loading the credential file as shell code can break on lines that aren't plain assignments and leave `WP_BASIC_AUTH_<name>` empty, so the request goes out unauthenticated (`rest_not_logged_in`). Extract only the one key you need with `grep '^KEY=' | cut -d= -f2-`, and send it as the `Authorization` header as is, because it already includes the `Basic ` prefix.
- **`app_web_rules_update` 422 "operation already in progress".** A push triggers an auto-deploy build (`node_build`). Poll `operation_status` until it completes, then retry.
- **Chip detection in `build-templates.py`.** Builder badges put `data-index` after `class`, so a regex that assumes `class` follows it finds no chips. Match `data-index` anywhere in the attribute list, and drop the empty `<figure>` for posts with no featured image, otherwise an empty `src` shows as a broken image.
- **Secrets in the repo.** Never commit `.env`, Application Passwords or tokens. Add `.env` to `.gitignore` before the first commit.
- **First Velocity deploy fails while the server is still provisioning.** `velocity_plan_activate` starts `add_server` and `node_build` together. The initial build stayed "Process is initiated" and was then `cancelled`, and a push made while `add_server` was still running produced a `webhook` deployment that `failed` in 2 seconds with no build log. Meanwhile the temporary domain answered 403 / 500. Do not push or redeploy until `operation_status` of `add_server` shows `is_completed: 1`, then redeploy with `velocity_build_config_update` (`deploy: true`, pass the build config back). That attempt succeeded in about 80 s.
- **`git push` fails after `gh repo create --push`.** `gh` pushes with its own token, but later plain `git push` asks for a username (`could not read Username`). Run `gh auth setup-git` once.
- **Hard-coded builder values.** WVC templates can hard-code reading times ("5 min read" on every post, "4 MIN READ" on every card) and contain dead links (`/ContactPage`). Template both (per-post reading time, contact mailto) and list them in the comparison sheet.
- **Blank builder pages.** A builder page can render empty on the live site because its bundle is missing (`window.<Page>VC` undefined, empty `#<page>-root`). Don't template the blank page: render a sensible replacement (the theme archive layout for a blog page) and report it as an intentional difference.
- **Equal post dates.** Imported posts often share one timestamp, and MySQL breaks the tie differently per archive. Capture each archive's article order from the live site (`<article id="post-N">`) and use it as the tie-breaker, otherwise archive heights differ.
- **Builder widgets need vanilla JS.** Radix dialogs, sheets, filters, "load more" and small widgets (e.g. a PIN pad) are dead in a static capture. Capture each widget's states (open dialog HTML, filter classes, widget state diffs) with puppeteer, store them as JSON islands, and drive them with one small script. Read values from the widget's own label, not from `box.textContent`: adjacent text nodes run together ("PIN: 2384" + "400M+" became 2384400).

## Verification

- Every required item in Phase 0 is Ready, with the table shown to the user
- Post and page counts in `src/content/` match the WordPress inventory, and the number of built routes matches `migration/exported-permalinks.txt`
- `npm run build` passes with zero errors on Node 22
- Zero unmatched URLs between `old-urls.txt` and the new build (after redirects)
- `scripts/parity-check.mjs` run against the live site at 1440 and 390 px width: same status and title, page height within a few px, text overlap near 1.00 on every page that should match. Explain any page that differs on purpose (archives, 404). When reporting, state what it measures: status, title, height and word overlap. It is not a pixel diff, so also look at the screenshot pairs yourself before calling the design identical.
- On the deployed domain, every old URL returns 200 **and its own title**, not the home page title. Velocity serves unknown paths as the home page with 200, so a status-only crawl passes even when pages are missing.
- The latest deployment in `velocity_deployment_history_list` is `success` for the pushed commit, and the final report has the Deployment attempts table (Golden Rule 12)
- Every `src`/`href` path linked from the built pages returns 200 on the deployed domain
- Lighthouse on the temporary domain is at or above the old site for Performance and SEO
- `/sitemap-index.xml` and `/feed/` resolve on the temporary domain
- `migration/COMPARISON.md` exists, is filled with real evidence, was shared with the user, and lists every known difference between the WordPress original and the migrated Node.js site
- User signed off on design and did the DNS cutover themselves

## Maintaining This Skill

- This skill is also published as a GitHub repo with a `README.md` (steps, migration, deployment). When you change the procedure, update `README.md` to match. Push the change from a copy of the skill folder, so no `.git` ends up inside `~/.hermes/skills/`.
- Before every push, scan all files for site URLs, server or app IDs, usernames and secrets (Golden Rule 7). Use placeholders like `<server_id>` in examples.
