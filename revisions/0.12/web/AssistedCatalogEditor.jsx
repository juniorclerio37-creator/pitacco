import {DraftPhoto,uploadDraftPhoto} from './AssistedMenuPhotos.jsx';
import React,{useState} from 'react';
const product=()=>({name:'',category:'Outros',description:'',price:'',photo_path:'',groups:[]});
const group=()=>({name:'',min:0,max:1,options:[]});
const option=()=>({name:'',price:0});
const replace=(a,i,v)=>a.map((x,n)=>n===i?v:x);
const remove=(a,i)=>a.filter((_,n)=>n!==i);
const number=v=>v===''?null:Number(v);
const normalize=items=>items.map((p,i)=>({name:String(p.name||'').trim(),category:String(p.category||'').trim(),description:String(p.description||''),price:number(p.price),photo_path:String(p.photo_path||''),active:true,groups:(p.groups||[]).map((g,k)=>({name:String(g.name||'').trim(),min:number(g.min),max:number(g.max),sort_order:k,options:(g.options||[]).map((o,n)=>({name:String(o.name||'').trim(),price:number(o.price),available:true,sort_order:n}))}))}));
export function CatalogPreview({client,items=[]}){return <div><strong>{items.length} produto(s)</strong>{items.map((p,i)=><details key={i}><summary>{p.category} · {p.name} · R$ {Number(p.price).toFixed(2)}</summary><DraftPhoto client={client} path={p.photo_path}/><p>{p.description}</p>{(p.groups||[]).map((g,k)=><div key={k}><strong>{g.name} (mín. {g.min}, máx. {g.max})</strong>{(g.options||[]).map((o,n)=><p key={n}>{o.name} · R$ {Number(o.price).toFixed(2)}</p>)}</div>)}</details>)}</div>;}
export default function AssistedCatalogEditor({client,row,onSave,busy}){
 const [revision]=useState(row.revision),[uploading,setUploading]=useState(false),[photoError,setPhotoError]=useState('');
 const [items,setItems]=useState(()=>row.catalog_draft?.length?structuredClone(row.catalog_draft):[product()]);
 const change=(i,patch)=>setItems(a=>replace(a,i,{...a[i],...patch}));
 function changeGroup(i,k,patch){change(i,{groups:replace(items[i].groups,k,{...items[i].groups[k],...patch})});}
 if(revision!==row.revision)return <p role="alert">Versão alterada. Feche e reabra o editor para atualizar.</p>;
 return <div className="cc-card"><h4>Digitação do cardápio · versão {row.revision}</h4><p>Salve um rascunho ou envie para aprovação. O catálogo ativo não será alterado. As fotos ficam privadas até o lojista aprovar a publicação.</p>
 {photoError&&<p role="alert">{photoError}</p>}
 <fieldset disabled={busy||uploading}>{items.map((p,i)=><details key={i} open={items.length===1||undefined}><summary>{p.name||'Novo produto'} · {p.category}</summary>
 <label>Nome<input maxLength={120} value={p.name} onChange={e=>change(i,{name:e.target.value})}/></label>
 <label>Categoria<input maxLength={80} value={p.category} onChange={e=>change(i,{category:e.target.value})}/></label>
 <label>Descrição<textarea maxLength={1000} value={p.description} onChange={e=>change(i,{description:e.target.value})}/></label>
 <label>Preço (R$)<input type="number" min="0.01" max="100000" step="0.01" value={p.price??''} onChange={e=>change(i,{price:e.target.value})}/></label>
 <DraftPhoto client={client} path={p.photo_path}/><label>Foto do produto<input type="file" accept="image/jpeg,image/png,image/webp" disabled={row.status==='awaiting_review'||uploading} onChange={async ev=>{const file=ev.target.files?.[0];if(!file)return;setUploading(true);setPhotoError('');try{change(i,{photo_path:await uploadDraftPhoto(client,row.id,file)});}catch(err){setPhotoError(err.message||'Falha no envio');}finally{setUploading(false);}}}/></label>{p.photo_path&&<button type="button" onClick={()=>change(i,{photo_path:''})}>Retirar foto do rascunho</button>}
 {(p.groups||[]).map((g,k)=><fieldset key={k}><legend>Grupo de complementos</legend>
 <label>Nome<input maxLength={100} value={g.name} onChange={e=>changeGroup(i,k,{name:e.target.value})}/></label>
 <label>Mínimo<input type="number" min="0" max="100" value={g.min??''} onChange={e=>changeGroup(i,k,{min:e.target.value})}/></label>
 <label>Máximo<input type="number" min="1" max="100" value={g.max??''} onChange={e=>changeGroup(i,k,{max:e.target.value})}/></label>
 {g.options.map((o,n)=><div key={n}><label>Complemento<input maxLength={100} value={o.name} onChange={e=>changeGroup(i,k,{options:replace(g.options,n,{...o,name:e.target.value})})}/></label><label>Adicional (R$)<input type="number" min="0" step="0.01" value={o.price??''} onChange={e=>changeGroup(i,k,{options:replace(g.options,n,{...o,price:e.target.value})})}/></label><button type="button" onClick={()=>changeGroup(i,k,{options:remove(g.options,n)})}>Remover complemento</button></div>)}
 <button type="button" disabled={g.options.length>=100} onClick={()=>changeGroup(i,k,{options:[...g.options,option()]})}>Adicionar complemento</button>
 <button type="button" onClick={()=>change(i,{groups:remove(p.groups,k)})}>Remover grupo</button></fieldset>)}
 <button type="button" disabled={p.groups.length>=40} onClick={()=>change(i,{groups:[...p.groups,group()]})}>Adicionar grupo</button><button type="button" onClick={()=>setItems(a=>remove(a,i))}>Remover produto</button></details>)}
 <button type="button" disabled={items.length>=300} onClick={()=>setItems(a=>[...a,product()])}>Adicionar produto</button>
 <button type="button" onClick={()=>onSave(normalize(items),false,revision)}>Salvar rascunho</button>
 <button type="button" disabled={!items.length} onClick={()=>{if(window.confirm('Enviar esta versão para revisão do lojista?'))onSave(normalize(items),true,revision);}}>Enviar para aprovação</button>
 </fieldset></div>;
}
