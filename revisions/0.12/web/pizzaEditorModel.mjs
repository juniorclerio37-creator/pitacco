// UI-only draft helpers. Prices remain merchant-entered decimal strings;
// the existing normalizer and server RPCs are still authoritative.
export function updatePizzaRow(config,key,id,patch){
 return {...config,[key]:config[key].map(row=>row.id===id?{...row,...patch}:row)};
}
export function removePizzaRow(config,key,id){
 if(key!=='sizes')return {...config,[key]:config[key].filter(row=>row.id!==id)};
 const clean=rows=>rows.map(row=>({...row,prices:Object.fromEntries(Object.entries(row.prices||{}).filter(([size])=>size!==id))}));
 return {...config,sizes:config.sizes.filter(row=>row.id!==id),flavors:clean(config.flavors),extras:clean(config.extras)};
}
export function updatePizzaPrice(config,key,id,sizeId,value){
 if(!['flavors','extras'].includes(key)||!config.sizes.some(row=>row.id===sizeId))return config;
 const row=config[key].find(row=>row.id===id);
 return row?updatePizzaRow(config,key,id,{prices:{...row.prices,[sizeId]:value}}):config;
}
const fold=value=>String(value??'').normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLocaleLowerCase('pt-BR');
export function filterPizzaRows(rows,query='',category='',availability='all'){
 const needle=fold(query).trim();
 return rows.filter(row=>(!category||(row.category||row.kind)===category)&&(availability==='all'||(row.available!==false)===(availability==='active'))&&(!needle||fold([row.name,row.description,row.ingredients,row.category,row.kind].join(' ')).includes(needle)));
}
export function pizzaDraftId(cryptoProvider=globalThis.crypto){
 if(typeof cryptoProvider?.randomUUID==='function')return cryptoProvider.randomUUID();
 const bytes=cryptoProvider.getRandomValues(new Uint8Array(16));
 bytes[6]=(bytes[6]&15)|64;bytes[8]=(bytes[8]&63)|128;
 const h=Array.from(bytes,b=>b.toString(16).padStart(2,'0')).join('');
 return h.slice(0,8)+'-'+h.slice(8,12)+'-'+h.slice(12,16)+'-'+h.slice(16,20)+'-'+h.slice(20);
}
