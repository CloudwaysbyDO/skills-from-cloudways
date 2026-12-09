#!/usr/bin/env node
// Parity check: compare the live WordPress site with the Astro build, page by page.
//
// For each path it loads both sites in headless Chrome at the same viewport, scrolls
// through the page (so scroll-reveal animations and lazy images run), then records:
//   HTTP status, <title>, page height, visible-text word overlap, broken images
// and saves a full-page screenshot of each side.
//
// It is a proxy for "looks the same", NOT a pixel diff: a wrong colour, font or image
// that keeps the height unchanged still passes, and word overlap ignores order.
// Say so when reporting, and look at the screenshots yourself.
//
// Usage (run in a scratch dir with puppeteer installed):
//   npm i puppeteer
//   WP_URL=https://old-site.example ASTRO_URL=http://127.0.0.1:4321 \
//   PATHS=/,/news/,/some-post/,/category/x/,/no-such-page/ \
//   OUT=./screens WIDTH=1440 [CHROME=/path/to/chrome-headless-shell] node parity-check.mjs
//
// Run it twice: WIDTH=1440 (desktop) and WIDTH=390 (phone).
// ASTRO_URL can be `astro preview` locally or the deployed temporary domain.
import puppeteer from 'puppeteer';
import fs from 'node:fs';

const WP = (process.env.WP_URL || '').replace(/\/$/, '');
const AS = (process.env.ASTRO_URL || 'http://127.0.0.1:4321').replace(/\/$/, '');
const OUT = process.env.OUT || './screens';
const WIDTH = Number(process.env.WIDTH || 1440);
const paths = (process.env.PATHS || '/').split(',').map((p) => p.trim()).filter(Boolean);
if (!WP) { console.error('Set WP_URL (the live WordPress site) and PATHS'); process.exit(1); }
fs.mkdirSync(OUT, { recursive: true });

const browser = await puppeteer.launch({
  headless: process.env.CHROME ? 'shell' : true,
  executablePath: process.env.CHROME || undefined,
  args: ['--no-sandbox'],
});

async function capture(base, p, tag) {
  const page = await browser.newPage();
  await page.setViewport({ width: WIDTH, height: 900 });
  const res = await page.goto(base + p, { waitUntil: 'networkidle2', timeout: 60000 });
  await page.evaluate(async () => {
    for (let y = 0; y < document.documentElement.scrollHeight; y += 400) {
      window.scrollTo(0, y);
      await new Promise((r) => setTimeout(r, 120));
    }
    window.scrollTo(0, 0);
  });
  await new Promise((r) => setTimeout(r, 1200));
  const info = await page.evaluate(() => ({
    h: document.documentElement.scrollHeight,
    title: document.title,
    overflowX: document.documentElement.scrollWidth > innerWidth,
    text: document.body.innerText.replace(/\s+/g, ' ').trim(),
    broken: [...document.images].filter((i) => i.complete && i.naturalWidth === 0).map((i) => i.getAttribute('src')),
  }));
  const file = `${(p.replace(/\//g, '_') || '_')}-${tag}-${WIDTH}.jpg`;
  await page.screenshot({ path: `${OUT}/${file}`, fullPage: true, type: 'jpeg', quality: 50 });
  await page.close();
  return { status: res.status(), file, ...info };
}

const words = (s) => new Set(s.toLowerCase().split(/\W+/).filter((w) => w.length > 2));
const rows = [];
for (const p of paths) {
  try {
    const a = await capture(WP, p, 'wp');
    const b = await capture(AS, p, 'astro');
    const wa = words(a.text), wb = words(b.text);
    const shared = [...wa].filter((w) => wb.has(w)).length;
    rows.push({
      path: p, wpStatus: a.status, astroStatus: b.status, wpH: a.h, astroH: b.h,
      textSim: (shared / Math.max(1, new Set([...wa, ...wb]).size)).toFixed(2),
      sameTitle: a.title === b.title, astroOverflowX: b.overflowX,
      wpBroken: a.broken.length, astroBroken: b.broken.length,
    });
  } catch (e) {
    rows.push({ path: p, error: e.message.slice(0, 120) });
  }
}
await browser.close();
console.table(rows);
fs.writeFileSync(`${OUT}/parity-${WIDTH}.json`, JSON.stringify(rows, null, 2));
