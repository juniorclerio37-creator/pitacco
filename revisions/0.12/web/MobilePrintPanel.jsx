import React,{useEffect,useState,useRef} from 'react';
import {mobileNative,mobileCall,mobileQueueEligible} from './mobilePrintBridge.mjs';
import {rasterReceipt} from './receiptArtwork.mjs';
import {readPrintPreferences} from './printPreferences.mjs';
import {loadReceiptLogo} from './receiptBranding.mjs';
import {loadReceiptMenuUrl} from './receiptMenuQr.mjs';
export function MobilePrintPanel({client,store,open}){
 const [device,setDevice]=useState(''),[bound,setBound]=useState(null),[sectors,setSectors]=useState([]),[routes,setRoutes]=useState({}),[enabled,setEnabled]=useState(null),[error,setError]=useState(''),[notice,setNotice]=useState(''),[busy,setBusy]=useState(false),[paired,setPaired]=useState([]);
 const [nativeReady,setNativeReady]=useState(false);
 const scope=useRef(null),lock=useRef(false);const id=store.id;
 const rpc=async(name,args)=>{const {data,error}=await client.rpc(name,args);if(error)throw error;return data};
 const ready=sectors.length>0&&sectors.every(s=>routes[s.sector]?.address);
 useEffect(()=>{let live=true;if(!mobileNative())return;mobileCall('device').then(x=>{if(live){setDevice(x);setNativeReady(true)}}).catch(e=>live&&setError(e.message));return()=>{live=false}},[]);
 useEffect(()=>{let live=true;const ticket={id};scope.current=ticket;async function refresh(){try{const [binding,configured,auto,local]=await Promise.all([client.from('print_devices').select('device_id').eq('store_id',id).maybeSingle(),client.from('print_sectors').select('*').eq('store_id',id).eq('enabled',true),rpc('pitacco_auto_print_status',{p_store:id}),mobileCall('routes',{storeId:id})]);if(binding.error||configured.error)throw binding.error||configured.error;if(live){setBound(binding.data?.device_id||null);setSectors(configured.data||[]);setEnabled(auto);setRoutes(local||{})}}catch(e){if(live)setError(e.message||String(e))}}
 if(nativeReady){void refresh();const timer=setInterval(refresh,5000);return()=>{live=false;clearInterval(timer);if(scope.current===ticket)scope.current=null}}return()=>{live=false;if(scope.current===ticket)scope.current=null}},[client,id,nativeReady]);
 useEffect(()=>{if(!nativeReady||!device||bound!==device||!ready)return;let live=true,running=false;
 const token=scope.current;async function tick(){if(!live||running||lock.current||scope.current!==token||document.visibilityState==='hidden')return;running=true;try{
  const binding=await client.from('print_devices').select('device_id').eq('store_id',id).maybeSingle();if(binding.error)throw binding.error;if(binding.data?.device_id!==device)return;
  const jobs=await rpc('claim_print_jobs',{p_store:id,p_device:device});
  for(const job of jobs||[]){
   if(!live||scope.current!==token)break;
   if(job.store_id!==id||job.device_id!==device||!['claimed','saved'].includes(job.state)||!routes[job.sector]?.address)continue;
   const ids=await rpc('pitacco_windows_print_authorized_ids',{p_store:id,p_device:device});
   if(!mobileQueueEligible(job,ids,id,device))continue;
   const previous=await mobileCall('jobStatus',{storeId:id,jobId:job.id});
   const ack=state=>rpc('ack_print_job',{p_job:job.id,p_device:device,p_state:state,p_error:state==='uncertain'?'Envio Android sem confirmação; confira o papel antes de reimprimir.':null});
   if(previous==='submitted'||previous==='uncertain'){await ack(previous);continue}
   if(job.state==='saved'&&!previous){await ack('uncertain');continue}
   const [logoImage,menuUrl]=await Promise.all([loadReceiptLogo(client,id,store.logo_path),loadReceiptMenuUrl(client,id)]);
   const raster=rasterReceipt(job,job.width,{...readPrintPreferences(id),storeName:store.name,logoImage,menuUrl});
   await mobileCall('prepare',{storeId:id,jobId:job.id,sector:job.sector,raster});
   await ack('saved');
   if(!live||scope.current!==token)break;
   const current=await rpc('pitacco_windows_print_authorized_ids',{p_store:id,p_device:device});
   if(!current.includes(job.id))continue;
   const state=await mobileCall('send',{storeId:id,jobId:job.id,sector:job.sector,raster});
   if(!['submitted','uncertain'].includes(state))throw Error('Resultado de impressão desconhecido.');
   await ack(state);if(state==='uncertain'){setError('Impressão incerta. Confira a impressora antes de solicitar nova via.');break}
  }
 }catch(e){if(live)setError(e.message||String(e))}finally{running=false}}
 void tick();const timer=setInterval(tick,5000);return()=>{live=false;clearInterval(timer)}},[client,id,device,bound,ready,nativeReady,JSON.stringify(routes)]);
 async function act(fn){if(lock.current)return;lock.current=true;setBusy(true);setError('');try{await fn()}catch(e){setError(e.message||String(e))}finally{lock.current=false;setBusy(false)}}
 async function saveRoute(event,sector){event.preventDefault();const f=new FormData(event.currentTarget);await act(async()=>{const next=await mobileCall('setRoute',{storeId:id,sector,type:f.get('type'),address:String(f.get('address')).trim()});setRoutes(next);setNotice('Destino salvo neste dispositivo.')})}
 if(!nativeReady)return open?<p role="status">A impressão direta exige o APK Pitacco Pedidos instalado.</p>:null;
 return <><p className="notice" role="status">{bound===device?'Impressão: este Android é o responsável.':bound?'Impressão: outro dispositivo responsável pela loja.':'Impressão: nenhum dispositivo vinculado.'} O aceite automático é compartilhado com o Windows.</p>{error&&<p role="alert">{error}</p>}{open&&<section className="panel pmo-print-panel"><h3>Impressão Bluetooth ou Wi-Fi</h3><p>Somente o dispositivo vinculado recebe a fila. Configure os setores existentes; a impressora da cozinha é independente. O app deve permanecer aberto para imprimir.</p>
 {notice&&<p role="status">{notice}</p>}
 {!sectors.length&&<form onSubmit={e=>{e.preventDefault();const width=Number(new FormData(e.currentTarget).get('width'));void act(async()=>{if(bound&&bound!==device)throw Error('Configure os setores no dispositivo atualmente responsável.');const {error}=await client.from('print_sectors').upsert({store_id:id,sector:'balcao',printer:'Pitacco Android',width,copies:1,enabled:true},{onConflict:'store_id,sector'});if(error)throw error;setNotice('Setor criado. Aguarde a atualização da lista.');})}}><label className="field">Papel<select name="width" defaultValue="80"><option value="58">58 mm</option><option value="80">80 mm</option></select></label><button disabled={busy}>Criar setor de impressão</button></form>}
 <button className="secondary" disabled={busy} onClick={()=>act(async()=>{setPaired(await mobileCall('paired'))})}>Listar Bluetooth pareados</button><datalist id="pmo-paired">{paired.map(p=><option key={p.address} value={p.address}>{p.name}</option>)}</datalist>
 {sectors.map(s=><form key={s.sector+':'+(routes[s.sector]?.address||'')} onSubmit={e=>saveRoute(e,s.sector)}><fieldset><legend>{s.sector==='pitacco_cozinha'?'Cozinha':s.sector} · {s.width} mm</legend><label className="field">Conexão<select name="type" defaultValue={routes[s.sector]?.type||'wifi'}><option value="wifi">Wi-Fi (IP local, porta 9100)</option><option value="bluetooth">Bluetooth clássico pareado</option></select></label><label className="field">IP local ou endereço Bluetooth<input list="pmo-paired" name="address" defaultValue={routes[s.sector]?.address||''} required placeholder="192.168.1.100 ou AA:BB:CC:DD:EE:FF"/></label><button disabled={busy}>Salvar impressora</button><button type="button" className="secondary" disabled={busy||!routes[s.sector]?.address} onClick={()=>act(async()=>{if(!window.confirm('Enviar uma comanda de teste? Nenhum pedido real será impresso.'))return;const raster=rasterReceipt({sector:s.sector,receipt:{store_name:store.name,display_number:'TESTE',items:[{name:'Teste de impressão',quantity:1}],total:0}},s.width,{});await mobileCall('test',{storeId:id,sector:s.sector,raster});setNotice('Teste enviado. Confirme se o papel saiu corretamente.');})}>Testar impressora</button></fieldset></form>)}
 <button disabled={busy||!ready||bound===device} onClick={()=>act(async()=>{if(!window.confirm('Transferir a impressão para este Android? O dispositivo anterior deixará de receber novos trabalhos.'))return;await rpc('pitacco_switch_print_device',{p_store:id,p_device:device});setBound(device);setNotice('Android vinculado à fila única da loja.')})}>Usar este dispositivo para imprimir</button>
 {bound===device&&<><button className="secondary" disabled={busy||typeof enabled!=='boolean'} onClick={()=>act(async()=>{await rpc('pitacco_set_auto_print',{p_store:id,p_enabled:!enabled});setEnabled(!enabled)})}>{enabled?'Desativar impressão automática':'Ativar impressão automática'}</button><button className="secondary" disabled={busy} onClick={()=>act(async()=>{if(!window.confirm('Desvincular este Android da impressão?'))return;await rpc('pitacco_unbind_print_device',{p_store:id,p_device:device});setBound(null)})}>Desvincular impressão</button></>}
 </section>}</>
}
