#!/usr/bin/env python3
"""Turn hydrated WVC (Cloudways AI builder) page snapshots into Astro templates.

Nothing site-specific is hard-coded. Everything is read from the project:

Input : migration/hydrated/<page>.html   rendered DOM of each page root, captured in a browser.
                                          One file per builder page (file name = page name) plus
                                          post.html, a captured single post.
        src/content/posts/**.md           exported posts (for slot detection)
        src/data/wp.json                  {site:{url}, categories, tags, authors} from the REST API
Output: src/wvc/<page>.html               templates with %%tokens%%
        src/wvc/archive.html, archive-card.html
        src/wvc/manifest.json             slot counts, chip classes
        migration/template-media.txt      upload paths referenced by templates

Usage (from the project root, after copying this file to migration/):
  python3 migration/build-templates.py [--site-url URL] [--archive-from PAGE] [--post-snapshot post]

Every list template is round-trip checked: refilling it with the posts it was
captured with must reproduce the snapshot byte for byte. Exit code 1 otherwise.
"""
import argparse, glob, html as H, json, os, re, sys
from datetime import datetime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SNAP = os.path.join(ROOT, 'migration/hydrated')
OUT = os.path.join(ROOT, 'src/wvc')

ap = argparse.ArgumentParser()
ap.add_argument('--site-url', help='WordPress site URL (default: site.url in src/data/wp.json, then $WP_SITE_URL)')
ap.add_argument('--archive-from', help='list page whose card grid becomes the archive template (default: auto)')
ap.add_argument('--post-snapshot', default='post', help='snapshot name of the captured single post (default: post)')
args = ap.parse_args()

wp = json.load(open(os.path.join(ROOT, 'src/data/wp.json')))
SITE = (args.site_url or wp.get('site', {}).get('url') or os.environ.get('WP_SITE_URL') or '').rstrip('/')
if not SITE:
    sys.exit('No site URL: pass --site-url or set site.url in src/data/wp.json')
CAT = {c['slug']: c['name'] for c in wp['categories']}
TAG = {t['slug']: t['name'] for t in wp['tags']}
AUTHOR_AVATAR = {a['name']: a.get('avatar', '') for a in wp['authors']}
os.makedirs(OUT, exist_ok=True)


def esc(s):
    return H.escape(s, quote=False).replace('"', '&quot;')


def load_posts():
    posts = []
    for dp, _, fs in os.walk(os.path.join(ROOT, 'src/content/posts')):
        for f in fs:
            if not f.endswith('.md'):
                continue
            fm = open(os.path.join(dp, f)).read().split('---')[1]
            g = lambda k: (re.search(rf'^{k}: (.*)$', fm, re.M) or [None, 'null'])[1]
            posts.append(dict(
                slug=json.loads(g('slug')), title=json.loads(g('title')), permalink=json.loads(g('permalink')),
                excerpt=json.loads(g('excerpt')), date=json.loads(g('date')), author=json.loads(g('author')),
                cats=json.loads(g('categories')), tags=json.loads(g('tags')), wpId=int(g('wpId')),
                img=json.loads(g('featuredImage')) if g('featuredImage') != 'null' else '',
                status=json.loads(g('status')),
            ))
    return sorted([p for p in posts if p['status'] == 'publish'], key=lambda p: (p['date'], p['wpId']), reverse=True)


def fields(p):
    d = datetime.fromisoformat(p['date'].replace('Z', '+00:00'))
    return {
        'url': p['permalink'], 'title': esc(p['title']), 'excerpt': esc(p['excerpt']), 'img': p['img'],
        'cat': esc(CAT.get(p['cats'][0], p['cats'][0]) if p['cats'] else ''),
        'date_iso': d.strftime('%Y-%m-%dT%H:%M:%S'), 'date_long': f"{d.strftime('%B')} {d.day}, {d.year}",
        'date_short': f"{d.strftime('%b')} {d.day}, {d.year}", 'date_upper': f"{d.strftime('%b').upper()} {d.day}, {d.year}",
        'author': esc(p['author']),
        'avatar': esc(AUTHOR_AVATAR.get(p['author'], '')),
    }


def common(h):
    for base in {SITE, SITE.replace('https://', 'http://'), re.sub(r'^(https?://)', r'\1www.', SITE)}:
        h = h.replace(f'{base}/wp-content/uploads/', '/wp/')
        h = h.replace(f'{base}/', '/').replace(f'{base}"', '/"')
    h = h.replace('<!-- -->', '')
    h = re.sub(r' data-wvc-(?:srcset|sizes)="[^"]*"', '', h)  # builder-only attributes
    # scroll-reveal snapshots: visible by default, animated only when JS runs
    h = re.sub(r' style="opacity: ?0;? ?(?:transform: ?translateY\((\d+)px\);?)?"',
               lambda m: f' data-reveal="{m.group(1) or 0}"', h)
    h = h.replace(' style="opacity: 1; transform: none;"', '')
    return h


def elem_end(s, i, tag):
    depth = 0
    for m in re.finditer(rf'<(/?){tag}\b[^>]*>', s[i:]):
        depth += -1 if m.group(1) else 1
        if depth == 0:
            return i + m.end()
    raise ValueError('unclosed ' + tag)


def text_sub(seg, value, token):
    """Replace value only where it is a whole text node or a whole attribute value."""
    if not value:
        return seg
    v = re.escape(value)
    seg = re.sub(rf'>(\s*){v}(\s*)<', lambda m: f'>{m.group(1)}{token}{m.group(2)}<', seg)
    return re.sub(rf'="{v}"', f'="{token}"', seg)


def provider_region(h):
    start = h.rfind('<div', 0, h.find('data-wvc-dynamic="PostsProvider"'))
    return start, elem_end(h, start, 'div')


def slotify(h, posts, name):
    start, end = provider_region(h)
    region = h[start:end]
    by_url = {p['permalink']: p for p in posts}
    seq = []
    for m in re.finditer(r'href="(/[^"#?]+/)"', region):
        if m.group(1) in by_url and m.group(1) not in seq:
            seq.append(m.group(1))
    if not seq:
        return h, []
    slots = [by_url[u] for u in seq]
    starts = []
    for p in slots:
        f = fields(p)
        cands = [region.find(x) for x in (f'href="{f["url"]}"', f'>{f["title"]}<', f'"{f["title"]}"', f'src="{f["img"]}"') if x]
        # start a card at the <img that holds its src, so attributes before src (alt="<title>") land in the
        # same segment and get templated too; otherwise card k keeps card k's alt in segment k-1 literally
        si = region.find(f'src="{f["img"]}"') if f['img'] else -1
        if si >= 0:
            cands.append(region.rfind('<img', 0, si))
        starts.append(min(c for c in cands if c >= 0))
    assert starts == sorted(starts), f'{name}: slots out of order'
    out = region[:starts[0]]
    for k, p in enumerate(slots):
        seg = region[starts[k]:(starts[k + 1] if k + 1 < len(slots) else len(region))]
        f = fields(p)
        seg = seg.replace(f'href="{f["url"]}"', f'href="%%{k}.url%%"')
        if f['img']:
            seg = seg.replace(f'src="{f["img"]}"', f'src="%%{k}.img%%"')
        for key in ('title', 'excerpt', 'cat', 'date_iso', 'date_long', 'date_short', 'date_upper', 'author', 'avatar'):
            seg = text_sub(seg, f[key], f'%%{k}.{key}%%')
        out += seg
    return h[:start] + out + h[end:], slots


def fill_slots(tpl, posts):
    return re.sub(r'%%(\d+)\.([a-z_]+)%%',
                  lambda m: fields(posts[int(m.group(1))])[m.group(2)] if int(m.group(1)) < len(posts) else '', tpl)


def card_grid(tpl):
    """First repeated card in a list template: element with data-index="0" that contains slot 0."""
    for m in re.finditer(r'<(article|div|li)\b[^>]*data-index="0"[^>]*>', tpl):
        tag, a0 = m.group(1), m.start()
        card = tpl[a0:elem_end(tpl, a0, tag)]
        if '%%0.url%%' in card and '%%1.' not in card:
            gs = tpl.rfind('<div', 0, a0)
            return a0, card, gs, elem_end(tpl, gs, 'div')
    return None


def replace_span(s, a, b, token):
    return s[:a] + token + s[b:]


posts = load_posts()
manifest = {'lists': {}, 'post': {}}
media = set()
ok = True
templates = {}

pages = sorted(os.path.splitext(os.path.basename(p))[0] for p in glob.glob(f'{SNAP}/*.html'))
pages = [p for p in pages if p != args.post_snapshot]
if not pages:
    sys.exit(f'No snapshots in {SNAP}')

for name in pages:
    h = common(open(f'{SNAP}/{name}.html').read())
    tpl, slots = (slotify(h, posts, name) if 'data-wvc-dynamic="PostsProvider"' in h else (h, []))
    if slots:
        same = fill_slots(tpl, slots) == h
        latest = [p['slug'] for p in posts[:len(slots)]] == [p['slug'] for p in slots]
        ok &= same and latest
        print(f'{name:12} slots={len(slots)} roundtrip={"OK" if same else "MISMATCH"} latest-N={"yes" if latest else "NO"}')
        manifest['lists'][name] = len(slots)
    else:
        print(f'{name:12} static')
    templates[name] = tpl
    media.update(re.findall(r'/wp/([^"\')\s?]+)', tpl))
    open(f'{OUT}/{name}.html', 'w').write(tpl)

# ----- archive template (category / tag / author / 404) from a list page's card grid -----
def build_archive(src):
    """Archive = list page with its card grid emptied (%%cards%%) and its section heading,
    eyebrow and description turned into tokens. Returns (archive, card, tokens) or None."""
    grid = card_grid(src)
    if not grid:
        return None
    a0, card0, gs, ge = grid
    archive = src[:gs] + src[gs:a0] + '%%cards%%</div>' + src[ge:]
    ps, _ = provider_region(archive)
    head = archive[ps:archive.find('%%cards%%')]
    h2 = re.search(r'(<h[12]\b[^>]*>)([^<]+)(</h[12]>)', head)
    found = []
    if h2:
        desc = re.search(r'(<p\b[^>]*>)([^<]+)(</p>)', head[h2.end():])
        before = list(re.finditer(r'>([^<>]*\S[^<>]*)<', head[:h2.start()]))
        edits = [(ps + h2.start(2), ps + h2.end(2), '%%heading%%')]
        if desc:
            edits.append((ps + h2.end() + desc.start(2), ps + h2.end() + desc.end(2), '%%desc%%'))
        if before:
            edits.append((ps + before[-1].start(1), ps + before[-1].end(1), '%%eyebrow%%'))
        for a, b, tok in sorted(edits, reverse=True):
            archive = replace_span(archive, a, b, tok)
            found.append(tok)
    return archive, re.sub(r'%%0\.', '%%c.', card0), sorted(found)


candidates = [args.archive_from] if args.archive_from else list(manifest['lists'])
built = {n: build_archive(templates[n]) for n in candidates if n in templates}
built = {n: v for n, v in built.items() if v}
if built:
    # prefer the page whose list section has the most usable header fields (heading, eyebrow, description)
    archive_src = max(built, key=lambda n: (len(built[n][2]), -candidates.index(n)))
    archive, card, found = built[archive_src]
    open(f'{OUT}/archive.html', 'w').write(archive)
    open(f'{OUT}/archive-card.html', 'w').write(card)
    manifest['archive'] = {'from': archive_src, 'tokens': found}
    print(f'archive      from={archive_src} card={len(card)}B tokens={found}'
          + ('' if args.archive_from else f'  (candidates: {", ".join(f"{n}={len(v[2])}" for n, v in built.items())})'))
else:
    print('archive      no list page with a repeated card grid; build archive pages by hand')

# ----- single post template -----
post_file = f'{SNAP}/{args.post_snapshot}.html'
if os.path.exists(post_file):
    h = common(open(post_file).read())
    h1 = re.search(r'<h1\b[^>]*>([^<]+)</h1>', h)
    p = next((x for x in posts if h1 and esc(x['title']) == h1.group(1).strip()), None)
    if not p:
        sys.exit(f'{args.post_snapshot}.html: <h1> does not match any exported post title')
    f = fields(p)
    c = h.find('<h2>') if '<h2>' in h else h.find('<p>', h1.end())
    w = h.rfind('<div', 0, c)
    we = elem_end(h, w, 'div')
    body_words = len(re.sub(r'<[^>]+>', ' ', h[w:we]).split())
    h = h[:w] + h[w:h.find('>', w) + 1] + '%%content%%</div>' + h[we:]

    def chip_loop(h, names, token, prefix=''):
        """Replace the run of chips <span ... data-index="N" ...>name</span> with a token.
        data-index can sit anywhere in the attribute list. Returns the attribute string without data-index."""
        for nm in names:
            m = re.search(rf'<span\b([^>]*?)\s?data-index="0"([^>]*)>{re.escape(prefix + esc(nm))}</span>', h)
            if m:
                g1, g2 = m.group(1), m.group(2)
                attrs = (g1.strip() + ' ' + g2.strip()).strip()
                run = rf'(?:<span\b{re.escape(g1)}\s?data-index="\d+"{re.escape(g2)}>[^<]+</span>)+'
                return re.sub(run, token, h, count=1), attrs
        return h, None

    h, chip_cat = chip_loop(h, [CAT.get(c, c) for c in p['cats']], '%%cats%%')
    h, chip_tag = chip_loop(h, [TAG.get(t, t) for t in p['tags']], '%%tags%%', '#')
    tag_prefix = '#'
    if not chip_tag:
        h, chip_tag = chip_loop(h, [TAG.get(t, t) for t in p['tags']], '%%tags%%')
        tag_prefix = ''
    if chip_tag:
        # wrap the smallest block holding the tag chips plus its label so posts without tags can drop it
        # = the nearest <div> ancestor of the chips (skip earlier sibling divs that close before them)
        ti = h.find('%%tags%%')
        tb = h.rfind('<div', 0, ti)
        while elem_end(h, tb, 'div') <= ti:
            tb = h.rfind('<div', 0, tb)
        te = elem_end(h, tb, 'div')
        h = h[:tb] + '%%tagsblock:start%%' + h[tb:te] + '%%tagsblock:end%%' + h[te:]
    if f['img']:
        h = h.replace(f'src="{f["img"]}"', 'src="%%img%%"')
    for key in ('title', 'date_short', 'date_long', 'author', 'avatar'):
        h = text_sub(h, f[key], f'%%{key}%%')
    rt = re.search(r'>(\d+) min read<', h)
    if rt:
        h = re.sub(r'>(\d+) min read<', '>%%reading%% min read<', h)
    print(f'post         sample="{p["slug"]}" body words={body_words} captured reading time={rt.group(1) + " min" if rt else "none"} '
          f'cat chips={"yes" if chip_cat else "no"} tag chips={"yes" if chip_tag else "no"}')
    open(f'{OUT}/post.html', 'w').write(h)
    manifest['post'] = {'chip_cat': chip_cat, 'chip_tag': chip_tag, 'tag_prefix': tag_prefix, 'words_per_minute': 200}
    media.update(re.findall(r'/wp/([^"\')\s?]+)', h))
    print('post tokens:', sorted(set(re.findall(r'%%[a-z_:]+%%', h))))
else:
    print(f'post         no {args.post_snapshot}.html snapshot; skipped')

json.dump(manifest, open(f'{OUT}/manifest.json', 'w'), indent=2)
open(os.path.join(ROOT, 'migration/template-media.txt'), 'w').write('\n'.join(sorted(media)) + '\n')
print('media referenced by templates:', len(media))
sys.exit(0 if ok else 1)
