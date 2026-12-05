import React,{useEffect,useRef,useState} from 'react';
import {AlertTriangle,CheckCircle2,RotateCcw,X,Image as ImageIcon} from 'lucide-react';
import {returnInspectionValid,returnCents,returnConfirmationIssue,updateReturnCondition,returnAutomaticCents,returnFinancialStatus,returnFinancialActions,returnRestockQuantity,beverageRecoveryQuantity} from './ownReturnBoard.mjs';
const reasons={customer_missing:'Cliente não localizado',customer_cancelled:'Pedido cancelado',damaged:'Pedido danificado'};
const financialLabels={undecided:'Decisão financeira pendente',authorized:'Desconto autorizado · aguardando lançamento',posted:'Desconto lançado no saldo',withdrawn:'Autorização retirada · sem desconto',reversed:'Desconto revertido',waived:'Sem desconto',not_applicable:'Sem avarias registradas'};
const states={requested:'Aguardando autorização da loja',returning:'Retornando à loja',at_store:'Aguardando conferência',received:'Devolução conferida'};
export function useOwnReturns(client,storeId){
 const [data,setData]=useState({store:null,rows:[]});const ref=useRef(null);
 useEffect(()=>{let alive=true,running=false;setData({store:storeId,rows:[]});async function load(){if(!client||!storeId||running)return;running=true;try{const r=await client.rpc('pitacco_own_return_list',{p_store:storeId});if(alive&&!r.error&&Array.isArray(r.data))setData({store:storeId,rows:r.data})}finally{running=false}}const safe=()=>load().catch(()=>{});ref.current=safe;void safe();const timer=setInterval(safe,5000);return()=>{alive=false;clearInterval(timer);if(ref.current===safe)ref.current=null}},[client,storeId]);
 return {rows:data.store===storeId?data.rows:[],refresh:()=>ref.current?.()};
}
export function OwnReturnCard({row:r,onOpen}){
 const received=r.state==='received',status=returnFinancialStatus(r),needsReview=received&&['undecided','authorized'].includes(status),Icon=received&&!needsReview?CheckCircle2:AlertTriangle;
 return <article className={'pedidos-card own-return-card '+(received&&!needsReview?'is-received':'is-issue')}><div className="own-return-card-heading"><Icon size={22}/><strong>#{r.public_number||'Pedido'}</strong><span>{received?'Devolução conferida':'Em devolução'}</span></div><p>{r.customer_name||'Cliente'}</p><small>Entregador: {r.courier_name||'Entregador próprio'}</small><p>{reasons[r.reason]} · {states[r.state]}</p>{received&&<p>{financialLabels[status]}</p>}<button type="button" className="own-return-action" onClick={onOpen}>{r.state==='at_store'?'Conferir devolução':r.state==='requested'?'Autorizar retorno':received?(needsReview?'Resolver desconto':'Ver detalhes'):'Acompanhar devolução'}</button></article>;
}
function LegacyOwnReturnDialog({row:r,client,onClose,onSaved}){
 const dialog=useRef(null),[busy,setBusy]=useState(false),[error,setError]=useState('');
 const [items,setItems]=useState(()=>Array.isArray(r.inspection)?r.inspection:(r.items||[]).map(i=>({line:i.line,eligible:0,quarantine:i.quantity,damaged:0,missing:0,safety_checked:false})));
 const [decision,setDecision]=useState('waived'),[loss,setLoss]=useState(''),[partial,setPartial]=useState(''),[note,setNote]=useState(''),[reference,setReference]=useState(''),[fault,setFault]=useState(false),[heard,setHeard]=useState(false),[basis,setBasis]=useState('');
 useEffect(()=>{const d=dialog.current;d.showModal();return()=>d.close()},[]);
 const [stockRows,setStockRows]=useState(null),[stockLine,setStockLine]=useState(null),[exitRef,setExitRef]=useState(''),[priorExit,setPriorExit]=useState(false),[sealed,setSealed]=useState(false);
 useEffect(()=>{let live=true;setStockRows(null);if(r.state==='received')client.rpc('pitacco_own_return_restock_status',{p_delivery:r.delivery_id}).then(({data,error})=>{if(live&&!error&&Array.isArray(data))setStockRows(data)}).catch(()=>{});return()=>{live=false}},[client,r.delivery_id,r.state]);
 const [beverages,setBeverages]=useState(null),[beverageChoice,setBeverageChoice]=useState(null),[beverageSealed,setBeverageSealed]=useState(false);
 useEffect(()=>{let live=true;setBeverages(null);if(r.state==='received')client.rpc('pitacco_own_return_beverages',{p_delivery:r.delivery_id}).then(({data,error})=>{if(live&&!error&&Array.isArray(data))setBeverages(data)}).catch(()=>{});return()=>{live=false}},[client,r.delivery_id,r.state]);
 const financial=returnFinancialActions(r),financialStatus=returnFinancialStatus(r),[financeReason,setFinanceReason]=useState('');
 const damage=items.some(i=>i.damaged>0||i.missing>0),deduct=decision==='full'||decision==='partial',lossCents=returnCents(loss),debitCents=decision==='full'?lossCents:returnCents(partial);
 const issue=returnConfirmationIssue({items:r.items,inspection:items,decision,loss,partial,note,reference,fault,heard,basis});
 const inspectionValid=returnInspectionValid(r.items,items);
 const valid=!issue;
 const update=(line,key,value,single=false)=>setItems(prev=>prev.map(x=>x.line===line?updateReturnCondition(x,key,value,single):x));
 async function save(defer=false){
  if(busy)return;
  if(r.state!=='requested'&&(!inspectionValid||(!defer&&!valid))){setError(defer?'Confira a condição e a quantidade dos itens antes de registrar a devolução.':issue);return;}
  if(defer&&(r.state!=='at_store'||!deduct||!damage))return;
  setBusy(true);setError('');
  try{
   let result;
   if(r.state==='requested')result=await client.rpc('pitacco_own_return_action',{p_delivery:r.delivery_id,p_action:'approve'});
   else if(r.state==='at_store'||financial.decide){
    const apply=deduct&&!defer;
    result=await client.rpc('pitacco_own_return_confirm',{p_delivery:r.delivery_id,p_inspection:items,p_decision:defer?'pending':apply?'approved_pending_posting':decision,p_loss_cents:apply?lossCents:null,p_debit_cents:apply?debitCents:0,p_justification:apply?note.trim():null,p_exclusive_fault:apply&&fault,p_driver_heard:apply&&heard,p_legal_basis:apply?basis:null,p_evidence_reference:apply?reference.trim():null});
   }else return;
   if(result.error||!result.data?.state)throw Error(result.error?.message||'Não foi possível confirmar. Confira a situação e os dados.');
   if(result.data?.decision==='approved_pending_posting'&&result.data?.posted!==true)window.alert('Conferência registrada. Desconto autorizado, mas ainda pendente de lançamento.');
   await onSaved();
  }catch(e){setError(e.message)}finally{setBusy(false)}
 }
 async function recoverBeverage(){
  if(busy||!beverageChoice||!beverageSealed)return;
  const qty=beverageRecoveryQuantity(beverageChoice);if(!qty)return;
  setBusy(true);setError('');
  try{
   const result=await client.rpc('pitacco_own_return_recover_beverage',{p_delivery:r.delivery_id,p_product:beverageChoice.product_id,p_quantity:qty,p_sealed_intact:true});
   if(result.error)throw Error(result.error.message||'Recuperação não confirmada.');
   const read=await client.rpc('pitacco_own_return_beverages',{p_delivery:r.delivery_id});
   if(read.error||!Array.isArray(read.data)){setBeverages(null);throw Error('Não foi possível atualizar o estoque. Reabra a conferência para consultar o registro.');}
   setBeverages(read.data);setBeverageChoice(null);setBeverageSealed(false);
   if(result.data?.recovered!==true)setError('Nenhuma unidade adicional foi recuperada. Consulte o saldo atualizado.');
  }catch(e){setError(e.message)}finally{setBusy(false)}
 }
 async function restock(){
  if(busy||stockLine===null||!priorExit||!sealed||exitRef.trim().length<5)return;
  const item=r.items?.find(i=>i.line===stockLine),inspection=r.inspection?.find(i=>i.line===stockLine),status=stockRows?.find(i=>i.line===stockLine);
  if(!returnRestockQuantity(item,inspection,status))return;
  setBusy(true);setError('');
  try{
   const result=await client.rpc('pitacco_own_return_restock',{p_delivery:r.delivery_id,p_line:stockLine,p_exit_reference:exitRef.trim(),p_prior_exit_confirmed:true,p_sealed_resalable:true});
   if(result.error||result.data?.restocked!==true)throw Error(result.error?.message||'Reposição não confirmada.');
   setStockRows(prev=>prev.map(x=>x.line===stockLine?{...x,restocked:true,quantity:result.data.quantity}:x));setStockLine(null);setExitRef('');setPriorExit(false);setSealed(false);
  }catch(e){setError(e.message)}finally{setBusy(false)}
 }
 async function financeAction(action){
  if(busy||!financial[action])return;
  if(action!=='post'&&financeReason.trim().length<5){setError('Informe o motivo da decisão.');return}
  setBusy(true);setError('');
  try{
   const rpc={post:'pitacco_own_return_post_damage',withdraw:'pitacco_own_return_withdraw_damage',reverse:'pitacco_own_return_reverse_damage'}[action];
   const args={p_delivery:r.delivery_id,...(action==='post'?{}:{p_reason:financeReason.trim()})};
   const result=await client.rpc(rpc,args);
   const key={post:'posted',withdraw:'withdrawn',reverse:'reversed'}[action];
   if(result.error)throw Error(result.error.message||'Não foi possível registrar a ação.');
   if(result.data?.[key]!==true){
    const reasons={period_already_paid:'O período já possui pagamento registrado. É necessário conferir o acerto antes de efetuar esta alteração.',insufficient_unpaid_balance:'O servidor ainda não confirmou o lançamento do desconto.',authorization_withdrawn:'A autorização foi retirada.',ineligible_scope:'Este pedido não é elegível para desconto.'};
    throw Error(reasons[result.data?.reason]||'A operação não foi confirmada.');
   }
   await onSaved();
  }catch(e){setError(e.message)}finally{setBusy(false)}
 }
 return <dialog ref={dialog} className="own-return-dialog" onCancel={e=>{e.preventDefault();if(!busy)onClose()}} aria-labelledby="own-return-title"><div className="own-return-surface"><header><RotateCcw size={23}/><h3 id="own-return-title">{r.state==='at_store'?'Conferir devolução':'Devolução'} do pedido #{r.public_number}</h3><button type="button" disabled={busy} onClick={onClose} aria-label="Fechar"><X size={20}/></button></header><div className="own-return-alert"><AlertTriangle size={18}/><p>{reasons[r.reason]} · {states[r.state]}</p></div>
 {r.state==='at_store'&&<><h4 className="own-return-section-title">Itens devolvidos <small>{r.items?.length||0} tipos de item</small></h4>{!r.items?.length&&<p>Itens indisponíveis. Conferência manual necessária.</p>}<div className="own-return-items">{r.items?.map(i=>{const x=items.find(x=>x.line===i.line);const options=[['eligible','Bom / apto'],['quarantine','Quarentena'],['damaged','Danificado'],['missing','Não recebido']];const total=options.reduce((n,[k])=>n+Number(x?.[k]||0),0);const single=i.quantity===1;return <fieldset key={i.line} className={single?"own-return-item-inline":""}>{!single&&<legend>{i.quantity} × {i.name}</legend>}{single?<label className="own-return-single"><span>{i.quantity} × {i.name}</span><select value={options.find(([k])=>x?.[k]===1)?.[0]||'quarantine'} onChange={e=>update(i.line,e.target.value,1,true)}>{options.map(([k,label])=><option key={k} value={k}>{label}</option>)}</select></label>:<><div className="own-return-quantities">{options.map(([k,label])=><label key={k}>{label}<input type="number" min="0" max={i.quantity} step="1" value={x?.[k]??0} onChange={e=>update(i.line,k,Math.max(0,Math.min(i.quantity,Number(e.target.value))))}/></label>)}</div><small className="own-return-count" data-valid={total===i.quantity}>{total} de {i.quantity} conferidos</small></>}</fieldset>})}</div>
 </>}
 {(r.state==='at_store'||financial.decide)&&<><h4 className="own-return-section-title">Desconto do entregador</h4><label className="own-return-single"><span>Decisão da loja</span><select value={decision} onChange={e=>setDecision(e.target.value)}><option value="waived">Não descontar</option><option value="full" disabled={!damage}>Descontar prejuízo total</option><option value="partial" disabled={!damage}>Descontar parte do prejuízo</option><option value="pending">Decidir depois</option></select></label>
 {deduct&&<div className="own-return-evidence own-return-deduction"><label>Prejuízo comprovado (R$)<input inputMode="decimal" value={loss} onChange={e=>setLoss(e.target.value)}/></label>{decision==='partial'&&<label>Valor do desconto (R$)<input inputMode="decimal" value={partial} onChange={e=>setPartial(e.target.value)}/></label>}<label>Justificativa (mín. 5 caracteres)<textarea rows={2} maxLength={500} value={note} onChange={e=>setNote(e.target.value)}/></label><label>Referência da apuração (mín. 5 caracteres)<input maxLength={200} value={reference} onChange={e=>setReference(e.target.value)}/></label><label>Base legal / contratual<select value={basis} onChange={e=>setBasis(e.target.value)}><option value="">Selecione</option><option value="agreement_and_proven_fault">Acordo prévio e culpa comprovada</option><option value="proven_intent">Dolo comprovado</option><option value="lawful_independent_contract">Contrato autônomo válido</option></select></label><label><input type="checkbox" checked={fault} onChange={e=>setFault(e.target.checked)}/>Responsabilidade exclusiva comprovada</label><label><input type="checkbox" checked={heard} onChange={e=>setHeard(e.target.checked)}/>Entregador notificado e ouvido</label><p className="own-return-hint">O desconto pode deixar o saldo negativo. Avaria por si só não comprova responsabilidade.</p></div>}</>}
 {r.state==='received'&&<><h4>Conferência registrada</h4>{r.received_name&&<p>Recebido por: <strong>{r.received_name}</strong></p>}{r.items?.map(i=>{const x=r.inspection?.find(x=>x.line===i.line);return <p key={i.line}>{i.name}: {x?.eligible||0} aptos, {x?.quarantine||0} em quarentena, {x?.damaged||0} danificados, {x?.missing||0} faltantes.</p>})}<p>{financialLabels[financialStatus]}</p><h4>Destinação ao estoque</h4><p>Alimentos preparados não retornam aos insumos. Bebidas industrializadas lacradas podem recuperar a baixa original; outros produtos acabados exigem saída anterior comprovada.</p>{stockRows===null?<p>Controle de reposição indisponível.</p>:r.items?.map(i=>{const st=stockRows.find(x=>x.line===i.line),qty=returnRestockQuantity(i,r.inspection?.find(x=>x.line===i.line),st);return <div key={i.line}>{st?.restocked?<p>{i.name}: {st.quantity} unidade(s) reposta(s).</p>:qty>0?<button type="button" disabled={busy} onClick={()=>{setStockLine(i.line);setExitRef('');setPriorExit(false);setSealed(false)}}>Repor {qty} × {i.name} no estoque</button>:<p>{i.name}: sem reposição automática.</p>}</div>})}{beverages===null?<p>Consulta de bebidas lacradas indisponível.</p>:beverages.length>0&&<div className="own-return-evidence"><h4>Bebidas lacradas com baixa original</h4>{beverages.map(b=><div key={b.product_id}><p>{b.name}: {b.confirmed} apta(s), {b.recovered} recuperada(s).</p>{beverageRecoveryQuantity(b)>0&&<button type="button" disabled={busy} onClick={()=>{setBeverageChoice(b);setBeverageSealed(false);setStockLine(null)}}>Recuperar {b.available} unidade(s)</button>}</div>)}{beverageChoice&&<><p>Recuperar {beverageChoice.available} × {beverageChoice.name} pelo controle de perdas existente.</p><label><input type="checkbox" checked={beverageSealed} onChange={e=>setBeverageSealed(e.target.checked)}/>Lacre industrial intacto, validade, conservação e revenda permitidas.</label><button type="button" disabled={busy||!beverageSealed} onClick={recoverBeverage}>Confirmar recuperação da bebida</button></>}</div>}{stockLine!==null&&<div className="own-return-evidence"><label>Referência da saída anterior<input maxLength={200} value={exitRef} onChange={e=>setExitRef(e.target.value)}/></label><label><input type="checkbox" checked={priorExit} onChange={e=>setPriorExit(e.target.checked)}/>Confirmei que estas unidades já foram retiradas do estoque e ainda não foram repostas.</label><label><input type="checkbox" checked={sealed} onChange={e=>setSealed(e.target.checked)}/>Produto original lacrado, idêntico ao cadastro, validade, conservação e revenda permitidas.</label><button type="button" disabled={busy||!priorExit||!sealed||exitRef.trim().length<5} onClick={restock}>Confirmar reposição</button></div>}</>}
 {r.state==='received'&&(financial.post||financial.reverse)&&<div className="own-return-evidence"><h4>Acerto financeiro</h4><p>Valor autorizado: {(Number(r.debit_cents||0)/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL',minimumFractionDigits:2,maximumFractionDigits:2})}</p>{financial.post&&<button type="button" disabled={busy} onClick={()=>financeAction('post')}>Lançar desconto autorizado</button>}<label>Motivo da {financial.reverse?'reversão':'retirada da autorização'}<textarea maxLength={500} value={financeReason} onChange={e=>setFinanceReason(e.target.value)}/></label><button type="button" className="secondary" disabled={busy||financeReason.trim().length<5} onClick={()=>financeAction(financial.reverse?'reverse':'withdraw')}>{financial.reverse?'Reverter desconto':'Não descontar — retirar autorização'}</button></div>}
 <footer>{(error||((r.state==='at_store'||financial.decide)&&issue))&&<p className="own-return-validation" role="status">{error||issue}</p>}{r.state==='at_store'&&deduct&&damage&&<button type="button" className="own-return-defer" disabled={busy||!inspectionValid} onClick={()=>save(true)}>Confirmar e decidir desconto depois</button>}<button type="button" disabled={busy} onClick={onClose}>{r.state==='received'||r.state==='returning'?'Fechar':'Cancelar'}</button>{(['requested','at_store'].includes(r.state)||financial.decide)&&<button className="primary" type="button" disabled={busy} onClick={()=>save(false)}>{r.state==='requested'?'Autorizar retorno':financial.decide?'Registrar decisão':'Confirmar devolução'}</button>}</footer></div></dialog>;
}

const returnMoney=cents=>(cents/100).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
function ReturnPhoto({item}){
 const [failed,setFailed]=useState(false);
 return <span className="own-return-photo">{item.photo_url&&!failed?<img src={item.photo_url} alt="" referrerPolicy="no-referrer" onError={()=>setFailed(true)}/>:<ImageIcon size={20} aria-hidden="true"/>}</span>;
}
export function OwnReturnDialog(props){
 const {row:r,client,onClose}=props;
 const useCompact=r.state==='at_store'||returnFinancialActions(r).decide;
 const [status,setStatus]=useState({id:null,loading:true,data:null,legacy:false,error:''});
 useEffect(()=>{let live=true;if(!useCompact)return;setStatus({id:r.delivery_id,loading:true,data:null,legacy:false,error:''});
  client.rpc('pitacco_own_return_inspection_details',{p_delivery:r.delivery_id}).then(({data,error})=>{
   if(!live)return;
   if(error){const legacy=['PGRST202','42883'].includes(error.code);setStatus({id:r.delivery_id,loading:false,data:null,legacy,error:legacy?'':error.message||'Não foi possível consultar a devolução.'});return;}
   setStatus({id:r.delivery_id,loading:false,data,legacy:false,error:Array.isArray(data?.items)?'':'Itens indisponíveis.'});
  }).catch(()=>{if(live)setStatus({id:r.delivery_id,loading:false,data:null,legacy:false,error:'Não foi possível consultar a devolução.'})});
  return()=>{live=false};
 },[client,r.delivery_id,useCompact]);
 if(!useCompact||status.legacy&&status.id===r.delivery_id)return <LegacyOwnReturnDialog {...props}/>;
 if(status.id!==r.delivery_id||status.loading||status.error)return <ReturnLoading error={status.error} onClose={onClose}/>;
 return <CompactOwnReturnDialog key={r.delivery_id} {...props} details={status.data}/>;
}
function ReturnLoading({error,onClose}){
 const ref=useRef(null);useEffect(()=>{const d=ref.current;d.showModal();return()=>d.close()},[]);
 return <dialog ref={ref} className="own-return-dialog" onCancel={e=>{e.preventDefault();onClose()}}><div className="own-return-surface"><p role="status">{error||'Carregando conferência…'}</p><footer><button type="button" onClick={onClose}>Fechar</button></footer></div></dialog>;
}
function CompactOwnReturnDialog({row:r,client,onClose,onSaved,details}){
 const ref=useRef(null),lines=details.items,review=r.state==='received';
 const [items,setItems]=useState(()=>Array.isArray(r.inspection)?r.inspection:lines.map(i=>({line:i.line,eligible:0,quarantine:i.quantity,damaged:0,missing:0,safety_checked:false})));
 const [name,setName]=useState(details.received_name||''),[deduct,setDeduct]=useState(false),[busy,setBusy]=useState(false),[error,setError]=useState('');
 const options=[['eligible','Bom / apto'],['damaged','Danificado'],['missing','Não recebido'],['quarantine','Quarentena']];
 const damage=items.some(i=>i.damaged>0||i.missing>0),cents=returnAutomaticCents(lines,items);
 const issue=!returnInspectionValid(lines,items)?'Confira a condição e a quantidade de todos os itens.':name.trim().length<2?'Informe quem recebeu a devolução.':deduct&&(!damage||cents===null||cents<=0)?'Desconto indisponível: confira os itens e os valores originais.':'';
 useEffect(()=>{const d=ref.current;d.showModal();return()=>d.close()},[]);
 const update=(line,key,qty,single)=>{setError('');setItems(prev=>prev.map(i=>i.line===line?updateReturnCondition(i,key,qty,single):i))};
 async function save(){
  if(busy)return;if(issue){setError(issue);return;}
  setBusy(true);setError('');
  try{
   const {data,error}=await client.rpc('pitacco_own_return_confirm_compact',{p_delivery:r.delivery_id,p_inspection:items,p_received_name:name.trim(),p_discount:deduct,p_authorized:deduct});
   if(error||data?.state!=='received'||(deduct&&data.posted!==true))throw Error(error?.message||'Não foi possível confirmar a devolução.');
   await onSaved();
  }catch(e){setError(e.message)}finally{setBusy(false)}
 }
 return <dialog ref={ref} className="own-return-dialog own-return-compact" aria-labelledby="compact-return-title" onCancel={e=>{e.preventDefault();if(!busy)onClose()}}>
  <div className="own-return-surface">
   <header><RotateCcw size={21}/><h3 id="compact-return-title">Conferir devolução #{r.public_number}</h3><button type="button" onClick={onClose} disabled={busy} aria-label="Fechar"><X size={20}/></button></header>
   <div className="own-return-alert"><AlertTriangle size={18}/><p>{reasons[r.reason]} · {states[r.state]}</p></div>
   <h4>Itens devolvidos</h4>
   <div className="own-return-compact-items">{lines.map(i=>{const x=items.find(y=>y.line===i.line),single=i.quantity===1,total=options.reduce((s,[k])=>s+(x?.[k]||0),0);return <div className="own-return-product" key={i.line}>
    <ReturnPhoto item={i}/><div className="own-return-product-title"><strong>{i.quantity} × {i.name}</strong><small>{Number.isSafeInteger(i.unit_cents)?returnMoney(i.unit_cents)+' / un.':'Valor original indisponível'}</small></div>
    {single?<select aria-label={'Condição de '+i.name} disabled={busy||review} value={options.find(([k])=>x?.[k]===1)?.[0]||'quarantine'} data-condition={options.find(([k])=>x?.[k]===1)?.[0]||'quarantine'} onChange={e=>update(i.line,e.target.value,1,true)}>{options.map(([k,l])=><option key={k} value={k}>{l}</option>)}</select>:<div className="own-return-product-quantities"><div className="own-return-quantities">{options.map(([k,l])=><label key={k}>{l}<input type="number" disabled={busy||review} min="0" max={i.quantity} step="1" value={x?.[k]??0} onChange={e=>update(i.line,k,Math.max(0,Math.min(i.quantity,Number(e.target.value))),false)}/></label>)}</div><small className="own-return-count" data-valid={total===i.quantity}>{total} de {i.quantity} conferidos</small></div>}
   </div>})}</div>
   <h4>Desconto do entregador</h4>
   <div className="own-return-compact-options" role="group" aria-label="Desconto do entregador">
    <button type="button" className={!deduct?'selected':''} aria-pressed={!deduct} disabled={busy} onClick={()=>{setDeduct(false);setError('')}}>Não descontar</button>
    <button type="button" className={deduct?'selected':''} aria-pressed={deduct} disabled={busy||!damage} onClick={()=>{setDeduct(true);setError('')}}>Descontar do entregador</button>
   </div>
   {deduct&&<div className="own-return-auto"><span>Valor do desconto<small>Calculado automaticamente</small></span><strong>{cents===null?'Indisponível':returnMoney(cents)}</strong></div>}
   <label className="own-return-recipient">Recebido por<input type="text" value={name} disabled={busy||!!details.received_name} maxLength={120} placeholder="Nome de quem recebeu" onChange={e=>{setName(e.target.value);setError('')}}/></label>
   {deduct&&<p className="own-return-authorization">Ao confirmar o desconto, a loja declara acordo prévio aplicável, culpa exclusiva comprovada, entregador ouvido e documentação da apuração mantida.</p>}
   {error&&<p className="own-return-validation" role="alert">{error}</p>}
   <footer><button type="button" disabled={busy} onClick={onClose}>Cancelar</button><button type="button" className="primary" disabled={busy} onClick={save}>{busy?'Confirmando…':'Confirmar devolução'}</button></footer>
  </div>
 </dialog>
}
