import React,{useEffect,useRef,useState} from 'react';
import {mobileNative,mobileCall} from './mobilePrintBridge.mjs';
import {rasterReceipt} from './receiptArtwork.mjs';
import StoreDeliveryPrintSwitch from './StoreDeliveryPrintSwitch.jsx';

const sectors=[['balcao','Principal'],['pitacco_cozinha','Cozinha']];
export default function MobilePrinterSetup({storeId,client}){
 const [open,setOpen]=useState(false),[routes,setRoutes]=useState({}),[paired,setPaired]=useState([]),[wifiDevices,setWifiDevices]=useState([]),[busy,setBusy]=useState(false),[notice,setNotice]=useState(''),[error,setError]=useState('');
 const lock=useRef(false),live=useRef(true);
 useEffect(()=>{live.current=true;if(mobileNative())mobileCall('routes',{storeId}).then(r=>{if(live.current)setRoutes(r||{})}).catch(e=>{if(live.current)setError(e.message)});return()=>{live.current=false}},[storeId]);
 async function act(fn){if(lock.current)return;lock.current=true;setBusy(true);setNotice('');setError('');try{await fn()}catch(e){if(live.current)setError(e.message||'Impressora indisponível.')}finally{lock.current=false;if(live.current)setBusy(false)}}
 if(!mobileNative())return null;
 return <section className="panel orders-mobile-printers">
 <button type="button" className="secondary" aria-expanded={open} onClick={()=>setOpen(v=>!v)}>Configurar impressoras</button>
 {open&&<><h3>Impressoras locais</h3><p>Configure e teste cada setor deste aparelho. A impressão dos outros dispositivos não muda. A impressora principal pode emitir uma segunda via manual.</p>
 <StoreDeliveryPrintSwitch key={storeId} client={client} storeId={storeId}/>
 {error&&<p role="alert">{error}</p>}{notice&&<p role="status">{notice}</p>}
 <button type="button" className="secondary" disabled={busy} onClick={()=>act(async()=>{setPaired([]);const p=await mobileCall('paired');if(live.current){setPaired(Array.isArray(p)?p:[]);setNotice(p?.length?'Dispositivos encontrados. Selecione a impressora no setor desejado.':'Nenhum dispositivo pareado. Pareie a impressora nas configurações Bluetooth do Android e tente novamente.')}})}>{busy?'Aguarde a operação…':'Ativar / listar Bluetooth pareados'}</button>
 <button type="button" className="secondary" disabled={busy} onClick={()=>act(async()=>{setWifiDevices([]);const result=await mobileCall('discoverWifi');if(live.current){setWifiDevices(Array.isArray(result)?result:[]);setNotice(result?.length?'Possíveis impressoras na rede. Selecione o endereço e faça uma impressão de teste.':'Nenhuma impressora TCP 9100 encontrada. Confira se está ligada e no mesmo Wi-Fi ou informe o IP manualmente.')}})}>{busy?'Aguarde a operação…':'Buscar impressoras na rede Wi-Fi'}</button>
 <small>A busca verifica a rede Wi-Fi local, sem imprimir. Use o IP manual se a impressora não aparecer.</small>
 <datalist id="orders-paired">{paired.map(p=><option key={p.address} value={p.address}>{p.name}</option>)}</datalist>
 {sectors.map(([sector,label])=><form key={sector+':'+JSON.stringify(routes[sector]||{})} onSubmit={e=>{e.preventDefault();const f=new FormData(e.currentTarget);void act(async()=>{const device=await mobileCall('device');const {data:config,error:readError}=await client.rpc('pitacco_device_print_config',{p_store:storeId,p_device:device});if(readError)throw readError;
 const existing=config?.routes?.find(r=>r.sector===sector&&r.enabled);
 if(existing){if(!window.confirm('Alterar a impressora desativa a impressão automática deste setor neste aparelho. Teste e ative novamente depois.'))return;
 const {error}=await client.rpc('pitacco_set_device_print_route',{p_store:storeId,p_device:device,p_platform:'android',p_sector:sector,p_width:existing.width,p_enabled:false,p_test_confirmed:false});if(error)throw error;window.dispatchEvent(new CustomEvent('pitacco-print-route-changed',{detail:storeId}));}
 const r=await mobileCall('setRoute',{storeId,sector,type:f.get('type'),address:String(f.get('address')).trim(),width:Number(f.get('width'))});window.dispatchEvent(new CustomEvent('pitacco-print-route-changed',{detail:storeId}));if(live.current){setRoutes(r);setNotice('Impressora salva somente neste aparelho.')}})}}>
 <fieldset><legend>{label}</legend><label>Conexão<select name="type" defaultValue={routes[sector]?.type||'wifi'}><option value="wifi">Wi-Fi (IP local)</option><option value="bluetooth">Bluetooth clássico</option></select></label>
 {paired.length>0&&<label>Dispositivos Bluetooth pareados<select defaultValue="" onChange={e=>{const form=e.currentTarget.form;const address=e.target.value;if(address&&form){form.elements.namedItem("type").value="bluetooth";form.elements.namedItem("address").value=address}}}><option value="">Selecione uma impressora</option>{paired.map(d=><option key={d.address} value={d.address}>{d.name||"Dispositivo Bluetooth"} — {d.address}</option>)}</select></label>}
 {wifiDevices.length>0&&<label>Possíveis impressoras Wi-Fi<select defaultValue="" onChange={e=>{const form=e.currentTarget.form;const address=e.target.value;if(address&&form){form.elements.namedItem("type").value="wifi";form.elements.namedItem("address").value=address}}}><option value="">Selecione o endereço</option>{wifiDevices.map(d=><option key={d.address} value={d.address}>{d.name} — {d.address}</option>)}</select></label>}
 <label>Endereço<input name="address" list="orders-paired" required defaultValue={routes[sector]?.address||''} placeholder="192.168.1.100 ou AA:BB:CC:DD:EE:FF"/></label>
 <label>Papel<select name="width" defaultValue={String(routes[sector]?.width||80)}><option value="58">58 mm</option><option value="80">80 mm</option></select></label><button disabled={busy}>Salvar impressora</button>
 <button type="button" className="secondary" disabled={busy||!routes[sector]?.address} onClick={()=>{const width=routes[sector]?.width===58?58:80;void act(async()=>{if(!window.confirm('Enviar somente uma comanda de teste?'))return;const raster=rasterReceipt({sector,test:true,receipt:{store_name:'Pitacco Pedidos',display_number:'TESTE',items:[{name:'Teste de impressão',quantity:1}],total:0}},width,{});await mobileCall('test',{storeId,sector,raster});if(live.current)setNotice('Teste enviado. Confira a saída do papel.');})}}>Testar impressora</button></fieldset></form>)}</>}
 </section>
}
