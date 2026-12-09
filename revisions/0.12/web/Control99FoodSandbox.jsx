import React,{useEffect,useRef,useState} from 'react';
// UI only. All authorization, enrollment and encryption belong to the server.
const valid=s=>s?.environment==='sandbox'&&typeof s.store_id==='string'&&typeof s.app_id==='string'&&typeof s.shop_id==='string'&&typeof s.app_shop_id==='string'&&typeof s.configured==='boolean'&&Number.isSafeInteger(s.revision)&&s.revision>=0&&typeof s.receiver_enabled==='boolean';
const same=(a,b)=>valid(a)&&valid(b)&&['store_id','app_id','shop_id','app_shop_id','revision','configured','receiver_enabled'].every(k=>a[k]===b[k]);
export default function Control99FoodSandbox({client,onChanged}){
 const [status,setStatus]=useState(null),[ready,setReady]=useState(false),[busy,setBusy]=useState(false),[note,setNote]=useState(''),[confirmed,setConfirmed]=useState(false);
 const live=useRef(false),sequence=useRef(0),running=useRef(false),form=useRef(null);
 // Report only predefined diagnostics. Never render response bodies, tokens or secrets.
 async function invoke(body){
  const r=await client.functions.invoke('integration-99food-sandbox-admin',{body});
  if(r.error){
   const response=r.error.context;
   const http=Number.isInteger(response?.status)&&response.status>=100&&response.status<=599?response.status:null;
   const allowed=new Set(['forbidden','session_required','not_configured','owner_context_unconfirmed','vault_unavailable','invalid_request','operation_not_confirmed','UNAUTHORIZED_NO_AUTH_HEADER','UNAUTHORIZED_INVALID_JWT','BOOT_ERROR','WORKER_ERROR']);
   let code='';if(http&&typeof response.clone==='function'){try{const data=await response.clone().json();for(const value of [data?.error,data?.code])if(typeof value==='string'&&allowed.has(value)){code=value;break;}}catch{}}
   const category=['FunctionsFetchError','FunctionsRelayError','FunctionsHttpError'].includes(r.error.name)?r.error.name:'falha de comunicação';
   throw Error(http?'HTTP '+http+(code?' · '+code:'') : category);
  }
  if(!valid(r.data))throw Error('resposta incompatível');
  return r.data;
 }
 async function refresh(){
  const seq=++sequence.current;setReady(false);setConfirmed(false);form.current?.reset();
  try{const r=await client.rpc('pitacco_99food_sandbox_status');if(r.error||!valid(r.data))throw Error('status_unavailable');
   if(!live.current||seq!==sequence.current)return;setStatus(r.data);
   try{const s=await invoke({action:'status'});if(!live.current||seq!==sequence.current)return;if(!same(r.data,s))throw Error('inconsistent');setStatus(s);setReady(true);}
   catch(error){if(live.current&&seq===sequence.current){const value=error?.message||'';const safe=/^(HTTP [1-5][0-9]{2}( · (forbidden|session_required|not_configured|owner_context_unconfirmed|vault_unavailable|invalid_request|operation_not_confirmed|UNAUTHORIZED_NO_AUTH_HEADER|UNAUTHORIZED_INVALID_JWT|BOOT_ERROR|WORKER_ERROR))?|FunctionsFetchError|FunctionsRelayError|FunctionsHttpError|falha de comunicação|resposta incompatível|inconsistent)$/.test(value)?value:'falha de comunicação';setNote('Banco consultado. Servidor seguro de credenciais ainda não confirmado. Diagnóstico: '+safe+'.');}}
  }catch{if(live.current&&seq===sequence.current){setStatus(null);setNote('Consulta indisponível. Verifique a sessão administrativa e a configuração do servidor.');}}
 }
 useEffect(()=>{live.current=true;void refresh();return()=>{live.current=false;sequence.current++;form.current?.reset()}},[client]);
 async function run(action,e){
  e?.preventDefault();if(running.current||!ready||!status||(action==='save'&&!confirmed)||(action==='test'&&(!status.configured||status.probe_available!==true)))return;
  const body={action,expected_revision:status.revision};if(action==='save'){body.app_secret=String(new FormData(e.currentTarget).get('app_secret')||'');e.currentTarget.reset();setConfirmed(false);}
  running.current=true;setBusy(true);setNote('');
  try{
   const r=await client.functions.invoke('integration-99food-sandbox-admin',{body});
   if(!live.current)return;
   const d=r.data;if(r.error||d?.environment!=='sandbox'||d.store_id!==status.store_id||d.app_id!==status.app_id||d.shop_id!==status.shop_id||d.app_shop_id!==status.app_shop_id)throw Error('unconfirmed');
   if(action==='save'&&d.configured===true&&d.revision===status.revision+1&&d.receiver_enabled===false)setNote('Credencial armazenada. Autenticação e webhook ainda não confirmados.');
   else if(action==='test'&&d.authenticated===true&&d.revision===status.revision)setNote('Autenticação confirmada neste teste. Homologação pendente.');
   else throw Error('unconfirmed');
   await refresh();onChanged?.();
  }catch{if(live.current){setNote('Operação não confirmada. Consulte a situação antes de tentar novamente.');await refresh();}}
  finally{if(action==='save')body.app_secret='';running.current=false;if(live.current)setBusy(false);}
 }
 return <section className="ih-webhook" aria-label="99Food — ambiente de teste">
  <h4>Credenciais de homologação</h4><p>Configuração administrativa exclusiva do ambiente de teste.</p>
  {status&&<><label>ID do aplicativo<input readOnly value={status.app_id}/></label><label>ID da loja<input readOnly value={status.shop_id}/></label><label>Identificador da loja no sistema<input readOnly value={status.app_shop_id}/></label><p>{status.configured?'Credencial cadastrada · revisão '+status.revision:'Credencial não cadastrada'} · {status.receiver_enabled?'Receptor habilitado':'Receptor bloqueado'}</p></>}
  {ready&&status&&<><form ref={form} autoComplete="off" onSubmit={e=>run('save',e)}>
   <label>Chave secreta<input required name="app_secret" type="password" autoComplete="new-password" maxLength={2048} disabled={busy}/></label>
   <label><input type="checkbox" checked={confirmed} disabled={busy} onChange={e=>setConfirmed(e.target.checked)}/> Confirmo que a credencial pertence ao ambiente de teste.</label>
   <button type="submit" disabled={busy||!confirmed}>Salvar credencial</button>
  </form><button className="secondary" type="button" disabled={busy||!status.configured||status.probe_available!==true} onClick={()=>run('test')}>Testar conexão</button></>}
  {!ready&&<p>Cadastro bloqueado até confirmar o servidor seguro. Nenhuma credencial deve ser enviada por outro canal.</p>}
  <button className="secondary" type="button" disabled={busy} onClick={()=>{setNote('');void refresh()}}>Atualizar situação</button>
  {note&&<p role="status">{note}</p>}
 </section>;
}
