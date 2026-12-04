import React,{useEffect,useState,useRef} from 'react';
const supported=new Set(['99food','keeta','ifood-shipping','99entrega','uber-direct','lalamove','pagbank','mercado-pago','infinitepay','whatsapp']);
export default function ControlIntegrationRelease({client,provider,onChanged}){
 const [row,setRow]=useState(null),[phase,setPhase]=useState('loading'),[confirmed,setConfirmed]=useState(false),[refresh,setRefresh]=useState(0);
 const generation=useRef(0),working=useRef(false);
 useEffect(()=>{
  const seq=++generation.current;setRow(null);setConfirmed(false);setPhase('loading');
  if(!supported.has(provider))return;
  Promise.resolve().then(()=>client.rpc('pitacco_owner_integration_catalog')).then(r=>{
   if(seq!==generation.current)return;
   const entry=Array.isArray(r.data)?r.data.find(x=>x.provider===provider):null;
   if(r.error||!entry||!Number.isSafeInteger(entry.revision)||!['connector_ready','production_approved','platform_enabled'].every(k=>typeof entry[k]==='boolean')){setPhase('unavailable');return;}
   setRow(entry);setPhase('ready');
  }).catch(()=>{if(seq===generation.current)setPhase('unavailable')});
  return()=>{generation.current++};
 },[client,provider,refresh]);
 async function save(){
  if(working.current||!row||!confirmed||(!row.platform_enabled&&!(row.connector_ready&&row.production_approved)))return;
  const seq=generation.current;working.current=true;setPhase('saving');
  try{
   const r=await client.rpc('pitacco_owner_integration_release',{p_provider:provider,p_enabled:!row.platform_enabled,p_revision:row.revision});
   if(seq!==generation.current)return;
   if(r.error||r.data?.provider!==provider||r.data?.platform_enabled!==!row.platform_enabled){setPhase('error');setConfirmed(false);return;}
   setRow(r.data);setConfirmed(false);setPhase('saved');onChanged?.();
  }catch{if(seq===generation.current){setPhase('error');setConfirmed(false)}}
  finally{working.current=false}
 }
 if(!supported.has(provider))return null;
 return <section className="ih-detail" aria-label="Liberação comercial">
  <h3>Disponibilidade para lojistas</h3>
  {!row?<p role="status">{phase==='loading'?'Consultando autorização…':'Não foi possível verificar a liberação comercial.'}</p>:<>
   <p>Conector: <strong>{row.connector_ready?'Validado':'Pendente'}</strong> · Homologação: <strong>{row.production_approved?'Aprovada':'Pendente'}</strong></p>
   <p>Disponibilidade: <strong>{row.platform_enabled?'Liberada':'Não liberada'}</strong></p>
   {(row.platform_enabled||row.connector_ready&&row.production_approved)&&<><label><input type="checkbox" checked={confirmed} disabled={phase==='saving'} onChange={e=>setConfirmed(e.target.checked)}/> Confirmo {row.platform_enabled?'a pausa de novas operações':'a disponibilização deste parceiro às lojas elegíveis'}.</label><button type="button" disabled={!confirmed||phase==='saving'||phase==='error'} onClick={()=>void save()}>{phase==='saving'?'Salvando…':row.platform_enabled?'Pausar parceiro':'Liberar parceiro'}</button></>}
   {!row.platform_enabled&&!(row.connector_ready&&row.production_approved)&&<button type="button" disabled>Liberar parceiro · homologação pendente</button>}
   <p>Liberação não conecta automaticamente as lojas nem contrata entregadores. A operação exige credenciais verificadas e ativação individual.</p>
  </>}
  {phase==='error'&&<p role="status">Alteração não confirmada. Atualize a situação e confirme a autenticação multifator.</p>}
  {phase==='saved'&&<p role="status">Disponibilidade atualizada pelo servidor.</p>}
  <button type="button" className="secondary" disabled={phase==='saving'} onClick={()=>setRefresh(n=>n+1)}>Atualizar autorização</button>
 </section>
}
