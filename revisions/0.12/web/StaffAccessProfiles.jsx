import React,{useEffect,useRef,useState} from 'react';
import {staffPermissionGroups,staffTemplates,normalizeStaffPermissions,toggleStaffPermission} from './staffPermissionCatalog.mjs';
const empty=()=>({email:'',display_name:'',permissions:[],revision:0});
export default function StaffAccessProfiles({client,storeId}){
 const [rows,setRows]=useState([]),[draft,setDraft]=useState(empty),[busy,setBusy]=useState(false),[notice,setNotice]=useState(''),[error,setError]=useState(''),[ready,setReady]=useState(false);
 const live=useRef(false),lock=useRef(false);
 async function rpc(name,args){const {data,error}=await client.rpc(name,{p_store:storeId,...args});if(error)throw error;return data}
 async function refresh(){const data=await rpc('pitacco_list_staff_access_proposals',{});if(live.current){setRows(Array.isArray(data)?data:[]);setReady(true)}}
 useEffect(()=>{live.current=true;void refresh().catch(()=>{if(live.current){setReady(false);setError('Cadastro de permissões individuais ainda não disponível neste servidor.')}});return()=>{live.current=false}},[client,storeId]);
 async function act(fn){if(lock.current)return;lock.current=true;setBusy(true);setError('');setNotice('');try{await fn();await refresh()}catch(e){if(live.current)setError(e.message||'Não foi possível salvar.')}finally{lock.current=false;if(live.current)setBusy(false)}}
 return <section className="panel" aria-label="Perfis de acesso individuais"><h3>Funcionários · permissões individuais</h3>
 <p>Prepare o perfil de cada funcionário, escolhendo as visualizações e ações. Nesta revisão, os perfis ficam pendentes e ainda não concedem acesso nem enviam convite.</p>
 {error&&<p role="alert">{error}</p>}{notice&&<p role="status">{notice}</p>}
 {!ready?<button type="button" className="secondary" disabled={busy} onClick={()=>void act(async()=>{})}>Atualizar disponibilidade</button>:<>
 <form onSubmit={e=>{e.preventDefault();void act(async()=>{await rpc('pitacco_save_staff_access_proposal',{p_email:draft.email,p_name:draft.display_name,p_permissions:normalizeStaffPermissions(draft.permissions),p_revision:draft.revision});if(live.current){setDraft(empty());setNotice('Perfil salvo. Acesso ainda não concedido.')}})}}>
 <label>Nome completo<input value={draft.display_name} maxLength={120} required onChange={e=>setDraft(v=>({...v,display_name:e.target.value}))}/></label>
 <label>E-mail<input type="email" value={draft.email} maxLength={320} readOnly={draft.revision>0} required onChange={e=>setDraft(v=>({...v,email:e.target.value}))}/></label>
 <label>Modelo de permissões<select value="personalizado" onChange={e=>{const t=staffTemplates.find(t=>t.id===e.target.value);if(t)setDraft(v=>({...v,permissions:normalizeStaffPermissions(t.permissions)}))}}>{staffTemplates.map(t=><option key={t.id} value={t.id}>{t.label}</option>)}</select></label>
 {staffPermissionGroups.map(group=><fieldset key={group.label}><legend>{group.label}</legend>{group.entries.map(p=><label key={p.id} style={{display:'flex',alignItems:'center',gap:8}}><input type="checkbox" checked={draft.permissions.includes(p.id)} onChange={e=>setDraft(v=>({...v,permissions:toggleStaffPermission(v.permissions,p.id,e.target.checked)}))}/>{p.label}</label>)}</fieldset>)}
 <button disabled={busy}>Salvar perfil pendente</button><button type="button" className="secondary" disabled={busy} onClick={()=>setDraft(empty())}>Limpar</button>
 </form>
 <h3>Perfis preparados</h3>
 {!rows.length&&<p>Nenhum perfil preparado.</p>}
 {rows.map(row=><div className="line" key={row.id}><div><strong>{row.display_name}</strong><p>{row.email} · {row.status==='cancelled'?'Cancelado':'Aguardando ativação'} · {row.permissions.length} permissões</p></div><button type="button" className="secondary" disabled={busy} onClick={()=>setDraft({email:row.email,display_name:row.display_name,permissions:normalizeStaffPermissions(row.permissions),revision:row.revision})}>Editar</button>{row.status==='pending'&&<button type="button" className="secondary" disabled={busy} onClick={()=>void act(async()=>{if(!window.confirm('Cancelar este perfil pendente?'))return;await rpc('pitacco_cancel_staff_access_proposal',{p_id:row.id,p_revision:row.revision});if(live.current){setDraft(empty());setNotice('Perfil cancelado.')}})}>Cancelar perfil</button>}</div>)}
 </>}
 </section>
}
