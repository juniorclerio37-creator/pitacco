import {partnerDeliveryRecovery} from './integration-delivery-recovery.mjs';
// Pure decision helper; backend must persist original search start and confirm all facts.
// Never directly dispatch, release a reservation or cancel the sale.
export function evaluateDeliveryWait({snapshot,policy,searchStartedAt,now=Date.now(),orderEligible,ownCourierAvailable,quotes=[]}={}){
 const base={action:'none',sound:false,overdue:false,allowNewDispatch:false};
 if(!policy||![5,10,15,20].includes(policy.max_wait_minutes)||!['manual','partner','own'].includes(policy.fallback_mode)||!Number.isFinite(searchStartedAt)||!Number.isFinite(now)||searchStartedAt>now||orderEligible!==true)return base;
 const recovery=partnerDeliveryRecovery(snapshot);
 const elapsed=now-searchStartedAt,overdue=elapsed>=policy.max_wait_minutes*60000;
 const warning=elapsed>=300000;
 if(recovery.priority==='urgent')return {...base,action:'urgent_review',sound:policy.sound_enabled===true,overdue,reason:recovery.reason};
 if(['courier_on_way','courier_arrived','in_delivery','delivered'].includes(recovery.state))return base;
 const common={...base,overdue,sound:warning&&policy.sound_enabled===true};
 if(!overdue)return {...common,action:warning?'warn_wait':'none'};
 if(!recovery.allowNewDispatch)return {...common,action:'await_verified_closure'};
 if(policy.fallback_mode==='manual')return {...common,action:'manual_review',allowNewDispatch:true};
 if(policy.fallback_mode==='own')return {...common,action:ownCourierAvailable===true?'propose_own':'manual_review',allowNewDispatch:true};
 const validFee=Number.isSafeInteger(policy.max_fee_cents)&&policy.max_fee_cents>0;
 const eligible=validFee&&Array.isArray(quotes)?quotes.filter(q=>q&&q.provider!==snapshot.provider&&q.authorized===true&&q.bindingVerified===true&&q.currency==='BRL'&&q.environment===snapshot.environment&&Number.isSafeInteger(q.feeCents)&&q.feeCents>=0&&q.feeCents<=policy.max_fee_cents&&Number.isFinite(q.expiresAt)&&q.expiresAt>now):[];
 return {...common,action:eligible.length?'propose_partner':'manual_review',allowNewDispatch:true,...(eligible.length?{quote:eligible.slice().sort((a,b)=>a.feeCents-b.feeCents)[0]}:{})};
}
