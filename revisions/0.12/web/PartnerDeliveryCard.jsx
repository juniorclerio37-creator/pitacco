import React from 'react';
import {Bike,CheckCircle,MapPin,RefreshCw,AlertTriangle,Truck,Clock} from 'lucide-react';
import {partnerDeliveryCard,partnerCancellationView} from './partner-delivery-card.mjs';
import './partner-delivery-card.css';
const symbols={courier_on_way:Bike,courier_arrived:MapPin,in_delivery:Truck,delivered:CheckCircle,reassigning:RefreshCw,attention:AlertTriangle,ready_for_requote:AlertTriangle,checking:Clock,searching:Clock};
export default function PartnerDeliveryCard({snapshot,onOpenTracking,onOpenPhoto,onManageCancellation}){
 const view=partnerDeliveryCard(snapshot),cancel=partnerCancellationView(snapshot);
 if(!view||!view.details)return null;
 const d=view.details,Symbol=symbols[snapshot.state]||Truck;
 const fields=[['Modal',d.vehicle],['Placa',d.plate],['Contato',d.phone],['Chegada à loja',d.pickupMinutes!=null?d.pickupMinutes+' min':null],['Previsão de entrega',d.deliveryMinutes!=null?d.deliveryMinutes+' min':null]].filter(([,value])=>value!=null);
 return <section className={'pdc pdc-'+view.tone} aria-label={'Entrega parceira: '+d.provider}>
  <header className="pdc-head"><Symbol size={18} aria-hidden="true"/><div><small>{d.provider}</small><strong>{view.label}</strong><span>{view.detail}</span></div></header>
  {view.progress&&<ol className="pdc-progress" aria-label="Etapas da entrega parceira">{view.progress.map(step=><li key={step.label} data-status={step.status} aria-current={step.status==='current'?'step':undefined}><span aria-hidden="true" className="pdc-step-dot"/><span>{step.label}<span className="pdc-sr-only">{step.status==='complete'?' — concluída':step.status==='current'?' — etapa atual':' — pendente'}</span></span></li>)}</ol>}
  {view.waitLabel&&<p className="pdc-overdue">{view.waitLabel}</p>}
  {view.recoveryNote&&<p className="pdc-recovery">{view.recoveryNote}</p>}
  {d.name&&<div className="pdc-driver"><strong>{d.name}</strong>{d.photoAvailable&&typeof onOpenPhoto==='function'&&<button type="button" className="secondary" onClick={e=>{e.stopPropagation();onOpenPhoto()}}>Ver foto</button>}</div>}
  {fields.length>0&&<dl className="pdc-fields">{fields.map(([label,value])=><div key={label}><dt>{label}</dt><dd>{value}</dd></div>)}</dl>}
  {d.pickupCode&&<div className="pdc-code"><span>Código de coleta</span><strong>{d.pickupCode}</strong></div>}
  {cancel?.message&&<p className="pdc-recovery" role="status">{cancel.message}</p>}
  {cancel?.canRequest&&typeof onManageCancellation==='function'&&<button type="button" className="secondary pdc-cancel" onClick={e=>{e.stopPropagation();onManageCancellation()}}>Cancelar solicitação de entregador</button>}
  {d.trackingAvailable&&typeof onOpenTracking==='function'&&<button type="button" className="secondary pdc-tracking" onClick={e=>{e.stopPropagation();onOpenTracking()}}>Acompanhar entrega</button>}
 </section>
}
