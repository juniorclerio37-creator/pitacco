"""Separate kitchen printer configuration from regular receipt sectors."""
from pathlib import Path
p=Path('web/Operations.jsx')
s=p.read_text(encoding='utf-8')
s="import KitchenPrinter from './KitchenPrinter.jsx';\nimport {KITCHEN_SECTOR} from './kitchenReceipt.mjs';\n"+s
anchor='<div className="panel"><h3>Impressoras por setor</h3>'
assert s.count(anchor)==1, 'Printer settings anchor changed'
s=s.replace(anchor,'''{manager&&<KitchenPrinter key={storeId} client={client} storeId={storeId} sectors={sectors} invoke={invoke} onSaved={row=>setSectors(old=>[...old.filter(x=>x.sector!==KITCHEN_SECTOR),row])}/>}
    '''+anchor,1)
s=s.replace('sectors.map(s=>','sectors.filter(s=>s.sector!==KITCHEN_SECTOR).map(s=>')
s=s.replace('sectors[0]?.width','sectors.find(s=>s.sector!==KITCHEN_SECTOR)?.width')
p.write_text(s,encoding='utf-8')
# Skip regular receipt logo and QR loading for the distinct kitchen destination.
p=Path('web/printBridge.mjs')
s=p.read_text(encoding='utf-8')
s="import {isKitchenJob,kitchenReceiptText} from './kitchenReceipt.mjs';\n"+s
anchor='  const preferences=readPrintPreferences(job.store_id);'
assert s.count(anchor)==1
s=s.replace(anchor,"  const preferences=isKitchenJob(job)?{}:readPrintPreferences(job.store_id);",1)
anchor='  const highlightStoreDelivery=await readStoreDeliveryPrintForJob(client,job.store_id);'
assert s.count(anchor)==1
s=s.replace(anchor,"  const highlightStoreDelivery=!isKitchenJob(job)&&await readStoreDeliveryPrintForJob(client,job.store_id);",1)
anchor="receipt:typeof document!=='undefined'&&job.receipt?rasterReceipt(job,job.width,{...preferences,storeName,menuUrl,logoImage,highlightStoreDelivery}):receiptText(job)"
assert s.count(anchor)==1
s=s.replace(anchor,"receipt:typeof document!=='undefined'&&job.receipt?rasterReceipt(job,job.width,{...preferences,storeName,menuUrl,logoImage,highlightStoreDelivery}):isKitchenJob(job)?kitchenReceiptText(job,job.width):receiptText(job)",1)
p.write_text(s,encoding='utf-8')
