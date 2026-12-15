# Node.js Frameworks: Where SEO Lives

Use this to map an audit issue to the file that controls it, and to propose `editable_paths` during setup. Draft patches in the framework's own idiom.

## Next.js (App Router, `app/` or `src/app/`)

| Concern | Where |
|---|---|
| Title and description | `export const metadata` or `export async function generateMetadata()` in `layout.tsx` or `page.tsx`. Nearest file wins |
| Title template | `metadata.title = { default, template }` in the root layout |
| Canonical | `metadata.alternates.canonical`, plus `metadataBase` in the root layout |
| Open Graph | `metadata.openGraph` |
| robots.txt | `app/robots.ts` or `public/robots.txt` |
| Sitemap | `app/sitemap.ts` or `public/sitemap.xml` |
| Redirects | `redirects()` in `next.config.(js|mjs|ts)`, often loading a JSON file |
| Images | `next/image` with `alt` prop |
| Structured data | `<script type="application/ld+json">` in the page component |

Suggested `editable_paths`: `app/*:src/app/*:public/robots.txt:redirects.json`

## Next.js (Pages Router, `pages/` or `src/pages/`)

| Concern | Where |
|---|---|
| Title and meta | `<Head>` from `next/head` in the page or `_app` / `_document` |
| Sitemap | `next-sitemap.config.js` or `public/sitemap.xml` |
| Redirects | `next.config.js` `redirects()` |

Suggested: `pages/*:src/pages/*:components/seo/*:public/robots.txt`

## Nuxt

| Concern | Where |
|---|---|
| Title and meta | `useSeoMeta()` or `useHead()` in `pages/*.vue`; defaults in `app.vue` or `nuxt.config` `app.head` |
| Redirects | `routeRules` in `nuxt.config.ts` |
| Sitemap and robots | `@nuxtjs/sitemap`, `@nuxtjs/robots` config, or `public/` |

Suggested: `pages/*:app.vue:layouts/*:public/robots.txt`

## Astro

| Concern | Where |
|---|---|
| Title and meta | `<head>` in `src/layouts/*.astro`, values passed as props from pages |
| Sitemap | `@astrojs/sitemap` in `astro.config.mjs` |
| Redirects | `redirects` in `astro.config.mjs`, or host redirects file |

Suggested: `src/layouts/*:src/pages/*:src/components/seo/*:public/robots.txt`

## SvelteKit

| Concern | Where |
|---|---|
| Title and meta | `<svelte:head>` in `+page.svelte` or `+layout.svelte` |
| Redirects | `redirect()` in `+page.server.ts`, or host redirects file |

Suggested: `src/routes/*:src/lib/seo/*:static/robots.txt`

## Remix / React Router v7

| Concern | Where |
|---|---|
| Title and meta | `export const meta` in route modules under `app/routes/` |
| Redirects | `redirect()` in loaders, or host redirects file |

Suggested: `app/routes/*:app/root.tsx:public/robots.txt`

## Gatsby

| Concern | Where |
|---|---|
| Title and meta | `export const Head` in pages and templates |
| Sitemap | `gatsby-plugin-sitemap` |
| Redirects | `createRedirect` in `gatsby-node.js` (recommend only) or host redirects file |

Suggested: `src/pages/*:src/templates/*:src/components/seo*:static/robots.txt`

## Express and other server rendered apps

| Concern | Where |
|---|---|
| Title and meta | View templates (`views/*.ejs`, `*.pug`, `*.hbs`) or a layout partial |
| Redirects | Route handlers (recommend only) |
| robots.txt and sitemap | Static folder (`public/`) or a route |

Suggested: `views/*:public/robots.txt`

## Host level redirect files

| `redirects_format` | File | Shape |
|---|---|---|
| `json` | Any JSON file loaded by the app, e.g. `redirects.json` read in `next.config` | `[{"source", "destination", "permanent"}]` |
| `vercel` | `vercel.json` | `{"redirects": [{"source", "destination", "permanent"}]}` |
| `netlify` | `public/_redirects` or `_redirects` | `source target code` per line |

If the app does not already load a redirects file, adding one needs a `next.config` change, which is build config. Recommend it to the developer instead of patching.

## Signs the site is client side rendered only

- Raw HTML body is an empty root element (`<div id="root"></div>`, `<div id="__next"></div>` with no content)
- Title or meta tags are missing from `curl` output but present in the browser tool
- Create React App or Vite SPA with no SSR framework in `package.json`

Report as high severity, recommend only. The fix is SSR, static generation or prerendering, not meta patches.
