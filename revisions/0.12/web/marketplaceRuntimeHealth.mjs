export const componentLabels={
  "intake": "Recebimento de pedidos",
  "actions": "Aceite e alterações de status",
  "logistics": "Logística",
  "finance": "Financeiro",
  "renewal": "Renovação de credenciais",
  "review_recovery": "Recuperação de pedidos em revisão",
  "completion": "Conclusão oficial",
  "scheduler": "Agendamento das contas",
  "manifest": "Sincronização de vínculos",
  "invitations": "Convites",
  "enrollment": "Preparação de credenciais",
  "activation": "Ativação de contas",
  "stage_sync": "Sincronização das etapas"
};
export const stateLabels={scheduled:'Timer ativo · última execução sem erro',running:'Em execução',failed:'Falha registrada',inactive:'Timer inativo',not_confirmed:'Execução não confirmada',missing:'Unidade não localizada',unknown:'Consulta não confirmada'};
export function normalizeRuntimeHealth(data,now=Date.now()){
 if(!data||!Array.isArray(data.components)||!['queued_over_2m','review_or_uncertain','own_ready_unassigned'].every(k=>Number.isSafeInteger(data[k])&&data[k]>=0)||!Number.isFinite(Date.parse(data.queried_at)))return null;
 const components=Object.keys(componentLabels).map(id=>{
  const matches=data.components.filter(c=>c?.component===id);
  const c=matches.length===1?matches[0]:null;
  const timestamp=Date.parse(c?.observed_at);
  const fresh=Number.isFinite(timestamp)&&timestamp<=now+60000&&now-timestamp<=180000;
  return {id,label:componentLabels[id],observedAt:fresh?c.observed_at:null,state:fresh&&Object.hasOwn(stateLabels,c.state)?c.state:'not_confirmed'};
 });
 return {...data,components};
}
