# SEO Caretaker

A [Hermes Agent](https://hermes-agent.nousresearch.com) skill that audits WordPress, WooCommerce and Node.js websites for technical SEO issues, applies safe fixes, asks before risky ones, and reports what changed. Every change can be rolled back.

## How it works

| | WordPress and WooCommerce | Node.js (Next.js, Nuxt, Astro, SvelteKit, Remix, Gatsby, Express) |
|---|---|---|
| Fixes | Written live through WP CLI | Commits on a `seo/<run_id>` branch, optional pull request |
| Goes live | Immediately | After a human merges and deploys |
| Rollback | Restores logged before values | Closes the branch, or opens a revert branch if merged |

All writes go through one Bash script, `scripts/seo-ops.sh`, with six subcommands: `detect`, `snapshot`, `dry-run`, `apply`, `rollback`, `purge`.

## Layout

```
SKILL.md                      Procedure Hermes follows
scripts/seo-ops.sh            The only script. Applies, logs and rolls back
references/audit-checklist.md Checks, severity and fix tier
references/fix-plan.md        Plan format the script accepts
references/node-frameworks.md Where SEO lives in each Node framework
templates/site.yaml           Per site settings
templates/report.md           Weekly report
```

## Install

```bash
git clone https://github.com/<you>/seo-caretaker ~/.hermes/skills/web/seo-caretaker
chmod +x ~/.hermes/skills/web/seo-caretaker/scripts/seo-ops.sh
```

Then ask Hermes to "set up SEO for example.com".

## Requirements

On the Hermes host: `jq`, `ssh`, `git`. Optional: `gh` for pull requests, a PageSpeed Insights API key.
On WordPress servers: WP CLI. Yoast or Rank Math for meta fixes, Redirection for redirects. If any of these is missing or inactive, Hermes offers to install and activate it through Cloudways WP Manager (Free plan), after your approval.

## Safety

- First run on any site is dry run only
- Node patches are limited to configured paths and can never touch `package.json`, lockfiles, `.env` files, CI config or scripts
- The agent never merges, deploys or force pushes
- Credentials (SSH keys, deploy keys, tokens) are stored on the Hermes host. Use a dedicated SSH user per WordPress site and a repo scoped deploy key per Node site

## Status

Early version. Tested against mocked WP CLI and real git repositories. Validate on a staging site before production use.
