// Advance only when a new selection fills a group. Never on deselection,
// initial render, a full group replacement, or the last group.
export function reachesOptionMaximum(before,after,max){
 const limit=Number(max);
 return Number.isInteger(limit)&&limit>0&&Number.isInteger(before)&&Number.isInteger(after)&&before>=0&&before<limit&&after===limit;
}
export function advanceOptionGroup(input,before,after,max){
 if(!reachesOptionMaximum(before,after,max))return false;
 const field=input?.closest?.('fieldset[data-option-step]');
 const root=field?.closest?.('[data-option-flow]');
 if(!field||!root)return false;
 const fields=[...root.querySelectorAll('fieldset[data-option-step]')].filter(el=>el.querySelector('input:not([type="hidden"])'));
 const index=fields.indexOf(field);
 const next=index>=0?fields[index+1]:null;
 if(!next)return false;
 // DOM is already laid out for ordinary groups; rAF also supports conditional
 // groups. Do not move keyboard focus or submit the order.
 requestAnimationFrame(()=>{
  if(!field.isConnected||!next.isConnected||!root.contains(next))return;
  const reduced=globalThis.matchMedia?.('(prefers-reduced-motion: reduce)')?.matches===true;
  // Find the nearest scrollable parent to avoid moving the page behind a modal.
  let scroller=next.parentElement;
  while(scroller&&scroller!==document.body){
   const overflow=getComputedStyle(scroller).overflowY;
   if(/auto|scroll|overlay/.test(overflow)&&scroller.scrollHeight>scroller.clientHeight+1)break;
   scroller=scroller.parentElement;
  }
  if(scroller&&scroller!==document.body){
   const target=scroller.scrollTop+next.getBoundingClientRect().top-scroller.getBoundingClientRect().top-12;
   const top=Math.max(0,Math.min(target,scroller.scrollHeight-scroller.clientHeight));
   if(Math.abs(top-scroller.scrollTop)>1)scroller.scrollTo({top,behavior:reduced?'instant':'smooth'});
  }else next.scrollIntoView({block:'start',behavior:reduced?'instant':'smooth'});
 });
 return true;
}
