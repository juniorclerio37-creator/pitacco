import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {filterPizzaRows,pizzaDraftId,removePizzaRow,updatePizzaPrice,updatePizzaRow} from '../revisions/0.12/web/pizzaEditorModel.mjs';
import {normalizePizzaConfig} from '../revisions/0.12/web/normalizePizzaConfig.mjs';
const draft=()=>({rule:'max',metadata:{image_url:'original'},sizes:[{id:'p',name:'Pequena',diameter:25,slices:4,maxFlavors:1},{id:'g',name:'Grande',diameter:35,slices:8,maxFlavors:2}],flavors:[{id:'a',name:'Muçarela',category:'Tradicional',available:true,library_id:'lib',image_url:'photo',prices:{p:'20',g:'40'}},{id:'b',name:'Calabresa',category:'Especial',available:false,prices:{p:'',g:'45'}}],extras:[{id:'e',name:'Borda',kind:'Borda',available:true,prices:{p:'0',g:'6.50'}}]});
test('matrix updates preserve unrelated sizes, metadata, library ID and decimal strings',()=>{const original=draft();let next=updatePizzaPrice(original,'flavors','a','g','50.90');assert.deepEqual(next.flavors[0].prices,{p:'20',g:'50.90'});assert.equal(next.flavors[0].library_id,'lib');assert.deepEqual(next.metadata,original.metadata);assert.equal(original.flavors[0].prices.g,'40');assert.equal(normalizePizzaConfig(next).flavors[0].prices.g,5090);assert.strictEqual(updatePizzaPrice(next,'extras','e','unknown','2'),next);});
test('blank remains unavailable and zero remains free',()=>{let d=updatePizzaPrice(draft(),'extras','e','g','');d=updatePizzaPrice(d,'extras','e','p','0');const n=normalizePizzaConfig(d);assert.deepEqual(n.extras[0].prices,{p:0});});
test('size removal only removes that size and associated prices',()=>{const d=draft(),n=removePizzaRow(d,'sizes','p');assert.deepEqual(n.sizes.map(x=>x.id),['g']);assert.deepEqual(n.flavors[0].prices,{g:'40'});assert.deepEqual(n.extras[0].prices,{g:'6.50'});assert.equal(n.flavors[0].image_url,'photo');assert.deepEqual(d.flavors[0].prices,{p:'20',g:'40'});assert.equal(normalizePizzaConfig(n).sizes.length,1);});
test('search is accent-insensitive with category and availability filters and keeps original data',()=>{const d=draft();assert.deepEqual(filterPizzaRows(d.flavors,'mucarela','Tradicional','active').map(x=>x.id),['a']);assert.deepEqual(filterPizzaRows(d.flavors,'calabresa','','inactive').map(x=>x.id),['b']);assert.deepEqual(filterPizzaRows(d.flavors,'calabresa','','active'),[]);assert.equal(d.flavors.length,2);assert.equal(updatePizzaRow(d,'flavors','a',{name:'Queijo'}).flavors[0].image_url,'photo');});
test('identifiers are UUID v4 even when browser randomUUID is missing',()=>{const id=pizzaDraftId({getRandomValues(bytes){bytes.fill(255);return bytes;}});assert.match(id,/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);assert.equal(pizzaDraftId({randomUUID:()=> 'native-uuid'}),'native-uuid');});
test('merchant workspace preserves explicit draft/publish and authoritative server quotation',()=>{const read=name=>readFileSync(new URL('../revisions/0.12/web/'+name,import.meta.url),'utf8');const editor=read('PizzaEditor.jsx'),studio=read('MenuStudio.jsx');for(const id of ['sizes','flavors','extras','prices'])assert.ok(editor.includes("id:'"+id+"'"));assert.match(editor,/normalizePizzaConfig\(value\)/);assert.match(editor,/price-rule/);assert.match(studio,/savePizzaDraft\(false\)/);assert.match(studio,/savePizzaDraft\(true\)/);assert.match(studio,/pitacco_quote_pizza_draft/);assert.ok(studio.includes('+ Nova pizza'));assert.match(read('PizzaComboEditor.jsx'),/pitacco_combo_draft_quote/);assert.match(read('PizzaRecipeEditor.jsx'),/pitacco_pizza_recipe_lines/);});

test('pizza presentation uses the product photo only without changing historical flavor data',()=>{
 const read=name=>readFileSync(new URL('../'+name,import.meta.url),'utf8');
 const editor=read('revisions/0.12/web/PizzaEditor.jsx'),studio=read('revisions/0.12/web/MenuStudio.jsx'),builder=read('revisions/0.12/web/PizzaBuilder.jsx'),menu=read('marketing/cardapio.html');
 assert.ok(!editor.includes('Foto do sabor'));
 assert.ok(!builder.includes('f.image_url'));
 assert.ok(studio.includes('src={previewUrl||draft.image_url} alt="Foto da pizza"'));
 assert.ok(menu.includes('options:c.flavors.filter(valid).map(o=>({...map(o),image_url:null}))'));
 assert.ok(menu.includes('addPhoto(intro,product.image_url)'));
});
