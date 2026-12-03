// Android-only bridge: no Tauri globals, no browser print dialog.
let sequence=0;const pending=new Map();
export function mobileNative(){return typeof window!=='undefined'&&typeof window.PitaccoPedidosNative?.postMessage==='function'}
export function mobileCall(command,args={}){
 if(!mobileNative())return Promise.reject(Error('Abra o Pitacco Pedidos instalado.'));
 const bridge=window.PitaccoPedidosNative;
 bridge.onmessage=event=>{let result;try{result=JSON.parse(event.data)}catch{return}const p=pending.get(result.id);if(!p)return;clearTimeout(p.timer);pending.delete(result.id);result.ok?p.resolve(result.data):p.reject(Error(result.error||'Operação indisponível'))};
 return new Promise((resolve,reject)=>{const id=String(++sequence);const timer=setTimeout(()=>{pending.delete(id);reject(Error('Sem confirmação do dispositivo. Confira a fila antes de repetir.'))},command==='paired'?120000:45000);pending.set(id,{resolve,reject,timer});bridge.postMessage(JSON.stringify({id,command,args}))});
}
export function mobileQueueEligible(job,ids,storeId,device){
 return job?.store_id===storeId&&job.device_id===device&&['claimed','saved'].includes(job.state)&&ids.includes(job.id);
}
