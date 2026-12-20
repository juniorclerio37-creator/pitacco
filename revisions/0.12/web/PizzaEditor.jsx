import React,{useEffect,useRef,useState} from 'react';
import {CircleCheck,ChevronDown,ChevronRight,Layers,LibraryBig,Plus,Search,Trash2,Wallet,Pizza,Ruler} from 'lucide-react';
import {normalizePizzaConfig} from './normalizePizzaConfig.mjs';
import {filterPizzaRows,pizzaDraftId,removePizzaRow,updatePizzaPrice,updatePizzaRow} from './pizzaEditorModel.mjs';
import './pizza-workspace.css';
const categories=['Tradicional','Especial','Premium','Doce'];
const extraKinds=['Borda','Massa','Adicional'];
export const pizzaSteps=[
 {id:'sizes',label:'Tamanhos',Icon:Ruler},
 {id:'flavors',label:'Sabores',Icon:Pizza},
 {id:'extras',label:'Bordas e adicionais',Icon:Layers},
 {id:'prices',label:'Preços',Icon:Wallet}
];
const steps=pizzaSteps;
const rules=[
 ['max','Sabor mais caro','Cobra o maior preço dos sabores escolhidos.'],
 ['min','Sabor mais barato','Cobra o menor preço dos sabores escolhidos.'],
 ['avg','Proporcional','Calcula a média dos sabores em partes iguais.'],
 ['fixed','Preço fixo por tamanho','Cobra o valor definido para cada tamanho.']
];
export const emptyPizza=()=>({rule:'max',sizes:[],flavors:[],extras:[]});
const Field=({name,children})=><label className="pz-field"><span>{name}</span>{children}</label>;
const Empty=({Icon=Pizza,title,description,action,onAction})=><div className="pz-empty"><Icon size={28} aria-hidden="true"/><strong>{title}</strong><p>{description}</p>{action&&<button type="button" onClick={onAction}><Plus size={16}/>{action}</button>}</div>;
function Header({title,subtitle,action,onAction}){return <div className="pz-section-head"><div><h3>{title}</h3><p>{subtitle}</p></div>{action&&<button type="button" onClick={onAction}><Plus size={16}/>{action}</button>}</div>;}
function PriceInput({value,onChange,label}){return <div className="pz-money"><span aria-hidden="true">R$</span><input aria-label={label} type="number" min="0" step=".01" placeholder="—" value={value??''} onChange={e=>onChange(e.target.value)}/></div>;}
export default function PizzaEditor({value,onChange,disabled=false,flavorLibrary=[],onSaveFlavor,activeStep,onStepChange,embedded=false}){
 const [localTab,setLocalTab]=useState('sizes'),[expanded,setExpanded]=useState(null),[query,setQuery]=useState(''),[category,setCategory]=useState(''),[availability,setAvailability]=useState('all');
 const [photoError,setPhotoError]=useState(''),[libraryChoice,setLibraryChoice]=useState(''),[libraryBusy,setLibraryBusy]=useState(false),[libraryOpen,setLibraryOpen]=useState(false);
 const tab=activeStep||localTab;
 const latest=useRef(value),alive=useRef(true);latest.current=value;
 useEffect(()=>{alive.current=true;return()=>{alive.current=false}},[]);
 const changeTab=id=>{setLocalTab(id);onStepChange?.(id);};
 useEffect(()=>{setQuery('');setCategory('');setAvailability('all');setExpanded(null);setLibraryOpen(false)},[tab]);
 const update=(key,id,patch)=>onChange(updatePizzaRow(latest.current,key,id,patch));
 const remove=(key,id)=>{if(key==='sizes'&&!window.confirm('Retirar este tamanho e seus preços?'))return;onChange(removePizzaRow(latest.current,key,id));if(expanded===id)setExpanded(null);};
 const add=(key,row)=>{const id=pizzaDraftId();onChange({...latest.current,[key]:[...latest.current[key],{id,...row}]});setQuery('');setCategory('');setAvailability('all');setExpanded(id);};
 const addSize=()=>add('sizes',{name:'',diameter:35,slices:8,maxFlavors:2,fixedPrice:''});
 const addFlavor=()=>add('flavors',{name:'',description:'',ingredients:'',image_url:'',category:'Tradicional',available:true,prices:{}});
 const addExtra=()=>add('extras',{kind:'Borda',name:'',available:true,prices:{}});
 async function saveFlavor(f){if(!onSaveFlavor||libraryBusy)return;setLibraryBusy(true);setPhotoError('');try{const saved=await onSaveFlavor(f);if(alive.current)update('flavors',f.id,{library_id:saved.id});}catch(e){if(alive.current)setPhotoError(e.message||'Falha ao salvar sabor');}finally{if(alive.current)setLibraryBusy(false);}}
 function importFlavor(){const f=flavorLibrary.find(x=>x.id===libraryChoice);if(!f||value.flavors.some(x=>x.library_id===f.id))return;const {id,name,description,ingredients,category,available}=f;add('flavors',{library_id:id,name,description,ingredients,category,available,prices:{}});setLibraryChoice('');}
 const applicable=flavorLibrary.filter(f=>!value.flavors.some(x=>x.library_id===f.id));
 const rows=tab==='flavors'?filterPizzaRows(value.flavors,query,category,availability):tab==='extras'?filterPizzaRows(value.extras,query,category,availability):[];
 let validation='';try{normalizePizzaConfig(value);}catch(e){validation=e.message;}
 const counts={sizes:value.sizes.length,flavors:value.flavors.length,extras:value.extras.length,prices:null};
 const setPrice=(key,row,size,v)=>onChange(updatePizzaPrice(latest.current,key,row,size,v));
 return <fieldset className="pz-workspace" disabled={disabled} aria-label="Configuração da pizza">
  {!embedded&&<><div className="pz-title"><div className="pz-title-icon"><Pizza size={24}/></div><div><h2>Monte sua pizza</h2><p>Configure o produto, os sabores e a cobrança.</p></div></div>
  <nav className="pz-steps" aria-label="Etapas da configuração">{steps.map(({id,label,Icon})=><button key={id} type="button" className={tab===id?'pz-step active':'pz-step secondary'} aria-pressed={tab===id} onClick={()=>changeTab(id)}><Icon size={18} aria-hidden="true"/><span>{label}</span>{counts[id]!==null&&<small>{counts[id]}</small>}</button>)}</nav></>}
  <div className="pz-content">
   {photoError&&<p className="pz-feedback error" role="alert">{photoError}</p>}
   {tab==='sizes'&&<>
    <Header title="Tamanhos da pizza" subtitle="Defina as medidas e a quantidade de sabores permitida." action="Novo tamanho" onAction={addSize}/>
    {!value.sizes.length?<Empty Icon={Ruler} title="Nenhum tamanho cadastrado" description="Comece criando os tamanhos que sua pizzaria vende."/>:<div className="pz-size-list">{value.sizes.map((size,index)=><article className="pz-card" key={size.id}><div className="pz-card-head"><div className="pz-size-icon"><Pizza size={22}/></div><div><strong>{size.name||'Novo tamanho'}</strong><small>{size.diameter||'—'} cm · {size.slices||'—'} fatias · {size.maxFlavors||'—'} sabor(es)</small></div>{embedded&&<button type="button" className="secondary pz-edit-size" aria-expanded={expanded===size.id} onClick={()=>setExpanded(expanded===size.id?null:size.id)}>Editar</button>}<button type="button" className="secondary pz-icon-button" aria-label={'Retirar tamanho '+(size.name||index+1)} onClick={()=>remove('sizes',size.id)}><Trash2 size={16}/></button></div>{(!embedded||expanded===size.id)&&<><Field name="Nome do tamanho"><input value={size.name} placeholder="Ex.: Grande" onChange={e=>update('sizes',size.id,{name:e.target.value})}/></Field><div className="pz-size-fields">{['diameter','slices','maxFlavors'].map((k,i)=><Field key={k} name={['Diâmetro (cm)','Fatias','Máx. sabores'][i]}><input type="number" min="1" max="100" step="1" value={size[k]} onChange={e=>update('sizes',size.id,{[k]:e.target.value})}/></Field>)}</div></>}</article>)}</div>}
   </>}
   {(tab==='flavors'||tab==='extras')&&<>
    <Header title={tab==='flavors'?'Sabores':'Bordas, massas e adicionais'} subtitle={tab==='flavors'?'Cadastre os sabores, fotos e ingredientes da sua pizza.':'Organize as opções que o cliente pode escolher.'} action={tab==='flavors'?'Novo sabor':'Nova opção'} onAction={tab==='flavors'?addFlavor:addExtra}/>
    {embedded&&tab==='flavors'&&onSaveFlavor&&<button type="button" className="secondary pz-library-toggle" aria-expanded={libraryOpen} onClick={()=>setLibraryOpen(!libraryOpen)}><LibraryBig size={18}/>Biblioteca de sabores</button>}
    {tab==='flavors'&&onSaveFlavor&&(!embedded||libraryOpen)&&<div className="pz-library"><LibraryBig size={20}/><div><strong>Biblioteca de sabores</strong><p>Reutilize os sabores da loja. Os preços são definidos nesta pizza.</p><div className="pz-library-row"><select aria-label="Sabor da biblioteca" value={libraryChoice} onChange={e=>setLibraryChoice(e.target.value)}><option value="">Selecione um sabor cadastrado</option>{applicable.map(f=><option key={f.id} value={f.id}>{f.name} · {f.category}</option>)}</select><button type="button" className="secondary" disabled={!libraryChoice||libraryBusy} onClick={importFlavor}>Adicionar</button></div></div></div>}
    <div className="pz-filters"><label className="pz-search"><Search size={17}/><input aria-label={tab==='flavors'?'Buscar sabor':'Buscar opção'} placeholder={tab==='flavors'?'Buscar sabores…':'Buscar opções…'} value={query} onChange={e=>setQuery(e.target.value)}/></label><select aria-label="Categoria ou tipo" value={category} onChange={e=>setCategory(e.target.value)}><option value="">Todos os tipos</option>{(tab==='flavors'?categories:extraKinds).map(c=><option key={c}>{c}</option>)}</select><select aria-label="Disponibilidade" value={availability} onChange={e=>setAvailability(e.target.value)}><option value="all">Todos</option><option value="active">Disponíveis</option><option value="inactive">Indisponíveis</option></select></div>
    {!rows.length?<Empty Icon={tab==='flavors'?Pizza:Layers} title={value[tab].length?'Nenhum resultado':'Nenhuma opção cadastrada'} description={value[tab].length?'Altere os filtros para encontrar outras opções.':tab==='flavors'?'Adicione seu primeiro sabor ou importe um da biblioteca.':'Cadastre bordas, massas ou adicionais, se desejar.'}/>:<div className="pz-list">{rows.map(row=>{const isFlavor=tab==='flavors',isOpen=expanded===row.id;return <article className="pz-card pz-option" key={row.id}>
     <div className="pz-option-top"><button type="button" className="pz-option-toggle secondary" aria-expanded={isOpen} onClick={()=>setExpanded(isOpen?null:row.id)}><span className="pz-thumb">{isFlavor?<Pizza size={21}/>:<Layers size={21}/>}</span><span className="pz-option-name"><strong>{row.name||(isFlavor?'Novo sabor':'Nova opção')}</strong><small>{row.category||row.kind}</small></span>{isOpen?<ChevronDown size={17}/>:<ChevronRight size={17}/>}</button><label className="pz-availability"><input type="checkbox" role="switch" aria-label={'Disponibilidade de '+(row.name||'opção')} checked={row.available!==false} onChange={event=>update(tab,row.id,{available:event.target.checked})}/><span>{row.available!==false?'Disponível':'Indisponível'}</span></label><button type="button" className="secondary pz-icon-button" aria-label={'Retirar '+(row.name||(isFlavor?'sabor':'opção'))} onClick={()=>remove(tab,row.id)}><Trash2 size={16}/></button></div>
     {isOpen&&<div className="pz-option-body"><Field name="Nome"><input value={row.name} onChange={e=>update(tab,row.id,{name:e.target.value})}/></Field><div className="pz-two"><Field name={isFlavor?'Categoria':'Tipo'}><select value={isFlavor?row.category:row.kind} onChange={e=>update(tab,row.id,isFlavor?{category:e.target.value}:{kind:e.target.value})}>{(isFlavor?categories:extraKinds).map(c=><option key={c}>{c}</option>)}</select></Field><label className="pz-check"><input type="checkbox" checked={row.available!==false} onChange={e=>update(tab,row.id,{available:e.target.checked})}/> Disponível</label></div>
      {isFlavor&&<><Field name="Descrição"><textarea rows={2} value={row.description||''} onChange={e=>update(tab,row.id,{description:e.target.value})}/></Field><Field name="Ingredientes"><textarea rows={2} value={row.ingredients||''} onChange={e=>update(tab,row.id,{ingredients:e.target.value})}/></Field>{onSaveFlavor&&<button type="button" className="secondary" disabled={libraryBusy||!row.name.trim()} onClick={()=>saveFlavor(row)}>{row.library_id?'Atualizar na biblioteca':'Salvar na biblioteca'}</button>}</>}
      <div className="pz-price-link"><button type="button" className="secondary" onClick={()=>changeTab('prices')}><Wallet size={16}/> Editar preços por tamanho</button></div>
     </div>}
    </article>})}</div>}
   </>}
   {tab==='prices'&&<>
    <Header title="Preços e regras de cobrança" subtitle="Escolha a regra e edite todos os valores em um só lugar."/>
    {embedded?<Field name="Forma de cálculo"><select value={value.rule} onChange={event=>onChange({...latest.current,rule:event.target.value})}>{rules.map(([id,name])=><option key={id} value={id}>{id==='max'?'Maior valor dos sabores':name}</option>)}</select></Field>:<div className="pz-rules" role="group" aria-label="Regra de cobrança">{rules.map(([id,name,description])=><label key={id} className={value.rule===id?'pz-rule active':'pz-rule'}><input type="radio" name="pizza-price-rule" checked={value.rule===id} onChange={()=>onChange({...latest.current,rule:id})}/><span><strong>{name}</strong><small>{description}</small></span></label>)}</div>}
    {!value.sizes.length?<Empty Icon={Ruler} title="Cadastre um tamanho antes de definir preços" description="Os valores são configurados individualmente por tamanho." action="Ir para tamanhos" onAction={()=>changeTab('sizes')}/>:<>
     {value.rule==='fixed'&&<div className="pz-fixed"><strong>Preço fixo por tamanho</strong><div className="pz-size-fields">{value.sizes.map(s=><Field key={s.id} name={s.name||'Tamanho'}><PriceInput label={'Preço fixo '+(s.name||'Tamanho')} value={s.fixedPrice} onChange={v=>update('sizes',s.id,{fixedPrice:v})}/></Field>)}</div></div>}
     <p className="pz-hint">Deixe em branco para indisponibilizar a opção naquele tamanho. Informe 0 para uma opção gratuita. {value.rule==='fixed'&&'No preço fixo, preencha 0 nos sabores que devem estar disponíveis sem acréscimo individual.'}</p>
     <div className="pz-matrix-scroll" tabIndex={0} role="region" aria-label="Tabela de preços por tamanho"><table className="pz-matrix"><thead><tr><th scope="col">Opção</th>{value.sizes.map(s=><th scope="col" key={s.id}>{s.name||'Tamanho'}</th>)}</tr></thead><tbody>{[['flavors','Sabores'],['extras','Bordas, massas e adicionais']].map(([key,title])=><React.Fragment key={key}><tr className="pz-matrix-group"><th colSpan={value.sizes.length+1}>{title}</th></tr>{value[key].length?value[key].map((r,index)=><tr key={r.id}><th scope="row">{r.name||('Opção '+(index+1))}<small>{r.available===false?'Indisponível':r.category||r.kind}</small></th>{value.sizes.map(s=><td key={s.id} data-size={s.name||'Tamanho'}><PriceInput label={'Preço '+(r.name||('Opção '+(index+1)))+' — '+(s.name||'Tamanho')} value={r.prices?.[s.id]} onChange={v=>setPrice(key,r.id,s.id,v)}/></td>)}</tr>):<tr><td colSpan={value.sizes.length+1}>Nenhuma opção cadastrada.</td></tr>}</React.Fragment>)}</tbody></table></div>
    </>}
   </>}
  </div>
  {!embedded&&<div className="pz-footer"><p className={validation?'pz-readiness':'pz-readiness ready'} role="status">{validation?<><span className="pz-status-dot"/><span>{validation}</span></>:<><CircleCheck size={17}/><span>Configuração válida. Revise os dados e salve a pizza.</span></>}</p><div className="pz-footer-actions">{tab!=='sizes'&&<button type="button" className="secondary" onClick={()=>changeTab(steps[steps.findIndex(s=>s.id===tab)-1].id)}>Voltar</button>}{tab!=='prices'&&<button type="button" onClick={()=>changeTab(steps[steps.findIndex(s=>s.id===tab)+1].id)}>Continuar <ChevronRight size={16}/></button>}</div></div>}
 </fieldset>;
}
