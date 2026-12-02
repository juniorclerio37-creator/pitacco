import React,{useEffect,useRef,useState} from 'react';
const providers=[['asaas_production','Asaas — produção'],['asaas_sandbox','Asaas — sandbox'],['ifood_production','iFood — produção'],['ifood_test','iFood — teste'],['pagbank_production','PagBank — produção'],['pagbank_sandbox','PagBank — sandbox'],['mercadopago_production','Mercado Pago — produção'],['mercadopago_test','Mercado Pago — teste'],['99food_production','99Food — produção'],['99food_sandbox','99Food — sandbox']];
export default function ProviderCandidates({client,access}){
 const [provider,setProvider]=useState(providers[0][0]),[rows,setRows]=useState([]),[busy,setBusy]=useState(false),[message,setMessage]=useState(''),[error,setError]=useState('');
 const form=useRef(null),allowed=access?.owner===true&&access?.aal==='aal2';
 const asaas=provider.startsWith('asaas_'),pagbank=provider.startsWith('pagbank_'),mp=provider.startsWith('mercadopago_'),food99=provider.startsWith('99food_');
 const testAvailable=!food99&&provider!=='pagbank_production';
 async function refresh(){const r=await client.rpc('pitacco_provider_candidate_status');if(r.error)throw Error('Configuração indisponível');setRows(r.data||[])}
 useEffect(()=>{if(allowed)refresh().catch(e=>setError(e.message))},[allowed,client]);
 async function save(e){e.preventDefault();if(!allowed||busy)return;setBusy(true);setMessage('');setError('');
 try{const fields=Object.fromEntries(new FormData(form.current));const r=await client.rpc('pitacco_provider_candidate_save',{p_provider:provider,p_credentials:fields});
 if(r.error)throw Error('Credencial não salva. Confira os campos e sua sessão.');
 setMessage('Credencial armazenada para teste. A integração em uso não foi alterada.');await refresh();}
 catch(err){setError(err.message)}finally{form.current?.reset();setBusy(false)}}
 async function test(){if(!allowed||busy)return;setBusy(true);setMessage('');setError('');
 try{const r=await client.functions.invoke('pitacco-provider-candidate-test',{body:{provider}});
 if(r.error)throw Error('Teste indisponível.');
 setMessage(r.data?.authenticated?(pagbank?'Token e consulta da aplicação confirmados. Client Secret e vínculo do vendedor ainda não validados.':mp?'Access Token aceito na consulta de meios de pagamento. OAuth, Public Key, ambiente e webhook ainda não validados.':'Autenticação confirmada pelo provedor. Webhook, permissões e ativação ainda precisam de validação.'):'Provedor não confirmou a autenticação.');}
 catch(err){setError(err.message)}finally{setBusy(false)}}
 if(!access?.owner)return null;
 return <section className="cc-card"><h3>Credenciais gerais — pagamentos e marketplaces</h3><p>Cadastre e teste uma nova credencial sem substituir a integração ativa. Segredos não serão exibidos depois de salvos.</p>{!allowed?<p>Confirme a autenticação em dois fatores.</p>:<>
 <label>Integração<select value={provider} disabled={busy} onChange={e=>{setProvider(e.target.value);form.current?.reset();setError('');setMessage('')}}>{providers.map(([id,label])=><option key={id} value={id}>{label}</option>)}</select></label>
 <p>{rows.find(r=>r.provider===provider)?.configured?'Credencial de preparação salva':'Nenhuma credencial de preparação'}</p>
 <form ref={form} key={provider} onSubmit={save} autoComplete="off">
 {asaas?<><label>API Key<input name="api_key" type="password" required maxLength={4096} autoComplete="new-password"/></label><label>Token de webhook<input name="webhook_token" type="password" required maxLength={255} autoComplete="new-password"/></label></>:food99?<><p>Armazene apenas as credenciais oficiais da sua aplicação 99Food. A estrutura da API e a autenticação serão definidas na homologação.</p><label>Credenciais fornecidas pela 99Food<input name="credential_package" type="password" minLength={8} maxLength={6000} required autoComplete="new-password"/></label></>:<><label>Client ID<input name="client_id" required maxLength={200}/></label><label>Client Secret<input name="client_secret" type="password" required maxLength={2048} autoComplete="new-password"/></label>{pagbank&&<label>Token da aplicação<input name="api_token" type="password" required maxLength={4096} autoComplete="new-password"/></label>}{mp&&<><label>Public Key<input name="public_key" required maxLength={512}/></label><label>Access Token<input name="access_token" type="password" required maxLength={4096} autoComplete="new-password"/></label><label>Chave secreta do webhook (opcional)<input name="webhook_secret" type="password" maxLength={1024} autoComplete="new-password"/></label></>}</>}
 <div className="cc-actions"><button disabled={busy} type="submit">Salvar para teste</button><button disabled={busy||!testAvailable||!rows.find(r=>r.provider===provider)?.configured} type="button" onClick={test}>Testar conexão</button></div></form>
 {!testAvailable&&<p>{food99?'Teste automático aguarda documentação e acesso oficial da 99Food.':'Teste de produção do PagBank aguarda validação do ambiente oficial.'}</p>}<p>A ativação operacional ainda não está disponível nesta versão.</p></>}{message&&<p role="status">{message}</p>}{error&&<p role="alert">{error}</p>}</section>
}
