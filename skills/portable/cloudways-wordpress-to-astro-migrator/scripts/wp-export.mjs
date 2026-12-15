#!/usr/bin/env node
// Export WordPress posts and pages to Astro Content Collections.
//
// Usage (run from the Astro project root):
//   npm i -D turndown turndown-plugin-gfm
//   node wp-export.mjs --out . [--types posts,pages] [--no-media] [--status publish]
//                      [--seo auto|yoast|rankmath|none] [--site <name>] [--uploads <dir>]
//   --uploads <dir>  local copy of wp-content/uploads (scripts/sftp-access.sh pull). Media is copied from it first
//                    and only fetched over HTTP when missing. Preferred: faster, and no bot challenge.
//
// Credentials, first match wins:
//   --site <name>  uses WP_URL_<name> + WP_BASIC_AUTH_<name> (wordpress-mcp-auth format,
//                  read from the environment, ~/.hermes/.env or ~/.openclaw/.env)
//   WP_SITE_URL + WP_BASIC_AUTH ("Basic ...")
//   WP_SITE_URL + WP_USERNAME + WP_APP_PASSWORD
// Read only. Only sends GET requests. Never writes to WordPress.
//
// Writes:
//   src/content/posts/YYYY/<slug>.md
//   src/content/pages/<permalink path>.md      (nested, so child pages never collide)
//   public/wp/<uploads path>                   only media referenced by content
//   migration/exported-permalinks.txt          published permalinks, for the Phase 5 URL diff
//   migration/shortcodes-todo.md               unknown shortcodes left as HTML comments
//   migration/media-failed.txt                 only if downloads failed
//   migration/warnings.txt                     only if there were warnings
//
// Notes:
// - Shortcodes are handled on the HTML before Turndown, so Markdown links and
//   images are never touched and code blocks are skipped.
// - Rank Math SEO needs "Headless CMS Support" enabled in Rank Math, General
//   Settings, Others. Yoast exposes yoast_head_json by default.
// - Editor accounts cannot list users with context=edit. The script falls back
//   to embedded author data.

import fs from 'node:fs/promises';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import TurndownService from 'turndown';
import { gfm } from 'turndown-plugin-gfm';

// Cloudways bot protection serves a JS challenge to the default Node User-Agent.
const UA = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36';
const _fetch = globalThis.fetch;
globalThis.fetch = (url, opts = {}) => _fetch(url, { ...opts, headers: { 'User-Agent': UA, ...(opts.headers || {}) } });

const args = Object.fromEntries(
  process.argv.slice(2).map((a, i, all) =>
    a.startsWith('--') ? [a.slice(2), all[i + 1] && !all[i + 1].startsWith('--') ? all[i + 1] : true] : []
  ).filter(e => e.length)
);

function dotenv(file) {
  const out = {};
  try {
    const text = readFileSync(file, 'utf8');
    for (const line of text.split('\n')) {
      const m = line.match(/^([A-Za-z_][A-Za-z0-9_]*)=(.*)$/);
      if (m) out[m[1]] = m[2].trim().replace(/^(['"])(.*)\1$/, '$2');
    }
  } catch {}
  return out;
}
// Hermes: ~/.hermes/.env. OpenClaw: variables arrive in process.env (skills.entries.<key>.env),
// or from $OPENCLAW_STATE_DIR/.env / ~/.openclaw/.env if present. process.env wins.
function runtimeEnv() {
  const home = os.homedir();
  const oc = path.join(process.env.OPENCLAW_STATE_DIR || path.join(home, '.openclaw'), '.env');
  return { ...dotenv(oc), ...dotenv(path.join(home, '.hermes/.env')) };
}
const ENV = { ...runtimeEnv(), ...process.env };
const SITE_NAME = typeof args.site === 'string' ? args.site : '';
const SITE = ((SITE_NAME ? ENV[`WP_URL_${SITE_NAME}`] : ENV.WP_SITE_URL) || '').replace(/\/$/, '');
const AUTH = SITE_NAME
  ? (ENV[`WP_BASIC_AUTH_${SITE_NAME}`] || '')
  : (ENV.WP_BASIC_AUTH || (ENV.WP_USERNAME && ENV.WP_APP_PASSWORD
      ? 'Basic ' + Buffer.from(`${ENV.WP_USERNAME}:${ENV.WP_APP_PASSWORD}`).toString('base64') : ''));
const OUT = path.resolve(args.out || '.');
const TYPES = (args.types || 'posts,pages').split(',');
const STATUS = args.status || 'publish';
const MEDIA = !args['no-media'];
const UPLOADS = typeof args.uploads === 'string' ? path.resolve(args.uploads) : '';  // --uploads <dir>: mirror of wp-content/uploads
const SEO_MODE = args.seo || 'auto';

if (!SITE || !AUTH.startsWith('Basic ')) {
  console.error(SITE_NAME
    ? `Missing WP_URL_${SITE_NAME} or WP_BASIC_AUTH_${SITE_NAME}. Run the Phase 0 access check first.`
    : 'Missing WP_SITE_URL plus WP_BASIC_AUTH or WP_USERNAME/WP_APP_PASSWORD. Run the Phase 0 access check first.');
  process.exit(1);
}

const SITE_URL = new URL(SITE);
const escapeRe = s => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const HOST_RE = `(?:https?:)?//(?:www\\.)?${escapeRe(SITE_URL.host.replace(/^www\./, ''))}`;
const UPLOADS_RE = new RegExp(`^(?:${HOST_RE})?/wp-content/uploads/`, 'i');
const SITE_RE = new RegExp(`^${HOST_RE}(?=[/?#]|$)`, 'i');

const td = new TurndownService({ headingStyle: 'atx', codeBlockStyle: 'fenced', bulletListMarker: '-' });
td.use(gfm);
td.keep(['iframe', 'video', 'audio']);

const shortcodeLog = new Map();
const mediaQueue = new Map();
const warnings = [];
const warn = msg => { warnings.push(msg); console.warn(`warning: ${msg}`); };
const sleep = ms => new Promise(r => setTimeout(r, ms));

async function wp(endpoint, params = {}, namespace = 'wp/v2') {
  const url = new URL(`${SITE}/wp-json/${namespace}/${endpoint}`);
  Object.entries(params).forEach(([k, v]) => url.searchParams.set(k, v));
  for (let attempt = 1; attempt <= 4; attempt++) {
    let res;
    try {
      res = await fetch(url, { headers: { Authorization: AUTH } });
    } catch (e) {
      if (attempt === 4) throw new Error(`${e.message} on ${url}`);
      await sleep(1000 * attempt);
      continue;
    }
    if (res.ok) return { data: await res.json(), totalPages: Number(res.headers.get('x-wp-totalpages') || 1) };
    if (res.status === 400 && params.page > 1) return { data: [], totalPages: 0 };
    // Only rate limits and server errors are worth retrying. 401, 403 and 404 fail fast.
    const retryable = res.status === 429 || res.status >= 500;
    if (!retryable || attempt === 4) {
      const err = new Error(`${res.status} on ${url}`);
      err.status = res.status;
      throw err;
    }
    await sleep(1000 * attempt);
  }
}

async function all(endpoint, params = {}) {
  const out = [];
  let page = 1, totalPages = 1;
  do {
    const r = await wp(endpoint, { per_page: 100, page, ...params });
    out.push(...r.data);
    totalPages = r.totalPages;
    page++;
  } while (page <= totalPages);
  return out;
}

const NAMED = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', hellip: '…', ndash: '–', mdash: '—',
  lsquo: '‘', rsquo: '’', ldquo: '“', rdquo: '”', laquo: '«', raquo: '»', copy: '©', reg: '®', trade: '™' };
const decode = s => String(s ?? '').replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, (m, e) => {
  if (e[0] !== '#') return NAMED[e.toLowerCase()] ?? m;
  const n = e[1].toLowerCase() === 'x' ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
  return n > 0 && n <= 0x10ffff ? String.fromCodePoint(n) : m;
});
const stripTags = s => decode(String(s || '').replace(/<[^>]+>/g, '')).replace(/\s+/g, ' ').trim();
const yamlStr = s => JSON.stringify(String(s ?? ''));

// ---------- URLs and media ----------

function rewriteUrl(url) {
  const clean = url.split(/[?#]/)[0];
  const m = clean.match(UPLOADS_RE);
  if (m) {
    const rel = clean.slice(m[0].length);
    mediaQueue.set(`${SITE_URL.origin}/wp-content/uploads/${rel}`, rel);
    return `/wp/${rel}`;
  }
  return url.replace(SITE_RE, '') || '/';
}

function rewriteMedia(html) {
  // Lazy load plugins put the real image in data-src and a placeholder in src.
  // srcset and sizes are dropped because Turndown does not keep them in Markdown.
  html = html.replace(/<img\b[^>]*>/gi, tag => {
    const lazy = tag.match(/\sdata-(?:lazy-)?src=(["'])(.*?)\1/i);
    if (lazy) tag = tag.replace(/\ssrc=(["']).*?\1/i, '').replace(/^<img\b/i, `<img src="${lazy[2]}"`);
    return tag.replace(/\s(?:data-(?:lazy-)?)?srcset=(["']).*?\1/gi, '').replace(/\ssizes=(["']).*?\1/gi, '');
  });
  return html.replace(/(\s)(src|href|poster)=(["'])(.*?)\3/gi, (m, sp, attr, q, val) => `${sp}${attr}=${q}${rewriteUrl(val)}${q}`);
}

// ---------- Shortcodes (on HTML, before Turndown) ----------

const KNOWN_SHORTCODES = new Set(['gallery', 'audio', 'video', 'playlist', 'caption', 'embed', 'contact-form-7',
  'contact-form', 'gravityform', 'wpforms', 'ninja_form', 'fluentform', 'mc4wp_form', 'woocommerce_cart',
  'products', 'product', 'button', 'su_button', 'tabs', 'tab', 'accordion', 'toggle', 'row', 'column', 'col',
  'vc_row', 'vc_column', 'vc_column_text', 'et_pb_section', 'et_pb_row', 'et_pb_column', 'et_pb_text',
  'elementor-template', 'rev_slider', 'smartslider3', 'table', 'toc', 'spoiler', 'quote', 'pullquote']);

function extractShortcodes(html, slug) {
  const found = [];
  const closers = new Set([...html.matchAll(/\[\/([a-zA-Z][\w-]*)\]/g)].map(m => m[1].toLowerCase()));
  // Split out <pre>, <code>, <script> and <style> so shortcode examples and
  // CSS attribute selectors / JS array indexes ([data-x], [i]) are not touched.
  const parts = html.split(/(<pre\b[\s\S]*?<\/pre>|<code\b[\s\S]*?<\/code>|<script\b[\s\S]*?<\/script>|<style\b[\s\S]*?<\/style>)/i);
  // Only text between tags: Tailwind classes like grid-rows-[auto_auto] live in attributes.
  const out = parts.map((part, i) => i % 2 ? part : part.replace(/(^|>)([^<]*)/g, (_, gt, text) => gt + text.replace(
    /\[(\/?)([a-zA-Z][\w-]*)((?:\s[^\]]*)?)\](?!\()/g,
    (match, close, name, attrs) => {
      const lower = name.toLowerCase();
      const looksLikeShortcode = close || attrs.trim() || closers.has(lower) || /[_-]/.test(name) || KNOWN_SHORTCODES.has(lower);
      if (!looksLikeShortcode) {
        warn(`possible shortcode left as text in ${slug}: ${match}`);
        return match;
      }
      if (['caption', 'embed'].includes(lower)) return '';
      if (!shortcodeLog.has(lower)) shortcodeLog.set(lower, new Set());
      shortcodeLog.get(lower).add(slug);
      found.push(match);
      return `WPSHORTCODE${found.length - 1}X`;
    }
  )));
  return { html: out.join(''), found };
}

const restoreShortcodes = (md, found) =>
  md.replace(/WPSHORTCODE(\d+)X/g, (_, i) => `<!-- shortcode: ${found[Number(i)].replace(/--/g, '')} -->`);

// ---------- SEO ----------

let rankMathAvailable = false;

function parseHead(head) {
  const meta = (attr, name) => {
    const tag = head.match(new RegExp(`<meta[^>]+${attr}=["']${escapeRe(name)}["'][^>]*>`, 'i'))?.[0];
    const v = tag?.match(/content=(["'])(.*?)\1/i)?.[2];
    return v ? decode(v) : undefined;
  };
  const title = head.match(/<title[^>]*>([\s\S]*?)<\/title>/i)?.[1];
  const canonical = head.match(/<link[^>]+rel=["']canonical["'][^>]*>/i)?.[0].match(/href=(["'])(.*?)\1/i)?.[2];
  return {
    title: title ? decode(title).trim() : undefined,
    description: meta('name', 'description') || meta('property', 'og:description'),
    canonical,
    ogImage: meta('property', 'og:image'),
  };
}

async function seoFor(it) {
  if (SEO_MODE === 'none') return {};
  const y = it.yoast_head_json;
  if (y && (SEO_MODE === 'auto' || SEO_MODE === 'yoast')) {
    return { title: y.title, description: y.description || y.og_description, canonical: y.canonical, ogImage: y.og_image?.[0]?.url };
  }
  if (rankMathAvailable && (SEO_MODE === 'auto' || SEO_MODE === 'rankmath')) {
    try {
      const { data } = await wp('getHead', { url: it.link }, 'rankmath/v1');
      if (data?.success && data.head) return parseHead(data.head);
    } catch (e) {
      rankMathAvailable = false;
      warn(`Rank Math getHead failed (${e.message}). Enable Headless CMS Support in Rank Math. SEO fields skipped from here on.`);
    }
  }
  return {};
}

// ---------- Export ----------

function permalinkFor(it, type) {
  const plain = /[?&](p|page_id)=\d+/.test(it.link);
  if (it.status !== 'publish') return `/drafts/${type}/${it.id}/`;
  if (plain) {
    warn(`${type} ${it.id} has a plain permalink (${it.link}). Using /${it.slug}/. Add a redirect if needed.`);
    return `/${it.slug}/`;
  }
  return new URL(it.link).pathname;
}

async function exportType(type, lookups, permalinks) {
  const items = await all(type, { status: STATUS, context: 'edit', _embed: 1 });
  const dir = path.join(OUT, 'src/content', type);
  const pageSlugs = Object.fromEntries(items.map(p => [p.id, p.slug]));
  for (const it of items) {
    const permalink = permalinkFor(it, type);
    if (it.status === 'publish') permalinks.push(permalink);
    const slugForLog = it.slug || String(it.id);
    const { html, found } = extractShortcodes(rewriteMedia(it.content?.rendered || ''), slugForLog);
    if (type === 'pages' && /elementor|et_pb_|vc_row/.test(it.content?.rendered || '')) warn(`page builder markup in ${type}/${slugForLog}, expect a manual rebuild`);
    const body = restoreShortcodes(td.turndown(html), found);
    const seo = await seoFor(it);
    const fm = [
      '---',
      `title: ${yamlStr(stripTags(it.title?.rendered))}`,
      `slug: ${yamlStr(it.slug)}`,
      `permalink: ${yamlStr(permalink)}`,
      `wpId: ${it.id}`,
      `status: ${yamlStr(it.status)}`,
    ];
    if (type === 'posts') {
      const hasGmt = it.date_gmt && !it.date_gmt.startsWith('0000');
      const author = it._embedded?.author?.[0]?.name || lookups.users[it.author] || '';
      fm.push(
        `date: ${yamlStr(hasGmt ? `${it.date_gmt}Z` : it.date)}`,
        `updated: ${yamlStr(it.modified_gmt ? `${it.modified_gmt}Z` : it.modified)}`,
        `author: ${yamlStr(author)}`,
        `categories: ${JSON.stringify((it.categories || []).map(id => lookups.categories[id]).filter(Boolean))}`,
        `tags: ${JSON.stringify((it.tags || []).map(id => lookups.tags[id]).filter(Boolean))}`,
        `excerpt: ${yamlStr(stripTags(it.excerpt?.rendered))}`
      );
      const fi = it._embedded?.['wp:featuredmedia']?.[0]?.source_url;
      if (fi) fm.push(`featuredImage: ${yamlStr(rewriteUrl(fi))}`);
    } else {
      fm.push(`menuOrder: ${it.menu_order || 0}`);
      if (it.parent) fm.push(`parent: ${yamlStr(pageSlugs[it.parent] || String(it.parent))}`);
    }
    const seoFields = Object.entries({
      title: seo.title && decode(seo.title),
      description: seo.description && decode(seo.description),
      canonical: seo.canonical,
      ogImage: seo.ogImage && rewriteUrl(seo.ogImage),
    }).filter(([, v]) => v);
    if (seoFields.length) fm.push('seo:', ...seoFields.map(([k, v]) => `  ${k}: ${yamlStr(v)}`));
    fm.push('---', '');

    let file;
    if (type === 'posts') {
      file = path.join(dir, String(new Date(it.date).getFullYear()), `${it.slug || it.id}.md`);
    } else {
      const rel = permalink.replace(/^\/|\/$/g, '') || 'index';
      file = path.join(dir, `${rel}.md`);
    }
    if (!path.resolve(file).startsWith(dir + path.sep)) { warn(`unsafe path for ${type} ${it.id}, skipped`); continue; }
    await fs.mkdir(path.dirname(file), { recursive: true });
    await fs.writeFile(file, fm.join('\n') + body + '\n');
  }
  console.log(`${type}: ${items.length} exported`);
  return items.length;
}

async function downloadMedia() {
  const base = path.join(OUT, 'public/wp');
  let ok = 0, fromMirror = 0;
  const failed = [];
  const entries = [...mediaQueue.entries()];
  for (let i = 0; i < entries.length; i += 8) {
    await Promise.all(entries.slice(i, i + 8).map(async ([url, rel]) => {
      let dest;
      try { dest = path.join(base, decodeURIComponent(rel)); } catch { dest = path.join(base, rel); }
      if (!path.resolve(dest).startsWith(base + path.sep)) { failed.push(`${url} (unsafe path)`); return; }
      try { await fs.access(dest); ok++; return; } catch {}
      if (UPLOADS) {  // local mirror of wp-content/uploads (pulled over SFTP): copy, no HTTP
        try {
          const src = path.join(UPLOADS, decodeURIComponent(rel));
          if (path.resolve(src).startsWith(UPLOADS + path.sep)) {
            await fs.access(src);
            await fs.mkdir(path.dirname(dest), { recursive: true });
            await fs.copyFile(src, dest);
            ok++; fromMirror++; return;
          }
        } catch {}
      }
      try {
        const res = await fetch(url);
        if (!res.ok) throw new Error(String(res.status));
        await fs.mkdir(path.dirname(dest), { recursive: true });
        await fs.writeFile(dest, Buffer.from(await res.arrayBuffer()));
        ok++;
      } catch (e) { failed.push(`${url} (${e.message})`); }
    }));
  }
  console.log(`media: ${ok} saved${UPLOADS ? ` (${fromMirror} from the SFTP mirror)` : ''}, ${failed.length} failed`);
  if (failed.length) await fs.writeFile(path.join(OUT, 'migration/media-failed.txt'), failed.join('\n') + '\n');
}

async function loadUsers() {
  try {
    return await all('users', { context: 'edit' });
  } catch (e) {
    if (e.status !== 401 && e.status !== 403) throw e;
    warn('users?context=edit not allowed for this role (Editor). Using embedded and public author data.');
    try { return await all('users'); } catch { return []; }
  }
}

async function detectRankMath() {
  if (SEO_MODE !== 'auto' && SEO_MODE !== 'rankmath') return;
  try {
    const res = await fetch(`${SITE}/wp-json/`, { headers: { Authorization: AUTH } });
    const index = res.ok ? await res.json() : {};
    rankMathAvailable = (index.namespaces || []).includes('rankmath/v1');
  } catch {}
  if (SEO_MODE === 'rankmath' && !rankMathAvailable) warn('--seo rankmath given but the rankmath/v1 namespace is not exposed');
}

async function main() {
  await fs.mkdir(path.join(OUT, 'migration'), { recursive: true });
  const [users, categories, tags] = await Promise.all([loadUsers(), all('categories'), all('tags')]);
  await detectRankMath();
  const lookups = {
    users: Object.fromEntries(users.map(u => [u.id, u.name])),
    categories: Object.fromEntries(categories.map(c => [c.id, c.slug])),
    tags: Object.fromEntries(tags.map(t => [t.id, t.slug])),
  };
  const permalinks = [];
  for (const t of TYPES) await exportType(t, lookups, permalinks);
  if (MEDIA) await downloadMedia();

  await fs.writeFile(path.join(OUT, 'migration/exported-permalinks.txt'), [...new Set(permalinks)].sort().join('\n') + '\n');
  const report = ['# Shortcodes to handle', ''];
  for (const [name, slugs] of shortcodeLog) report.push(`- \`[${name}]\` in ${slugs.size} items: ${[...slugs].slice(0, 10).join(', ')}`);
  await fs.writeFile(path.join(OUT, 'migration/shortcodes-todo.md'), report.join('\n') + '\n');
  console.log(`shortcodes: ${shortcodeLog.size} distinct, see migration/shortcodes-todo.md`);
  if (warnings.length) {
    await fs.writeFile(path.join(OUT, 'migration/warnings.txt'), warnings.join('\n') + '\n');
    console.log(`warnings: ${warnings.length}, see migration/warnings.txt`);
  }
}

main().catch(e => { console.error(e.message); process.exit(1); });
