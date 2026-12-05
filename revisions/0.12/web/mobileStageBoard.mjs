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

// Compare identity and stage, not counts: a new order may replace one that
// advanced in the same refresh. Search and collapse do not affect this signal.
export function mobileAttentionSnapshot(orders,stage,returns){
 const entries=new Map();
 for(const o of orders){
  if(!o?.id||returns.orderIds.has(o.id))continue;
  const key=stage(o);
  if(key==='analysis'||key==='preparing'||key==='ready'||key==='delivery')entries.set('order:'+o.id,key);
 }
 for(const r of returns.active)if(r?.delivery_id)entries.set('return:'+r.delivery_id+':'+r.state,'delivery');
 return entries;
}
export function mobileNewAttentionStages(previous,current){
 return [...new Set([...current].filter(([id,stage])=>previous.get(id)!==stage).map(([,stage])=>stage))];
}
export function reopenMobileStages(collapsed,stages){
 if(!stages.some(id=>collapsed[id]===true))return collapsed;
 return {...collapsed,...Object.fromEntries(stages.map(id=>[id,false]))};
}

/** Read-only presentation policy; uncertain or mixed configuration fails open to manual analysis. */
export function tabletAcceptanceMode(rows){
 if(!Array.isArray(rows))return 'unknown';
 const enabled=rows.filter(r=>r?.enabled===true);
 if(!enabled.length||enabled.some(r=>!['automatic','manual'].includes(r.mode)))return 'unknown';
 return enabled.every(r=>r.mode==='automatic')?'automatic':enabled.every(r=>r.mode==='manual')?'manual':'mixed';
}
export function tabletMainStageIds(mode,wide=false){
 return mode==='automatic'?['preparing','ready','delivery']:wide?['analysis','preparing','ready','delivery']:['analysis','preparing','ready'];
}
