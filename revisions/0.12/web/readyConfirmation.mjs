import {receiptItems} from './receiptItems.mjs';
export function readyItems(order){
 return receiptItems(order?.receipt).map(item=>{
  const n=Number(item.quantity);
  return {name:item.name,quantity:Number.isFinite(n)&&n>0?n:null};
 });
}
export function readyCount(items){
 if(!items.length||items.some(i=>i.quantity===null))return null;
 return items.reduce((sum,i)=>sum+i.quantity,0);
}
export function readyFingerprint(order){
 return JSON.stringify(order?.receipt?.items??null);
}
