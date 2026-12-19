import React,{useEffect,useState} from 'react';
const percent=bps=>bps==null?'—':(Number(bps)/100).toLocaleString('pt-BR',{maximumFractionDigits:2})+'%';
const date=value=>String(value||'').split('-').reverse().join('/');
export default function OwnerFlexRateSettings({client,storeId=null,onSaved}){
 const [data,setData]=useState(null),[rate,setRate]=useState(''),[inherit,setInherit]=useState(false),[reason,setReason]=useState(''),[busy,setBusy]=useState(false),[error,setError]=useState(''),[notice,setNotice]=useState(''),[revision,reload]=useState(0);
 useEffect(()=>{let live=true;setData(null);setError('');setNotice('');setReason('');
 client.rpc('pitacco_owner_flex_rate_settings',{p_store:storeId}).then(({data,error})=>{if(!live)return;if(error||!data){setError(error?.message||'Configuração de taxas indisponível.');return;}setData(data);setRate(String(Number(data.next_bps)/100).replace('.',','));setInherit(Boolean(storeId)&&data.next_override_bps==null);}).catch(e=>{if(live)setError(e.message||'Falha na consulta.');});return()=>{live=false};},[client,storeId,revision]);
 const validRate=/^\d{1,3}([,.]\d{1,2})?$/.test(rate.trim())&&Number(rate.replace(',','.'))>=0.01&&Number(rate.replace(',','.'))<=100;
 async function save(event){event.preventDefault();if(busy||!data||reason.trim().length<3||(!inherit&&!validRate))return;
 const bps=storeId&&inherit?null:Math.round(Number(rate.replace(',','.'))*100);
 if(!window.confirm('Confirmar '+(bps==null?'retorno à taxa padrão':percent(bps))+' para '+(storeId?'este estabelecimento':'as lojas que seguem a taxa padrão')+' a partir de '+date(data.next_effective_from)+'?'))return;
 setBusy(true);setError('');setNotice('');
 try{const {data:result,error}=await client.rpc('pitacco_owner_schedule_flex_rate',{p_store:storeId,p_rate_bps:bps,p_expected:data.scope_version,p_reason:reason.trim()});if(error)throw error;
 if(!result?.effective_from)throw Error('Resposta de agendamento inválida.');
 const {data:updated,error:readError}=await client.rpc('pitacco_owner_flex_rate_settings',{p_store:storeId});if(readError||!updated){setData(null);setNotice('Alteração registrada para '+date(result.effective_from)+'. Atualize a consulta.');}else{setData(updated);setNotice('Alteração registrada para '+date(result.effective_from)+'.');setRate(String(Number(updated.next_bps)/100).replace('.',','));setInherit(Boolean(storeId)&&updated.next_override_bps==null);}
 setReason('');onSaved?.();
 }catch(e){setError(e.message||'Não foi possível registrar a taxa.');}finally{setBusy(false);}}
 return <section className="sub-card" aria-label={storeId?'Taxa Flex do estabelecimento':'Taxa padrão Flex'}>
 <h4>{storeId?'Taxa Flex do estabelecimento':'Taxa padrão Flex'}</h4>
 {error&&<p role="alert">{error}</p>}{notice&&<p role="status">{notice}</p>}
 <button type="button" className="secondary" disabled={busy} onClick={()=>reload(n=>n+1)}>Atualizar taxa</button>
 {data&&<><div className="line"><b>Taxa vigente</b><strong>{percent(data.current_bps)}</strong></div><div className="line"><b>Próximo ciclo · {date(data.next_effective_from)}</b><strong>{percent(data.next_bps)}</strong></div>
 {storeId&&<p>Taxa padrão: {percent(data.current_default_bps)} · próximo ciclo: {percent(data.next_default_bps)}. Taxa individual prevalece sobre o padrão.</p>}
 <form onSubmit={save}>{storeId&&<label><input type="checkbox" checked={inherit} onChange={e=>setInherit(e.target.checked)} disabled={busy}/> Usar taxa padrão</label>}
 {!inherit&&<label>Nova taxa (%) <input inputMode="decimal" value={rate} onChange={e=>setRate(e.target.value)} required disabled={busy}/></label>}
 <label>Justificativa <textarea value={reason} onChange={e=>setReason(e.target.value)} minLength={3} maxLength={500} required disabled={busy}/></label>
 <p>Vigência no próximo ciclo semanal. As faturas anteriores e o plano Livre não são alterados.</p>
 <button disabled={busy||reason.trim().length<3||(!inherit&&!validRate)}>{busy?'Salvando…':'Agendar taxa'}</button></form></>}
 </section>;
}
