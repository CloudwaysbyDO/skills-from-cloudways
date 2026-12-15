# Comparison Sheet: WordPress original vs migrated Node.js (Astro) site

Mandatory deliverable for every migration. Write it to `migration/COMPARISON.md` in the project, commit it, and
paste the same tables into the final report to the user. Fill every row with evidence from a real call or
measurement. Never write "same" from memory. If something was not checked, write **Not checked**.

## How to collect the evidence

- Parity numbers: `scripts/parity-check.mjs` at WIDTH=1440 and WIDTH=390, against the live WordPress site and
  the deployed temporary domain. Report status, title, height, text overlap, broken images.
- Counts: REST `X-WP-Total` (WordPress) vs `src/content/` files and `dist/` routes (Astro).
- URLs: `migration/old-urls.txt` and `exported-permalinks.txt` vs the deployed domain, comparing **titles**.
- Headers and features: `curl -sI` on both sites.
- Lighthouse on both, if it ran. Otherwise write Not checked.

## Template

```markdown
# <Site name>: WordPress vs Astro on Node.js

Original: <wp url> | Migrated: <velocity url> | Date: <date> | Commit: <sha> | Plan: <name, price>

## 1. At a glance
| Area | WordPress (original) | Astro on Node.js (migrated) | Same? |
|---|---|---|---|
| Platform | WordPress <ver>, <theme>, <page builder> | Astro <ver> static build (CSR), Node <ver> | No |
| Hosting | Cloudways <server/app> | Cloudways Velocity <plan, $/mo, region> | No |
| Posts / pages | N / N | N / N (built routes: N) | Yes/No |
| Categories / tags / authors | N / N / N | N / N / N | |
| Media files | N | N (referenced only) | |
| Permalinks | <structure> | identical, trailing slash always | |

## 2. Page-by-page parity (desktop 1440 / phone 390)
| Path | Status WP / Astro | Title same | Height WP / Astro | Text overlap | Broken images | Notes |
|---|---|---|---|---|---|---|

## 3. Features
| Feature | WordPress | Migrated | Action needed |
|---|---|---|---|
| Contact / newsletter forms | <plugin or builder form> | <mailto fallback / service> | <TODO> |
| Comments | | | |
| Site search | | | |
| Admin / editing | wp-admin | edit Markdown in Git, push to deploy | Tell the user |
| Plugins (SEO, cache, security, forms) | <list> | <replacement or removed> | |
| RSS `/feed/` | <yes> | <internal rewrite to feed.xml> | |
| Sitemap | <url> | /sitemap-index.xml | |
| SEO tags (title, description, canonical, OG) | Yoast/Rank Math | carried over from frontmatter | |
| Analytics | | | |

## 4. Behaviour differences
| Behaviour | WordPress | Migrated |
|---|---|---|
| Unknown URL | 404 status | <200 with home page on Velocity CSR, or 404> |
| Content updates | live in wp-admin | commit and push, auto-deploy |
| Dynamic lists (latest posts, archives) | rendered per request | rebuilt at deploy time |
| Reading time, dates, ordering | | |
| Archive page layout | | |

## 5. Known differences and approximations
One line each: what differs, why, and whether it is fixable. Include any height difference over a few px and
any hard-coded builder text (counts, testimonials) carried over as is.

## 6. Not checked
List anything skipped (Lighthouse, mobile screenshots reviewed by eye, etc).

## 7. Deployment attempts
| # | Deployment id | Trigger | Commit | Result | Cause | Fix |
|---|---|---|---|---|---|---|

## 8. Open items for the user
SFTP users and IP allowlist to remove, passwords to rotate, WordPress kept as rollback for 30 days, domain and
DNS cutover steps.
```
