# Astro Project Structure

## Folder Layout

```
src/
  (media lives in public/wp/, mirrored from wp-content/uploads)
  components/             # Header, Footer, PostCard, Gallery, Embed
  content/
    posts/YYYY/slug.md
    pages/slug.md
  content.config.ts
  layouts/                # BaseLayout, PostLayout, PageLayout
  pages/
    index.astro
    [...slug].astro       # posts and pages at their original permalinks
    category/[slug]/[...page].astro
    tag/[slug]/[...page].astro
    author/[slug]/[...page].astro
    feed.xml.js           # must be reachable at /feed/ (see SKILL.md Pitfalls, a static `redirects` entry is not enough)
    404.astro
migration/
  old-urls.txt
  new-urls.txt
  unmatched-urls.txt
  shortcodes-todo.md
```

## Content Collection Schema

```ts
// src/content.config.ts
import { defineCollection, z } from 'astro:content';
import { glob } from 'astro/loaders';

// Use the file path as the entry id. By default the glob loader uses the
// frontmatter `slug`, which silently drops child pages that share a slug
// (for example /a/faq/ and /b/faq/).
const pathId = ({ entry }) => entry.replace(/\.mdx?$/, '');

const seo = z.object({
  title: z.string().optional(),
  description: z.string().optional(),
  canonical: z.string().optional(),
  ogImage: z.string().optional(),
}).optional();

const posts = defineCollection({
  loader: glob({ pattern: '**/*.{md,mdx}', base: './src/content/posts', generateId: pathId }),
  schema: z.object({
    title: z.string(),
    slug: z.string(),
    permalink: z.string(),        // original path, e.g. /2024/05/my-post/
    date: z.coerce.date(),
    updated: z.coerce.date().optional(),
    author: z.string(),
    categories: z.array(z.string()).default([]),
    tags: z.array(z.string()).default([]),
    excerpt: z.string().optional(),
    featuredImage: z.string().optional(),
    status: z.enum(['publish', 'draft', 'private']).default('publish'),
    wpId: z.number(),
    seo,
  }),
});

const pages = defineCollection({
  loader: glob({ pattern: '**/*.{md,mdx}', base: './src/content/pages', generateId: pathId }),
  schema: z.object({
    title: z.string(),
    slug: z.string(),
    permalink: z.string(),
    parent: z.string().optional(),
    menuOrder: z.number().default(0),
    status: z.enum(['publish', 'draft', 'private']).default('publish'),
    wpId: z.number(),
    seo,
  }),
});

export const collections = { posts, pages };
```

## Permalink Routing

Store the original permalink in frontmatter and build routes from it. This keeps URLs identical no matter what permalink structure WordPress used.

```astro
---
// src/pages/[...slug].astro
import { getCollection } from 'astro:content';
export async function getStaticPaths() {
  const posts = await getCollection('posts', p => p.data.status === 'publish');
  const pages = await getCollection('pages', p => p.data.status === 'publish');
  return [...posts, ...pages].map(entry => ({
    params: { slug: entry.data.permalink.replace(/^\/|\/$/g, '') },
    props: { entry },
  }));
}
---
```

## astro.config.mjs Essentials

```js
import { defineConfig } from 'astro/config';
import sitemap from '@astrojs/sitemap';
import mdx from '@astrojs/mdx';

export default defineConfig({
  site: 'https://example.com',
  trailingSlash: 'always',
  integrations: [mdx(), sitemap()],
  redirects: {
    // filled from migration/unmatched-urls.txt
    // static builds turn these into HTML meta refresh pages, not HTTP 301s
    // '/old-path/': '/new-path/',
  },
});
```
