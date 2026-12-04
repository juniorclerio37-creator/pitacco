import React,{useEffect,useRef,useState} from 'react';
const valid=p=>p&&[5,10,15,20].includes(p.max_wait_minutes)&&['manual','partner','own'].includes(p.fallback_mode)&&Number.isSafeInteger(p.revision)&&p.revision>=0&&typeof p.operational==='boolean';
function cents(text){if(!/^\d{1,4}(?:[,.]\d{1,2})?$/.test(text))return null;const [a,b='']=text.replace(',','.').split('.');const n=Number(a)*100+Number(b.padEnd(2,'0'));return n>=1&&n<=100000?n:null;}
export default function MerchantDeliveryRecoverySettings({client,storeId}){
 const [row,setRow]=useState(null),[wait,setWait]=useState(10),[mode,setMode]=useState('manual'),[fee,setFee]=useState(''),[phase,setPhase]=useState('loading'),[refresh,setRefresh]=useState(0);
 const generation=useRef(0),busy=useRef(false);
 function populate(p){setRow(p);setWait(p.max_wait_minutes);setMode(p.fallback_mode);setFee(p.max_fee_cents==null?'':(p.max_fee_cents/100).toFixed(2).replace('.',','))}
 useEffect(()=>{const seq=++generation.current;setRow(null);setPhase('loading');Promise.resolve().then(()=>client.rpc('pitacco_merchant_delivery_recovery_policy',{p_store:storeId})).then(r=>{
  if(seq!==generation.current)return;if(r.error||!valid(r.data)){setPhase('unavailable');return;}populate(r.data);setPhase('ready');
 }).catch(()=>{if(seq===generation.current)setPhase('unavailable')});return()=>{generation.current++}},[client,storeId,refresh]);
 async function save(e){
  e.preventDefault();if(busy.current||!row||phase==='error'||mode==='partner'&&cents(fee)===null)return;
  const seq=generation.current;busy.current=true;setPhase('saving');
  try{const r=await client.rpc('pitacco_merchant_delivery_recovery_save',{p_store:storeId,p_revision:row.revision,p_wait:wait,p_mode:mode,p_fee:mode==='partner'?cents(fee):null});
   if(seq!==generation.current)return;if(r.error||!valid(r.data)){setPhase('error');return;}populate(r.data);setPhase('saved');
  }catch{if(seq===generation.current)setPhase('error')}finally{busy.current=false}
 }
 return <section className="mih-detail" aria-label="Recuperação de entregas"><h3>Entregas sob demanda</h3>
  <p>Os entregadores próprios da loja sempre têm prioridade na seleção. A consulta manual aos parceiros permanece disponível. Configure a recuperação de entregas quando ninguém aceitar. Os alertas aparecem somente nos cards dos pedidos.</p>
  {!row?<p role="status">{phase==='loading'?'Consultando preferências…':'Configuração ainda indisponível neste ambiente.'}</p>:<form onSubmit={save}>
   <label>Tempo máximo de espera<select value={wait} disabled={phase==='saving'} onChange={e=>setWait(Number(e.target.value))}>{[5,10,15,20].map(n=><option key={n} value={n}>{n} minutos</option>)}</select></label>
   <label>Quando ninguém aceitar<select value={mode} disabled={phase==='saving'} onChange={e=>setMode(e.target.value)}><option value="manual">Aguardar decisão da loja</option><option value="partner">Buscar outro parceiro se não houver entregador próprio disponível</option><option value="own">Aguardar disponibilidade da equipe própria</option></select></label>
   {mode==='partner'&&<label>Valor máximo por entrega (R$)<input inputMode="decimal" value={fee} onChange={e=>setFee(e.target.value)} disabled={phase==='saving'} required/></label>}
   <p>Nenhuma nova contratação será iniciada antes da confirmação do encerramento da anterior, da localização do pedido e da indisponibilidade da equipe própria.</p>
   {!row.operational&&<p role="status">As preferências podem ser salvas, mas a recuperação automática ainda não está operacional.</p>}
   <button type="submit" disabled={phase==='saving'||phase==='error'||mode==='partner'&&cents(fee)===null}>{phase==='saving'?'Salvando…':'Salvar preferências'}</button>
  </form>}
  {phase==='saved'&&<p role="status">Preferências salvas.</p>}{phase==='error'&&<p role="status">Não foi possível confirmar a gravação. Atualize antes de tentar novamente.</p>}
  <button className="secondary" type="button" disabled={phase==='saving'} onClick={()=>setRefresh(n=>n+1)}>Atualizar preferências</button>
 </section>
}
