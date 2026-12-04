import React,{useEffect,useState} from 'react';
const money=n=>Number(n||0).toLocaleString('pt-BR',{style:'currency',currency:'BRL'});
const day=d=>new Date(d).toLocaleDateString('en-CA',{timeZone:'America/Sao_Paulo'});
export default function CourierFinance({client,storeId,view}){
 const [couriers,setCouriers]=useState([]),[deliveries,setDeliveries]=useState([]),
  [allowances,setAllowances]=useState([]),[payments,setPayments]=useState([]),[adjustments,setAdjustments]=useState([]),[adjustReady,setAdjustReady]=useState(false),[accountBalances,setAccountBalances]=useState(null);
 const [selected,setSelected]=useState(''),[period,setPeriod]=useState('dia'),
  [busy,setBusy]=useState(false),[error,setError]=useState(''),[note,setNote]=useState('');
 const refresh=async()=>{
  const [a,b,c,d]=await Promise.all([
   client.rpc('pitacco_store_couriers',{p_store:storeId}),
   client.from('deliveries').select('id,courier_id,status,courier_payment,updated_at')
    .eq('store_id',storeId).eq('status','entregue'),
   client.from('pitacco_courier_payouts')
    .select('id,courier_id,amount,period_start,period_end,created_at,note')
    .eq('store_id',storeId).order('created_at',{ascending:false}),
   client.from('pitacco_courier_daily_allowances')
    .select('courier_id,work_date,amount').eq('store_id',storeId)
  ]);
  for(const result of [a,b,c,d])if(result.error)throw result.error;
  setCouriers(a.data||[]);setDeliveries(b.data||[]);
  setPayments(c.data||[]);setAllowances(d.data||[]);
 };
 useEffect(()=>{
  if(!storeId)return;
  const run=()=>refresh().catch(e=>setError(e.message));
  run();
  const timer=setInterval(run,15000);
  return()=>clearInterval(timer);
 },[client,storeId]);
 const today=day(new Date()),date=new Date(today+'T12:00:00'),start=new Date(date);
 if(period==='semana')start.setDate(date.getDate()-(date.getDay()+6)%7);
 if(period==='mes')start.setDate(1);
 const from=day(start),to=today;
 const forCourier=(id)=>deliveries.filter(d=>d.courier_id===id&&day(d.updated_at)>=from&&day(d.updated_at)<=to);
 const dailyFor=(id)=>allowances.filter(a=>a.courier_id===id&&a.work_date>=from&&a.work_date<=to)
  .reduce((sum,a)=>sum+Number(a.amount||0),0);
 const selectedRows=forCourier(selected);
 const deliveryEarned=selectedRows.reduce((sum,d)=>sum+Number(d.courier_payment||0),0);
 const dailyEarned=dailyFor(selected);
 const earned=deliveryEarned+dailyEarned;
 const paid=payments.filter(p=>p.courier_id===selected&&p.period_start>=from&&p.period_end<=to)
  .reduce((sum,p)=>sum+Number(p.amount||0),0);
 useEffect(()=>{let live=true;setAdjustReady(false);setAdjustments([]);setAccountBalances(null);async function read(){try{const [r,b]=await Promise.all([client.rpc('pitacco_own_return_financial_entries',{p_store:storeId,p_start:from,p_end:to}),client.rpc('pitacco_own_return_account_balances',{p_store:storeId})]);if(live&&!r.error&&Array.isArray(r.data)&&!b.error&&Array.isArray(b.data)){setAdjustments(r.data);setAccountBalances(b.data);setAdjustReady(true)}else if(live){setAccountBalances(null);setAdjustReady(false)}}catch{if(live){setAccountBalances(null);setAdjustReady(false)}}}void read();const timer=setInterval(read,10000);return()=>{live=false;clearInterval(timer)}},[client,storeId,from,to]);
 const deduction=id=>adjustments.filter(x=>x.courier_id===id).reduce((sum,x)=>sum+(x.kind==='debit'?1:-1)*Number(x.cents||0)/100,0);
 const account=id=>{const b=accountBalances?.find(x=>x.courier_id===id);return b&&b.balance!=null&&Number.isFinite(Number(b.balance))?Number(b.balance):null};
 const balance=account(selected),due=balance===null?0:Math.max(0,Math.min(balance,Math.round((earned-paid)*100)/100));
 async function pay(){
  if(!selected||due<=0||busy||!adjustReady)return;
  if(!window.confirm('Registrar pagamento de '+money(due)+' ao entregador?'))return;
  setBusy(true);setError('');
  try{
   const {error}=await client.rpc('pitacco_register_courier_payout',{
    p_store:storeId,p_courier:selected,p_start:from,p_end:to,p_amount:due,p_note:note
   });
   if(error)throw error;
   setNote('');await refresh();
  }catch(e){setError(e.message)}finally{setBusy(false)}
 }
 return <div className="panel">
  <h3>{view==='Relatório de motoboys'?'Relatório de entregadores':'Pagamento de entregadores'}</h3>
  <p className="hint">Entregas concluídas + diárias registradas. Cancelamentos valem R$ 0,00. A loja e o motoboy consultam o mesmo repasse.</p>
  {error&&<p role="alert">{error}</p>}
  <label className="field">Período
   <select value={period} onChange={e=>setPeriod(e.target.value)}>
    <option value="dia">Hoje</option><option value="semana">Semana</option><option value="mes">Mês</option>
   </select>
  </label>
  {view==='Relatório de motoboys'?<div style={{overflowX:'auto'}}><table>
   <thead><tr><th>Entregador</th><th>Entregas concluídas</th><th>Por entregas</th><th>Diárias</th><th>Descontos líquidos</th><th>Total do período</th><th>Saldo acumulado</th></tr></thead>
   <tbody>{couriers.map(c=>{
    const rows=forCourier(c.id),d=rows.reduce((sum,x)=>sum+Number(x.courier_payment||0),0),a=dailyFor(c.id);
    return <tr key={c.id}><td>{c.name}</td><td>{rows.length}</td><td>{money(d)}</td><td>{money(a)}</td><td>{adjustReady?money(deduction(c.id)):'A conferir'}</td><td>{adjustReady?money(d+a-deduction(c.id)):'A conferir'}</td><td>{adjustReady&&account(c.id)!==null?money(account(c.id)):'A conferir'}</td></tr>;
   })}</tbody>
  </table></div>:<>
   <label className="field">Entregador
    <select value={selected} onChange={e=>setSelected(e.target.value)}>
     <option value="">Selecione</option>
     {couriers.map(c=><option key={c.id} value={c.id}>{c.name}</option>)}
    </select>
   </label>
   {selected&&<>
    <p>Entregas concluídas: <b>{selectedRows.length}</b></p>
    <p>Valor por entregas: <b>{money(deliveryEarned)}</b></p>
    <p>Diárias: <b>{money(dailyEarned)}</b></p>
    <p>Total gerado: <b>{money(earned)}</b></p>
    <p>Já pago: <b>{money(paid)}</b></p>
    <p>Descontos autorizados (líquidos): <b>{adjustReady?money(deduction(selected)):'A conferir'}</b></p><h3>Saldo acumulado: {adjustReady&&balance!==null?money(balance):'A conferir'}</h3>{balance!==null&&balance<0&&<p>Saldo negativo será compensado pelos próximos ganhos.</p>}<p>Disponível para pagar neste período: {adjustReady&&balance!==null?money(due):'A conferir'}</p>{!adjustReady&&<p role="status">Conferência de descontos indisponível. Pagamento bloqueado até sincronizar.</p>}
    <label className="field">Observação<input value={note} onChange={e=>setNote(e.target.value)}/></label>
    <button type="button" disabled={busy||due<=0||!adjustReady} onClick={pay}>
     Registrar pagamento de {money(due)}
    </button>
    <h3>Descontos e reversões</h3>{adjustments.filter(x=>x.courier_id===selected).map(x=><p key={x.delivery_id+':'+x.kind}>Pedido #{x.public_number} · {x.kind==='debit'?'Desconto':'Reversão'} · {money(x.cents/100)} · {x.reason}</p>)}
    <h3>Histórico de pagamentos</h3>
    <table><thead><tr><th>Data</th><th>Período</th><th>Valor</th></tr></thead>
     <tbody>{payments.filter(p=>p.courier_id===selected).map(p=><tr key={p.id}>
      <td>{new Date(p.created_at).toLocaleDateString('pt-BR')}</td>
      <td>{p.period_start} a {p.period_end}</td><td>{money(p.amount)}</td>
     </tr>)}</tbody>
    </table>
   </>}
  </>}
 </div>;
}
