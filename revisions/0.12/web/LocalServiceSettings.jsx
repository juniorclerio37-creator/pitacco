import React,{useEffect,useRef,useState} from 'react';

// Shared merchant configuration; not mounted for the restricted waiter.
export default function LocalServiceSettings({client,storeId,onClose}){
 const [config,setConfig]=useState(null),[enabled,setEnabled]=useState(false),[standalone,setStandalone]=useState(false),[service,setService]=useState(false),[label,setLabel]=useState(''),[editing,setEditing]=useState(null),[busy,setBusy]=useState(false),[error,setError]=useState(''),[attempt,setAttempt]=useState(0);
 const scope=useRef(null),lock=useRef(false);
 function apply(data){setConfig(data);setEnabled(data.enabled===true);setStandalone(data.allow_standalone===true);setService(data.service_fee_enabled===true)}
 useEffect(()=>{const current={active:true};scope.current=current;setConfig(null);setEditing(null);setLabel('');setError('');
  client.rpc('pitacco_local_service_config',{p_store:storeId}).then(({data,error})=>{if(!current.active)return;if(error||!Array.isArray(data?.tables)){setError('Configuração de mesas e comandas indisponível neste servidor.');return}apply(data)}).catch(()=>{if(current.active)setError('Não foi possível carregar a configuração.')});
  return()=>{current.active=false};
 },[client,storeId,attempt]);
 async function write(name,args){if(lock.current)return;const current=scope.current;if(!current?.active)return;lock.current=true;setBusy(true);setError('');
  try{const {data,error}=await client.rpc(name,{p_store:storeId,...args});if(error)throw error;if(current.active){if(!Array.isArray(data?.tables))throw Error('Resposta inválida');apply(data);setEditing(null);setLabel('')}}
  catch(e){if(current.active)setError(e.code==='23505'?'Já existe uma mesa ativa com esse nome.':e.message||'Não foi possível salvar.')}
  finally{lock.current=false;if(current.active)setBusy(false)}
 }
 const settingsDirty=config&&(enabled!==config.enabled||standalone!==config.allow_standalone||service!==Boolean(config.service_fee_enabled));
 return <section className="panel" aria-label="Configuração de mesas e comandas">
 <div className="line"><h3>Mesas e comandas</h3><button type="button" className="secondary" disabled={busy} onClick={onClose}>Voltar ao Novo Pedido</button></div>
 <p>Configuração exclusiva desta loja, compartilhada entre os aplicativos Pitacco.</p>
 {error&&<p role="alert">{error}</p>}
 {!config?<button type="button" className="secondary" onClick={()=>setAttempt(x=>x+1)}>Atualizar</button>:<>
 <form onSubmit={e=>{e.preventDefault();void write('pitacco_save_local_service_with_service',{p_enabled:enabled,p_allow_standalone:standalone,p_revision:config.revision,p_service_fee_enabled:service})}}>
 <label><input type="checkbox" checked={enabled} disabled={busy} onChange={e=>setEnabled(e.target.checked)}/> Habilitar mesas e comandas</label>
 <label><input type="checkbox" checked={standalone} disabled={busy||!enabled} onChange={e=>setStandalone(e.target.checked)}/> Permitir comandas avulsas sem mesa</label>
 <label><input type="checkbox" checked={service} disabled={busy||!enabled} onChange={e=>setService(e.target.checked)}/> Oferecer taxa de serviço de 10% no caixa</label><small>Opcional: o cliente pode recusar. Não se aplica ao balcão.</small>
 <button type="submit" disabled={busy||!settingsDirty}>Salvar configuração</button>
 </form>
 <h4>Mesas cadastradas</h4>
 <form onSubmit={e=>{e.preventDefault();void write('pitacco_save_local_service_table',{p_table:editing?.id??null,p_label:label.trim(),p_active:editing?.active??true,p_revision:editing?.revision??0})}}>
 <label>Nome ou número da mesa<input required maxLength={40} value={label} disabled={busy} placeholder="Ex.: Mesa 01" onChange={e=>setLabel(e.target.value)}/></label>
 <button type="submit" disabled={busy||!label.trim()||Boolean(settingsDirty)}>{editing?'Salvar mesa':'Adicionar mesa'}</button>
 {editing&&<button type="button" className="secondary" onClick={()=>{setEditing(null);setLabel('')}}>Cancelar edição</button>}
 </form>
 {!config.tables.length&&<p>Nenhuma mesa cadastrada.</p>}
 {config.tables.map(t=><div key={t.id} className="line"><div><strong>{t.label}</strong><p>{t.occupied?'Comanda aberta':t.active?'Ativa':'Desativada'}</p></div><button type="button" className="secondary" disabled={busy||t.occupied||Boolean(settingsDirty)} onClick={()=>{setEditing(t);setLabel(t.label)}}>Editar</button><button type="button" className="secondary" disabled={busy||t.occupied||Boolean(settingsDirty)} onClick={()=>void write('pitacco_save_local_service_table',{p_table:t.id,p_label:t.label,p_active:!t.active,p_revision:t.revision})}>{t.active?'Desativar':'Reativar'}</button></div>)}
 <p><small>O lançamento de itens está em homologação. O fechamento financeiro ainda não está disponível.</small></p>
 </>}
 </section>;
}
