#!/usr/bin/env node
// Offline fixture for testing scripts/wp-export.mjs without touching a live site.
// Serves a fake WordPress REST API on http://127.0.0.1:8899 with the edge cases
// that broke earlier converter versions:
//   - Editor role: users?context=edit returns 403
//   - Markdown-looking brackets ([1], [sic]) next to real links
//   - unregistered shortcodes, paired shortcodes, a shortcode inside <pre><code>
//   - lazy loaded image (data-src + placeholder src + srcset), single quoted src,
//     http variant of the site URL, %20 in filenames, ?ver= query strings
//   - draft with ?p= link, null date_gmt and empty slug
//   - two child pages with the same slug under different parents (/a/faq/, /b/faq/)
//   - Rank Math namespace + getHead
//
// Run (background it, it never exits):
//   node mock-wp-server.mjs
// Then, in a scratch dir with turndown + turndown-plugin-gfm installed:
//   WP_SITE_URL=http://127.0.0.1:8899/ WP_USERNAME=u WP_APP_PASSWORD=p \
//     node wp-export.mjs --out out --status publish,draft
// Expect: posts 2, pages 4, media 3 saved, 2 shortcodes, [sic] warned,
// out/src/content/pages/a/faq.md AND b/faq.md, Markdown links intact.
// Then copy out/src + out/public into an Astro project using the schema in
// references/astro-structure.md and `npm run build`: expect 5 routes, no WARN.

import http from 'node:http';
const S = 'http://127.0.0.1:8899';
const posts = [
  { id: 1, slug: 'hello', status: 'publish', link: `${S}/2024/05/hello/`, date: '2024-05-01T10:00:00', date_gmt: '2024-05-01T08:00:00',
    modified: '2024-05-02T10:00:00', modified_gmt: '2024-05-02T08:00:00', author: 7, categories: [3], tags: [4],
    title: { rendered: 'Don&#8217;t &amp; &#8220;Quote&#8221;' }, excerpt: { rendered: '<p>Short &hellip;</p>' },
    content: { rendered: `<p>See <a href="${S}/about/">about</a> and <a href="https://other.com/x">other</a> [1] [sic].</p>
<p><img src="data:image/svg+xml,placeholder" data-src="http://127.0.0.1:8899/wp-content/uploads/2024/05/my%20pic.jpg" srcset="${S}/wp-content/uploads/2024/05/my%20pic-300x200.jpg 300w" alt="Pic"></p>
<p><img src='${S}/wp-content/uploads/2024/05/b.png?ver=2' alt='B'></p>
<p>[contact-form-7 id="12" title="Contact"]</p>
<p>[myplugin]inner[/myplugin]</p>
<pre><code>[shortcode_example attr="1"]</code></pre>` },
    _embedded: { author: [{ name: 'Jane Doe' }], 'wp:featuredmedia': [{ source_url: `${S}/wp-content/uploads/2024/05/b.png` }] } },
  { id: 2, slug: '', status: 'draft', link: `${S}/?p=2`, date: '2025-01-01T00:00:00', date_gmt: null, modified: '2025-01-01T00:00:00', modified_gmt: null,
    author: 7, categories: [], tags: [], title: { rendered: 'Draft' }, excerpt: { rendered: '' }, content: { rendered: '<p>wip</p>' } },
];
const pages = [
  { id: 10, slug: 'a', status: 'publish', parent: 0, menu_order: 1, link: `${S}/a/`, title: { rendered: 'A' }, content: { rendered: '<p>A</p>' } },
  { id: 11, slug: 'faq', status: 'publish', parent: 10, menu_order: 0, link: `${S}/a/faq/`, title: { rendered: 'FAQ A' }, content: { rendered: '<p>q</p>' } },
  { id: 12, slug: 'b', status: 'publish', parent: 0, menu_order: 2, link: `${S}/b/`, title: { rendered: 'B' }, content: { rendered: '<p>B</p>' } },
  { id: 13, slug: 'faq', status: 'publish', parent: 12, menu_order: 0, link: `${S}/b/faq/`, title: { rendered: 'FAQ B' }, content: { rendered: '<p>q2</p>' } },
];
const send = (res, code, body, extra = {}) => { res.writeHead(code, { 'content-type': 'application/json', 'x-wp-totalpages': '1', ...extra }); res.end(JSON.stringify(body)); };
http.createServer((req, res) => {
  const u = new URL(req.url, S);
  const p = u.pathname;
  if (p.startsWith('/wp-content/uploads/')) { res.writeHead(200); return res.end('IMG' + p); }
  if (p === '/wp-json/') return send(res, 200, { namespaces: ['wp/v2', 'rankmath/v1'] });
  if (p === '/wp-json/wp/v2/users') return u.searchParams.get('context') === 'edit' ? send(res, 403, { code: 'rest_forbidden_context' }) : send(res, 200, [{ id: 7, name: 'Jane Public' }]);
  if (p === '/wp-json/wp/v2/categories') return send(res, 200, [{ id: 3, slug: 'news' }]);
  if (p === '/wp-json/wp/v2/tags') return send(res, 200, [{ id: 4, slug: 'astro' }]);
  if (p === '/wp-json/wp/v2/posts') { const st = (u.searchParams.get('status') || 'publish').split(','); return send(res, 200, posts.filter(x => st.includes(x.status))); }
  if (p === '/wp-json/wp/v2/pages') return send(res, 200, pages);
  if (p === '/wp-json/rankmath/v1/getHead') return send(res, 200, { success: true, head: `<title>SEO &amp; Title</title><meta name="description" content="It's a desc"/><link rel="canonical" href="${u.searchParams.get('url')}"/><meta property="og:image" content="${S}/wp-content/uploads/2024/05/og.jpg"/>` });
  send(res, 404, {});
}).listen(8899, () => console.log('mock up on 8899'));
