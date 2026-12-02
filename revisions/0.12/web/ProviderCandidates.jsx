import React,{useEffect,useRef,useState} from 'react';
import {BellRing,ShoppingBag,CreditCard,Wallet,ShieldCheck,ChevronRight,KeyRound,RefreshCw,LockKeyhole} from 'lucide-react';
import FirebaseSettings from './FirebaseSettings.jsx';
const cards=[
 {id:'firebase',name:'Firebase',description:'Notificações Android',icon:BellRing,tone:'amber',environments:[]},
 {id:'ifood',name:'iFood',description:'Pedidos e marketplaces',icon:ShoppingBag,tone:'red',environments:['ifood_production','ifood_test']},
 {id:'99food',name:'99Food',description:'Pedidos e marketplaces',icon:ShoppingBag,tone:'amber',environments:['99food_production','99food_sandbox']},
 {id:'asaas',name:'Asaas',description:'Cobranças do Pitacco',icon:Wallet,tone:'blue',environments:['asaas_production','asaas_sandbox']},
 {id:'pagbank',name:'PagBank',description:'Pagamentos dos lojistas',icon:CreditCard,tone:'green',environments:['pagbank_production','pagbank_sandbox']},
 {id:'mercadopago',name:'Mercado Pago',description:'Pagamentos dos lojistas',icon:CreditCard,tone:'cyan',environments:['mercadopago_production','mercadopago_test']}
];
const providers=[['asaas_production','Asaas — produção'],['asaas_sandbox','Asaas — sandbox'],['ifood_production','iFood — produção'],['ifood_test','iFood — teste'],['pagbank_production','PagBank — produção'],['pagbank_sandbox','PagBank — sandbox'],['mercadopago_production','Mercado Pago — produção'],['mercadopago_test','Mercado Pago — teste'],['99food_production','99Food — produção'],['99food_sandbox','99Food — sandbox']];
export default function ProviderCandidates({client,access}){
 const [provider,setProvider]=useState(providers[0][0]),[rows,setRows]=useState([]),[busy,setBusy]=useState(false),[message,setMessage]=useState(''),[error,setError]=useState('');
 const form=useRef(null),allowed=access?.owner===true&&access?.aal==='aal2';
 const [rotation,setRotation]=useState(null),[firebaseStatus,setFirebaseStatus]=useState(null),[loaded,setLoaded]=useState(false);
 const selected=cards.find(c=>c.id==='firebase'?provider==='firebase':c.environments.includes(provider))||cards[3];
 const firebase=selected.id==='firebase';
 const configured=rows.find(r=>r.provider===provider)?.configured===true;
 const ActiveIcon=selected.icon;
 const selectProvider=id=>{if(busy)return;setProvider(id);form.current?.reset();setMessage('');setError('')};
 const asaas=provider.startsWith('asaas_'),pagbank=provider.startsWith('pagbank_'),mp=provider.startsWith('mercadopago_'),food99=provider.startsWith('99food_');
 const testAvailable=!food99&&provider!=='pagbank_production';
 async function refresh(){const r=await client.rpc('pitacco_provider_candidate_status');if(r.error)throw Error('Configuração indisponível');setRows(r.data||[]);setLoaded(true);const [q,f]=await Promise.all([client.rpc('pitacco_asaas_rotation_status'),client.rpc('pitacco_firebase_settings_status')]);if(!q.error)setRotation(q.data);if(!f.error)setFirebaseStatus(f.data)}
 useEffect(()=>{setLoaded(false);setRows([]);setRotation(null);setFirebaseStatus(null);if(allowed)refresh().catch(e=>setError(e.message))},[allowed,client]);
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
 async function checkCoverage(){if(!allowed||busy)return;setBusy(true);setError('');setMessage('');
 try{const r=await client.functions.invoke('pitacco-provider-candidate-test',{body:{provider,action:'coverage'}});
 if(r.error)throw Error('Não foi possível verificar os vínculos. Confira a configuração atual e a credencial candidata.');
 const d=r.data;
 setMessage('Autenticação: '+(d.authenticated?'confirmada':'não confirmada')+'. Lojas confirmadas: '+d.confirmed+'/'+d.total+'. Aplicação: '+(d.same_application?'mesma':'diferente')+'. Segredo de assinatura: '+(d.signing_secret_unchanged?'inalterado':'alterado')+'. '+(d.total===0?'Nenhum vínculo central ativo neste ambiente. ':'')+'Nenhuma credencial foi ativada.');
 }catch(e){setError(e.message)}finally{setBusy(false)}}
 async function rotate(action){if(!allowed||busy)return;if(!window.confirm(action==='activate'?'Ativar a nova chave somente se for da mesma carteira e mantiver o token do webhook? Mantenha a chave anterior válida.':'Restaurar a chave anterior, se ainda estiver válida?'))return;setBusy(true);setError('');setMessage('');
 try{const r=await client.functions.invoke('pitacco-provider-candidate-test',{body:{provider:'asaas_production',action}});if(r.error||r.data?.active!==true)throw Error('Rotação não concluída. Verifique a liberação do ambiente, a carteira, a credencial anterior e o webhook.');setMessage('Credencial atualizada no cofre. Confira as cobranças e os webhooks.');await refresh();}catch(e){setError(e.message)}finally{setBusy(false)}}
 if(!access?.owner)return null;
 return <section className="cc-integrations" aria-label="Central de integrações">
 <header className="cc-int-hero"><div><span className="cc-kicker">Pitacco Control Center / Tecnologia</span><h2>Central de integrações</h2><p>Gerencie credenciais, conexões e ambientes em um só lugar.</p></div><div className="cc-int-security"><ShieldCheck size={19}/><span><strong>Cofre seguro</strong><small>Credenciais protegidas · acesso com 2FA</small></span></div></header>
 {!allowed?<div className="cc-int-locked" role="status"><LockKeyhole size={24}/><div><strong>Confirme sua autenticação em dois fatores</strong><p>Abra a área de segurança da sua conta para liberar o gerenciamento.</p></div></div>:<>
 <div className="cc-int-toolbar"><span className="cc-kicker">Integrações disponíveis</span><button type="button" className="secondary cc-int-refresh" disabled={busy} onClick={()=>{setBusy(true);refresh().catch(e=>setError(e.message)).finally(()=>setBusy(false))}}><RefreshCw size={15}/> Atualizar</button></div>
 <div className="cc-int-grid">{cards.map(card=>{
 const Icon=card.icon;
 const count=card.environments.filter(id=>rows.some(r=>r.provider===id&&r.configured)).length;
 const status=card.id==='firebase'?(firebaseStatus?.managed?(firebaseStatus.enabled?'Configurado no painel':'Desativado'):'Sem confirmação no painel'):!loaded?'Consultando…':count?'Credencial salva · '+count+'/'+card.environments.length:card.id==='99food'?'Aguardando homologação':'Não configurado no painel';
 return <button key={card.id} type="button" className={'cc-int-tile'+(selected.id===card.id?' is-selected':'')} aria-pressed={selected.id===card.id} disabled={busy} onClick={()=>selectProvider(card.id==='firebase'?'firebase':card.environments[0])}>
 <span className={'cc-int-symbol tone-'+card.tone}><Icon size={23}/></span><span className="cc-int-tile-text"><strong>{card.name}</strong><small>{card.description}</small></span><ChevronRight className="cc-int-chevron" size={17}/><span className="cc-int-status">{status}</span></button>
 })}</div>
 <section className="cc-int-detail" aria-label={'Configuração de '+selected.name}>
 <div className="cc-int-detail-head"><div className={'cc-int-symbol tone-'+selected.tone}><ActiveIcon size={23}/></div><div><h3>{selected.name}</h3><p>{selected.description}</p></div>{!firebase&&<span className="cc-int-status">{configured?'Credencial de preparação salva':loaded?'Aguardando credencial':'Consultando…'}</span>}</div>
 {firebase?<FirebaseSettings client={client} access={access} onStatus={setFirebaseStatus} onBusy={setBusy}/>:<>
 <div className="cc-int-env" role="group" aria-label="Ambiente">{selected.environments.map(id=><button type="button" key={id} className="secondary" aria-pressed={provider===id} disabled={busy} onClick={()=>selectProvider(id)}>{id.endsWith('_production')?'Produção':id.endsWith('_sandbox')?'Sandbox':'Teste'}</button>)}</div>
 <div className="cc-int-note"><KeyRound size={18}/><p>Salve uma nova credencial para teste. Os segredos não são exibidos após o envio; a configuração em operação não será substituída automaticamente.</p></div>
 <form ref={form} key={provider} onSubmit={save} autoComplete="off">
 <div className="cc-int-fields">
 {asaas?<><label>API Key<input name="api_key" type="password" required maxLength={4096} autoComplete="new-password" disabled={busy} placeholder="Insira a chave da API"/></label><label>Token do webhook<input name="webhook_token" type="password" required maxLength={255} autoComplete="new-password" disabled={busy} placeholder="Insira o token"/></label></>:food99?<label className="cc-int-full">Credenciais oficiais da aplicação 99Food<input name="credential_package" type="password" minLength={8} maxLength={6000} required autoComplete="new-password" disabled={busy}/><small>Fornecidas pela 99Food durante a homologação.</small></label>:<><label>Client ID<input name="client_id" required maxLength={200} disabled={busy} placeholder="Identificador da aplicação"/></label><label>Client Secret<input name="client_secret" type="password" required maxLength={2048} autoComplete="new-password" disabled={busy} placeholder="Insira a chave secreta"/></label>{pagbank&&<label>Token da aplicação<input name="api_token" type="password" required maxLength={4096} autoComplete="new-password" disabled={busy}/></label>}{mp&&<><label>Public Key<input name="public_key" required maxLength={512} disabled={busy}/></label><label>Access Token<input name="access_token" type="password" required maxLength={4096} autoComplete="new-password" disabled={busy}/></label><label>Chave secreta do webhook (opcional)<input name="webhook_secret" type="password" maxLength={1024} autoComplete="new-password" disabled={busy}/></label></>}</>}
 </div><div className="cc-int-actions"><button disabled={busy||!loaded} type="submit">Salvar para teste</button><button className="secondary" disabled={busy||!testAvailable||!configured} type="button" onClick={test}>Testar conexão</button></div></form>
 {provider.startsWith('ifood_')&&<div className="cc-int-extra"><h4>Vínculos das lojas</h4><p>Verifique as autorizações dos estabelecimentos sem alterar pedidos. A rotação depende da validação dos webhooks.</p><button type="button" className="secondary" disabled={busy||!configured} onClick={checkCoverage}>Verificar vínculos das lojas</button></div>}
 {!testAvailable&&<div className="cc-int-extra"><h4>Homologação pendente</h4><p>{food99?'Teste automático aguarda documentação e acesso oficial da 99Food.':'Teste de produção do PagBank aguarda validação do ambiente oficial.'}</p></div>}
 {provider==='asaas_production'?<div className="cc-int-extra"><h4>Rotação da chave de produção</h4><p>{rotation?.managed?'Gerenciada pelo painel.':'Configuração anterior do servidor.'} Exige liberação da infraestrutura, mesma carteira e mesmo token de webhook.</p><div className="cc-int-actions"><button type="button" className="secondary" disabled={busy||!rotation||!configured} onClick={()=>rotate('activate')}>Ativar chave da mesma conta</button><button type="button" className="secondary" disabled={busy||!rotation?.rollback_available} onClick={()=>rotate('rollback')}>Restaurar chave anterior</button></div></div>:<p className="cc-int-footnote">Ativação operacional ainda não disponível nesta versão.</p>}
 </>}
 {message&&<p className="cc-int-feedback" role="status">{message}</p>}{error&&<p className="cc-int-feedback is-error" role="alert">{error}</p>}
 </section>
 </>}
 </section>;
}
