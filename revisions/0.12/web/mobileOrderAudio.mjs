// One bell + the approved recorded voice per unique order; never overlap.
export function mobileOrderAudio({play,onError=()=>{}}){
 const seen=new Set();let tail=Promise.resolve(),closed=false;
 function add(){
  const task=tail.then(async()=>{if(closed)return;await play('bell');if(!closed)await play('voice')});
  tail=task.catch(e=>{if(!closed)onError(e)});
  return task;
 }
 return {announce(rows){for(const row of rows){if(!row?.id||seen.has(row.id))continue;seen.add(row.id);void add().catch(()=>{})}},test:()=>add(),close(){closed=true}};
}
