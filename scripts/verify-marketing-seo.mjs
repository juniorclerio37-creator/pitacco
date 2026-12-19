import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {setTimeout as delay} from 'node:timers/promises';

const canonical = 'https://pitacco.com.br';
const origin = process.argv[2] || canonical;
const local = path => readFile(new URL('../web/dist' + path, import.meta.url), 'utf8');

async function get(path, type) {
  for (let attempt = 1; ; attempt++) {
    try {
      const response = await fetch(origin + path, {
        headers: {'Cache-Control': 'no-cache'},
        redirect: 'manual',
        signal: AbortSignal.timeout(15000)
      });
      assert.equal(response.status, 200, path);
      assert.match(response.headers.get('content-type') || '', type, path);
      assert.doesNotMatch(response.headers.get('x-robots-tag') || '', /\b(noindex|none)\b/i, path);
      return await response.text();
    } catch (error) {
      if (attempt === 3) throw error;
      await delay(2000);
    }
  }
}

const sitemap = await get('/sitemap.xml', /xml/i);
assert.equal(sitemap, await local('/sitemap.xml'));
// Cloudflare can prepend managed groups, including Google-Extended.
const robots = await get('/robots.txt', /text\/plain/i);
assert.ok(robots.includes('Sitemap: ' + canonical + '/sitemap.xml'));
assert.match(robots, /^User-agent: *\*\s+Allow: *\/\s*$/im);
for (const group of robots.split(/(?=^User-agent:)/im)) {
  if (/^User-agent: *(?:\*|Googlebot)\s*$/im.test(group)) {
    assert.doesNotMatch(group, /^Disallow: *\/\s*$/im);
  }
}

const urls = [...sitemap.matchAll(/<loc>([^<]+)<\/loc>/g)].map(m => new URL(m[1]));
assert.ok(urls.length);
for (const url of urls) {
  const route = url.pathname;
  assert.equal(url.href, canonical + route);
  const html = await get(route, /text\/html/i);
  const expected = await local(route + 'index.html');
  assert.doesNotMatch(html, /<meta\b[^>]*\b(noindex|none)\b[^>]*name="(?:robots|googlebot)"|<meta\b[^>]*name="(?:robots|googlebot)"[^>]*\b(noindex|none)\b/i, route);
  assert.ok(html.includes('rel="canonical" href="' + url.href + '"'), route);
  for (const pattern of [/<title>[^<]+<\/title>/, /<meta name="description"[^>]+>/, /<h1>.*?<\/h1>/s, /<script type="application\/ld\+json">.*?<\/script>/s]) {
    const tag = expected.match(pattern)?.[0];
    assert.ok(tag && html.includes(tag), route + ' ' + pattern);
  }
  assert.ok(html.includes('/assets/marketing-brand.css'), route);
  console.log('PASS SEO public route ' + route);
}
for (const route of ['/assets/marketing-brand.css','/assets/pitacco-mark.svg']) {
  assert.equal(await get(route, /css|svg/i), await local(route), route);
}
