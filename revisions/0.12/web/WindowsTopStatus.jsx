import React,{useEffect,useState} from 'react';
import {Printer,Bell,Wifi,Store} from 'lucide-react';
import {invoke} from './printBridge.mjs';
import {topStatus} from './windowsTopStatus.mjs';
const initial={connection:null,print:null,alerts:null};
export default function WindowsTopStatus({client,storeId,hours,hoursFault}){
 const [snapshot,setSnapshot]=useState(initial);
 useEffect(()=>{let live=true,running=false;setSnapshot(initial);
  async function tick(){if(running)return;running=true;
   try{
    const [connection,auto,sectors,printers,jobs,watch]=await Promise.allSettled([
     client.rpc('pitacco_windows_connection',{p_store:storeId}),
     client.rpc('pitacco_auto_print_status',{p_store:storeId}),
     client.from('print_sectors').select('printer,enabled').eq('store_id',storeId),
     invoke('list_printers'),invoke('list_jobs'),invoke('windows_alert_health',{storeId})
    ]);
    const value=r=>r.status==='fulfilled'?r.value:null;
    const checked=r=>{const v=value(r);return v&&!v.error?v.data:null};
    if(live)setSnapshot({connection:checked(connection)?.status||'unknown',print:{enabled:checked(auto),sectors:checked(sectors),printers:value(printers),jobs:Array.isArray(value(jobs))?value(jobs).filter(j=>j.store_id===storeId):null},alerts:value(watch)});
   }finally{running=false}
  }
  void tick();const timer=setInterval(tick,15000);return()=>{live=false;clearInterval(timer)};
 },[client,storeId]);
 const items=topStatus({...snapshot,hours,hoursFault});
 return <div className="windows-top-status" role="group" aria-label="Estado operacional da loja">{items.map(([key,label,state,detail],i)=>{const Icon=[Wifi,Store,Printer,Bell][i];return <span key={key} className="windows-status-chip" data-state={state} title={detail}><Icon size={14} aria-hidden="true"/>{label}</span>})}</div>
}
