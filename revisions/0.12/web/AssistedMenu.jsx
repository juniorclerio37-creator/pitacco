import React,{useEffect,useState} from 'react';
const bucket='pitacco-assisted-menu';
const labels={draft:'Rascunho não enviado',received:'Recebida',in_progress:'Em digitação',needs_info:'Aguardando informações',canceled:'Cancelada'};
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
 const [open,setOpen]=useState(false);
 const allowed=!admin||access?.aal==='aal2';
 async function refresh(){if(!allowed)return;try{setRows(await rpc(client,'list',{p_store:admin?null:storeId,p_page:page})||[]);}catch(e){setError(e.message||'Não foi possível consultar solicitações.');}}
 useEffect(()=>{let live=true;if(!allowed)return;async function load(){try{const r=await rpc(client,'list',{p_store:admin?null:storeId,p_page:page});if(live)setRows(r||[]);}catch(e){if(live)setError(e.message||'Consulta indisponível');}}void load();const timer=setInterval(load,30000);return()=>{live=false;clearInterval(timer)};},[client,storeId,admin,allowed,page]);
 async function submit(e){e.preventDefault();if(busy)return;setError('');setNotice('');setBusy(true);let id;
 try{
 if(!files.length&&!link.trim())throw Error('Envie pelo menos uma foto, PDF ou link. O link não é obrigatório.');
 if(files.length>10)throw Error('Envie até 10 arquivos por solicitação.');
 for(const f of files)await checkFile(f);
 id=await rpc(client,'create',{p_store:storeId,p_link:link.trim(),p_notes:notes});
 for(let i=0;i<files.length;i++){const r=await client.storage.from(bucket).upload(id+'/'+(i+1),files[i],{contentType:files[i].type,upsert:false});if(r.error)throw r.error;}
 await rpc(client,'submit',{p_id:id});setNotice('Cardápio enviado! A equipe do Pitacco recebeu sua solicitação.');setFiles([]);setLink('');setNotes('');e.target.reset?.();setOpen(false);
 }catch(err){setError((err.message||'Envio não concluído.')+(id?' Se a solicitação aparecer como rascunho, cancele-a e tente novamente.':''));}finally{setBusy(false);await refresh();}
 }
 async function action(name,args){setBusy(true);setError('');setNotice('');try{await rpc(client,name,args);setNotice('Solicitação atualizada.');}catch(e){setError(e.message||'Não foi possível atualizar.');}finally{setBusy(false);await refresh();}}
 if(!allowed)return <section className="cc-card"><h2>Solicitações de cardápio</h2><p>Valide o segundo fator em Minha segurança para consultar os anexos privados.</p></section>;
 return <section className={admin?'cc-card':'mi-warning'} aria-label="Solicitações de cardápio"><h3>{admin?'Solicitações de cardápio':'Prefere que nossa equipe cadastre seu cardápio?'}</h3>
 {!admin&&<><p>Envie fotos do cardápio, PDF ou um link. Não precisa ter cardápio online.</p><button type="button" onClick={()=>setOpen(v=>!v)} disabled={busy}>Enviar cardápio para a equipe do Pitacco</button>{open&&<form onSubmit={submit}><fieldset disabled={busy}><label>Fotos ou PDF (até 10 arquivos de 10 MB)<input type="file" multiple accept="image/jpeg,image/png,image/webp,application/pdf" onChange={e=>setFiles(Array.from(e.target.files||[]))}/></label><label>Link (opcional)<input type="url" maxLength={2048} value={link} onChange={e=>setLink(e.target.value)}/></label><label>Observações (opcional)<textarea maxLength={2000} value={notes} onChange={e=>setNotes(e.target.value)}/></label><button type="submit">{busy?'Enviando…':'Solicitar cadastro do cardápio'}</button></fieldset></form>}</>}
 {error&&<p role="alert">{error}</p>}{notice&&<p role="status">{notice}</p>}
 <button type="button" onClick={refresh} disabled={busy}>Atualizar solicitações</button>
 {rows.length===0&&<p>Nenhuma solicitação nesta página.</p>}
 {rows.map(r=><article className={admin?'cc-card':'panel'} key={r.id}><strong>{admin?r.store_name:'Solicitação'} · {labels[r.status]||r.status}</strong><p>{new Date(r.created_at).toLocaleString('pt-BR')}</p>{r.source_link&&<p style={{overflowWrap:'anywhere'}}>Link informado: {r.source_link}</p>}{r.notes&&<p style={{whiteSpace:'pre-wrap'}}>{r.notes}</p>}{r.team_message&&<p style={{whiteSpace:'pre-wrap'}}>Equipe: {r.team_message}</p>}
 <p>{r.attachments.length} anexo(s)</p>{r.attachments.map((p,i)=><button type="button" key={p} onClick={()=>download(client,p).catch(e=>setError(e.message))}>Baixar anexo {i+1}</button>)}
 {admin?<><p>Arquivos enviados pelo lojista: trate como conteúdo não confiável.</p><label>Mensagem para o lojista<textarea maxLength={2000} value={messages[r.id]??r.team_message} onChange={e=>setMessages(m=>({...m,[r.id]:e.target.value}))}/></label><button type="button" disabled={busy} onClick={()=>action('update',{p_id:r.id,p_status:'in_progress',p_message:messages[r.id]??r.team_message})}>Marcar em digitação</button><button type="button" disabled={busy} onClick={()=>action('update',{p_id:r.id,p_status:'needs_info',p_message:messages[r.id]??r.team_message})}>Pedir esclarecimentos</button></>:['draft','received','needs_info'].includes(r.status)&&<button type="button" disabled={busy} onClick={()=>{if(window.confirm('Cancelar solicitação?'))void action('cancel',{p_id:r.id});}}>Cancelar</button>}
 </article>)}
 <button type="button" disabled={!page||busy} onClick={()=>setPage(n=>n-1)}>Anterior</button><button type="button" disabled={rows.length<25||busy} onClick={()=>setPage(n=>n+1)}>Próxima</button>
 </section>;
}
