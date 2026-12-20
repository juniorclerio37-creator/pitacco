import React,{useEffect,useMemo,useState} from 'react';
import PizzaEditor,{emptyPizza,pizzaSteps} from './PizzaEditor.jsx';
import PizzaBuilder from './PizzaBuilder.jsx';
import PizzaRecipeEditor from './PizzaRecipeEditor.jsx';
import PizzaComboEditor from './PizzaComboEditor.jsx';
import {normalizePizzaConfig} from './normalizePizzaConfig.mjs';
import ProductComplements from './ProductComplements.jsx';
import CentralComplementLibrary from './CentralComplementLibrary.jsx';
import ProductPhotoCrop from './ProductPhotoCrop.jsx';
import CatalogFinishedStock from './CatalogFinishedStock.jsx';
import Inventory from './Inventory.jsx';
import StoreDesignStudio from './StoreDesignStudio.jsx';
import './catalog-studio-modern.css';
import {uploadStoreImage,mediaUrl} from './StoreProfile.jsx';
import {CategoryIcon,CATEGORY_ICON_GROUPS,CATEGORY_ICON_KEYS,inferCategoryIcon} from './CategoryIcons.jsx';
const brl=n=>Number(n||0).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
const empty=()=>({name:'',description:'',category:'',price:'',cost:'',menu_active:true,image_url:''});
const field={display:'grid',gap:5,marginBottom:13};
export default function MenuStudio({client,storeId,products=[],store=null,manager=true,onRefresh,onImport,initialSection='Produtos',navigationKey,sidebarOnly=false}){
 const [draft,setDraft]=useState(empty),[editing,setEditing]=useState(null),[groups,setGroups]=useState([]),[photo,setPhoto]=useState(null),[previewUrl,setPreviewUrl]=useState(''),[filter,setFilter]=useState(''),[selectedCategory,setSelectedCategory]=useState('Todas'),[busy,setBusy]=useState(false),[notice,setNotice]=useState(''),[section,setSection]=useState(!sidebarOnly&&initialSection==='Categorias'?'Produtos':initialSection),[showEditor,setShowEditor]=useState(false);
 useEffect(()=>{setSection(!sidebarOnly&&initialSection==='Categorias'?'Produtos':initialSection);if(initialSection==='Itens pausados'){setSelectedCategory('Todas');setFilter('')}setShowEditor(false);if(!sidebarOnly&&initialSection==='Categorias')requestAnimationFrame(()=>document.getElementById('catalog-category-navigation')?.scrollIntoView({block:'nearest'}))},[initialSection,navigationKey]);
 const [categoryIcons,setCategoryIcons]=useState({}),[configuringCategory,setConfiguringCategory]=useState(null),[iconBusy,setIconBusy]=useState(false);
 const [categoryRanks,setCategoryRanks]=useState({});
 const [newGroups,setNewGroups]=useState([]);
 const [pizzaPreview,setPizzaPreview]=useState(false),[pizzaDraft,setPizzaDraft]=useState(emptyPizza),[pizzaEditorSession,setPizzaEditorSession]=useState(0),[pizzaStep,setPizzaStep]=useState('sizes'),[pizzaPreviewOpen,setPizzaPreviewOpen]=useState(false);
 const [pizzaDraftId,setPizzaDraftId]=useState(null),[pizzaDrafts,setPizzaDrafts]=useState([]),[pizzaPublications,setPizzaPublications]=useState([]);
 const [flavorLibrary,setFlavorLibrary]=useState([]);
 const [comboPublications,setComboPublications]=useState([]),[comboTarget,setComboTarget]=useState(null);
 async function refreshCombos(){if(!manager||!storeId)return;const r=await client.rpc('pitacco_combo_publication_status',{p_store:storeId});if(!r.error)setComboPublications(Array.isArray(r.data)?r.data:[]);}
 useEffect(()=>{setComboPublications([]);setComboTarget(null);refreshCombos();},[storeId,manager]);
 useEffect(()=>{let live=true;setFlavorLibrary([]);if(manager&&storeId)client.from('pitacco_pizza_flavor_library').select('*').eq('store_id',storeId).order('name').then(r=>{if(live&&!r.error)setFlavorLibrary(r.data||[])});return()=>{live=false}},[client,storeId,manager]);
 async function saveLibraryFlavor(f){const row={store_id:storeId,name:f.name.trim(),description:f.description||'',ingredients:f.ingredients||'',category:f.category,available:f.available!==false,updated_at:new Date().toISOString()};if(!f.library_id)row.image_url='';const q=f.library_id?client.from('pitacco_pizza_flavor_library').update(row).eq('store_id',storeId).eq('id',f.library_id):client.from('pitacco_pizza_flavor_library').insert(row);const {data,error}=await q.select('*').single();if(error)throw Error(error.code==='23505'?'Este sabor já existe na biblioteca. Selecione-o na lista.':error.message);setFlavorLibrary(old=>[...old.filter(x=>x.id!==data.id),data].sort((a,b)=>a.name.localeCompare(b.name,'pt-BR')));return data;}
 async function loadPizzaDrafts(){if(!manager||!storeId)return;const [drafts,publications]=await Promise.all([client.from('pitacco_pizza_drafts').select('id,name,config').eq('store_id',storeId).order('updated_at',{ascending:false}),client.rpc('pitacco_pizza_publication_status',{p_store:storeId})]);if(drafts.error||publications.error){if(pizzaPreview)setNotice((drafts.error||publications.error).message);return;}setPizzaDrafts(drafts.data||[]);setPizzaPublications(Array.isArray(publications.data)?publications.data:[]);}
 useEffect(()=>{setPizzaDrafts([]);setPizzaPublications([]);loadPizzaDrafts();},[storeId,manager]);
 useEffect(()=>{if(pizzaPreview)loadPizzaDrafts();},[pizzaPreview]);
 async function savePizzaDraft(publish=false){if(busy||!manager)return;setBusy(true);try{if(!draft.name.trim())throw Error('Informe o nome da pizza.');if(draft.name.trim().length>180)throw Error('Nome muito longo.');normalizePizzaConfig(pizzaDraft);const metadata={description:draft.description,category:draft.category,image_url:draft.image_url||''};if(photo)metadata.image_url=mediaUrl(client,await uploadStoreImage(client,storeId,photo,'products'));const row={store_id:storeId,name:draft.name.trim(),config:{...pizzaDraft,metadata},updated_at:new Date().toISOString()};const query=pizzaDraftId?client.from('pitacco_pizza_drafts').update(row).eq('id',pizzaDraftId).eq('store_id',storeId):client.from('pitacco_pizza_drafts').insert(row);const {data,error}=await query.select('id').single();if(error)throw error;setPizzaDraftId(data.id);setDraft(p=>({...p,image_url:metadata.image_url}));setPhoto(null);if(publish){const {data:published,error:publishError}=await client.rpc('pitacco_publish_pizza',{p_store:storeId,p_draft:data.id,p_active:true});if(publishError)throw publishError;if(!published?.published)throw Error('O servidor não confirmou a publicação.');setEditing(published.product_id);setNotice('Pizza salva e publicada no cardápio digital.');onRefresh?.();}else setNotice('Cadastro de pizza salvo como rascunho. A versão publicada, se houver, permanece sem alterações.');await loadPizzaDrafts();}catch(e){setNotice(e.message||String(e));}finally{setBusy(false);}}
 const changeGroup=(id,patch)=>setNewGroups(old=>old.map(g=>g.id===id?{...g,...patch}:g));
 const changeOption=(g,id,patch)=>changeGroup(g.id,{options:g.options.map(o=>o.id===id?{...o,...patch}:o)});
 const categoryName=value=>String(value||'').trim()||'Outros';
 const allCategories=useMemo(()=>[...new Set(products.map(p=>categoryName(p.category)))].sort((a,b)=>a.localeCompare(b,'pt-BR')),[products]);
 const orderedCategories=useMemo(()=>[...allCategories].sort((a,b)=>{
  const ra=categoryRanks[a],rb=categoryRanks[b];
  return (ra==null?2147480000:ra)-(rb==null?2147480000:rb)||a.localeCompare(b,'pt-BR');
 }),[allCategories,categoryRanks]);
 const categories=['Todas',...orderedCategories];
 const orderedProducts=useMemo(()=>[...products].sort((a,b)=>
  ((categoryRanks[categoryName(a.category)]??2147480000)-(categoryRanks[categoryName(b.category)]??2147480000))
  ||categoryName(a.category).localeCompare(categoryName(b.category),'pt-BR')
  ||(Number(a.sort_order)||0)-(Number(b.sort_order)||0)
  ||String(a.name||'').localeCompare(String(b.name||''),'pt-BR')
  ||a.id.localeCompare(b.id)
 ),[products,categoryRanks]);
 const filtered=orderedProducts.filter(p=>(section!=='Itens pausados'||p.menu_active===false)&&(selectedCategory==='Todas'||categoryName(p.category)===selectedCategory)&&String(p.name||'').toLowerCase().includes(filter.toLowerCase()));
 useEffect(()=>{
  let active=true;
  setConfiguringCategory(null);
  client.rpc('pitacco_menu_category_icons_state',{p_store:storeId}).then(({data,error})=>{
   if(!active)return;
   if(error){setNotice('Não foi possível carregar os ícones. '+error.message);return;}
   setCategoryIcons(data&&typeof data==='object'&&!Array.isArray(data)?data:{});
  }).catch(err=>{if(active)setNotice('Não foi possível carregar os ícones: '+(err?.message||'falha de conexão'));});
  return()=>{active=false};
 },[client,storeId]);
 useEffect(()=>{
  let live=true;
  client.from('pitacco_menu_category_order').select('category,sort_order').eq('store_id',storeId)
   .then(({data,error})=>{
    if(!live)return;
    if(error){setNotice('Não foi possível consultar a ordem das categorias: '+error.message);return;}
    setCategoryRanks(Object.fromEntries((data||[]).map(x=>[x.category,x.sort_order])));
   }).catch(error=>{if(live)setNotice('Erro ao carregar ordem das categorias: '+error.message)});
  return()=>{live=false};
 },[client,storeId]);
 async function persistOrder(kind,ids,{parent=null,category=null,categories=null}={}){
  if(busy)return;
  setBusy(true);setNotice('');
  try{
   const {data,error}=await client.rpc('pitacco_catalog_reorder',{
    p_store:storeId,p_kind:kind,p_ids:kind==='categories'?null:ids,
    p_parent:parent,p_category:category,p_categories:categories
   });
   if(error)throw error;
   if(!data?.saved)throw Error('Servidor não confirmou a sequência.');
   if(kind==='categories')setCategoryRanks(Object.fromEntries(categories.map((name,i)=>[name,(i+1)*10])));
   setNotice('Ordem salva e aplicada ao cardápio público.');
   if(kind!=='categories')await onRefresh?.();
  }catch(error){setNotice('Não foi possível ordenar: '+(error.message||String(error)));}
  finally{setBusy(false)}
 }
 function moveCategory(name,direction){
  const ordered=[...orderedCategories],from=ordered.indexOf(name),to=from+direction;
  if(to<0||to>=ordered.length)return;
  [ordered[from],ordered[to]]=[ordered[to],ordered[from]];
  persistOrder('categories',null,{categories:ordered});
 }
 function moveProduct(product,direction){
  const key=categoryName(product.category);
  const siblings=orderedProducts.filter(p=>categoryName(p.category)===key);
  const from=siblings.findIndex(p=>p.id===product.id),to=from+direction;
  if(from<0||to<0||to>=siblings.length)return;
  [siblings[from],siblings[to]]=[siblings[to],siblings[from]];
  persistOrder('products',siblings.map(p=>p.id),{category:key});
 }
 const iconFor=name=>categoryIcons[name]&&CATEGORY_ICON_KEYS.includes(categoryIcons[name])?categoryIcons[name]:inferCategoryIcon(name);
 async function chooseCategoryIcon(category,key){
  if(iconBusy||!CATEGORY_ICON_KEYS.includes(key))return;
  setIconBusy(true);setNotice('');
  try{
   const {data,error}=await client.rpc('pitacco_menu_category_set_icon',{p_store:storeId,p_category:category,p_icon:key});
   if(error)throw error;
   if(!data?.saved)throw Error('O servidor não confirmou o ícone.');
   setCategoryIcons(previous=>({...previous,[category]:key}));
   setNotice('Ícone de '+category+' atualizado no cardápio.');
  }catch(err){setNotice('Não foi possível salvar o ícone: '+(err?.message||'falha de conexão'))}
  finally{setIconBusy(false)}
 }
 useEffect(()=>{if(!photo){setPreviewUrl('');return}const url=URL.createObjectURL(photo);setPreviewUrl(url);return()=>URL.revokeObjectURL(url)},[photo]);
 const change=(k,v)=>setDraft(p=>({...p,[k]:v}));
 const begin=product=>{
  setPizzaEditorSession(old=>old+1);setPizzaStep('sizes');setPizzaPreviewOpen(false);
  const combo=comboPublications.find(x=>x.product_id===product?.id);if(combo){setComboTarget(combo.draft_id);setSection('Combos');setShowEditor(false);return;}
  setEditing(product?.id||null);setDraft(product?{...empty(),...product}:empty());
  setGroups([]);setNewGroups([]);const pub=pizzaPublications.find(x=>x.product_id===product?.id),saved=pizzaDrafts.find(x=>x.id===pub?.draft_id);setPizzaPreview(Boolean(pub));setPizzaDraft(saved?.config||emptyPizza());setPizzaDraftId(saved?.id||null);if(saved)setDraft({...empty(),...product,...saved.config?.metadata,name:saved.name});setPhoto(null);setShowEditor(true);setNotice('');
 };
 async function save(e){
  e.preventDefault();if(busy||pizzaPreview)return;setBusy(true);setNotice('');
  try{
   const price=Number(draft.price),cost=Number(draft.cost||0);
   if(!draft.name.trim()||!Number.isFinite(price)||price<0||!Number.isFinite(cost)||cost<0)throw Error('Confira nome, preço e custo.');
   for(const g of newGroups){
    if(g.name.trim().length<2||!Number.isInteger(Number(g.min))||!Number.isInteger(Number(g.max))||Number(g.min)<0||Number(g.max)<1||Number(g.max)>100||Number(g.min)>Number(g.max)||g.options.filter(o=>o.available).length<Number(g.min))throw Error('Confira o nome e os limites dos grupos.');
    for(const o of g.options)if(!o.name.trim()||!Number.isFinite(Number(o.price))||Number(o.price)<0||Number(o.price)>100000)throw Error('Confira nome e preço dos complementos.');
   }
   const row={store_id:storeId,name:draft.name.trim(),price,cost,description:draft.description,category:draft.category,menu_active:draft.menu_active};
   if(photo)row.image_url=mediaUrl(client,await uploadStoreImage(client,storeId,photo,'products'));
   const query=editing?client.from('products').update(row).eq('id',editing).eq('store_id',storeId):client.from('products').insert(row);
   const {data,error}=await query.select('id').single();
   if(error)throw error;
   setEditing(data.id);
   if(row.image_url)setDraft(previous=>({...previous,image_url:row.image_url}));
   setPhoto(null);
   for(const g of newGroups){
    const options=[];
    for(const o of g.options){let image=o.image_url||'';if(o.photo)image=mediaUrl(client,await uploadStoreImage(client,storeId,o.photo,'products'));options.push({id:o.id,name:o.name.trim(),price:Number(o.price),available:o.available,image_url:image});}
    const {data:saved,error:groupError}=await client.rpc('pitacco_complement_template_save',{p_store:storeId,p_template:null,p_name:g.name.trim(),p_min:Number(g.min),p_max:Number(g.max),p_options:options,p_product_ids:[data.id]});
    if(groupError)throw groupError;if(!saved?.saved)throw Error('O servidor não confirmou o grupo.');
    setNewGroups(old=>old.filter(x=>x.id!==g.id));
   }
   setNotice('Produto e complementos salvos.');onRefresh?.();
  }catch(err){setNotice(err.message||String(err))}finally{setBusy(false)}
 }
 async function toggle(p){setBusy(true);const {error}=await client.from('products').update({menu_active:!p.menu_active}).eq('id',p.id).eq('store_id',storeId);setBusy(false);setNotice(error?.message||'Disponibilidade atualizada.');if(!error){setPizzaPublications(old=>old.map(x=>x.product_id===p.id?{...x,active:!p.menu_active}:x));onRefresh?.()}}


 if(showEditor&&pizzaPreview){
  const stepIndex=pizzaSteps.findIndex(step=>step.id===pizzaStep);
  const moveStep=id=>{setPizzaStep(id);setPizzaPreviewOpen(false);document.querySelector('.pz-page-scroll')?.scrollTo({top:0,behavior:'instant'});};
  const closePizza=()=>{setShowEditor(false);setPizzaPreviewOpen(false);};
  let readiness='';try{normalizePizzaConfig(pizzaDraft);if(!draft.name.trim())readiness='Informe o nome da pizza.';}catch(err){readiness=err.message;}
  const setSavedPizza=event=>{const p=pizzaDrafts.find(x=>x.id===event.target.value);setPizzaEditorSession(old=>old+1);setPizzaDraftId(p?.id||null);setPizzaDraft(p?.config||emptyPizza());setDraft({...empty(),...p?.config?.metadata,name:p?.name||''});setPhoto(null);moveStep('sizes');};
  return <section className="pz-product-drawer pz-page" aria-label="Cadastro de pizza">
   <header className="pz-page-header"><div className="pz-page-heading"><button type="button" className="secondary pz-back" aria-label="Voltar ao catálogo" disabled={busy} onClick={closePizza}>←</button><h2>{editing?'Editar pizza':'Nova pizza'}</h2></div><button type="button" className="secondary" disabled={busy} onClick={closePizza}>✕ Fechar</button></header>
   <nav className="pz-page-steps" aria-label="Etapas do cadastro de pizza">{pizzaSteps.map(({id,label},i)=><button type="button" key={id} aria-current={pizzaStep===id?'step':undefined} className={pizzaStep===id?'pz-page-step active':'pz-page-step secondary'} disabled={busy} onClick={()=>moveStep(id)}><span className="pz-step-number">{i+1}</span><span>{id==='extras'?'Adicionais':label}</span></button>)}</nav>
   {notice&&<p className="pz-page-notice notice" role="status">{notice}</p>}
   <div className={'pz-page-scroll'+(pizzaPreviewOpen?' pz-show-preview':'')}>
    <div className="pz-page-main">
     {pizzaStep==='sizes'&&<section className="pz-page-meta" aria-label="Dados da pizza">
      {!editing&&pizzaDrafts.length>0&&<label>Cadastros de pizzas<select disabled={busy} value={pizzaDraftId||''} onChange={setSavedPizza}><option value="">Novo rascunho</option>{pizzaDrafts.map(p=><option key={p.id} value={p.id}>{p.name}{pizzaPublications.find(x=>x.draft_id===p.id)?.active?' · Publicada':''}</option>)}</select></label>}
      <label>Nome da pizza<input required maxLength={180} disabled={busy} value={draft.name} onChange={event=>change('name',event.target.value)} placeholder="Ex.: Pizza tradicional"/></label>
      <label>Categoria<input value={draft.category} disabled={busy} onChange={event=>change('category',event.target.value)} list="catalog-categories"/><datalist id="catalog-categories">{categories.filter(x=>x!=='Todas').map(x=><option key={x} value={x}/>)}</datalist></label>
      <details className="pz-product-details"><summary>Foto e descrição da pizza</summary><div><label>Foto da pizza (JPG, PNG, WebP)<input type="file" disabled={busy} accept="image/png,image/jpeg,image/webp" onChange={event=>{const f=event.target.files?.[0];if(f&&(!['image/png','image/jpeg','image/webp'].includes(f.type)||f.size>5*1024*1024)){setNotice('Selecione JPG, PNG ou WebP de até 5 MB.');return;}setPhoto(f||null)}}/></label><ProductPhotoCrop source={previewUrl||draft.image_url} disabled={busy} onApply={setPhoto}/><label>Descrição<textarea maxLength={1200} rows={3} disabled={busy} value={draft.description} onChange={event=>change('description',event.target.value)}/></label><p className="pz-hint">A foto é única para este produto, independentemente dos sabores selecionados.</p></div></details>
     </section>}
     <PizzaEditor key={storeId+':'+pizzaEditorSession} embedded activeStep={pizzaStep} onStepChange={moveStep} value={pizzaDraft} onChange={setPizzaDraft} disabled={busy} flavorLibrary={flavorLibrary} onSaveFlavor={saveLibraryFlavor}/>
     {pizzaStep==='prices'&&<section className="pz-config-summary"><h3>Resumo da configuração</h3><dl><dt>Tamanhos</dt><dd>{pizzaDraft.sizes.length} · {pizzaDraft.sizes.map(x=>x.name).filter(Boolean).join(', ')||'Nenhum cadastrado'}</dd><dt>Sabores</dt><dd>{pizzaDraft.flavors.length} · {pizzaDraft.flavors.filter(x=>x.available!==false).length} disponíveis</dd><dt>Bordas e adicionais</dt><dd>{pizzaDraft.extras.length}</dd></dl>{readiness&&<p role="status">{readiness}</p>}</section>}
     {pizzaStep==='prices'&&manager&&editing&&pizzaPublications.some(p=>p.product_id===editing)&&<PizzaRecipeEditor key={storeId+':'+editing} client={client} storeId={storeId} productId={editing} config={pizzaDraft} disabled={busy}/>}
    </div>
    <aside className="pz-preview pz-page-preview" aria-label="Prévia da montagem"><div className="pz-preview-heading"><h3>Prévia da montagem</h3><button type="button" className="secondary pz-preview-close" onClick={()=>setPizzaPreviewOpen(false)}>Voltar</button></div>{(previewUrl||draft.image_url)?<img className="pz-product-image" src={previewUrl||draft.image_url} alt="Foto da pizza"/>:<div className="pz-product-image pz-image-empty">Foto do produto</div>}<h3>{draft.name||'Nome da pizza'}</h3>{draft.description&&<p>{draft.description}</p>}<div className="pz-preview-summary">{pizzaDraft.sizes.length} tamanhos · {pizzaDraft.flavors.length} sabores · {pizzaDraft.extras.length} adicionais</div><PizzaDraftPreview key={storeId+':'+(pizzaDraftId||'new')+':'+JSON.stringify(pizzaDraft)} config={pizzaDraft} client={client} storeId={storeId} saved={pizzaDrafts.find(p=>p.id===pizzaDraftId)}/></aside>
   </div>
   <footer className="pz-page-footer"><div className="pz-page-footer-left">{stepIndex>0&&<button type="button" className="secondary" disabled={busy} onClick={()=>moveStep(pizzaSteps[stepIndex-1].id)}>← Voltar</button>}<button type="button" className="secondary pz-preview-toggle" onClick={()=>setPizzaPreviewOpen(!pizzaPreviewOpen)}>{pizzaPreviewOpen?'Editar pizza':'Ver prévia'}</button></div><div className="pz-page-actions"><button type="button" className="secondary" disabled={busy} onClick={()=>savePizzaDraft(false)}>Salvar rascunho</button>{stepIndex<3?<button type="button" disabled={busy} onClick={()=>moveStep(pizzaSteps[stepIndex+1].id)}>Continuar →</button>:<button type="button" disabled={busy} onClick={()=>savePizzaDraft(true)}>{busy?'Salvando…':'Salvar e publicar'}</button>}</div></footer>
  </section>;
 }

 return <section className="menu-studio">
 <div className="page-intro"><div><span className="eyebrow">MEU CARDÁPIO</span><h3>{sidebarOnly?section:'Editor de cardápio'}</h3><p>{sidebarOnly?'Gerencie esta seção do cardápio.':'Gerencie produtos e veja as alterações no cardápio do cliente enquanto edita.'}</p></div>{!sidebarOnly&&<button type="button" className="secondary" onClick={onImport}>Importar cardápio</button>}</div>
 {!sidebarOnly&&<div className="catalog-studio-tabs" role="tablist" aria-label="Gestão do cardápio">
 {(manager?['Produtos','Complementos','Combos','Banners','Estoque','Insumos']:['Produtos','Complementos','Banners','Estoque','Insumos']).map(t=><button role="tab" aria-selected={section===t}
  type="button" key={t} className={section===t?'active':'secondary'} onClick={()=>{setSection(t);setComboTarget(null);setShowEditor(false);setNotice('')}}>{t}</button>)}
 </div>}
 {notice&&!showEditor&&<p className="notice" role="status">{notice}</p>}
 {section==='Combos'&&manager&&<PizzaComboEditor key={storeId+':'+(comboTarget||'new')} client={client} storeId={storeId} initialDraftId={comboTarget} onChanged={()=>{refreshCombos();onRefresh?.()}}/>}
 {section==='Complementos'&&<CentralComplementLibrary client={client} storeId={storeId} products={products} onChanged={onRefresh}/>}
 {section==='Banners'&&(store?<StoreDesignStudio key={storeId+'-banners'} client={client} store={store} manager={manager}
  products={products} focus="banners"/>:<p role="alert">Não foi possível identificar a loja para abrir os banners.</p>)}
 {section==='Estoque'&&<>
   <CatalogFinishedStock client={client} storeId={storeId} products={products} manager={manager}/>
   {!sidebarOnly&&<div className="catalog-inventory-wrap"><h3>Movimentações e insumos vinculados</h3>
    <Inventory client={client} storeId={storeId} manager={manager} products={products} initialView="Movimentações"/>
   </div>}
 </>}
 {section==='Insumos'&&<div className="catalog-inventory-wrap">
  <Inventory client={client} storeId={storeId} manager={manager} products={products} initialView="Insumos"/>
 </div>}
 {(section==='Produtos'||section==='Categorias'||section==='Itens pausados')&&<><div className={sidebarOnly&&section==='Categorias'?'menu-studio-list catalog-categories-only':'menu-studio-list'}>
 <div className="panel" id="catalog-category-navigation"><h3>{sidebarOnly&&section==='Produtos'?'Filtrar por categoria':'Categorias'}</h3>{(!sidebarOnly||section==='Categorias')&&<p className="hint">Organize as categorias pelas setas: a mesma ordem será usada no cardápio dos clientes. Para mudar o ícone, toque na engrenagem.</p>}
 {categories.map(c=><div key={c} style={{display:'flex',gap:6,alignItems:'center',marginBottom:7}}>
  <button type="button" className={selectedCategory===c?'active':'secondary'} style={{flex:1,minWidth:0,display:'flex',alignItems:'center',gap:7,textAlign:'left'}} onClick={()=>setSelectedCategory(c)}>
   <CategoryIcon icon={c==='Todas'?'more':iconFor(c)} size={22}/>{c}
  </button>
  {c!=='Todas'&&(!sidebarOnly||section==='Categorias')&&<>
   <button type="button" className="secondary catalog-sort-arrow" disabled={busy||orderedCategories.indexOf(c)===0}
    aria-label={'Mover categoria '+c+' para cima'} title="Subir categoria" onClick={()=>moveCategory(c,-1)}>↑</button>
   <button type="button" className="secondary catalog-sort-arrow" disabled={busy||orderedCategories.indexOf(c)===orderedCategories.length-1}
    aria-label={'Mover categoria '+c+' para baixo'} title="Descer categoria" onClick={()=>moveCategory(c,1)}>↓</button>
   <button type="button" className="secondary catalog-sort-arrow" aria-label={'Configurar ícone da categoria '+c}
    title={'Configurar ícone de '+c} onClick={()=>setConfiguringCategory(prev=>prev===c?null:c)}>⚙</button>
  </>}
 </div>)}
 {(!sidebarOnly||section==='Categorias')&&configuringCategory&&categories.includes(configuringCategory)&&<div className="pitacco-category-settings">
  <h4>Ícone da categoria: {configuringCategory}</h4>
  <p>Escolha a imagem que aparecerá no cardápio dos clientes. A mudança é exclusiva desta loja.</p>
  {CATEGORY_ICON_GROUPS.map(group=><section key={group.name} aria-label={group.name}>
   <h4>{group.name}</h4><div className="pitacco-icon-picker">
    {group.icons.map(([key,label])=><button key={key} type="button" className="pitacco-icon-choice"
      aria-label={label} aria-pressed={iconFor(configuringCategory)===key} disabled={iconBusy}
      onClick={()=>chooseCategoryIcon(configuringCategory,key)}>
     <CategoryIcon icon={key} size={39}/><small>{label}</small>
    </button>)}
   </div>
  </section>)}
 </div>}
 </div>
 {(section==='Produtos'||section==='Itens pausados')&&<div className="panel catalog-product-panel"><div className="line"><h3>{section==='Itens pausados'?'Itens pausados':'Produtos'}</h3>{section!=='Itens pausados'&&<div className="pz-catalog-actions">{manager&&<button type="button" className="secondary pz-new-pizza" onClick={()=>{begin(null);setPizzaPreview(true)}}>+ Nova pizza</button>}<button type="button" onClick={()=>begin(null)}>+ Novo produto</button></div>}</div>
 <p className="hint">Use ↑ e ↓ para colocar os produtos na ordem desejada dentro de cada categoria. Ex.: Açaí 400 ml pode ficar primeiro, independente do nome.</p>
 <input aria-label="Buscar produto" placeholder="Buscar produtos..." value={filter} onChange={e=>setFilter(e.target.value)}/>
 <div className="catalog-card-grid">
 {filtered.map(p=><article className="catalog-product-card" key={p.id}>
  <div className="catalog-product-cover">
   {p.image_url?<img src={p.image_url} alt={'Foto de '+p.name} loading="lazy"/>:<div className="catalog-product-photo-empty">📷 <small>Adicionar foto</small></div>}
   <span className={'catalog-availability '+(p.menu_active===false?'inactive':'')}>{p.menu_active===false?'Inativo':'Ativo'}</span>
  </div>
  <div className="catalog-product-caption"><b>{p.name}</b><small>{p.category||'Sem categoria'}</small><strong>{pizzaPublications.some(x=>x.product_id===p.id)?'A partir de ':''}{brl(p.price)}</strong></div>
  <div className="catalog-card-actions">
   <button type="button" className="secondary catalog-sort-arrow" disabled={busy||orderedProducts.filter(x=>categoryName(x.category)===categoryName(p.category))[0]?.id===p.id}
    title="Subir produto" aria-label={'Mover produto '+p.name+' para cima'} onClick={()=>moveProduct(p,-1)}>↑</button>
   <button type="button" className="secondary catalog-sort-arrow" disabled={busy||orderedProducts.filter(x=>categoryName(x.category)===categoryName(p.category)).at(-1)?.id===p.id}
    title="Descer produto" aria-label={'Mover produto '+p.name+' para baixo'} onClick={()=>moveProduct(p,1)}>↓</button>
   <button type="button" className="secondary" aria-label="Editar" onClick={()=>begin(p)}>✎ Editar</button>
   <button type="button" className="secondary" disabled={busy} onClick={()=>comboPublications.some(x=>x.product_id===p.id)?begin(p):toggle(p)}>{comboPublications.some(x=>x.product_id===p.id)?'Gerenciar combo':p.menu_active===false?(sidebarOnly?'Reativar':'Ativar'):(sidebarOnly?'Pausar':'Desativar')}</button>
  </div>
 </article>)}
 </div>{!filtered.length&&<p>Nenhum produto nesta categoria.</p>}</div>}
 </div>
 {showEditor&&<div style={{position:'fixed',inset:0,zIndex:90,background:'rgba(0,0,0,.5)',display:'flex',justifyContent:'flex-end'}}>
 <div className={pizzaPreview?"pz-product-drawer":undefined} style={{background:'var(--background,#fff)',color:'var(--foreground,#222)',height:'100%',width:'min(1100px,100%)',overflowY:'auto',padding:22,boxSizing:'border-box'}}>
 <div className={pizzaPreview?"line pz-drawer-head":"line"}><h3>{pizzaPreview?(editing?'Editar pizza':'Nova pizza'):(editing?'Editar produto':'Novo produto')}</h3><button type="button" className="secondary" onClick={()=>setShowEditor(false)}>Fechar</button></div>
 {notice&&<p className="notice" role="status">{notice}</p>}
 <div className="menu-studio-editor">
 <div><form id="pitacco-product-editor" onSubmit={save} aria-label="Dados do produto">
 <label style={field}>Tipo de produto<select disabled={busy||Boolean(editing)} value={pizzaPreview?"pizza":"traditional"} onChange={e=>setPizzaPreview(e.target.value==="pizza")}><option value="traditional">Produto tradicional</option><option value="pizza">Pizza (montagem personalizada)</option></select></label>
 {pizzaPreview&&<><p role="status">Configure a pizza e escolha salvar o rascunho ou publicar no cardápio.</p><label style={field}>Cadastros de pizzas<select disabled={busy||Boolean(editing)} value={pizzaDraftId||''} onChange={e=>{const p=pizzaDrafts.find(x=>x.id===e.target.value);setPizzaEditorSession(old=>old+1);setPizzaDraftId(p?.id||null);setPizzaDraft(p?.config||emptyPizza());setDraft({...empty(),...p?.config?.metadata,name:p?.name||''});setPhoto(null);}}><option value=''>Novo rascunho</option>{pizzaDrafts.map(p=><option key={p.id} value={p.id}>{p.name}{pizzaPublications.find(x=>x.draft_id===p.id)?.active?' · Publicada':''}</option>)}</select></label></>}
 {pizzaPreview?<><div className="pz-product-meta"> <label style={field}>Nome<input required maxLength={180} value={draft.name} onChange={e=>change('name',e.target.value)}/></label>
 <label style={field}>Categoria<input value={draft.category} onChange={e=>change('category',e.target.value)} list="catalog-categories"/><datalist id="catalog-categories">{categories.filter(x=>x!=='Todas').map(x=><option key={x} value={x}/>)}</datalist></label>
<details className="pz-product-details"><summary>Foto e descrição do produto</summary><div> <label style={field}>Foto do produto (JPG, PNG, WebP)<input type="file" accept="image/png,image/jpeg,image/webp" onChange={e=>{const f=e.target.files?.[0];if(f&&f.size>5*1024*1024){setNotice('Imagem maior que 5 MB.');return}setPhoto(f||null)}}/></label>
 <ProductPhotoCrop source={previewUrl||draft.image_url} disabled={busy} onApply={setPhoto}/>
 <label style={field}>Descrição<textarea maxLength={1200} rows={3} value={draft.description} onChange={e=>change('description',e.target.value)}/></label>
</div></details></div><PizzaEditor key={storeId+':'+pizzaEditorSession} value={pizzaDraft} onChange={setPizzaDraft} disabled={busy} flavorLibrary={flavorLibrary} onSaveFlavor={saveLibraryFlavor}/></>:<> <label style={field}>Foto do produto (JPG, PNG, WebP)<input type="file" accept="image/png,image/jpeg,image/webp" onChange={e=>{const f=e.target.files?.[0];if(f&&f.size>5*1024*1024){setNotice('Imagem maior que 5 MB.');return}setPhoto(f||null)}}/></label>
 <ProductPhotoCrop source={previewUrl||draft.image_url} disabled={busy} onApply={setPhoto}/>
 <label style={field}>Nome<input required maxLength={180} value={draft.name} onChange={e=>change('name',e.target.value)}/></label>
 <label style={field}>Descrição<textarea maxLength={1200} rows={3} value={draft.description} onChange={e=>change('description',e.target.value)}/></label>
 <label style={field}>Categoria<input value={draft.category} onChange={e=>change('category',e.target.value)} list="catalog-categories"/><datalist id="catalog-categories">{categories.filter(x=>x!=='Todas').map(x=><option key={x} value={x}/>)}</datalist></label>
</>}
 {!pizzaPreview&&<><label style={field}>Status no delivery<select value={String(draft.menu_active)} onChange={e=>change('menu_active',e.target.value==='true')}><option value="true">Ativo</option><option value="false">Inativo</option></select></label>
 <label style={field}>Preço (R$)<input type="number" min="0" step="0.01" required value={draft.price} onChange={e=>change('price',e.target.value)}/></label>
 <label style={field}>Custo interno (R$)<input type="number" min="0" step="0.01" value={draft.cost} onChange={e=>change('cost',e.target.value)}/></label>
 </>}{pizzaPreview&&<div className='pz-save-actions'><button type='button' className='secondary' disabled={busy} onClick={()=>savePizzaDraft(false)}>Salvar rascunho</button><button type='button' disabled={busy} onClick={()=>savePizzaDraft(true)}>{busy?'Salvando…':'Salvar e publicar pizza'}</button></div>}<div className="quick-actions"><button type="button" className="secondary" onClick={()=>setShowEditor(false)}>Cancelar</button></div>
 </form>
 {!pizzaPreview&&<section className="panel" style={{display:"grid",gap:14,minWidth:0}} aria-label="Novos grupos de complementos">
 <h3>Grupos e complementos</h3><p className="hint">Cadastre os grupos agora. Ao salvar o produto, eles serão adicionados à biblioteca de complementos da loja.</p>
 <button type="button" disabled={busy} onClick={()=>setNewGroups(old=>[...old,{id:crypto.randomUUID(),name:'',min:0,max:1,options:[]}])}>+ Criar grupo de complementos</button>
 {newGroups.map(g=><fieldset key={g.id} disabled={busy} style={{display:"grid",gap:12,minWidth:0,margin:0,padding:14,border:"1px solid #ddd",borderRadius:14}}>
 <label style={{display:"grid",gap:6,minWidth:0}}>Nome do grupo<input style={{width:"100%",minWidth:0,boxSizing:"border-box"}} maxLength={100} value={g.name} onChange={e=>changeGroup(g.id,{name:e.target.value})}/></label>
 <label style={{display:"grid",gap:6,minWidth:0}}>Mínimo<input style={{width:"100%",minWidth:0,boxSizing:"border-box"}} type="number" min={0} max={100} value={g.min} onChange={e=>changeGroup(g.id,{min:e.target.value})}/></label>
 <label style={{display:"grid",gap:6,minWidth:0}}>Máximo<input style={{width:"100%",minWidth:0,boxSizing:"border-box"}} type="number" min={1} max={100} value={g.max} onChange={e=>changeGroup(g.id,{max:e.target.value})}/></label>
 {g.options.map(o=><div className="catalog-option-edit" key={o.id} style={{display:"grid",gridTemplateColumns:"minmax(0,1fr)",gap:12,minWidth:0,padding:12}}>
 <label style={{display:"grid",gap:6,minWidth:0}}>Nome do complemento<input style={{width:"100%",minWidth:0,boxSizing:"border-box"}} maxLength={100} value={o.name} onChange={e=>changeOption(g,o.id,{name:e.target.value})}/></label>
 <label style={{display:"grid",gap:6,minWidth:0}}>Valor adicional (R$)<input style={{width:"100%",minWidth:0,boxSizing:"border-box"}} type="number" min={0} max={100000} step=".01" value={o.price} onChange={e=>changeOption(g,o.id,{price:e.target.value})}/></label>
 <label style={{display:"grid",gap:6,minWidth:0}}>Foto<input style={{width:"100%",minWidth:0,boxSizing:"border-box"}} type="file" accept="image/png,image/jpeg,image/webp" onChange={e=>{const f=e.target.files?.[0];if(f&&(!['image/png','image/jpeg','image/webp'].includes(f.type)||f.size>5*1024*1024)){setNotice('Selecione JPG, PNG ou WebP de até 5 MB.');return}changeOption(g,o.id,{photo:f||null})}}/></label>
 <label style={{display:"flex",alignItems:"center",gap:8}}><input style={{width:"auto"}} type="checkbox" checked={o.available} onChange={e=>changeOption(g,o.id,{available:e.target.checked})}/>Disponível</label>
 <button type="button" className="secondary" onClick={()=>changeGroup(g.id,{options:g.options.filter(x=>x.id!==o.id)})}>Retirar complemento</button>
 </div>)}
 <button type="button" disabled={g.options.length>=100} onClick={()=>changeGroup(g.id,{options:[...g.options,{id:crypto.randomUUID(),name:'',price:0,available:true}]})}>+ Adicionar complemento</button>
 <button type="button" className="secondary" onClick={()=>setNewGroups(old=>old.filter(x=>x.id!==g.id))}>Retirar grupo</button>
 </fieldset>)}
 <button type="submit" form="pitacco-product-editor" disabled={busy||pizzaPreview} style={{width:"100%"}}>{busy?"Salvando…":"Salvar produto e complementos"}</button>
 </section>}
 {pizzaPreview&&manager&&editing&&pizzaPublications.some(p=>p.product_id===editing)&&<PizzaRecipeEditor key={storeId+':'+editing} client={client} storeId={storeId} productId={editing} config={pizzaDraft} disabled={busy}/>}
 {editing&&!pizzaPreview&&<ProductComplements key={editing+":"+newGroups.length} client={client} storeId={storeId} product={{id:editing,name:draft.name}} onGroupsChange={setGroups}/>}
 </div>
 <aside className={pizzaPreview?"panel pz-preview":"panel"} style={{position:'sticky',top:0}}><span className="eyebrow">{pizzaPreview?'PRÉVIA DA MONTAGEM':'PRÉVIA AUTOMÁTICA · CLIENTE FINAL'}</span><div style={{border:'1px solid #ddd',borderRadius:18,overflow:'hidden',background:'white',color:'#222',marginTop:12}}>{(previewUrl||draft.image_url)?<img src={previewUrl||draft.image_url} alt="Foto selecionada" style={{width:'100%',height:230,objectFit:'contain',background:'#faf4fa'}}/>:<div style={{height:150,background:'#f0f1f3',display:'grid',placeItems:'center'}}>Foto do produto</div>}<div style={{padding:14}}><small>{draft.category||'Categoria'}</small><h3>{draft.name||'Nome do produto'}</h3><p>{draft.description||'Descrição do produto'}</p>{pizzaPreview?<PizzaDraftPreview key={storeId+':'+(pizzaDraftId||'new')+':'+JSON.stringify(pizzaDraft)} config={pizzaDraft} client={client} storeId={storeId} saved={pizzaDrafts.find(p=>p.id===pizzaDraftId)}/>:<><h3>{brl(draft.price)}</h3>{[...groups,...newGroups].map((g,i)=><div key={i} style={{borderTop:'1px solid #eee',paddingTop:10,marginTop:10}}><b>{g.name}</b><small style={{display:'block'}}>Escolha {g.min} a {g.max} · {g.min>0?'Obrigatório':'Opcional'}</small>{g.options.filter(o=>o.available).map((o,j)=><p key={j} style={{margin:'7px 0'}}>◯ {o.name} · {brl(o.price)}</p>)}</div>)}<button type="button" disabled style={{width:'100%',marginTop:12}}>Adicionar ao pedido</button></>}</div></div><p className="hint">Prévia ilustrativa em tempo real, sem publicação automática.</p></aside>
 </div></div></div>}
 </>}
 </section>;
}

const stablePizzaJson=value=>JSON.stringify(value,(_key,item)=>item&&typeof item==='object'&&!Array.isArray(item)?Object.fromEntries(Object.entries(item).sort(([a],[b])=>a.localeCompare(b))):item);
function PizzaDraftPreview({config,client,storeId,saved}){
 const [checking,setChecking]=useState(false),[result,setResult]=useState(null),[error,setError]=useState('');
 let normalized,canCheck=false;
 try{normalized=normalizePizzaConfig(config);canCheck=Boolean(saved&&stablePizzaJson(normalizePizzaConfig(saved.config))===stablePizzaJson(normalized));}catch(e){if(!normalized)return <p className='hint'>Complete a configuração: {e.message}</p>}
 async function verify(selection){if(!canCheck||checking)return;setChecking(true);setResult(null);setError('');try{const {data,error}=await client.rpc('pitacco_quote_pizza_draft',{p_store:storeId,p_draft:saved.id,p_size:selection.sizeId,p_flavors:selection.flavorIds,p_extras:selection.extraIds});if(error)throw error;if(!Number.isSafeInteger(data?.total_cents))throw Error('Cotação inválida');setResult(data);}catch(e){setError(e.message||'Falha ao conferir preço');}finally{setChecking(false);}}
 return <><PizzaBuilder key={JSON.stringify(normalized)} config={normalized} onConfirm={canCheck?verify:undefined} confirmLabel='Conferir preço no servidor' confirmBusy={checking}/>{!canCheck&&<p className='hint'>Salve a configuração para conferir o preço no servidor.</p>}{result&&<p role='status'>Última montagem conferida ({result.size_name}): <b>{brl(result.total_cents/100)}</b></p>}{error&&<p role='alert'>{error}</p>}</>;
}
