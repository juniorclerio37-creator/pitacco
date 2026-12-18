import React from 'react';
import {food99ProductionState} from './integrationSetupState.mjs';
export default function Control99FoodProductionStatus({data,onRefresh,onRequests}){
 const state=food99ProductionState(data);
 const known=state.tone!=='neutral';
 const date=data?.last_legacy_admission&&Date.parse(data.last_legacy_admission);
 return <section className="ih-detail" aria-label="99Food em produção">
  <h3>Operação comercial 99Food</h3>
  <span className={'ih-status ih-status-pill ih-'+state.tone}><i/>{state.status}</span>
  {known?<><p>Contas de produção habilitadas: <strong>{data.legacy_enabled+data.scoped_enabled}</strong></p>
   <p>Estabelecimentos elegíveis para solicitar vínculos: <strong>{data.eligible_stores}</strong></p>
   {date?<p>Última admissão registrada no conector original: <strong>{new Date(date).toLocaleString('pt-BR',{timeZone:'America/Sao_Paulo'})}</strong></p>:null}
   <p>Os dados refletem a configuração e o histórico de produção, não um teste de disponibilidade em tempo real.</p></>:<p>Não foi possível confirmar a configuração de produção. Isso não significa que a integração esteja pendente.</p>}
  <p>A liberação comercial ocorre por conta verificada, não pelo cadastro genérico de parceiros.</p>
  <div className="ih-detail-actions"><button type="button" onClick={onRequests}>Gerenciar solicitações</button><button type="button" className="secondary" onClick={onRefresh}>Atualizar situação</button></div>
 </section>
}
