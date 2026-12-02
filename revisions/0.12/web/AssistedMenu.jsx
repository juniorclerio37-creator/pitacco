import {Headset,Info} from 'lucide-react';
import './AssistedMenu.css';
import {prepareApprovedPhotos} from './AssistedMenuPhotos.jsx';
import AssistedMenuNotices from './AssistedMenuNotices.jsx';
import AssistedCatalogEditor,{CatalogPreview} from './AssistedCatalogEditor.jsx';
import React,{useEffect,useState} from 'react';
const bucket='pitacco-assisted-menu';
const labels={draft:'Rascunho não enviado',received:'Recebida',in_progress:'Em digitação',needs_info:'Aguardando informações',awaiting_review:'Aguardando sua revisão',completed:'Concluída',canceled:'Cancelada'};
const types={'image/jpeg':'jpg','image/png':'png','image/webp':'webp','application/pdf':'pdf'};
async function rpc(client,name,args){const r=await client.rpc('pitacco_assisted_menu_'+name,args);if(r.error)throw r.error;return r.data;}
async function checkFile(f){
 if(!types[f.type]||!f.size||f.size>10*1024*1024)throw Error('Use fotos JPG, PNG, WebP ou PDF de até 10 MB por arquivo.');
 const b=new Uint8Array(await f.slice(0,12).arrayBuffer()),s=String.fromCharCode(...b);
 const valid=f.type==='image/jpeg'?b[0]===255&&b[1]===216&&b[2]===255:f.type==='image/png'?b[0]===137&&s.slice(1,4)==='PNG':f.type==='image/webp'?s.startsWith('RIFF')&&s.slice(8,12)==='WEBP':s.startsWith('%PDF-');
 if(!valid)throw Error('O formato do arquivo não corresponde ao conteúdo.');
}
async function download(client,path){
 const r=await client.storage.from(bucket).download(path);if(r.error)throw r.error;
 const url=URL.createObjectURL(r.data);const a=document.createElement('a');a.href=url;a.download='cardapio-'+path.split('/').pop()+'.'+(types[r.data.type]||'bin');a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);
}
export default function AssistedMenu({client,storeId,admin=false,access}){
 const [files,setFiles]=useState([]),[link,setLink]=useState(''),[notes,setNotes]=useState(''),[rows,setRows]=useState([]),[page,setPage]=useState(0),[busy,setBusy]=useState(false),[error,setError]=useState(''),[notice,setNotice]=useState(''),[messages,setMessages]=useState({});
 const [open,setOpen]=useState(false),[editing,setEditing]=useState(null),[showRequests,setShowRequests]=useState(false),[loaded,setLoaded]=useState(false);
 const allowed=!admin||access?.aal==='aal2';
 async function refresh(){if(!allowed)return;try{setRows(await rpc(client,'list',{p_store:admin?null:storeId,p_page:page})||[]);setLoaded(true);}catch(e){setError(e.message||'Não foi possível consultar solicitações.');}}
 useEffect(()=>{let live=true;if(!allowed)return;async function load(){try{const r=await rpc(client,'list',{p_store:admin?null:storeId,p_page:page});if(live){setRows(r||[]);setLoaded(true);}}catch(e){if(live)setError(e.message||'Consulta indisponível');}}void load();const timer=setInterval(load,30000);return()=>{live=false;clearInterval(timer)};},[client,storeId,admin,allowed,page]);
 async function submit(e){e.preventDefault();if(busy)return;setError('');setNotice('');setBusy(true);let id;
 try{
 if(!files.length&&!link.trim())throw Error('Envie pelo menos uma foto, PDF ou link. O link não é obrigatório.');
 if(files.length>10)throw Error('Envie até 10 arquivos por solicitação.');
 for(const f of files)await checkFile(f);
 id=await rpc(client,'create',{p_store:storeId,p_link:link.trim(),p_notes:notes});
 for(let i=0;i<files.length;i++){const r=await client.storage.from(bucket).upload(id+'/'+(i+1),files[i],{contentType:files[i].type,upsert:false});if(r.error)throw r.error;}
 await rpc(client,'submit',{p_id:id});setNotice('Cardápio enviado! A equipe do Pitacco recebeu sua solicitação.');setFiles([]);setLink('');setNotes('');e.target.reset?.();setOpen(false);setShowRequests(true);
 }catch(err){setError((err.message||'Envio não concluído.')+(id?' Se a solicitação aparecer como rascunho, cancele-a e tente novamente.':''));}finally{setBusy(false);await refresh();}
 }
 async function action(name,args){setBusy(true);setError('');setNotice('');try{if(name==='publish'){const row=rows.find(r=>r.id===args.p_id&&r.revision===args.p_revision);if(!row)throw Error('Atualize a solicitação.');await prepareApprovedPhotos(client,row);}await rpc(client,name,args);setNotice('Solicitação atualizada.');if(name==='save_catalog')setEditing(null);}catch(e){setError(e.message||'Não foi possível atualizar.');}finally{setBusy(false);await refresh();}}
 if(!allowed)return <section className="cc-card"><h2>Solicitações de cardápio</h2><p>Valide o segundo fator em Minha segurança para consultar os anexos privados.</p></section>;
 return <section className={admin?'cc-card':'mi-assisted-card'} aria-label="Solicitações de cardápio">{admin?<h3>Solicitações de cardápio</h3>:<div className="mi-assisted-heading"><span className="mi-assisted-icon"><Headset size={25} aria-hidden="true"/></span><div><h3>Precisa de ajuda com o cardápio?</h3><p>Envie fotos, PDF ou um link. Nossa equipe pode cadastrar para você.</p></div></div>}
 {admin&&<AssistedMenuNotices client={client} admin access={access}/>}
 {!admin&&<><div className="mi-assisted-actions"><button className="mi-assisted-primary" type="button" aria-expanded={open} onClick={()=>setOpen(v=>!v)} disabled={busy}>{open?'Fechar formulário':'Solicitar ajuda da equipe'}</button><button className="mi-assisted-link" type="button" aria-expanded={showRequests} onClick={()=>{setShowRequests(v=>!v);if(!showRequests)void refresh()}} disabled={busy}>{showRequests?'Ocultar solicitações':'Ver solicitações'}</button></div>{open&&<form className="mi-assisted-form" onSubmit={submit}><fieldset disabled={busy}><label>Fotos ou PDF (até 10 arquivos de 10 MB)<input type="file" multiple accept="image/jpeg,image/png,image/webp,application/pdf" onChange={e=>setFiles(Array.from(e.target.files||[]))}/></label><label>Link (opcional)<input type="url" maxLength={2048} value={link} onChange={e=>setLink(e.target.value)}/></label><label>Observações (opcional)<textarea maxLength={2000} value={notes} onChange={e=>setNotes(e.target.value)}/></label><button type="submit">{busy?'Enviando…':'Solicitar cadastro do cardápio'}</button></fieldset></form>}</>}
 {error&&<p role="alert">{error}</p>}{notice&&<p role="status">{notice}</p>}
 {!admin&&<div className="mi-assisted-status" role="status"><Info size={16} aria-hidden="true"/><span>{!loaded?(error?'Não foi possível consultar as solicitações.':'Consultando solicitações…'):rows.length===0&&page===0?'Nenhuma solicitação no momento.':rows.length===0?'Nenhuma solicitação nesta página.':rows.length+' solicitação(ões) nesta página.'}</span></div>}
 {(admin||showRequests)&&<div className="mi-assisted-history"><button type="button" className="secondary" onClick={refresh} disabled={busy}>Atualizar solicitações</button>
 {admin&&loaded&&rows.length===0&&<p>Nenhuma solicitação nesta página.</p>}
 {rows.map(r=><article className={admin?'cc-card':'panel'} key={r.id}><strong>{admin?r.store_name:'Solicitação'} · {labels[r.status]||r.status}</strong><p>{new Date(r.created_at).toLocaleString('pt-BR')}</p>{r.source_link&&<p style={{overflowWrap:'anywhere'}}>Link informado: {r.source_link}</p>}{r.notes&&<p style={{whiteSpace:'pre-wrap'}}>{r.notes}</p>}{r.team_message&&<p style={{whiteSpace:'pre-wrap'}}>Equipe: {r.team_message}</p>}{r.merchant_message&&<p style={{whiteSpace:'pre-wrap'}}>Lojista: {r.merchant_message}</p>}
 <p>{r.attachments.length} anexo(s)</p>{r.attachments.map((p,i)=><button type="button" key={p} onClick={()=>download(client,p).catch(e=>setError(e.message))}>Baixar anexo {i+1}</button>)}
 {r.status==='completed'&&<p>Publicação concluída: {r.publish_summary?.created??0} novos produtos; {r.publish_summary?.duplicates??0} repetidos ignorados.</p>}
 {admin&&['received','in_progress','needs_info','awaiting_review'].includes(r.status)&&<><button type="button" onClick={()=>setEditing(editing===r.id?null:r.id)}>Digitar / editar cardápio</button>{editing===r.id&&<AssistedCatalogEditor key={r.id} client={client} row={r} busy={busy} onSave={(items,review,revision)=>action('save_catalog',{p_id:r.id,p_revision:revision,p_items:items,p_review:review})}/>}</>}
 {!admin&&r.status==='awaiting_review'&&<><CatalogPreview client={client} items={r.catalog_draft}/><p>A aprovação adiciona novos produtos; itens de mesmo nome e categoria são mantidos.</p><button type="button" disabled={busy} onClick={()=>{if(window.confirm('Aprovar e publicar os novos produtos e suas fotos? Os produtos existentes serão preservados.'))void action('publish',{p_id:r.id,p_revision:r.revision});}}>Aprovar e publicar</button></>}
 {!admin&&['awaiting_review','needs_info'].includes(r.status)&&<><label>Correções ou esclarecimentos<textarea maxLength={2000} value={messages[r.id]||''} onChange={e=>setMessages(m=>({...m,[r.id]:e.target.value}))}/></label><button type="button" disabled={busy||!(messages[r.id]||'').trim()} onClick={()=>action('feedback',{p_id:r.id,p_revision:r.revision,p_message:messages[r.id]})}>Enviar para a equipe</button></>}
 {admin&&r.status!=='completed'?<><p>Arquivos enviados pelo lojista: trate como conteúdo não confiável.</p><label>Mensagem para o lojista<textarea maxLength={2000} value={messages[r.id]??r.team_message} onChange={e=>setMessages(m=>({...m,[r.id]:e.target.value}))}/></label><button type="button" disabled={busy} onClick={()=>action('update',{p_id:r.id,p_status:'in_progress',p_message:messages[r.id]??r.team_message})}>Marcar em digitação</button><button type="button" disabled={busy} onClick={()=>action('update',{p_id:r.id,p_status:'needs_info',p_message:messages[r.id]??r.team_message})}>Pedir esclarecimentos</button></>:!admin&&['draft','received','needs_info','awaiting_review'].includes(r.status)&&<button type="button" disabled={busy} onClick={()=>{if(window.confirm('Cancelar solicitação?'))void action('cancel',{p_id:r.id});}}>Cancelar</button>}
 </article>)}
 {(page>0||rows.length>=25)&&<div className="mi-assisted-pagination"><button className="secondary" type="button" disabled={!page||busy} onClick={()=>setPage(n=>n-1)}>Anterior</button><span>Página {page+1}</span><button className="secondary" type="button" disabled={rows.length<25||busy} onClick={()=>setPage(n=>n+1)}>Próxima</button></div>}</div>}
 </section>;
}
