// Visual-only projection for a merchant order card. The trusted server supplies
// the normalized state, provider identity and wait decision; this module never
// creates audio, push, toast, or operational commands.
const states={
 searching:{label:'Buscando entregador',detail:'Aguardando aceitação do parceiro.',tone:'neutral'},
 courier_on_way:{label:'Entregador aceitou',detail:'A caminho da loja para coletar.',tone:'success'},
 courier_arrived:{label:'Entregador chegou',detail:'Aguardando retirada do pedido.',tone:'success'},
 reassigning:{label:'Entregador desistiu',detail:'Aguardando outro entregador do parceiro.',tone:'warning'},
 checking:{label:'Verificando entrega',detail:'Aguardando confirmação do parceiro.',tone:'warning'},
 in_delivery:{label:'Pedido coletado',detail:'Entrega em andamento.',tone:'success'},
 delivered:{label:'Entrega concluída',detail:'Conclusão confirmada pelo parceiro.',tone:'success'},
 attention:{label:'Entrega requer atenção',detail:'Confira a situação antes de solicitar outro entregador.',tone:'danger'},
 ready_for_requote:{label:'Busca encerrada',detail:'Disponível para nova cotação após confirmação.',tone:'warning'}
};
export function partnerDeliveryCard(snapshot){
 if(!snapshot||snapshot.verified!==true||!Object.hasOwn(states,snapshot.state))return null;
 const current=states[snapshot.state],overdue=snapshot.overdue===true&&['searching','reassigning','checking','ready_for_requote'].includes(snapshot.state);
 return {...current,channel:'order_card',overdue,waitLabel:overdue?'Tempo máximo de espera excedido':null,tone:overdue?'danger':current.tone};
}
