"""Speed up the shared order board only after an authoritative 99Food step."""
from pathlib import Path

p=Path('web/Operations.jsx')
s=p.read_text(encoding='utf-8')
s="import {watchConfirmedStep,mergeConfirmedStep,preserveNewerStep} from './food99StepRefresh.mjs';\n"+s

def change(old,new):
 global s
 assert s.count(old)==1, f'99Food fast refresh anchor changed: {old[:100]}'
 s=s.replace(old,new,1)

anchor=" const rpc=async(name,args)=>"
change(anchor,""" const food99RefreshScope=useRef(null);
 useEffect(()=>{
  const scope={client,storeId,confirmed:new Map(),watching:new Map()};
  food99RefreshScope.current=scope;
  return()=>{if(food99RefreshScope.current===scope)food99RefreshScope.current=null};
 },[client,storeId,manager]);
 function watchFood99Step(id,action){
  const owner=food99RefreshScope.current;
  if(!manager||!owner||owner.storeId!==storeId||owner.client!==client||owner.watching.has(id))return;
  const scope={id,storeId};
  const active=()=>food99RefreshScope.current===owner;
  const work=watchConfirmedStep({scope,action,active,read:async()=>{
   const controller=new AbortController(),timer=setTimeout(()=>controller.abort(),3000);
   try{
    const {data,error}=await client.from('orders').select('*').eq('store_id',storeId).eq('id',id).eq('source','99food').abortSignal(controller.signal).maybeSingle();
    if(error)throw error;
    return data;
   }finally{clearTimeout(timer)}
  }});
  owner.watching.set(id,work);
  void work.then(row=>{
   if(!row||!active())return;
   owner.confirmed.set(id,{row,scope,action,at:performance.now()});
   setOrders(rows=>active()?mergeConfirmedStep(rows,row,scope,action):rows);
  }).catch(()=>{}).finally(()=>{if(owner.watching.get(id)===work)owner.watching.delete(id)});
 }
"""+anchor)
change("  async function refresh(){","  async function refresh(){\n   const food99StartedAt=performance.now();")
change("    setOrders(scoped);","""    const fastScope=food99RefreshScope.current;
    const visibleOrders=fastScope?.storeId===storeId&&fastScope.client===client
     ?preserveNewerStep(scoped,fastScope.confirmed,food99StartedAt):scoped;
    setOrders(visibleOrders);""")
accept=" if(!['queued','claimed','confirmed'].includes(result?.status))throw Error('Ação 99Food não confirmada.');\n})} onAcceptIfood="
change(accept," if(!['queued','claimed','confirmed'].includes(result?.status))throw Error('Ação 99Food não confirmada.');\n watchFood99Step(id,'confirm');\n})} onAcceptIfood=")
ready="   return; // Only the trusted worker commits readiness; no client-side dispatch."
change(ready,"   watchFood99Step(order.id,'ready');\n"+ready)
p.write_text(s,encoding='utf-8')
