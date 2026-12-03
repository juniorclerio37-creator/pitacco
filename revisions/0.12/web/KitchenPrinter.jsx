import React,{useEffect,useState} from 'react';
import {KITCHEN_SECTOR} from './kitchenReceipt.mjs';
import {rasterReceipt} from './receiptArtwork.mjs';
export default function KitchenPrinter({client,storeId,sectors,onSaved,invoke}){
 const initial=sectors.find(s=>s.sector===KITCHEN_SECTOR);
 const [enabled,setEnabled]=useState(initial?.enabled===true),[printer,setPrinter]=useState(initial?.printer||''),[width,setWidth]=useState(Number(initial?.width)===58?58:80),[saving,setSaving]=useState(false),[message,setMessage]=useState('');
 useEffect(()=>{setEnabled(initial?.enabled===true);setPrinter(initial?.printer||'');setWidth(Number(initial?.width)===58?58:80)},[storeId,initial?.enabled,initial?.printer,initial?.width]);
 async function save(e){
  e.preventDefault();if(saving||!storeId)return;setSaving(true);setMessage('');
  try{
   if(!printer.trim()&&(enabled||initial))throw Error('Selecione a impressora da cozinha.');
   if(!enabled&&!initial){setMessage('Impressão da cozinha desativada.');return;}
   const row={store_id:storeId,sector:KITCHEN_SECTOR,printer:printer.trim(),width,copies:1,enabled,sources:[],categories:[]};
   const {error}=await client.from('print_sectors').upsert(row,{onConflict:'store_id,sector'});if(error)throw error;
   onSaved(row);setMessage(enabled?'Impressão da cozinha habilitada.':'Impressão da cozinha desativada.');
  }catch(e){setMessage(e.message||'Não foi possível salvar.')}finally{setSaving(false)}
 }
 async function test(){if(saving||!printer.trim())return;setSaving(true);setMessage('');try{
  const receipt=rasterReceipt({sector:KITCHEN_SECTOR,test:true,receipt:{number:'TESTE',items:[{name:'Açaí 500 ml',quantity:2,modifiers:[{name:'Leite em pó',quantity:1}],notes:'Sem granola'}]}},width,{});
  setMessage(await invoke('test_printer',{printerName:printer.trim(),width,receipt}));
 }catch(e){setMessage(e.message||String(e))}finally{setSaving(false)}}
 return <section className="panel" aria-label="Impressão da cozinha"><h3>Impressão da cozinha</h3><p>Comanda independente da nota normal, sem valores, dados de entrega ou pagamento. Use uma impressora exclusiva ou a mesma do balcão.</p>
 <form onSubmit={save}><label className="field"><input type="checkbox" checked={enabled} onChange={e=>setEnabled(e.target.checked)}/> Habilitar impressão automática na cozinha</label>
 <label className="field">Impressora da cozinha<input list="windows-printers" value={printer} onChange={e=>setPrinter(e.target.value)} required={enabled} placeholder="Selecione a impressora"/></label>
 <label className="field">Largura do papel<select value={width} onChange={e=>setWidth(Number(e.target.value))}><option value={58}>58 mm</option><option value={80}>80 mm</option></select></label>
 <div className="quick-actions"><button type="submit" disabled={saving}>Salvar cozinha</button><button type="button" className="secondary" disabled={saving||!printer.trim()} onClick={test}>Imprimir teste da cozinha</button></div></form>{message&&<p role="status">{message}</p>}</section>
}
