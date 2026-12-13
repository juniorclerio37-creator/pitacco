// The native marketplace delivery is not a new Delivery Hub request.
// Fail closed for conflicting or missing production 99Food logistics.
export function native99FoodLogistics(order){
 const r=order?.receipt;
 if(order?.source!=='99food'||r?.environment!=='production'||r?.provider_sandbox!==false||r?.is_test!==false||r?.test!==false)return null;
 return ['loja','marketplace','retirada'].includes(r.logistics)?r.logistics:'unknown';
}
export function allowOwnAssignment(order,delivery){
 const mode=native99FoodLogistics(order);
 return (mode===null||mode==='loja')&&delivery?.logistics_provider==='loja';
}
export function native99FoodBadge(order){
 const mode=native99FoodLogistics(order);
 if(mode==='marketplace')return {type:'partner',label:'Entrega via 99Food'};
 if(mode==='retirada')return {type:'pickup',label:'Retirada na loja'};
 if(mode==='unknown')return {type:'unknown',label:'Logística a confirmar'};
 return null;
}
