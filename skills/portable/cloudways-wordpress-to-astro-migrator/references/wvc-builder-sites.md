# Cloudways WP AI Builder (WVC) sites

Detect: theme `wvc-theme`, post type `wvc_template`, REST namespace `wvc/v1`, page roots `<div id="<page>-root">`,
`data-wvc-dynamic="MenuProvider|PostsProvider|FormProvider"` placeholders, CSS at
`/wp-content/uploads/wvc-builds/build_/<Page>/<Page>.css`.

The pages are React + Tailwind (shadcn tokens). `content.rendered` flattens to Markdown without layout, and the
SSR HTML has skeletons where the dynamic providers go. Do not rebuild the design by hand. Capture and template it:

1. **Capture the hydrated DOM.** Load each builder page plus one single post in a browser, scroll to the bottom,
   wait for the providers to finish, then save `document.querySelector('[id$="-root"]').outerHTML` to
   `migration/hydrated/<page>.html`. The root includes the header and footer. The shared browser can drop the
   connection on long pages: retry per page, or use local puppeteer (see Pitfalls).
2. **CSS.** Every page CSS file was byte-identical (one full Tailwind build). Keep one copy as `public/wvc/wvc.css`
   plus `wvc-theme/style.css` as `theme.css`. Check with md5sum before deduping.
3. **Generate templates** with `scripts/build-templates.py`. Copy it into the project's `migration/` and run it
   from the project root. It reads everything from the project, with nothing site-specific in the script: the
   site URL from `src/data/wp.json` (`site.url`, or `--site-url`), the pages from `migration/hydrated/*.html`,
   the sample post by matching the `<h1>` of `post.html` to an exported title, and the archive source by
   picking the list page with the most templatable header fields (`--archive-from <page>` to override). The
   script:
   - rewrites site and upload URLs to `/` and `/wp/`
   - drops `data-wvc-srcset` / `data-wvc-sizes` (builder junk that looks like file paths)
   - turns framer-motion snapshots `style="opacity:0;transform:translateY(Npx)"` into `data-reveal="N"`.
     Captured below-the-fold elements are frozen invisible otherwise. The layout's script animates them only
     when JS runs, so content stays visible without JS.
   - **slot-templates PostsProvider lists**: each list is the newest N posts. Every card slot becomes
     `%%k.field%%` (url, title, excerpt, img, cat, date_iso/long/short, author, avatar), segmented by each post's
     first unique marker. Substitutions only hit whole text nodes or whole attribute values.
   - **round-trip checks** every list: refilling with the captured posts must reproduce the snapshot exactly,
     and the captured posts must be the newest N. Exit code 1 on mismatch.
   - builds the single-post template (`%%content%%` split point, category and tag chip loops found by the
     sample post's own category and tag names, and a tags block that is dropped when a post has no tags) and
     an archive template from a list page's card grid for category, tag, author and 404 pages (its section
     heading, eyebrow and description become `%%heading%%`, `%%eyebrow%%`, `%%desc%%`).
4. **Astro** renders `fillSlots(tpl, posts)` with `<Fragment set:html>`. The post page renders
   `before + <Content/> + after`. Markdown output lands directly inside the `[&>h2]:...` wrapper, so the
   builder's typography classes still apply.
5. **Verify parity**: compare page height and visible text with the live site at the same viewport.

Builder behaviours seen so far (check each one on the site you are migrating):
- The single-post template can hard-code the reading time (for example "3 min read" on every post). Compute a
  real reading time and tell the user.
- FormProvider field names can be unrelated to their labels (builder-generated). There is no backend after
  migration: wire up a form service or a mailto fallback to the site's own contact address, and record it as
  a TODO.
- The mobile menu is a Radix sheet. Replace it with a small toggle script on `[data-slot="sheet-trigger"]`.
- The archive pages (category, tag, author) use the plain theme template, not the builder. Reusing a list
  page's card layout looks consistent. Mention the change.
