import React,{useEffect,useRef,useState} from 'react';
import {mobileNative,mobileCall} from './mobilePrintBridge.mjs';
import {rasterReceipt} from './receiptArtwork.mjs';

const sectors=[['balcao','Principal'],['pitacco_cozinha','Cozinha']];
export default function MobilePrinterSetup({storeId}){
 const [open,setOpen]=useState(false),[routes,setRoutes]=useState({}),[paired,setPaired]=useState([]),[busy,setBusy]=useState(false),[notice,setNotice]=useState(''),[error,setError]=useState('');
 const lock=useRef(false),live=useRef(true);
 useEffect(()=>{live.current=true;if(mobileNative())mobileCall('routes',{storeId}).then(r=>{if(live.current)setRoutes(r||{})}).catch(e=>{if(live.current)setError(e.message)});return()=>{live.current=false}},[storeId]);
 async function act(fn){if(lock.current)return;lock.current=true;setBusy(true);setNotice('');setError('');try{await fn()}catch(e){if(live.current)setError(e.message||'Impressora indisponível.')}finally{lock.current=false;if(live.current)setBusy(false)}}
 if(!mobileNative())return null;
 return <section className="panel orders-mobile-printers">
 <button type="button" className="secondary" aria-expanded={open} onClick={()=>setOpen(v=>!v)}>Configurar impressoras</button>
 {open&&<><h3>Impressoras locais</h3><p>Configure e teste sem modificar a fila da loja. A impressão automática permanece no Windows; a impressora principal pode emitir uma segunda via manual.</p>
 {error&&<p role="alert">{error}</p>}{notice&&<p role="status">{notice}</p>}
 <button type="button" className="secondary" disabled={busy} onClick={()=>act(async()=>{const p=await mobileCall('paired');if(live.current)setPaired(p)})}>Listar Bluetooth pareados</button>
 <datalist id="orders-paired">{paired.map(p=><option key={p.address} value={p.address}>{p.name}</option>)}</datalist>
 {sectors.map(([sector,label])=><form key={sector+':'+JSON.stringify(routes[sector]||{})} onSubmit={e=>{e.preventDefault();const f=new FormData(e.currentTarget);void act(async()=>{const r=await mobileCall('setRoute',{storeId,sector,type:f.get('type'),address:String(f.get('address')).trim(),width:Number(f.get('width'))});if(live.current){setRoutes(r);setNotice('Impressora salva somente neste aparelho.')}})}}>
 <fieldset><legend>{label}</legend><label>Conexão<select name="type" defaultValue={routes[sector]?.type||'wifi'}><option value="wifi">Wi-Fi (IP local)</option><option value="bluetooth">Bluetooth clássico</option></select></label>
 <label>Endereço<input name="address" list="orders-paired" required defaultValue={routes[sector]?.address||''} placeholder="192.168.1.100 ou AA:BB:CC:DD:EE:FF"/></label>
 <label>Papel<select name="width" defaultValue={String(routes[sector]?.width||80)}><option value="58">58 mm</option><option value="80">80 mm</option></select></label><button disabled={busy}>Salvar impressora</button>
 <button type="button" className="secondary" disabled={busy||!routes[sector]?.address} onClick={e=>{const width=Number(new FormData(e.currentTarget.form).get('width'));void act(async()=>{if(!window.confirm('Enviar somente uma comanda de teste?'))return;const raster=rasterReceipt({sector,test:true,receipt:{store_name:'Pitacco Pedidos',display_number:'TESTE',items:[{name:'Teste de impressão',quantity:1}],total:0}},width,{});await mobileCall('test',{storeId,sector,raster});if(live.current)setNotice('Teste enviado. Confira a saída do papel.');})}}>Testar impressora</button></fieldset></form>)}</>}
 </section>
}
