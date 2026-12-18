import React,{useEffect,useState} from 'react';
import {Activity,RefreshCw} from 'lucide-react';
import {normalizeRuntimeHealth,stateLabels} from './marketplaceRuntimeHealth.mjs';

export default function ControlMarketplaceMonitor({client}){
 const [data,setData]=useState(null),[loading,setLoading]=useState(true),[refresh,setRefresh]=useState(0);
 useEffect(()=>{
  let live=true,running=false;
  async function load(){
   if(running)return;running=true;if(live)setLoading(true);
   try{const result=await client.rpc('pitacco_owner_marketplace_runtime_health_v2');
    if(live)setData(result.error?null:normalizeRuntimeHealth(result.data));
   }catch{if(live)setData(null)}finally{running=false;if(live)setLoading(false)}
  }
  void load();const timer=setInterval(load,60000);
  return()=>{live=false;clearInterval(timer)};
 },[client,refresh]);
 const failed=data?.components.filter(c=>['failed','inactive'].includes(c.state)).length;
 const unknown=data?.components.filter(c=>['not_confirmed','missing','unknown'].includes(c.state)).length;
 return <section className="ih-detail ih-monitor" aria-label="Monitoramento operacional">
  <div className="ih-monitor-heading"><h3><Activity size={19}/> Monitoramento operacional</h3><button className="secondary" type="button" disabled={loading} onClick={()=>setRefresh(n=>n+1)}><RefreshCw size={15}/> {loading?'Verificando…':'Atualizar'}</button></div>
  {!data?<p role="status">Monitoramento não confirmado. A operação atual não foi alterada.</p>:<>
   <div className="ih-monitor-metrics">
    <div><strong>{failed}</strong><span>Serviços sinalizados</span></div>
    <div><strong>{unknown}</strong><span>Sem confirmação recente</span></div>
    <div><strong>{data.queued_over_2m}</strong><span>Ações 99Food em fila há mais de 2 min</span></div>
    <div><strong>{data.review_or_uncertain}</strong><span>Ações 99Food em revisão/incertas</span></div>
    <div><strong>{data.own_ready_unassigned}</strong><span>Prontos próprios sem entregador</span></div>
   </div>
   <details className="ih-advanced"><summary>Serviços 99Food na VPS</summary><ul className="ih-monitor-units">{data.components.map(c=><li key={c.id}><strong>{c.label}</strong><span className={'ih-status ih-status-pill ih-'+(['failed','inactive'].includes(c.state)?'warning':['scheduled','running'].includes(c.state)?'success':'neutral')}><i/>{stateLabels[c.state]}</span></li>)}</ul></details>
   <p>Filas e pedidos das últimas 24 horas. Os estados dos temporizadores não confirmam a disponibilidade do marketplace; esta consulta não reinicia serviços nem reenvia pedidos.</p>
   <small>Consulta: {new Date(data.queried_at).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'})}</small>
  </>}
 </section>;
}
