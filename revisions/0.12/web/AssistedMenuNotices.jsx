import React,{useEffect,useState} from 'react';
const messages={received:'Novo cardápio recebido para digitação.',in_progress:'A equipe do Pitacco iniciou a digitação do seu cardápio.',needs_info:'Precisamos de mais informações para cadastrar seu cardápio.',awaiting_review:'Seu cardápio está pronto para revisão e aprovação.',completed:'Seu cardápio foi aprovado e publicado.',canceled:'O lojista cancelou uma solicitação.',feedback:'O lojista enviou correções ou esclarecimentos.'};
export default function AssistedMenuNotices({client,storeId,admin=false,access}){
 const [rows,setRows]=useState([]),[busy,setBusy]=useState(false);
 const allowed=admin?access?.aal==='aal2':!!storeId;
 useEffect(()=>{let live=true,running=false;setRows([]);if(!allowed)return;async function load(){if(running)return;running=true;try{const r=await client.rpc('pitacco_assisted_menu_notifications',{p_store:admin?null:storeId});if(live&&!r.error)setRows(r.data||[]);}catch{}finally{running=false;}}void load();const timer=setInterval(()=>{if(document.visibilityState==='visible')void load()},15000);return()=>{live=false;clearInterval(timer)}},[client,storeId,admin,allowed]);
 async function dismiss(id){setBusy(true);try{const r=await client.rpc('pitacco_assisted_menu_notifications',{p_store:admin?null:storeId,p_read:id});if(!r.error)setRows(a=>a.filter(x=>x.id!==id));}finally{setBusy(false)}}
 if(!allowed||!rows.length)return null;
 return <section aria-label="Avisos de cardápio" className={admin?'cc-card':'panel'}><h3>Avisos de cardápio ({rows.length})</h3>{rows.map(r=><article key={r.id}><strong>{admin?r.store_name:'Pitacco'}</strong><p>{messages[r.kind]||'Solicitação atualizada.'}</p><small>{new Date(r.created_at).toLocaleString('pt-BR')}</small><p>{admin?'Consulte Solicitações de cardápio.':'Consulte o Importador Inteligente de Cardápio para acompanhar.'}</p><button type="button" disabled={busy} onClick={()=>dismiss(r.id)}>Marcar como lido</button></article>)}</section>;
}
