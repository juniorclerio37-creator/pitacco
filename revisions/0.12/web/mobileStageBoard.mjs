// A mobile stage board is a projection only. No changes to order state,
// printing, acceptance, dispatch or payment behavior.
export const mobileStageDefinitions=[
 ['analysis','Em análise'],['preparing','Em preparo'],['ready','Pronto'],['delivery','Em entrega'],
 ['scheduled','Agendados'],['completed','Concluídos'],['cancelled','Cancelados'],['returned','Devoluções']
];
export function mobileStageGroups(orders,stage,sort,returns){
 const groups=mobileStageDefinitions.map(([id,label])=>({id,label,items:[],returns:[]}));
 const index=new Map(groups.map(g=>[g.id,g]));
 const excluded=returns.orderIds;
 for(const o of orders){
  if(excluded.has(o.id))continue;
  const key=stage(o)==='rejected'?'cancelled':stage(o);
  let group=index.get(key);
  if(!group){group=index.get('other');if(!group){group={id:'other',label:'Outros',items:[],returns:[]};index.set('other',group);groups.push(group)}}
  group.items.push(o);
 }
 index.get('delivery').returns=returns.active;
 index.get('returned').returns=returns.received;
 for(const g of groups)g.items.sort(sort);
 return groups;
}
export function mobileSectionExpanded(collapsed,id){return collapsed[id]!==true;}
