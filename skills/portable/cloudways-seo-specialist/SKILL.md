---
name: cloudways-seo-specialist
description: SEO audit and safe fixes for WordPress and Node.js sites
version: 2.1.0
author: Cloudways Managed AI Agents
platforms: [linux]
metadata:
  hermes:
    tags: [seo, wordpress, woocommerce, nodejs, nextjs, nuxt, cloudways, audit]
    category: web
    requires_toolsets: [terminal]
    config:
      - key: seo_caretaker.sites_dir
        description: Folder holding one site YAML per client site
        default: "~/.hermes/seo-caretaker/sites"
        prompt: Where should site configs live
      - key: seo_caretaker.max_changes
        description: Hard cap on changes per apply run
        default: "50"
        prompt: Maximum changes per run
      - key: seo_caretaker.url_cap
        description: Maximum URLs crawled per audit
        default: "500"
        prompt: Maximum URLs per audit
required_environment_variables:
  - name: PAGESPEED_API_KEY
    prompt: Google PageSpeed Insights API key
    help: Create one at https://developers.google.com/speed/docs/insights/v5/get-started
    required_for: Core Web Vitals checks
---

# SEO Caretaker

Audits a website for technical SEO problems, ranks them by impact, applies low risk fixes, asks before risky ones, and reports what changed. Works on two platforms.

| | WordPress and WooCommerce | Node.js (Next.js, Nuxt, Astro, SvelteKit, Remix, Gatsby, Express) |
|---|---|---|
| Where SEO lives | Database (SEO plugin fields, media, content) | Source code and config files in git |
| How fixes land | Written live through WP CLI | Commits on a `seo/<run_id>` branch, pushed, optional PR |
| Goes live | Immediately after apply | After a human merges and the site deploys |
| Safety net | Cloudways backup plus before values in the run log | Git history, the base commit and an undo patch |
| Rollback | Restores before values | Closes the unmerged branch, or opens a revert branch if already merged |

Every write goes through `scripts/seo-ops.sh`. It is the only script in this skill.

## When to Use

- The user asks to audit, check or fix SEO on a WordPress, WooCommerce or Node.js site
- A scheduled SEO run fires for a site in `seo_caretaker.sites_dir`
- The user approves pending SEO fixes from an earlier report
- The user asks to undo an SEO run

Do not use for content strategy, keyword research, rewriting page copy or ranking predictions.

## Hard Rules

1. All writes go through `scripts/seo-ops.sh`. Never run `wp` write commands, SQL, `git commit`, `git push` or file edits against a site or its repository directly.
2. Only these invocations are allowed against a site: `seo-ops.sh detect | snapshot | dry-run | apply | rollback | purge`.
3. Do not create or run `.php`, `.py` or other new script files to operate this skill, and do not use `execute_code`. Editing a Node site's own source files through a `file_patch` is allowed because that is the site's code, not a tool.
4. Never touch robots directives, canonicals, theme files, plugin settings, `package.json`, lockfiles, `.env` files, CI config or build tooling. The script blocks the Node ones regardless of config; report the rest as recommend only.
5. Never claim ranking gains or produce an overall "SEO score".
6. First run on any site is dry run only.
7. On Node sites never merge, deploy or force push. A human merges.
8. On WordPress, plugin installs and activations go only through Cloudways WP Manager (`wp_manager` toolset). Never use `wp plugin`, wp-admin or a file upload. Whenever a fix needs a plugin that is missing or inactive (an SEO plugin for meta fixes, Redirection for redirects), **always offer** to install or activate it through WP Manager in a `clarify` prompt box. Do not just tell the user to do it. Only a "yes" proceeds; a timeout or a "no" leaves the fixes as recommend only. Configuring plugin settings is still covered by Hard Rule 4.

## Procedure

### 1. Load the site

1. Read `<sites_dir>/<site>.yaml` (template in `templates/site.yaml`). If it is missing and the user only asked to *check* or *audit*, skip Setup and run step 2 straight away, because the audit is read-only over HTTP and needs no SSH or YAML. Before running the audit, tell the user it changes nothing on the site. Run **Setup** only when they ask for fixes.
2. Export the environment for the platform (see `templates/site.yaml` for the mapping). Always set `SITE_PLATFORM` and `MAX_CHANGES`.
3. Run `scripts/seo-ops.sh detect`.
   - WordPress: note the SEO plugin, Redirection, WooCommerce and Breeze. If `seo_plugin` is `none`, or Redirection is needed but inactive, offer the WP Manager install or activation (Hard Rule 8) before drafting the plan. Until it is active, the dependent fixes stay recommend only.
   - Node: note `framework`, `router` and `gh_ready`. If `framework` is `unknown`, every code fix becomes recommend only. Read `references/node-frameworks.md` for that framework before drafting anything.
4. Node only: make sure the clone is current with `git -C <repo_path> fetch` (read only, allowed).

### 2. Audit

Follow `references/audit-checklist.md`. Auditing is over HTTP and is the same for both platforms, plus a platform section.

1. Fetch `/robots.txt` and the sitemap with the web extract tool. Build the URL list, apply `exclude_paths`, cap at `url_cap`. Sample large catalogs.
2. For each URL run `curl -sIL -o /dev/null -w '%{http_code} %{num_redirects} %{url_effective} %{time_starttransfer}\n' <url>` with `crawl_delay_ms` between requests.
3. Fetch the raw HTML with `curl -sL <url>` and read the title, meta description, canonical, robots meta, H1 and JSON LD. Do steps 2 and 3 in one terminal loop that writes one TSV row per URL, then aggregate it with awk (recipe in `references/audit-checklist.md` → Crawl recipe). Set `timeout` of 600 on that call and `-m 20` on every curl, because the default call timeout kills a 100-URL crawl partway through.
4. Node sites: open the same URL with the browser tool and compare with the raw HTML. Content, title or links present only after JavaScript runs is a client side rendering issue.
5. WordPress sites: read fields from the WP REST API (`/wp-json/wp/v2/posts`, `/pages`, `/media?_fields=id,source_url,alt_text`) to map each issue to a post or attachment ID.
6. Node sites: map each issue to the source file that controls it, using `references/node-frameworks.md`. Read files with the file read tool. If the value comes from a CMS or API rather than the repo (headless site), mark the issue recommend only and name the system to fix it in.
7. Call PageSpeed Insights for the home page and up to 5 `key_templates`.
8. If Search Console is connected through MCP, pull coverage and indexing errors.

### 3. Prioritize

1. Give each issue severity (blocking, high, medium, low), affected URL count and tier (auto, approval, recommend) from `references/audit-checklist.md`.
2. Downgrade tiers the site YAML does not allow. Fix types not in `auto_fix` become approval.
3. Node sites: a template level fix (one layout file) that resolves many URLs ranks above many single page fixes.
4. Sort by severity, then affected URLs. Show the top 25 in chat.

### 4. Draft the fix plan

Write the plan described in `references/fix-plan.md` to `~/.hermes/seo-ops/plans/<run_id>.json`. `run_id` format is `<site>-<YYYYMMDD>-<HHMM>`.

Text rules for both platforms: titles 30 to 60 characters, descriptions 70 to 155, alt text under 125 and literal. Source facts from the page itself; never invent claims, prices or specs. Before drafting text for more than 100 items, tell the user the count and ask to continue, because BYOK costs land on their bill.

WordPress: use `meta_title`, `meta_description`, `image_alt`, `replace_link`, `redirect`.

Node: use `file_patch` and `redirect`.
- Read the exact current file from `origin/<base_branch>` (`git -C <repo> show origin/<base>:<path>`) right before writing the diff, so context lines match.
- One logical fix per `file_patch`. Keep patches small and in the framework's own idiom (see `references/node-frameworks.md`).
- Only touch paths covered by `editable_paths`. Anything else is recommend only.
- `redirect` needs `redirects_file` in the YAML. Without it, put the redirect in a `file_patch` against the framework's redirect config, or recommend it.

### 5. Protect

- WordPress: trigger a Cloudways backup through Cloudways MCP and wait for it. If `use_staging: true`, target the staging app.
- Node: nothing extra. The script works in a scratch git worktree from the base branch and never touches the checked out branch or the live site.
- Both: run `scripts/seo-ops.sh dry-run <plan>`. On Node this applies every patch in a throwaway worktree, so a `FAIL patch does not apply` means redraft that patch from the current file and dry run again. Two failed redrafts make it recommend only.

### 6. Apply

1. First run on the site, or nothing eligible: send the dry run and approval list to the user and stop.
2. Otherwise run `scripts/seo-ops.sh apply <plan>`.
3. WordPress: run `scripts/seo-ops.sh purge`, then purge Varnish through Cloudways MCP.
4. Node: read `summary.json`. Report the branch and PR link. Say clearly that nothing is live until the PR is merged and deployed.
5. Any `failed` or `unverified`: report it and offer `rollback <run_id>`.

### 7. Report

1. Fill `templates/report.md` and send it on the site's `report_channel`.
2. Include change ids so the user can reply "approve c3 c7" or "approve all high".
3. On approval, copy the plan with a new `run_id`, set `"approved": true` on those items, and repeat steps 5 and 6.
4. Node: on the next run after a merge, confirm the fixes are visible on the live URLs before marking them resolved.

### Setup (no site YAML yet)

1. Ask for the domain. Ask whether the site is WordPress or Node.js only if you cannot tell from the HTML (`wp-content`, `/_next/`, `/_nuxt/`, `/_astro/`).
2. WordPress: pull app ID, path, server and staging app from Cloudways MCP. A temporary domain `wordpress-<server_id>-<app_id>.cloudwaysapps.com` already contains both IDs, so call `app_list(app_ids=<app_id>)` for `sys_user` and then `server_get(server_id)` for `public_ip` and `server_fqdn`. Use `/home/<server_fqdn>/<sys_user>/public_html` as `wp_path`, and confirm it with `detect` once SSH works.
   - SSH: if the user has no key for Hermes yet, create a dedicated one (`ssh-keygen -t ed25519 -N '' -C hermes-seo-<site> -f ~/.ssh/hermes_seo_<site>`). Use an **application-level** user, never the master user, because an app user can reach only one app. Never ask the user for a password.
   - If the user asks you to provision access or install the SEO plugin through Cloudways MCP, follow `references/cloudways-provisioning.md`. Otherwise show the public key and ask them to add the app user themselves (Cloudways → Application → Access Details).
   - If `seo_plugin` would be `none`, **always offer** to install and activate Yoast or Rank Math through WP Manager (Hard Rule 8, steps in `references/cloudways-provisioning.md`). Ask for approval and the plugin choice in one `clarify` prompt. Mention a manual install only if the user declines. Until the plugin is active, only `image_alt` fixes are possible.
   - Approvals: ask for each change through a `clarify` prompt box, one question per step. A timed-out prompt is a **no**: leave that change undone, say so, and ask again later. Never treat silence as consent for a write, even when the `clarify` notice says to use your best judgement.
3. Node: ask for the repository URL and base branch. Clone it to `~/.hermes/seo-caretaker/repos/<site>` with the deploy key the user provides. Run `detect` and propose `editable_paths` from `references/node-frameworks.md`.
4. Ask only two questions: which fix types may apply without approval, and where reports should go. Put the pending prerequisites (SSH username, plugin choice) in the same `clarify` call. If it times out, write the YAML with the template defaults (`auto_fix: [meta_description, image_alt]`, report to `origin`), add a comment saying they are defaults, and tell the user they can change them.
5. Write the YAML and confirm the summary with the user. Leave `wp_ssh: ""` marked PENDING until the user confirms the SSH user exists, and run nothing against the site before then.

### Scheduling

On request, create a cron job per site (default weekly, Monday 06:00 site timezone) that loads this skill with the site name. Scheduled runs never apply approval items without a fresh user reply.

### Rollback

`scripts/seo-ops.sh rollback <run_id>`
- WordPress restores every before value newest first, then purge caches.
- Node checks whether the run's changes are in the base branch. If not, it closes the PR and deletes the branch. If they are (merged, squashed or rebased), it pushes a `seo/revert-<run_id>` branch, opens a PR when enabled, and a human merges it. If the base has drifted so neither applies, it saves `undo.patch` in the run folder and reports a manual revert.

## Pitfalls

- **WP CLI meta writes bypass REST permissions.** The approval gate and run log are the only controls, so keep the agent restricted to the six subcommands.
- **Redirect sources reach SQL on WordPress rollback.** Sources must match `^/[A-Za-z0-9/_.~%+=:-]*$`; report anything else as recommend only.
- **Redirects on WordPress need the Redirection plugin.** Rank Math redirects are not supported. If Redirection is missing, offer to install it through WP Manager (Hard Rule 8) rather than dropping the redirect fixes.
- **Unified diffs fail on stale context.** Always draft from `origin/<base>`, not from the local checkout or memory.
- **Next.js metadata merges down the tree.** A `description` in a nested layout or page overrides the root layout. Check the closest `layout` or `page` file before patching the root.
- **Client side rendered pages cannot be fixed with meta patches.** If the raw HTML has no content, report it as a rendering issue (needs SSR or prerendering) rather than patching tags that crawlers may not see.
- **jq rewrites the whole JSON redirects file.** The first redirect commit may reformat it. Mention that in the PR.
- **Headless sites split ownership.** Titles and descriptions often come from a CMS. Patching a hard coded fallback in code will not change pages that receive CMS values.
- **Cloudways temporary domains send `X-Robots-Tag: noindex, nofollow` on every URL.** Always check response headers, not only the robots meta. On a `*.cloudwaysapps.com` URL this header is the platform default, not a site bug. Report it as blocking, but say it disappears once a custom domain is attached.
- **Raw HTML word counts are mostly theme chrome.** For thin-content checks, count words in `content.rendered` from `/wp-json/wp/v2/posts`, because headers, footers and menus inflate the HTML count to hundreds of words on every page.
- **Builder themes often have no `<h1>` on single posts.** The only headings can be footer `<h3>`s. That is a theme template fix, so mark it recommend only.
- **Pages and categories with the same name produce duplicate titles** ("News – Site" twice). Flag them in pairs.
- **Crawling small servers.** Without a delay, TTFB spikes pollute the Core Web Vitals readings from the same run.
- **Credentials sit on the instance.** SSH keys, deploy keys and any Search Console or gh token are stored unencrypted on the Hermes server alongside LLM keys. Use a dedicated SSH user per WordPress site and a repo scoped deploy key per Node site, never a personal token.

## Verification

- `summary.json` in `~/.hermes/seo-ops/runs/<run_id>/` shows `failed: 0`
- WordPress: re-fetch 3 changed URLs after cache purge and confirm the new values in the HTML
- Node: `git -C <repo> log --oneline origin/seo/<run_id>` shows one commit per applied change, and the PR diff touches only `editable_paths`
- Node, after merge and deploy: re-fetch the affected URLs and confirm the new tags appear in the raw HTML, not only after JavaScript
- Every changed redirect resolves in one hop with `curl -sIL`
- The next scheduled audit shows fixed items resolved and no new blocking issues
