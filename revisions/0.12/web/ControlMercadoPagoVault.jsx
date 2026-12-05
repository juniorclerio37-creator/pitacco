import React,{useEffect,useRef,useState} from 'react';
const fields=[['client_id','Client ID',false],['client_secret','Client Secret',true],['public_key','Public Key',false],['access_token','Access Token',true],['webhook_secret','Assinatura secreta do webhook',true]];
export default function ControlMercadoPagoVault({client,onChanged}){
 const [environment,setEnvironment]=useState('sandbox');
 return <section className="ih-webhook" aria-label="Credenciais da aplicação Mercado Pago"><h4>Aplicação Mercado Pago do Pitacco</h4>
 <p>Credenciais da plataforma, separadas da conta comercial de cada lojista. O cadastro não ativa pagamentos nem comprova homologação.</p>
 <label>Ambiente<select value={environment} onChange={e=>setEnvironment(e.target.value)}><option value="sandbox">Teste / homologação</option><option value="production">Produção</option></select></label>
 <VaultForm key={environment} client={client} environment={environment} onChanged={onChanged}/></section>;
}
function VaultForm({client,environment,onChanged}){
 const [status,setStatus]=useState(null),[notice,setNotice]=useState(''),[busy,setBusy]=useState(false),[confirmed,setConfirmed]=useState(false);
 const alive=useRef(false),running=useRef(false),form=useRef(null),sequence=useRef(0);
 async function refresh(){const id=++sequence.current;try{
  const r=await client.rpc('pitacco_mercado_pago_vault_status',{p_environment:environment});
  if(!alive.current||id!==sequence.current)return;
  if(r.error||r.data?.environment!==environment||typeof r.data.configured!=='boolean'||!Number.isSafeInteger(r.data.revision)){setStatus(null);setNotice('Cofre indisponível. Confirme o segundo fator e a instalação do servidor.');return}
  setStatus(r.data);
 }catch{if(alive.current&&id===sequence.current){setStatus(null);setNotice('Não foi possível consultar o cofre.')}}}
 useEffect(()=>{alive.current=true;void refresh();return()=>{alive.current=false;sequence.current++;form.current?.reset()}},[client,environment]);
 async function save(e){
  e.preventDefault();if(running.current||!confirmed||!status)return;
  const values=new FormData(e.currentTarget),credentials=Object.fromEntries(fields.map(([key])=>[key,String(values.get(key)||'').trim()]));
  e.currentTarget.reset();setConfirmed(false);running.current=true;setBusy(true);setNotice('');
  try{
   const r=await client.functions.invoke('integration-vault-pilot',{body:{action:'save_mercado_pago_platform',environment,expected_revision:status.revision,fields:credentials}});
   if(!alive.current)return;
   if(r.error||r.data?.configured!==true||r.data.token_authenticated!==true||r.data.environment!==environment||r.data.revision!==status.revision+1)throw Error('unconfirmed');
   setNotice('Access Token aceito pelo Mercado Pago e credenciais gravadas. OAuth, ambiente, assinatura do webhook e homologação ainda precisam ser validados. Pix disponível na consulta: '+(r.data.pix_available?'sim':'não')+'.');await refresh();onChanged?.();
  }catch{if(alive.current){setNotice('Gravação não confirmada. Atualize a situação antes de repetir.');await refresh()}}
  finally{for(const key of Object.keys(credentials))credentials[key]='';running.current=false;if(alive.current)setBusy(false)}
 }
 return <><p>{status?status.configured?'Credenciais protegidas · revisão '+status.revision:'Nenhuma credencial cadastrada.':'Disponibilidade do cofre não confirmada.'}</p>
 <button type="button" className="secondary" disabled={busy} onClick={()=>void refresh()}>Atualizar situação do cofre</button>
 {status&&<form ref={form} onSubmit={save} autoComplete="off">{fields.map(([key,label,secret])=><label key={key}>{label}<input name={key} type={secret?'password':'text'} required maxLength={1024} autoComplete={secret?'new-password':'off'} spellCheck={false} disabled={busy}/></label>)}
 <p>URL OAuth cadastrada: https://app.pitacco.com.br/oauth/mercado-pago/callback (endpoint ainda não validado).</p>
 <label><input type="checkbox" checked={confirmed} onChange={e=>setConfirmed(e.target.checked)} disabled={busy}/> Confirmo que as credenciais pertencem à aplicação Pitacco e ao ambiente selecionado.</label>
 <button type="submit" disabled={busy||!confirmed}>{busy?'Salvando…':'Testar Access Token e salvar no cofre'}</button></form>}
 {notice&&<p role="status">{notice}</p>}</>;
}
