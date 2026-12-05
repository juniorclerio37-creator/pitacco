import React,{useEffect,useRef,useState} from 'react';
import {CheckCircle,Copy,ExternalLink,Globe,ShieldCheck} from 'lucide-react';
import {onboardingFor,proposedWebhookUrl,validBootstrapReceipt} from './integrationOnboarding.mjs';
export default function ControlIntegrationOnboarding({provider,webhookOnly=false}){
 const config=onboardingFor(provider);
 const [environment,setEnvironment]=useState('sandbox'),[step,setStep]=useState(0),[result,setResult]=useState('idle'),[copied,setCopied]=useState(false);
 const pending=useRef(null);
 const url=proposedWebhookUrl(provider,environment);
 useEffect(()=>{setResult('idle');setCopied(false);if(webhookOnly&&url)void verify();return()=>{pending.current?.abort();pending.current=null}},[provider,environment,webhookOnly]);
 if(webhookOnly&&provider==='ifood')return <section className="ih-webhook" aria-label="Webhook de pedidos iFood"><h4><Globe size={17}/> Webhook Order/Events existente</h4><p>Endereço de produção utilizado pela integração na VPS. Consulte os registros de pedidos para verificar o recebimento. Não substitua a URL nem altere a assinatura durante a operação.</p><label>Webhook de produção<input readOnly value="https://api.pitacco.com.br/functions/v1/ifood-orders/production" onFocus={e=>e.currentTarget.select()}/></label><button type="button" className="secondary" onClick={async()=>{try{await navigator.clipboard.writeText('https://api.pitacco.com.br/functions/v1/ifood-orders/production');setCopied(true)}catch{setCopied(false)}}}><Copy size={15}/>{copied?'Copiado':'Copiar endereço'}</button><p>O endereço é exibido para consulta; o recebimento de eventos autenticados não foi testado nesta tela.</p></section>;
 if(!config||webhookOnly&&!config.webhook)return <p className="ih-info">Não há receptor de webhook específico confirmado para este serviço neste assistente. Use as ferramentas oficiais já configuradas, quando disponíveis.</p>;
 const current=config.steps[step]||config.steps[0];
 async function verify(){
  if(!url)return;
  pending.current?.abort();
  const ctl=new AbortController();pending.current=ctl;setResult('checking');setCopied(false);
  const timeout=setTimeout(()=>ctl.abort(),provider==='mercado-pago'?16000:8000);
  try{
   const response=await fetch(url,{method:'GET',cache:'no-store',credentials:'omit',redirect:'error',signal:ctl.signal});
   const receipt=response.ok&&response.headers.get('content-type')?.includes('application/json')?await response.json():null;
   const valid=validBootstrapReceipt(receipt,provider,environment);
   if(pending.current===ctl)setResult(valid?(receipt.accepts_events?'ready':'reachable'):'unavailable');
  }catch{if(pending.current===ctl)setResult('unavailable')}
  finally{clearTimeout(timeout);if(pending.current===ctl)pending.current=null}
 }
 async function copy(){
  if(!url||!['reachable','ready'].includes(result))return;
  try{await navigator.clipboard.writeText(url);setCopied(true)}catch{setCopied(false)}
 }
 return <section className="ih-onboarding" aria-label="Assistente de configuração">
  <header><h3>{webhookOnly?'Webhook do Pitacco':'Assistente de configuração'}</h3><p>{webhookOnly?'O endereço é gerado pelo Pitacco para o ambiente selecionado. Verifique o receptor antes de cadastrá-lo no fornecedor.':'Roteiro específico do fornecedor. A navegação não equivale à aprovação das etapas.'}</p></header>
  <div className="ih-wizard-environment"><label>Ambiente <select value={environment} onChange={e=>setEnvironment(e.target.value)}><option value="sandbox">Teste / homologação</option><option value="production">Produção</option></select></label></div>
  {!webhookOnly&&<><ol className="ih-steps">{config.steps.map((s,i)=><li key={i}><button type="button" aria-current={i===step?'step':undefined} onClick={()=>setStep(i)}><span>{i+1}</span>{s.title}</button></li>)}</ol>
  <div className="ih-wizard-step"><small>ETAPA {step+1} DE {config.steps.length} · {current.owner}</small><h4>{current.title}</h4><p>{current.description}</p></div></>}
  {config.webhook&&<article className="ih-webhook"><h4><Globe size={17}/> Endereço de webhook</h4><p>{config.webhookFirst?'Disponível para preparar antes das credenciais.':'Prepare o endereço conforme o roteiro do fornecedor.'} O teste verifica apenas o receptor HTTPS, não a homologação.</p>
   <label>Endereço previsto<input readOnly value={url}/></label>
   <div className="ih-detail-actions"><button type="button" className="secondary" disabled={result==='checking'} onClick={verify}>{result==='checking'?'Verificando…':'Verificar endereço'}</button><button type="button" className="secondary" disabled={!["reachable","ready"].includes(result)} onClick={copy}><Copy size={15}/>{copied?'Copiado':'Copiar endereço'}</button></div>
   {result==='ready'?<p role="status"><CheckCircle size={15}/> Receptor de teste apto a receber eventos assinados. A validação do fornecedor ainda está pendente.</p>:result==='reachable'?<p role="status"><CheckCircle size={15}/> Receptor HTTPS confirmado. Eventos ainda bloqueados até a configuração do verificador oficial. Não conclui a validação do portal.</p>:result==='unavailable'?<p role="status">Receptor não confirmado. Não use este endereço no cadastro até a publicação e a validação.</p>:<p role="status">Aguardando verificação de disponibilidade.</p>}
  </article>}
  {config.docs&&<a className="ih-doclink" href={config.docs} target="_blank" rel="noopener noreferrer">Abrir documentação oficial <ExternalLink size={14}/></a>}
  <p className="ih-info"><ShieldCheck size={16}/> Use somente o formulário protegido do fornecedor, quando disponível nesta página. As credenciais de teste e produção são independentes.</p>
  {!webhookOnly&&<div className="ih-detail-actions"><button type="button" className="secondary" disabled={!step} onClick={()=>setStep(s=>s-1)}>Voltar</button><button type="button" disabled={step===config.steps.length-1} onClick={()=>setStep(s=>s+1)}>Próxima orientação</button></div>}
 </section>
}
