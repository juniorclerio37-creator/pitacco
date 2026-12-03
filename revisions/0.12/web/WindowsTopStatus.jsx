import React,{useEffect,useState} from 'react';
import {Printer,Bell,Wifi,Store} from 'lucide-react';
import {invoke} from './printBridge.mjs';
import {topStatus} from './windowsTopStatus.mjs';
import {QUEUE_HEALTH_EVENT,currentQueueHealth} from './windowsQueueHealth.mjs';
const initial={connection:null,print:null,alerts:null};
export default function WindowsTopStatus({client,storeId,hours,hoursFault}){
 const [snapshot,setSnapshot]=useState(initial),[queue,setQueue]=useState(null),[now,setNow]=useState(Date.now());
 useEffect(()=>{setQueue(null);const receive=e=>{if(e.detail?.storeId===storeId){setQueue(e.detail);setNow(Date.now())}};window.addEventListener(QUEUE_HEALTH_EVENT,receive);const timer=setInterval(()=>setNow(Date.now()),2000);return()=>{window.removeEventListener(QUEUE_HEALTH_EVENT,receive);clearInterval(timer)}},[storeId]);
 useEffect(()=>{let live=true,running=false;setSnapshot(initial);
  async function tick(){if(running)return;running=true;
   try{
    const [connection,auto,sectors,printers,watch]=await Promise.allSettled([
     client.rpc('pitacco_windows_connection',{p_store:storeId}),
     client.rpc('pitacco_auto_print_status',{p_store:storeId}),
     client.from('print_sectors').select('printer,enabled').eq('store_id',storeId),
     invoke('list_printers'),invoke('windows_alert_health',{storeId})
    ]);
    const value=r=>r.status==='fulfilled'?r.value:null;
    const checked=r=>{const v=value(r);return v&&!v.error?v.data:null};
    if(live)setSnapshot({connection:checked(connection)?.status||'unknown',print:{enabled:checked(auto),sectors:checked(sectors),printers:value(printers)},alerts:value(watch)});
   }finally{running=false}
  }
  void tick();const timer=setInterval(tick,15000);return()=>{live=false;clearInterval(timer)};
 },[client,storeId]);
 const items=topStatus({...snapshot,print:snapshot.print?{...snapshot.print,queue:currentQueueHealth(queue,storeId,now)}:null,hours,hoursFault});
 return <div className="windows-top-status" role="group" aria-label="Estado operacional da loja">{items.map(([key,label,state,detail],i)=>{const Icon=[Wifi,Store,Printer,Bell][i];return <span key={key} className="windows-status-chip" data-state={state} title={detail}><Icon size={14} aria-hidden="true"/>{label}</span>})}</div>
}
