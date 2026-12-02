import React,{useEffect,useState,useRef} from 'react';
export default function FirebaseSettings({client,access,onStatus,onBusy}){
 const [status,setStatus]=useState(null),[busy,setBusy]=useState(false),[message,setMessage]=useState(''),[error,setError]=useState('');
 const input=useRef(null);
 const allowed=access?.owner===true&&access?.aal==='aal2';
 useEffect(()=>{let live=true;if(allowed)client.rpc('pitacco_firebase_settings_status').then(r=>{if(!live)return;if(r.error)setError('Configuração indisponível.');else {setStatus(r.data);onStatus?.(r.data);}});return()=>{live=false}},[client,allowed]);
 async function save(disable=false){
  if(!allowed||busy)return;
  if(disable&&!window.confirm('Desativar o envio Firebase? As notificações pendentes serão preservadas para quando reativar.'))return;
  setBusy(true);onBusy?.(true);setError('');setMessage('');
  try{
   let account=null;
   if(!disable){
    const file=input.current?.files?.[0];
    if(!file||file.size>24000)throw Error('Selecione o JSON da conta de serviço Firebase (até 24 KB).');
    try{account=JSON.parse(await file.text());}catch{throw Error('Arquivo JSON inválido.');}
    if(account?.type!=='service_account'||typeof account.private_key!=='string')throw Error('Use o JSON oficial da conta de serviço.');
    if(!window.confirm('Salvar a configuração do projeto '+String(account.project_id||'')+'? Valide a conexão e os dispositivos antes de iniciar os envios.'))return;
   }
   const r=await client.rpc('pitacco_firebase_settings_save',{p_account:account,p_disable:disable});
   if(r.error)throw Error('Não foi possível salvar a configuração. Verifique o arquivo e sua sessão.');
   setStatus(r.data);onStatus?.(r.data);setMessage(disable?'Firebase desativado no Pitacco.':'Configuração salva. A validação OAuth e o envio real ainda precisam ser confirmados.');
  }catch(e){setError(e.message||'Falha na configuração.');}finally{if(input.current)input.current.value='';setBusy(false);onBusy?.(false);}
 }
 if(!access?.owner)return null;
 return <section className="cc-int-firebase"><div className="cc-int-note"><p>Configure a conta de serviço diretamente neste painel. A chave privada é armazenada no cofre do servidor e não é retornada ao navegador após o envio.</p></div>
 {!allowed?<p>Confirme o segundo fator em Minha segurança para configurar o Firebase.</p>:<>
 <p>{status?.managed?(status.enabled?'Configurado pelo painel · conexão não confirmada':'Desativado pelo painel'):'Ainda sem configuração pelo painel (pode existir configuração legada no servidor).'}</p>
 {status?.project_id&&<p>Projeto: {status.project_id}</p>}
 <label className="cc-int-file">Arquivo JSON da conta de serviço<small>Arquivo oficial do Firebase · até 24 KB</small><input ref={input} type="file" accept=".json,application/json" disabled={busy}/></label>
 <div className="cc-int-actions"><button type="button" disabled={busy||!status} onClick={()=>save(false)}>Salvar ou substituir credencial</button><button type="button" className="secondary" disabled={busy||!status} onClick={()=>save(true)}>Desativar Firebase</button></div>
 <p>Utilize o mesmo projeto Firebase do aplicativo Android instalado. Mudar o projeto exige revisar a configuração nativa e os registros dos dispositivos.</p>
 </>}
 {error&&<p role="alert">{error}</p>}{message&&<p role="status">{message}</p>}</section>;
}
