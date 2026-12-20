import assert from 'node:assert/strict';
import {build} from '../web/node_modules/esbuild/lib/main.js';
import {chromium} from '../web/node_modules/playwright/index.mjs';
import {fileURLToPath} from 'node:url';
const web=fileURLToPath(new URL('../web/',import.meta.url));
const entry=`
import React,{useState} from 'react';
import {createRoot} from 'react-dom/client';
import PizzaEditor from './PizzaEditor.jsx';
const initial={rule:'max',sizes:[{id:'p',name:'Pequena',diameter:25,slices:4,maxFlavors:1},{id:'g',name:'Grande',diameter:35,slices:8,maxFlavors:2}],flavors:[{id:'a',name:'Muçarela',category:'Tradicional',description:'Queijo',ingredients:'Muçarela',available:true,prices:{p:'20',g:'40'}},{id:'b',name:'Calabresa',category:'Especial',description:'',ingredients:'',available:true,prices:{p:'25',g:'45'}}],extras:[{id:'e',name:'Catupiry',kind:'Borda',available:true,prices:{p:'0',g:'6.50'}}]};
function Fixture(){const [draft,setDraft]=useState(initial);window.fixtureDraft=draft;return <PizzaEditor value={draft} onChange={setDraft} flavorLibrary={[{id:'library',name:'Margherita',category:'Tradicional',description:'',ingredients:'',available:true}]} onSaveFlavor={async()=>({id:'library'})}/>}
createRoot(document.getElementById('root')).render(<Fixture/>);
`;
const built=await build({stdin:{contents:entry,resolveDir:web,sourcefile:'pizza-fixture.jsx',loader:'jsx'},bundle:true,format:'iife',outdir:'fixture',write:false,jsx:'automatic'});
const js=built.outputFiles.find(f=>f.path.endsWith('.js')).text;
const css=built.outputFiles.find(f=>f.path.endsWith('.css')).text;
const browser=await chromium.launch({executablePath:process.env.PITACCO_CHROMIUM});
try{
 for(const width of [320,375,768,1440]){
  const page=await browser.newPage({viewport:{width,height:900}});
  const errors=[];page.on('pageerror',e=>errors.push(e.message));
  await page.route('https://pizza.fixture.invalid/**',route=>{const path=new URL(route.request().url()).pathname;if(path==='/bundle.js')return route.fulfill({contentType:'text/javascript',body:js});if(path==='/bundle.css')return route.fulfill({contentType:'text/css',body:css});return route.fulfill({contentType:'text/html',body:'<!doctype html><html lang="pt-BR"><meta name="viewport" content="width=device-width,initial-scale=1"><style>body{margin:0;background:#f7f7f7;font:14px/1.5 system-ui;color:#242424}button,input,select,textarea{font:inherit}button{cursor:pointer}#root{padding:10px;max-width:680px;margin:auto}</style><link rel="stylesheet" href="/bundle.css"><div id="root"></div><script src="/bundle.js"></script></html>'})});
  await page.goto('https://pizza.fixture.invalid/');
  const workspace=page.locator('.pz-workspace');
  await workspace.waitFor();
  async function noOverflow(){assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth+1),true,'workspace overflow at '+width)}
  await noOverflow();
  await workspace.getByRole('button',{name:'Novo tamanho',exact:true}).click();
  await workspace.getByLabel('Nome do tamanho',{exact:true}).last().fill('Família');
  assert.equal(await page.evaluate(()=>window.fixtureDraft.sizes.length),3);
  await workspace.getByRole('button',{name:/^Sabores/}).click();
  await workspace.getByLabel('Buscar sabor').fill('mucarela');
  assert.equal(await workspace.locator('.pz-option').count(),1);
  await workspace.getByLabel('Buscar sabor').fill('');
  await workspace.getByLabel('Sabor da biblioteca').selectOption('library');
  await workspace.getByRole('button',{name:'Adicionar',exact:true}).click();
  assert.equal(await page.evaluate(()=>window.fixtureDraft.flavors.at(-1).library_id),'library');
  await workspace.getByRole('button',{name:/^Bordas e adicionais/}).click();
  assert.equal(await workspace.locator('.pz-option').count(),1);
  await workspace.getByRole('button',{name:'Preços',exact:true}).click();
  await workspace.getByLabel('Preço Muçarela — Grande',{exact:true}).fill('42.50');
  await workspace.getByLabel('Preço Catupiry — Pequena',{exact:true}).fill('0');
  await workspace.getByLabel('Preço Margherita — Família',{exact:true}).fill('60.00');
  assert.deepEqual(await page.evaluate(()=>window.fixtureDraft.flavors[0].prices),{p:'20',g:'42.50'});
  assert.equal(await page.evaluate(()=>window.fixtureDraft.extras[0].prices.p),'0');
  await noOverflow();
  await workspace.getByRole('radio',{name:/Preço fixo por tamanho/}).check();
  await workspace.getByLabel('Preço fixo Grande',{exact:true}).fill('39.90');
  assert.equal(await page.evaluate(()=>window.fixtureDraft.sizes[1].fixedPrice),'39.90');
  await workspace.getByRole('button',{name:/^Tamanhos/}).click();
  page.once('dialog',d=>d.accept());
  await workspace.getByRole('button',{name:'Retirar tamanho Família'}).click();
  assert.equal(await page.evaluate(()=>window.fixtureDraft.sizes.length),2);
  assert.equal(await page.evaluate(()=>Object.keys(window.fixtureDraft.flavors.at(-1).prices).length),0);
  assert.deepEqual(errors,[]);
  await noOverflow();
  await page.close();
  console.log('PASS modern pizza configuration, filters, price matrix and responsive layout '+width+'px');
 }
}finally{await browser.close();}
