import React,{useEffect,useState,useRef} from 'react';

const categories={pedidos:'Pedidos',impressoes:'Impressão',entregas:'Entregas',financeiro:'Financeiro',integracoes:'Integrações',acesso:'Acesso',outros:'Outros'};
const suggestionTypes={melhoria:'Melhoria',integracao:'Nova integração',funcionalidade:'Nova funcionalidade',outra:'Outra ideia'};
const statuses={open:'Aberto',in_progress:'Em atendimento',waiting_store:'Aguardando lojista',resolved:'Resolvido',closed:'Encerrado'};
const dt=new Intl.DateTimeFormat('pt-BR',{timeZone:'America/Sao_Paulo',dateStyle:'short',timeStyle:'short'});
const stamp=value=>value?dt.format(new Date(value)):'—';

export default function SupportCenter({client,storeId=null,stores=[],owner=false,suggestionMode=false,displayMode='all',helpCapabilities=null,onOpenNew,onOpenHistory}){
 const [selectedStore,setSelectedStore]=useState(storeId||''),[status,setStatus]=useState('');
 const [page,setPage]=useState(0),[revision,refresh]=useState(0);
 const [records,setRecords]=useState(null),[details,setDetails]=useState(null);
 const [opened,setOpened]=useState(null),[busy,setBusy]=useState(false),[failure,setFailure]=useState(''),[notice,setNotice]=useState('');
 const [category,setCategory]=useState('pedidos'),[subject,setSubject]=useState(''),[description,setDescription]=useState('');
 const [orderNumber,setOrderNumber]=useState(''),[image,setImage]=useState(null),[attached,setAttached]=useState(null);
 const showForm=!owner&&displayMode!=='history',showHistory=displayMode!=='create';
 const [suggestionType,setSuggestionType]=useState('melhoria');
 const submitting=useRef(false);
 const [reply,setReply]=useState(''),[newStatus,setNewStatus]=useState('in_progress'),[reason,setReason]=useState('');

 useEffect(()=>{
  if(!showHistory)return;
  let live=true;
  setFailure('');setRecords(null);
  client.rpc('pitacco_support_list',{p_store:storeId||selectedStore||null,p_status:status||null,p_page:page})
   .then(({data,error})=>{if(error)throw error;if(live)setRecords(data)})
   .catch(err=>{if(live)setFailure(err.message||'Não foi possível carregar os chamados.')});
  return()=>{live=false};
 },[client,storeId,selectedStore,status,page,revision,showHistory]);
 useEffect(()=>{
  if(!opened){setDetails(null);return;}
  let live=true;
  client.rpc('pitacco_support_details',{p_ticket:opened})
   .then(({data,error})=>{if(error)throw error;if(live)setDetails(data)})
   .catch(error=>{if(live)setFailure(error.message||'Não foi possível abrir o histórico.')});
  return()=>{live=false};
 },[client,opened,revision]);

 useEffect(()=>{
  setAttached(null);if(!opened||(!owner&&!helpCapabilities?.attachments))return;let live=true;
  async function getImage(){try{if(owner){const cap=await client.rpc('pitacco_support_help_capabilities');if(cap.error||!cap.data?.attachments)return;}const {data,error}=await client.rpc('pitacco_support_image',{p_ticket:opened});if(live&&!error&&['image/png','image/jpeg'].includes(data?.mime)&&typeof data.base64==='string'&&data.base64.length<2200000&&/^[A-Za-z0-9+/=\s]+$/.test(data.base64))setAttached('data:'+data.mime+';base64,'+data.base64.replace(/\s/g,''));}catch{}}
  void getImage();return()=>{live=false};
 },[client,opened,owner,helpCapabilities?.attachments]);
 async function act(call,params,success){
  setBusy(true);setFailure('');setNotice('');
  try{
   const {error}=await client.rpc(call,params);
   if(error)throw error;
   setNotice(success);refresh(x=>x+1);
   return true;
  }catch(err){setFailure(err.message||'Não foi possível concluir a operação.');return false;}
  finally{setBusy(false)}
 }
 async function create(event){
  event.preventDefault();
  if(suggestionMode&&!owner){
   if(submitting.current||!storeId)return;
   const title=subject.trim(),body=description.trim();
   if(title.length<8||title.length>120||body.length<15||body.length>3000||!Object.hasOwn(suggestionTypes,suggestionType)){setFailure('Informe um assunto de 8 a 120 caracteres e uma descrição de 15 a 3000 caracteres.');return;}
   submitting.current=true;setBusy(true);setFailure('');setNotice('');
   try{
    const {data,error}=await client.rpc('pitacco_support_create',{p_store:storeId,p_category:suggestionType==='integracao'?'integracoes':'outros',p_subject:`Sugestão · ${suggestionTypes[suggestionType]}: ${title}`,p_description:body});
    if(error)throw error;
    if(typeof data!=='string'||!/^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/i.test(data))throw new Error('Não foi possível confirmar o envio. Confira o histórico antes de tentar novamente.');
    setNotice('Sugestão enviada ao Super Admin. Obrigado por contribuir com o Pitacco!');setSubject('');setDescription('');setPage(0);setStatus('');refresh(x=>x+1);
   }catch(err){setFailure(err.message||'Não foi possível enviar a sugestão.');}
   finally{submitting.current=false;setBusy(false);}
   return;
  }
  if(submitting.current||!storeId)return;
  const body=description.trim()+(orderNumber.trim()?'\n\nNúmero do pedido: '+orderNumber.trim():'');
  if(description.trim().length<15||body.length>3000||subject.trim().length<8){setFailure('Confira o assunto e a descrição (até 3000 caracteres incluindo o número do pedido).');return;}
  if(image&&(!helpCapabilities?.attachments||!['image/png','image/jpeg'].includes(image.type)||image.size>1572864)){setFailure('Selecione uma imagem PNG ou JPEG de até 1,5 MB.');return;}
  submitting.current=true;setBusy(true);setFailure('');setNotice('');
  try{
   const params={p_store:storeId,p_category:category,p_subject:subject.trim(),p_description:body};
   if(image){const url=await new Promise((resolve,reject)=>{const reader=new FileReader();reader.onload=()=>resolve(reader.result);reader.onerror=()=>reject(new Error('Não foi possível ler a imagem.'));reader.readAsDataURL(image)});params.p_image=String(url).split(',')[1];params.p_mime=image.type;}
   const {data,error}=await client.rpc(image?'pitacco_support_create_with_image':'pitacco_support_create',params);
   if(error)throw error;if(typeof data!=='string'||!/^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/i.test(data))throw new Error('Não foi possível confirmar o envio. Confira seus chamados antes de tentar novamente.');
   setNotice('Chamado criado. O administrador poderá acompanhar e responder.');setSubject('');setDescription('');setOrderNumber('');setImage(null);setPage(0);refresh(x=>x+1);
  }catch(err){setFailure(err.message||'Não foi possível abrir o chamado.');}finally{submitting.current=false;setBusy(false)}
 }
 async function sendReply(event){
  event.preventDefault();
  const ok=await act('pitacco_support_reply',{p_ticket:opened,p_message:reply.trim()},'Mensagem enviada ao histórico do chamado.');
  if(ok)setReply('');
 }
 async function changeStatus(event){
  event.preventDefault();
  const ok=await act('pitacco_owner_support_status',{p_ticket:opened,p_status:newStatus,p_reason:reason.trim()},'Situação registrada no histórico.');
  if(ok)setReason('');
 }
 return <section className={owner?'panel':'panel hc-support'} aria-label={owner?'Central de suporte do Pitacco':suggestionMode?'Enviar sugestão':'Chamados de suporte'}>
  <h3>{owner?'Central de suporte · Todas as lojas':suggestionMode?'Envie sua sugestão':displayMode==='history'?'Meus chamados':'Abrir chamado'}</h3>
  <p>{suggestionMode?'Compartilhe ideias de melhorias, novas integrações e funcionalidades diretamente com a equipe do Pitacco.':'Envie solicitações sem sair do painel. As mensagens ficam vinculadas à loja e podem ser acompanhadas aqui.'}</p>
  {displayMode==='history'&&onOpenNew&&<button className="hc-primary" type="button" onClick={onOpenNew}>Abrir chamado</button>}
  {showForm&&<form onSubmit={create} aria-label={suggestionMode?'Formulário de sugestão':'Abrir chamado de suporte'}>
   {!suggestionMode&&<label>Tipo de problema<select value={category} onChange={e=>setCategory(e.target.value)}>{Object.entries(categories).map(([key,label])=><option key={key} value={key}>{label}</option>)}</select></label>}
   <label>Assunto<input required minLength={8} maxLength={suggestionMode?120:160} value={subject} onChange={e=>setSubject(e.target.value)} placeholder={suggestionMode?'Resuma sua ideia':'Descreva o problema em poucas palavras'}/></label>
   {suggestionMode&&<label>Tipo de sugestão<select value={suggestionType} onChange={e=>setSuggestionType(e.target.value)}>{Object.entries(suggestionTypes).map(([key,label])=><option key={key} value={key}>{label}</option>)}</select></label>}
   <label>Descrição<textarea required minLength={15} maxLength={3000} rows={4} value={description}
    onChange={e=>setDescription(e.target.value)} placeholder={suggestionMode?'Conte como sua ideia ajudaria a operação, sem informar dados pessoais ou senhas':'Explique o que aconteceu, sem informar senhas ou dados bancários'}/></label>
   {!suggestionMode&&<><label>Número do pedido (opcional)<input value={orderNumber} onChange={e=>setOrderNumber(e.target.value)} maxLength={80} placeholder="Ex.: 12345"/></label>{helpCapabilities?.attachments&&<><label>Adicionar imagem (opcional)<input key={image?'selected':'empty'} aria-label="Adicionar imagem" type="file" accept="image/png,image/jpeg" onChange={e=>{const file=e.target.files?.[0];setFailure('');if(file&&(!['image/png','image/jpeg'].includes(file.type)||file.size>1572864)){setFailure('Selecione PNG ou JPEG de até 1,5 MB.');e.target.value='';return;}setImage(file||null)}}/><small>PNG ou JPEG, até 1,5 MB. Não inclua dados pessoais ou senhas.</small></label>{image&&<button type="button" className="hc-route" onClick={()=>setImage(null)}>{image.name} · Remover imagem</button>}</>}</>}
   <button type="submit" disabled={busy||!storeId}>{suggestionMode?(busy?'Enviando…':'Enviar sugestão'):(busy?'Enviando…':'Enviar chamado')}</button>
   {onOpenHistory&&<button type="button" className="hc-link" onClick={onOpenHistory}>Acompanhar meus chamados</button>}
  </form>}
  {failure&&<p role="alert">{failure}</p>}
  {notice&&<p role="status">{notice}</p>}
  {showHistory&&<>{suggestionMode&&<h4>Histórico de solicitações da loja</h4>}
  <div className="dispatch-actions">
   {owner&&<label>Loja<select aria-label="Filtrar chamados por loja" value={selectedStore} onChange={e=>{setSelectedStore(e.target.value);setPage(0);setOpened(null)}}>
    <option value="">Todas as lojas</option>{stores.map(store=><option value={store.id} key={store.id}>{store.name}</option>)}
   </select></label>}
   <label>Situação<select aria-label="Filtrar chamados por situação" value={status} onChange={e=>{setStatus(e.target.value);setPage(0);setOpened(null)}}>
    <option value="">Todas</option>{Object.entries(statuses).map(([key,label])=><option key={key} value={key}>{label}</option>)}
   </select></label>
   <button type="button" className="secondary" disabled={busy} onClick={()=>refresh(x=>x+1)}>Atualizar chamados</button>
  </div>
  {!records&&!failure&&<p role="status">Carregando chamados…</p>}
  {records?.rows?.length===0&&<p>Nenhum chamado encontrado.</p>}
  <div style={{display:'grid',gap:8}}>
   {records?.rows?.map(row=><div key={row.id} className={owner?'panel':'hc-history-row'} style={{margin:0,padding:12}}>
    <div>{row.subject?.startsWith('Sugestão · ')&&<small style={{color:'#b45309',fontWeight:700}}>Sugestão · </small>}<strong>{row.subject?.startsWith('Sugestão · ')?row.subject.slice('Sugestão · '.length):row.subject}</strong> · {statuses[row.status]||row.status}</div>
    <small>{owner?row.store_name+' · ':''}{categories[row.category]||row.category} · Atualizado em {stamp(row.updated_at)}</small>
    <div className="dispatch-actions"><button type="button" className="secondary" onClick={()=>{setOpened(row.id);setDetails(null);setFailure('');setNotice('')}}>Ver histórico e responder</button></div>
   </div>)}
  </div>
  {(page>0||records?.has_more)&&<div className="dispatch-actions">
   <button type="button" className="secondary" disabled={page===0} onClick={()=>{setPage(p=>p-1);setOpened(null)}}>Anterior</button>
   <span>Página {page+1}</span>
   <button type="button" className="secondary" disabled={!records?.has_more} onClick={()=>{setPage(p=>p+1);setOpened(null)}}>Próxima</button>
  </div>}
  {opened&&<section className="panel" aria-label="Histórico do chamado">
   <div className="dispatch-actions"><h4>{details?.ticket?.subject||'Carregando histórico…'}</h4><button type="button" className="secondary" onClick={()=>{setOpened(null);setDetails(null)}}>Fechar histórico</button></div>
   {details&&<>
    <p>Situação: <strong>{statuses[details.ticket.status]}</strong></p>
    <ol>{details.messages.map(m=><li key={m.id} style={{marginBottom:10}}>
     <small>{stamp(m.created_at)} · {m.event_type==='status'?'Alteração de situação':m.from_admin?'Equipe Pitacco':'Lojista'}</small>
     <div style={{whiteSpace:'pre-wrap',overflowWrap:'anywhere'}}>{m.body}</div>
    </li>)}</ol>
    {attached&&<div><h4>Imagem anexada</h4><img alt="Imagem enviada no chamado" src={attached} style={{maxWidth:'100%',maxHeight:480,objectFit:'contain'}}/></div>}
    {details.ticket.status!=='closed'&&<form onSubmit={sendReply}>
     <label>Responder<textarea required minLength={4} maxLength={3000} rows={3} value={reply} onChange={e=>setReply(e.target.value)}/></label>
     <button disabled={busy}>Enviar resposta</button>
    </form>}
    {owner&&<form onSubmit={changeStatus} aria-label="Alterar situação do chamado">
     <label>Nova situação<select value={newStatus} onChange={e=>setNewStatus(e.target.value)}>
      {Object.entries(statuses).map(([key,label])=><option key={key} value={key}>{label}</option>)}
     </select></label>
     <label>Motivo da alteração<textarea required minLength={5} maxLength={1000} rows={2} value={reason} onChange={e=>setReason(e.target.value)}/></label>
     <button disabled={busy||newStatus===details.ticket.status}>Registrar alteração</button>
    </form>}
   </>}
  </section>}</>}
 </section>;
}
