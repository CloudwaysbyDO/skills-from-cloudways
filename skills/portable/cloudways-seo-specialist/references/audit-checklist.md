# Audit Checklist

Severity: **blocking** stops indexing or ranking, **high** affects many pages or key templates, **medium** affects a few pages, **low** is cosmetic or best practice.

Tier: **auto** can be applied without asking, **approval** needs a user reply, **recommend** is reported only.

Fix column shows the plan type for WordPress (WP) and Node.

## Indexability (both)

| Check | How | Severity | Tier | Fix |
|---|---|---|---|---|
| Site wide noindex | Robots meta or `X-Robots-Tag` on home page | blocking | recommend | |
| robots.txt blocks key paths | Fetch `/robots.txt`, compare with sitemap paths | blocking | recommend | |
| robots.txt missing | 404 on `/robots.txt` | medium | approval | Node `file_patch` (create `public/robots.txt`); WP recommend |
| Sitemap missing or 404 | Fetch sitemap index | high | recommend | |
| Sitemap lists non 200 URLs | curl status | medium | recommend | |
| Canonical points elsewhere | Compare canonical with URL | high | recommend | |
| 4xx or 5xx on internal URLs | curl status | high | recommend | |
| Soft 404 (missing page returns 200) | Request a random path | medium | recommend | |
| Redirect chains (2+ hops) | `num_redirects` | medium | approval | `redirect` to final URL |
| Trailing slash or case duplicates | Same page on 2 URLs with 200 | medium | recommend | |

## On page (both)

| Check | How | Severity | Tier | Fix |
|---|---|---|---|---|
| Missing meta description | None in raw HTML | medium | auto (WP), approval (Node) | WP `meta_description`; Node `file_patch` |
| Duplicate meta description | Same text on 2+ URLs | medium | approval | WP `meta_description`; Node `file_patch` |
| Missing or generic title | Empty, or equals site name on every page | high | approval | WP `meta_title`; Node `file_patch` (often a title template in the root layout) |
| Title over 60 or under 30 chars | Length | low | approval | as above |
| Missing H1 or multiple H1 | Raw HTML | low | recommend | |
| Thin content (under 150 words) | Word count | low | recommend | |
| Missing Open Graph tags | `og:title`, `og:image` absent | low | approval | Node `file_patch`; WP recommend |

## Media (both)

| Check | How | Severity | Tier | Fix |
|---|---|---|---|---|
| Missing alt text | WP REST `alt_text` empty; Node `<img>` or `<Image>` without `alt` in source | medium | auto (WP), approval (Node) | WP `image_alt`; Node `file_patch` |
| Images over 300 KB | HEAD size | medium | recommend | |
| No modern format | Content type | low | recommend | |

## Links (both)

| Check | How | Severity | Tier | Fix |
|---|---|---|---|---|
| Internal link to a 404 | curl status of links | high | approval | WP `replace_link` or `redirect`; Node `redirect` or `file_patch` |
| Internal link to a redirect | `num_redirects` above 0 | low | auto (WP), approval (Node) | WP `replace_link`; Node `file_patch` |
| Orphan page | Sitemap minus linked URLs | low | recommend | |
| Broken external link | curl status | low | recommend | |

## Performance (both)

| Check | How | Severity | Tier |
|---|---|---|---|
| LCP over 2.5s | PageSpeed Insights | high | recommend |
| CLS over 0.1 | PageSpeed Insights | medium | recommend |
| INP over 200ms | PageSpeed Insights field data | medium | recommend |
| TTFB over 800ms | curl `time_starttransfer` | medium | recommend |
| Cache miss on repeat request | Cache headers | medium | recommend |

## Structured data (both)

| Check | How | Severity | Tier | Fix |
|---|---|---|---|---|
| No Organization or WebSite schema | JSON LD in head | low | approval (Node), recommend (WP) | Node `file_patch` in root layout |
| Product pages missing Product schema | JSON LD on sampled products | high | recommend | |
| Schema with errors | Missing required fields | medium | recommend | |

## WordPress and WooCommerce only

| Check | How | Severity | Tier |
|---|---|---|---|
| Faceted URLs indexable | `?filter_`, `?orderby=` without noindex | medium | recommend |
| Out of stock products 404 | curl status | medium | recommend |
| No SEO plugin installed | `detect` shows `none` | medium | recommend |

## Node.js only

| Check | How | Severity | Tier |
|---|---|---|---|
| Client side rendered content | Raw HTML lacks body text, title or links that the browser tool shows | high | recommend |
| Meta set only on the client | Tags appear after JavaScript runs, missing in `curl` | high | recommend |
| Hydration errors | Browser console errors on load | medium | recommend |
| Build artifacts exposed | `/.next/`, `/_nuxt/` source maps, `/.env` returning 200 | high | recommend |
| Every page shares one title | Root layout title with no per page override | high | approval (`file_patch`) |

## Security signals (both)

| Check | How | Severity | Tier |
|---|---|---|---|
| HTTP does not redirect to HTTPS | curl `http://` | high | recommend |
| Mixed content | `http://` assets on HTTPS pages | medium | recommend |
| SSL expiring under 14 days | Certificate dates | high | recommend |

## Crawl recipe (one terminal call, read only)

The crawl uses only shell commands, so no script file is created. Run it with terminal `timeout=600` inside `$TMPDIR`.

```bash
U=https://example.com
curl -sL -m 20 $U/wp-sitemap.xml | grep -o '<loc>[^<]*' | sed 's/<loc>//' > subs.txt   # or sitemap_index.xml
: > urls.txt; for s in $(cat subs.txt); do curl -sL -m 20 $s | grep -o '<loc>[^<]*' | sed 's/<loc>//' >> urls.txt; done
while read u; do
  xr=$(curl -sIL -m 20 "$u" | grep -i '^x-robots-tag' | tail -1 | cut -d: -f2- | tr -d '\r' | xargs)
  m=$(curl -sL -m 20 -o page.html -w '%{http_code}\t%{num_redirects}\t%{time_starttransfer}' "$u")
  f=$(tr '\n' ' ' < page.html)
  t=$(grep -oP '<title[^>]*>\K[^<]*' <<<"$f" | head -1)
  d=$(grep -oP '<meta[^>]+name="description"[^>]*>' <<<"$f" | grep -oP 'content="\K[^"]*' | head -1)
  c=$(grep -oP '<link[^>]+rel="canonical"[^>]*>' <<<"$f" | grep -oP 'href="\K[^"]*' | head -1)
  r=$(grep -oP '<meta[^>]+name="robots"[^>]*>' <<<"$f" | grep -oP 'content="\K[^"]*' | head -1)
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$u" "$m" "$xr" "$t" "$d" "$c" "$r" \
    "$(grep -oi '<h1' page.html | wc -l)" "$(grep -c og:title page.html)" "$(grep -c application/ld+json page.html)" >> crawl.tsv
  sleep 0.5
done < urls.txt
```

Columns: url, code, hops, ttfb, xrobots, title, desc, canonical, robots, h1count, og, jsonld. Use awk to aggregate counts, duplicates (`tt[$6]++`), and title lengths (note that `&#8211;` counts as 7 characters). Also run:
- `curl -s -o /dev/null -w '%{http_code}' $U/zz-not-real-12345/` for the soft-404 check
- `curl -sI http://<host>/` to confirm HTTP redirects to HTTPS
- `echo | openssl s_client -servername H -connect H:443 | openssl x509 -noout -enddate` for the certificate expiry
- `/wp-json/wp/v2/media?per_page=100&_fields=id,alt_text` (with the `x-wp-total` header) to count images missing alt text
