import React,{useEffect,useState} from 'react';
import {Rocket,Store,Printer,Bike,Plug,Wallet,Search,ChevronRight,ArrowLeft,Headphones,MessageSquare,Ticket,BookOpen,ThumbsUp,ThumbsDown,ExternalLink} from 'lucide-react';
import SupportCenter from './SupportCenter.jsx';
import {helpCategories,helpArticles,recommendedIds,searchHelp} from './helpArticles.mjs';

import './help-center.css';
const icons={Rocket,Store,Printer,Bike,Plug,Wallet};
const states={open:'Aberto',in_progress:'Em atendimento',waiting_store:'Aguardando lojista',resolved:'Resolvido',closed:'Encerrado'};
const read=(key,fallback)=>{try{return JSON.parse(localStorage.getItem(key))??fallback}catch{return fallback}};
const save=(key,value)=>{try{localStorage.setItem(key,JSON.stringify(value))}catch{}};
export default function HelpCenter({client,storeId,canContact=true,onNavigate=()=>{},canNavigate=()=>true,suggestionsOnly=false}){
 const [view,setView]=useState(suggestionsOnly?'suggestion':'tutorials'),[category,setCategory]=useState(''),[query,setQuery]=useState(''),[article,setArticle]=useState(null);
 const [recent,setRecent]=useState(null),[capabilities,setCapabilities]=useState(null),[vote,setVote]=useState(null),[voting,setVoting]=useState(false),[voteError,setVoteError]=useState('');
 const usageKey='pitacco:help:usage:'+storeId, [usage,setUsage]=useState(()=>read(usageKey,{}));
 const rootRef=React.useRef(null),voteLock=React.useRef(false);
 const [guideImages,setGuideImages]=useState({});
 useEffect(()=>{if(!article)return;let active=true;import('./helpScreenshots.mjs').then(({helpScreenshots})=>{if(active)setGuideImages(helpScreenshots)}).catch(()=>{});return()=>{active=false}},[article]);
 const goTop=()=>requestAnimationFrame(()=>{rootRef.current?.scrollIntoView({block:'start'});});
 function tab(next){setView(next);setArticle(null);setCategory('');setQuery('');goTop()}
 function openGuide(id){const item=helpArticles.find(a=>a.id===id);if(!item)return;setArticle(item);setView('tutorials');setVote(null);setVoteError('');setUsage(old=>{const updated={...old,[id]:(Number(old[id])||0)+1};save(usageKey,updated);return updated});goTop()}
 useEffect(()=>{let live=true;if(!canContact)return;client.rpc('pitacco_support_help_capabilities').then(({data,error})=>{if(live&&!error)setCapabilities(data)}).catch(()=>{});return()=>{live=false}},[client,canContact,storeId]);
 useEffect(()=>{let live=true;if(!canContact||!storeId)return;client.rpc('pitacco_support_list',{p_store:storeId,p_status:null,p_page:0}).then(({data,error})=>{if(live&&!error)setRecent(data?.rows?.[0]??null)}).catch(()=>{});return()=>{live=false}},[client,storeId,canContact,view]);
 async function answer(helpful){if(!article||voteLock.current||vote!==null)return;voteLock.current=true;setVoting(true);setVoteError('');
  try{
   if(!capabilities?.feedback)throw new Error('A avaliação ainda não está disponível. Se precisar, abra um chamado.');
   const {data,error}=await client.rpc('pitacco_help_feedback',{p_store:storeId,p_article:article.id,p_helpful:helpful});
   if(error||data!==true)throw new Error('Não foi possível registrar a avaliação. Tente novamente.');
   setVote(helpful);
  }catch(e){setVoteError(e.message)}finally{setVoting(false);voteLock.current=false}
 }
 const results=searchHelp(query,category);
 const ordered=[...recommendedIds,...helpArticles.filter(a=>!recommendedIds.includes(a.id)).map(a=>a.id)].sort((a,b)=>(Number(usage[b])||0)-(Number(usage[a])||0)).slice(0,3);
 const selectedCategory=helpCategories.find(c=>c.id===category);
 const list=(items)=> <div className="hc-list">{items.map(item=><button key={item.id} type="button" className="hc-list-item" onClick={()=>openGuide(item.id)}><BookOpen size={22}/><span>{item.title}</span><ChevronRight size={20}/></button>)}</div>;
 return <section ref={rootRef} className="hc-shell" aria-label="Central de ajuda">
  <div className="hc-header"><h1>Central de ajuda</h1><p>Como podemos ajudar?</p></div>
  <div className="hc-layout"><div className="hc-main">
   {!article&&view==='tutorials'&&<label className="hc-search"><Search size={23}/><input aria-label="Buscar tutorial" placeholder="Busque por uma dúvida ou tarefa" value={query} onChange={e=>setQuery(e.target.value)}/></label>}
   <nav className="hc-tabs" aria-label="Seções da central de ajuda">
    <button type="button" aria-current={view==='tutorials'?'page':undefined} onClick={()=>tab('tutorials')}>Tutoriais</button>
    {canContact&&<><button type="button" aria-current={view==='tickets'||view==='new'?'page':undefined} onClick={()=>tab('tickets')}>Meus chamados</button><button type="button" aria-current={view==='suggestion'?'page':undefined} onClick={()=>tab('suggestion')}>Enviar sugestão</button></>}
   </nav>
   {view==='tutorials'&&!article&&<>
    {!query&&!category?<><div className="hc-categories">{helpCategories.map(c=>{const Icon=icons[c.icon];return <button type="button" key={c.id} className="hc-category" onClick={()=>{setCategory(c.id);goTop()}}><Icon size={32}/><span>{c.title}</span><ChevronRight size={18} className="hc-mobile-arrow"/></button>})}</div>
    <h2>{Object.values(usage).some(v=>v>0)?'Mais acessados neste dispositivo':'Tutoriais recomendados'}</h2>{list(ordered.map(id=>helpArticles.find(a=>a.id===id)).filter(Boolean))}
    </>:<><div className="hc-heading"><button type="button" className="hc-back" onClick={()=>{setCategory('');setQuery('')}}><ArrowLeft size={18}/> Todas as categorias</button><h2>{query?'Resultados da busca':selectedCategory?.title}</h2></div>{results.length?list(results):<div className="hc-empty">Nenhum tutorial encontrado. Tente outra palavra ou abra um chamado.</div>}</>}
   </>}
   {view==='tutorials'&&article&&<article className="hc-article" aria-label={article.title}>
    <button type="button" className="hc-back" onClick={()=>{setArticle(null);goTop()}}><ArrowLeft size={19}/> Voltar aos tutoriais</button>
    <h2>{article.title}</h2><p className="hc-breadcrumb">{helpCategories.find(c=>c.id===article.category)?.title}</p><p>{article.summary}</p>
    <ol className="hc-steps">{article.steps.map((s,i)=><li key={i}><span className="hc-number">{i+1}</span><div><h3>{s.title}</h3><p>{s.body}</p>{s.route&&canNavigate(s.route)&&<button type="button" className="hc-route" onClick={()=>onNavigate(s.route)}><ExternalLink size={16}/>{s.label}</button>}{(guideImages[article.id]||[]).filter(pic=>pic.step===i).map(pic=><figure className="hc-guide-image" key={pic.caption}><a href={pic.src} download={`pitacco-${article.id}-${i+1}.webp`} title="Baixar captura"><img src={pic.src} alt={pic.caption} loading="lazy"/></a><figcaption>{pic.caption}</figcaption></figure>)}</div></li>)}</ol>
    <div className="hc-check"><h3>Como conferir se funcionou</h3><p>{article.check}</p></div>
    <div className="hc-check"><h3>Se algo não funcionar</h3><p>{article.fix}</p></div>
    {capabilities?.feedback&&<div className="hc-feedback"><strong>Este tutorial ajudou?</strong>{vote===null?<div><button disabled={voting} type="button" onClick={()=>answer(true)}><ThumbsUp size={17}/> Sim</button><button disabled={voting} type="button" onClick={()=>answer(false)}><ThumbsDown size={17}/> Não</button></div>:<span role="status">Obrigado pela avaliação!</span>}{voteError&&<p role="alert">{voteError}</p>}</div>}
    {canContact&&<button className="hc-route" type="button" onClick={()=>tab('new')}>Ainda preciso de ajuda <ChevronRight size={17}/></button>}
   </article>}
   {canContact&&view==='tickets'&&<SupportCenter key="tickets" client={client} storeId={storeId} displayMode="history" helpCapabilities={capabilities} onOpenNew={()=>tab('new')}/>}
   {canContact&&view==='new'&&<SupportCenter key="new" client={client} storeId={storeId} displayMode="create" helpCapabilities={capabilities} onOpenHistory={()=>tab('tickets')}/>}
   {canContact&&view==='suggestion'&&<SupportCenter key="suggestion" client={client} storeId={storeId} suggestionMode helpCapabilities={capabilities}/>}
  </div>
  {canContact&&<div className="hc-aside" role="complementary" aria-label="Atalhos de atendimento">
   <div className="hc-side-card hc-contact"><Headphones size={32}/><h2>Precisa de ajuda?</h2><p>Abra um chamado e acompanhe a resposta.</p><button type="button" className="hc-primary" onClick={()=>tab('new')}><Headphones size={19}/> Abrir chamado</button></div>
   <div className="hc-side-card hc-tickets"><h2><Ticket size={23}/> Meus chamados</h2>{recent&&<div className="hc-latest"><span>{states[recent.status]||recent.status}</span><small>{recent.subject}</small></div>}<button type="button" className="hc-link" onClick={()=>tab('tickets')}>Ver chamados <ChevronRight size={18}/></button></div>
   <button type="button" className="hc-side-card hc-suggestion" onClick={()=>tab('suggestion')}><MessageSquare size={24}/> Enviar sugestão <ChevronRight size={18}/></button>
   <div className="hc-mobile-actions"><button type="button" className="hc-primary" onClick={()=>tab('new')}><Headphones size={18}/> Abrir chamado</button><button type="button" className="hc-route" onClick={()=>tab('tickets')}><Ticket size={18}/> Meus chamados</button></div>
  </div>}
  </div>
  {!canContact&&<p className="hc-empty">Para solicitar atendimento, peça acesso de gestor da loja.</p>}
 </section>
}
