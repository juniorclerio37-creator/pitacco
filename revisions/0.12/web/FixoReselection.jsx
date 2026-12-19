import {isLivreOffer,LivreAmount,livreAmountCents} from './LivreAmount.jsx';
import React,{useEffect,useState} from 'react';
const labels={free:'Completo Flex',complete:'Pitacco Livre'};
const money=c=>new Intl.NumberFormat('pt-BR',{style:'currency',currency:'BRL'}).format(Number(c)/100);
const absent=e=>e?.code==='PGRST202'||e?.code==='42883';

// The server is the authority. Older backend versions do not enable this flow.
export default function FixoReselection({client,storeId,admin=false,onChanged,showUnavailable=false,currentPlan=null}){
 const [state,setState]=useState(null),[error,setError]=useState(''),[busy,setBusy]=useState(false);
 const [plan,setPlan]=useState(''),[accepted,setAccepted]=useState(false),[reason,setReason]=useState(''),[revision,reload]=useState(0),[amount,setAmount]=useState('59,90');
 useEffect(()=>{
  let live=true;
  setState(null);setError('');setPlan('');setAccepted(false);setReason('');
  async function load(){
   try{
    let {data,error}=await client.rpc('pitacco_fixo_reselection_options',{p_store:storeId});
    if(admin&&(absent(error)||(!error&&data?.state==='not_available'))){
     const general=await client.rpc('pitacco_owner_plan_options_for_store',{p_store:storeId});
     if(!live)return;
     if(general.error){setError(absent(general.error)?'A alteração administrativa ainda não foi liberada no servidor.':general.error.message);return;}
     data={...general.data,state:'general'};error=null;
    }
    if(!live)return;
    if(error){if(!absent(error))setError(error.message||'Não foi possível verificar a nova contratação.');else setState({storeId,data:null});return;}
    setState({storeId,data});
   }catch(e){if(live)setError(e.message||'Não foi possível verificar a nova contratação.');}
  }
  if(storeId)void load();
  return()=>{live=false};
 },[client,storeId,revision]);
 const data=state?.storeId===storeId?state.data:null;
 const offer=data?.plans?.find(p=>p.code===plan);
 const livre=isLivreOffer(offer);
 async function confirm(){
  if(busy||!['eligible','general'].includes(data?.state)||(data.state==='eligible'&&!data.contract_id)||!data.terms_version||!offer||!accepted||(admin&&reason.trim().length<5)||(livre&&(livreAmountCents(amount)===null||data.state==='general')))return;
  setBusy(true);setError('');
  try{
   const {error}=data.state==='general'?await client.rpc('pitacco_owner_confirm_plan_change',{p_store:storeId,p_plan:plan,p_terms:data.terms_version,p_reason:reason.trim()}):await client.rpc(livre?'pitacco_confirm_livre_reselection':'pitacco_confirm_fixo_reselection',{p_store:storeId,p_contract:data.contract_id,p_plan:plan,p_terms:data.terms_version,p_reason:admin?reason.trim():'Nova contratação confirmada após expiração da ativação',...(livre?{p_monthly_cents:livreAmountCents(amount)}:{})});
   if(error)throw error;
   setState(null);setAccepted(false);setPlan('');setReason('');reload(n=>n+1);onChanged?.();
  }catch(e){setError(e.message||'Não foi possível confirmar a nova contratação.');setAccepted(false);}
  finally{setBusy(false)}
 }
 if(!data||!['eligible','needs_reconciliation','general'].includes(data.state))return error?<p role="alert">{error}</p>:showUnavailable?<p role="status">{!state?'Consultando disponibilidade da alteração…':data?.state==='waiting'?'Existe uma ativação Livre aguardando pagamento. A nova contratação só poderá ocorrer após o prazo aplicável.':'Alteração indisponível para esta loja.'}</p>:null;
 if(data.state==='needs_reconciliation')return <section className="sub-card"><h4>Alteração de plano em conciliação</h4><p>Existe uma pendência que precisa ser conferida antes de trocar o plano. Não faça um novo pagamento sem verificar a cobrança anterior.</p><button type="button" className="secondary" onClick={()=>reload(n=>n+1)}>Atualizar situação</button></section>;
 return <section className="sub-card" aria-label="Nova contratação após vencimento">
  <h3>{admin?'Alterar plano da loja':'Escolha um novo plano'}</h3>
  <p>{data.state==='general'?'Escolha o plano conforme as condições vigentes. Não haverá nova cortesia. A cobertura paga será preservada e o Fixo só será ativado após pagamento confirmado.':'A cobrança de ativação do Fixo ultrapassou 48 horas do vencimento. Ao confirmar, ela será encerrada e a nova contratação não terá um novo período gratuito.'}</p>
  <div className="sub-plan-grid">{(Array.isArray(data.plans)?data.plans:[]).filter(p=>['free','complete'].includes(p.code)&&p.available!==false).map(p=><article key={p.code} className={'sub-plan'+(plan===p.code?' is-selected':'')}><h4>{labels[p.code]}</h4><strong>{isLivreOffer(p)?'A partir de '+money(p.minimum_monthly_cents):money(p.monthly_cents)}/mês</strong><p>{p.code==='free'?(Number(p.commission_basis_points)/100).toLocaleString('pt-BR')+'% de comissão sobre vendas elegíveis de todos os canais.':'Ativação após confirmação da nova mensalidade.'}</p><button type="button" className="secondary" disabled={busy||(data.state==='general'&&(p.code===currentPlan||isLivreOffer(p)))} aria-pressed={plan===p.code} onClick={()=>{setPlan(p.code);setAccepted(false)}}>{data.state==='general'&&p.code===currentPlan?'Plano atual':'Escolher '+labels[p.code]}</button></article>)}</div>
  {offer&&<div className="sub-payment-form">{livre&&<LivreAmount value={amount} onChange={v=>{setAmount(v);setAccepted(false)}} disabled={busy}/>}
   {admin&&<label>Justificativa<textarea maxLength={500} value={reason} disabled={busy} onChange={e=>setReason(e.target.value)}/></label>}
   <label><input type="checkbox" checked={accepted} disabled={busy} onChange={e=>setAccepted(e.target.checked)}/> Confirmo {labels[plan]} nas condições apresentadas, sem novo teste gratuito.</label>
   <button type="button" disabled={busy||!accepted||(admin&&reason.trim().length<5)||(livre&&livreAmountCents(amount)===null)} onClick={confirm}>{busy?'Confirmando…':'Confirmar nova contratação'}</button>
   <button type="button" className="secondary" disabled={busy} onClick={()=>{setPlan('');setAccepted(false)}}>Voltar</button>
  </div>}
  {error&&<p role="alert">{error} <button type="button" className="secondary" disabled={busy} onClick={()=>reload(n=>n+1)}>Atualizar condições</button></p>}
 </section>;
}
