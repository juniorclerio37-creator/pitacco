import React,{useEffect,useState} from 'react';
import './marketplace-connections.css';
export default function Owner99FoodRequests({client,stores=[]}){
 const [rows,setRows]=useState(null),[error,setError]=useState(false);
 useEffect(()=>{let alive=true;async function load(){try{const {data,error}=await client.rpc('pitacco_owner_99food_requests_v2');if(alive){setError(!!error||!Array.isArray(data));setRows(!error&&Array.isArray(data)?data:null)}}catch{if(alive){setError(true);setRows(null)}}}load();const timer=setInterval(load,15000);return()=>{alive=false;clearInterval(timer)}},[client]);
 return <section className="mc-shell"><header className="mc-header"><div><h3>Solicitações comerciais 99Food</h3><p>Contas aguardando análise. A ativação depende da validação oficial.</p></div></header>{error?<p role="alert">Fila indisponível. Consulte a instalação do serviço administrativo.</p>:rows===null?<p role="status">Consultando solicitações…</p>:rows.length===0?<p>Nenhuma solicitação pendente.</p>:rows.map(r=><article className="mc-account" key={r.id}><strong>{stores.find(s=>s.id===r.store_id)?.name||r.store_id}</strong><p>Conta {r.slot} · Em análise</p><p>Shop ID: {r.external_shop_id}</p><button type="button" onClick={()=>navigator.clipboard?.writeText(r.external_shop_id).catch(()=>{})}>Copiar Shop ID</button></article>)}</section>
}
