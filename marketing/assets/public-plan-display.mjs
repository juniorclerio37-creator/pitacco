import {createClient} from '/assets/menu-supabase.mjs';
const client=createClient('https://mdevzehqcpcgxspwbiyz.supabase.co','sb_publishable_JLIp1y5II26GrztrKDNIyQ_ryETrCuj');
let version=0;
const brl=new Intl.NumberFormat('pt-BR',{style:'currency',currency:'BRL'});
async function refresh(){
 const request=++version;
 let fixed=null,flex=null;
 try{
  const {data,error}=await client.rpc('pitacco_public_plan_offer');
  if(error||!data?.terms_version)throw Error('Oferta indisponível');
  const f=data.plans?.find(p=>p.code==='complete'&&p.available!==false);
  const x=data.plans?.find(p=>p.code==='free'&&p.available!==false);
  if(Number.isInteger(f?.monthly_cents)&&f.monthly_cents>0&&Number.isInteger(f.trial_days)&&f.trial_days>=0)fixed=f;
  if(Number.isInteger(x?.commission_basis_points)&&x.commission_basis_points>=1&&x.commission_basis_points<=10000)flex=x;
 }catch{}
 if(request!==version)return;
 document.querySelectorAll('[data-fixed-price]').forEach(e=>e.textContent=fixed?brl.format(fixed.monthly_cents/100):'valor em consulta');
 document.querySelectorAll('[data-fixed-trial]').forEach(e=>e.textContent=fixed?(fixed.trial_days?fixed.trial_days+' dias de teste':'Sem período de teste'):'Período de teste em consulta');
 document.querySelectorAll('[data-flex-rate]').forEach(e=>e.textContent=flex?(flex.commission_basis_points/100).toLocaleString('pt-BR',{maximumFractionDigits:2})+'%':'taxa vigente');
}
window.addEventListener('focus',()=>void refresh());
void refresh();
