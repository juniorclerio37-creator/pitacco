import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read=p=>readFileSync(new URL('../'+p,import.meta.url),'utf8');
test('public SEO pages have unique canonicals and live links',()=>{const home=read('marketing/index.html');assert.match(home,/<title>Sistema para Delivery/);assert.equal((home.match(/<h1>/g)||[]).length,1);for(const slug of ['cardapio-digital','gestao-de-pedidos','gestao-de-entregas']){const route='/solucoes/'+slug+'/';assert.ok(home.includes('href="'+route+'"'));const html=read('marketing'+route+'index.html');assert.ok(html.includes('rel="canonical" href="https://pitacco.com.br'+route+'"'));assert.ok(read('marketing/sitemap.xml').includes('<loc>https://pitacco.com.br'+route+'</loc>'));assert.equal((html.match(/<h1>/g)||[]).length,1)}assert.match(read('marketing/robots.txt'),/Sitemap: https:\/\/pitacco\.com\.br\/sitemap\.xml/);assert.doesNotMatch(home.slice(home.indexOf('id="integracoes"'),home.indexOf('id="precos"')),/<b>(99Food|Keeta|Uber Direct|99 Entregas|Mercado Pago|PagBank \(PagSeguro\))<\/b>/)});

test('system catalog is crawlable, focused on available features and linked from home',()=>{const html=read('marketing/sistema.html');assert.match(html,/rel="canonical" href="https:\/\/pitacco\.com\.br\/sistema\//);assert.equal((html.match(/<h1>/g)||[]).length,1);assert.equal((html.match(/<article class="feature" data-group=/g)||[]).length,17);assert.ok(read('marketing/sitemap.xml').includes('<loc>https://pitacco.com.br/sistema/</loc>'));assert.ok(read('marketing/index.html').includes('href="/sistema/"'));assert.doesNotMatch(html,/99Food|Keeta|Uber Direct|Mercado Pago|PagBank|em homologação|em desenvolvimento|integração planejada/i);const ids=[...html.matchAll(/\bid="([^"]+)"/g)].map(m=>m[1]);assert.equal(ids.length,new Set(ids).size);for(const m of html.matchAll(/href="#([^"]+)"/g))assert.ok(ids.includes(m[1]),m[1]);const structured=JSON.parse(html.match(/<script type="application\/ld\+json">([^<]+)<\/script>/)[1]);assert.equal(structured.url,'https://pitacco.com.br/sistema/');});

test('all commercial pages use the Pitacco identity and SEO URLs',()=>{const sitemap=read('marketing/sitemap.xml');const pages=['marketing/index.html','marketing/sistema.html','marketing/cadastro.html','marketing/privacidade.html','marketing/termos.html','marketing/solucoes/cardapio-digital/index.html','marketing/solucoes/gestao-de-pedidos/index.html','marketing/solucoes/gestao-de-entregas/index.html','marketing/solucoes/sistema-para-acaiteria/index.html','marketing/solucoes/sistema-para-hamburgueria/index.html','marketing/solucoes/sistema-para-pizzaria/index.html','marketing/solucoes/delivery-sem-mensalidade/index.html'];for(const file of pages){const h=read(file);assert.ok(h.includes('/assets/marketing-brand.css'),file);assert.ok(h.includes('/assets/pitacco-mark.svg'),file);assert.match(h,/class="marketing-page /);assert.equal((h.match(/<h1>/g)||[]).length>=1,true,file)}for(const m of sitemap.matchAll(/<loc>https:\/\/pitacco\.com\.br([^<]+)<\/loc>/g)){const route=m[1];const file=route==='/'?'marketing/index.html':route==='/sistema/'?'marketing/sistema.html':'marketing'+route+'index.html';assert.ok(read(file).includes('rel="canonical" href="https://pitacco.com.br'+route+'"'),file)}const home=read('marketing/index.html');const graph=JSON.parse(home.match(/<script type="application\/ld\+json">([^<]+)<\/script>/)[1]);assert.ok(graph['@graph'].some(x=>x['@type']==='WebSite'&&x.name==='Pitacco'));assert.ok(read('scripts/build-cloudflare.sh').includes('marketing/assets/marketing-brand.css'));});

test('priority search intents are visible in the primary headings and connected pages',()=>{const home=read('marketing/index.html');const menu=read('marketing/solucoes/cardapio-digital/index.html');assert.match(home,/<h1>Sistema para delivery\./i);assert.match(menu,/<h1>Cardápio digital para delivery e restaurantes<\/h1>/i);assert.ok(home.includes('href="/solucoes/cardapio-digital/"'));assert.ok(menu.includes('href="/">sistema para delivery Pitacco</a>'));assert.match(menu,/Qual a diferença entre um cardápio digital e um catálogo em PDF\?/);assert.match(menu,/Quanto custa o cardápio digital Pitacco\?/);});

test('commercial sitemap preserves public routes and distinct indexable HTML', () => {
  const base = 'https://pitacco.com.br';
  const routes = ['/', '/sistema/', ...[
    'cardapio-digital', 'gestao-de-pedidos', 'gestao-de-entregas',
    'sistema-para-acaiteria', 'sistema-para-hamburgueria',
    'sistema-para-pizzaria', 'delivery-sem-mensalidade'
  ].map(slug => '/solucoes/' + slug + '/')];
  const locations = [...read('marketing/sitemap.xml').matchAll(/<loc>(.*?)<\/loc>/gs)];
  assert.deepEqual(locations.map(m => m[1]).sort(), routes.map(path => base + path).sort());
  const home = read('marketing/index.html');
  const seen = new Set();
  for (const route of routes) {
    const html = read(route === '/sistema/' ? 'marketing/sistema.html' : 'marketing' + route + 'index.html');
    if (route !== '/') assert.ok(home.includes('href="' + route + '"'), route);
    assert.equal(html.match(/rel="canonical"/g)?.length, 1, route);
    assert.ok(html.includes('rel="canonical" href="' + base + route + '"'), route);
    assert.match(html, /name="robots" content="index,follow"/);
    assert.doesNotMatch(html, /<meta[^>]+\bnoindex\b/i);
    for (const tag of [/<title>(.*?)<\/title>/gs, /<h1\b[^>]*>(.*?)<\/h1>/gs, /name="description" content="([^"]*)"/g]) {
      const matches = [...html.matchAll(tag)];
      assert.equal(matches.length, 1, route + ' ' + tag);
      const value = matches[0][1].replace(/<[^>]+>/g, '').trim();
      assert.ok(value && !seen.has(tag.source + value), route + ' ' + value);
      seen.add(tag.source + value);
    }
    const data = JSON.parse(html.match(/application\/ld\+json">([^<]+)</)[1]);
    if (route !== '/') {
      assert.equal(data.url, base + route);
      continue;
    }
    const organization = data['@graph'].find(x => x['@type'] === 'Organization');
    const app = data['@graph'].find(x => x['@type'] === 'SoftwareApplication');
    assert.equal(organization.name, 'Pitacco');
    assert.equal(app.publisher['@id'], organization['@id']);
    assert.equal(app.url, base + '/sistema/');
    assert.equal(app.name, 'Pitacco');
  }
});
