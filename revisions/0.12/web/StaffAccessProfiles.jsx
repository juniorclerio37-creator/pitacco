import './merchant-team.css';
import {Users,UserPlus,ShieldCheck,Search,ChevronRight,X,Check,Mail,Clipboard,Plus,MoreHorizontal,UserRound,LockKeyhole} from 'lucide-react';
import {canInviteStaff,issueStaffInvite,staffJoinPath} from './staffInviteClient.mjs';
import React,{useEffect,useRef,useState} from 'react';
import {staffPermissionGroups,staffTemplates,normalizeStaffPermissions,toggleStaffPermission,staffStagingScopes} from './staffPermissionCatalog.mjs';
const empty=()=>({email:'',display_name:'',permissions:[],revision:0});
export default function StaffAccessProfiles({client,storeId,members=[],currentUserId,currentUserName,onMembersChanged}){
 const [rows,setRows]=useState([]),[draft,setDraft]=useState(empty),[busy,setBusy]=useState(false),[notice,setNotice]=useState(''),[error,setError]=useState(''),[ready,setReady]=useState(false);
 const [editor,setEditor]=useState(false),[kind,setKind]=useState('staff'),[role,setRole]=useState('lojista'),[template,setTemplate]=useState('personalizado'),[query,setQuery]=useState(''),[filter,setFilter]=useState('all'),[advanced,setAdvanced]=useState(false);
 const dialog=useRef(null);
 useEffect(()=>{if(editor&&dialog.current&&!dialog.current.open)dialog.current.showModal()},[editor]);
 function closeEditor(){if(busy)return;setEditor(false);setDraft(empty());setError('');setTemplate('personalizado');setAdvanced(false)}
 function startEditor(){setDraft(empty());setKind('staff');setTemplate('personalizado');setRole('lojista');setAdvanced(false);setEditor(true)}
 const staging=import.meta.env.VITE_PITACCO_STAFF_STAGING==='1';
 const [statuses,setStatuses]=useState([]),[invite,setInvite]=useState(null);
 const live=useRef(false),lock=useRef(false);
 async function rpc(name,args){const {data,error}=await client.rpc(name,{p_store:storeId,...args});if(error)throw error;return data}
 async function refresh(){const data=await rpc('pitacco_list_staff_access_proposals',{});const status=staging?await rpc('pitacco_staff_invite_status',{}):[];if(live.current){setRows(Array.isArray(data)?data:[]);setStatuses(Array.isArray(status)?status:[]);setReady(true)}}
 useEffect(()=>{live.current=true;void refresh().catch(()=>{if(live.current){setReady(false);setError('Cadastro de permissões individuais ainda não disponível neste servidor.')}});return()=>{live.current=false}},[client,storeId]);
 async function act(fn){if(lock.current)return;lock.current=true;setBusy(true);setError('');setNotice('');setInvite(null);try{await fn();await refresh()}catch(e){if(live.current)setError(e.message||'Não foi possível salvar.')}finally{lock.current=false;if(live.current)setBusy(false)}}
 const match=text=>String(text||'').toLocaleLowerCase('pt-BR').includes(query.trim().toLocaleLowerCase('pt-BR'));
 const filteredRows=filter==='management'?[]:rows.filter(r=>match(r.display_name)||match(r.email));
 const filteredMembers=filter==='staff'?[]:members.filter(m=>match(m.full_name)||match(m.email)||match(m.role)||m.user_id===currentUserId&&match(currentUserName||'Você'));
 const canSave=kind==='management'||draft.permissions.length>0;
 function save(e){e.preventDefault();if(!canSave)return;void act(async()=>{
  if(kind==='management'){
   await (async()=>{const {error}=await client.rpc('add_store_member',{s:storeId,member_email:draft.email.trim(),member_role:role});if(error)throw error})();
   await onMembersChanged?.();
   if(live.current)setNotice('Acesso ao painel vinculado.');
  }else{
   await rpc('pitacco_save_staff_access_proposal',{p_email:draft.email,p_name:draft.display_name,p_permissions:normalizeStaffPermissions(draft.permissions),p_revision:draft.revision});
   if(live.current)setNotice(staging?'Perfil salvo. Gere o convite para concluir o acesso.':'Perfil salvo. Acesso ainda não concedido.');
  }
  if(live.current){setEditor(false);setDraft(empty())}
 })}
 return <section className="team-workspace" aria-label="Perfis de acesso individuais">
  <div className="team-hero"><div><span className="team-eyebrow"><Users size={15}/> GESTÃO DE EQUIPE</span><h2>Usuários e permissões</h2><p>Gerencie os acessos da sua loja em um só lugar.</p></div><button type="button" className="team-primary" disabled={busy} onClick={startEditor}><UserPlus size={18}/> Novo acesso</button></div>
  <div className="team-kpis"><article><Users size={18}/><span>Funcionários</span><strong>{ready?rows.filter(r=>r.status!=='cancelled').length:'—'}</strong></article><article><ShieldCheck size={18}/><span>Acessos ao painel</span><strong>{members.length}</strong></article><article><Mail size={18}/><span>Convites pendentes</span><strong>{staging&&ready?statuses.filter(r=>r.state==='invited').length:'—'}</strong></article></div>
  {error&&!editor&&<p role="alert" className="team-feedback error">{error}</p>}{notice&&<p role="status" className="team-feedback">{notice}</p>}
   {staging&&invite&&<div className="team-invite" role="status"><h4>Convite gerado</h4><p>Compartilhe apenas com {invite.email}. O código não será exibido novamente após fechar.</p><p>Válido até {new Date(invite.expires_at).toLocaleString('pt-BR')}</p><label>Código exclusivo<input readOnly value={invite.code}/></label><button type="button" className="secondary" onClick={async()=>{try{await navigator.clipboard.writeText('Acesse '+new URL(staffJoinPath,window.location.origin).href+' e use o código: '+invite.code);setNotice('Convite copiado. Envie somente ao funcionário.')}catch{setError('Não foi possível copiar. Copie o código e o endereço manualmente.')}}}>Copiar convite</button><p><a href={staffJoinPath} target="_blank" rel="noopener noreferrer">Página de cadastro do funcionário</a></p><button type="button" className="secondary" onClick={()=>setInvite(null)}>Fechar código</button></div>}
  <div className="team-list"><div className="team-list-head"><h3>Minha equipe</h3><label className="team-search"><Search size={17}/><input type="search" aria-label="Buscar pessoas" placeholder="Buscar pessoa..." value={query} onChange={e=>setQuery(e.target.value)}/></label></div>
   <div className="team-filters" aria-label="Tipo de acesso">{[['all','Todos'],['staff','Funcionários'],['management','Painel da loja']].map(([id,label])=><button type="button" key={id} aria-pressed={filter===id} onClick={()=>setFilter(id)}>{label}</button>)}</div>
   {!ready&&filter!=='management'&&<button type="button" className="secondary" disabled={busy} onClick={()=>void act(async()=>{})}>Atualizar disponibilidade</button>}
   {!filteredRows.length&&!filteredMembers.length&&<div className="team-empty"><Users size={30}/><strong>Nenhum acesso encontrado</strong><p>Adicione uma pessoa ou altere a busca.</p></div>}
    {filteredRows.map(row=>{const state=statuses.find(s=>s.proposal_id===row.id&&s.revision===row.revision)?.state||'pending';return <div className="team-person" key={row.id}><span className="team-avatar"><UserRound size={20}/></span><div className="team-person-copy"><strong>{row.display_name}</strong><small>{row.email}</small><span className={"team-badge "+(state==='bound'&&row.status!=='cancelled'?'active':'pending')}>{row.status==='cancelled'?'Cancelado':state==='bound'?'Acesso ativo':state==='invited'?'Convite pendente':'Aguardando ativação'}</span><small>{row.permissions.length} permissões · Pitacco Pedidos</small></div><div className="team-row-actions"><button type="button" className="secondary" disabled={busy} onClick={()=>{setDraft({email:row.email,display_name:row.display_name,permissions:normalizeStaffPermissions(row.permissions),revision:row.revision});setKind('staff');setTemplate('personalizado');setAdvanced(true);setEditor(true)}}>Editar</button>{row.status==='pending'&&<button type="button" className="secondary" disabled={busy} onClick={()=>void act(async()=>{if(!window.confirm('Cancelar este perfil pendente?'))return;await rpc('pitacco_cancel_staff_access_proposal',{p_id:row.id,p_revision:row.revision});if(live.current){setDraft(empty());setNotice('Perfil cancelado.')}})}>Cancelar perfil</button>}{staging&&canInviteStaff(row)&&state!=='bound'&&<button type="button" className="secondary" disabled={busy} onClick={()=>void act(async()=>{const created=await issueStaffInvite(client,storeId,row);if(live.current)setInvite({...created,email:row.email})})}>{state==='invited'?'Gerar novo convite':'Gerar convite'}</button>}{staging&&state==='invited'&&<button type="button" className="secondary" disabled={busy} onClick={()=>void act(async()=>{await rpc('pitacco_cancel_staff_invite',{p_proposal:row.id,p_revision:row.revision});if(live.current)setNotice('Convite cancelado.')})}>Cancelar convite</button>}{staging&&state==='bound'&&<button type="button" className="secondary" disabled={busy} onClick={()=>{if(window.confirm('Revogar o acesso deste funcionário?'))void act(async()=>{await rpc('pitacco_revoke_staff_access',{p_proposal:row.id,p_revision:row.revision});if(live.current)setNotice('Acesso revogado.')})}}>Revogar acesso</button>}</div></div>})}
   {filteredMembers.map(m=><div className="team-person" key={'member-'+m.user_id}><span className="team-avatar management"><ShieldCheck size={20}/></span><div className="team-person-copy"><strong>{m.user_id===currentUserId?(currentUserName||'Você'):(m.full_name||m.email||(m.role==='gestor'?'Gestor da loja':'Lojista vinculado'))}</strong><small>{m.email|| (m.user_id===currentUserId?'Sua conta':'Acesso administrativo')}</small><span className="team-badge active">Vinculado</span><small>{m.role==='gestor'?'Gestor':'Lojista'} · Painel da loja</small>{m.user_id!==currentUserId&&!m.email&&<details><summary>Identificação técnica</summary><small>{m.user_id}</small></details>}</div></div>)}
  </div>
  {editor&&<dialog ref={dialog} className="team-dialog" aria-label={draft.revision?'Editar acesso':'Novo acesso'} onCancel={e=>{e.preventDefault();closeEditor()}}>
   <div className="team-dialog-head"><div><h3>{draft.revision?'Editar acesso':'Novo acesso'}</h3><p>Escolha o tipo e personalize o acesso.</p></div><button type="button" className="secondary" aria-label="Fechar" disabled={busy} onClick={closeEditor}><X size={20}/></button></div>
   <form className="team-editor" onSubmit={save}>
    <div className="team-editor-body">
    {!draft.revision&&<div className="team-access-types"><button type="button" aria-pressed={kind==='staff'} onClick={()=>setKind('staff')}><UserRound size={21}/><strong>Funcionário</strong><small>Somente Pitacco Pedidos</small></button><button type="button" aria-pressed={kind==='management'} onClick={()=>setKind('management')}><ShieldCheck size={21}/><strong>Acesso ao painel</strong><small>Lojista ou gestor</small></button></div>}
    {kind==='staff'?<>
     {!ready?<p role="alert">Não foi possível consultar os perfis. Atualize a disponibilidade antes de criar um funcionário.</p>:<>
     <div className="team-fields"><label>Nome completo<input required maxLength={120} value={draft.display_name} placeholder="Nome do funcionário" onChange={e=>setDraft(v=>({...v,display_name:e.target.value}))}/></label><label>E-mail<input type="email" required maxLength={320} value={draft.email} readOnly={draft.revision>0} placeholder="email@exemplo.com" onChange={e=>setDraft(v=>({...v,email:e.target.value}))}/></label></div>
     <h4>Perfil de acesso</h4><div className="team-templates">{staffTemplates.map(t=><button key={t.id} type="button" aria-pressed={template===t.id} onClick={()=>{setTemplate(t.id);setDraft(v=>({...v,permissions:normalizeStaffPermissions(t.permissions)}));setAdvanced(t.id==='personalizado')}}>{t.label}{template===t.id&&<Check size={14}/>}</button>)}</div>
     <button type="button" className="team-permission-toggle secondary" aria-expanded={advanced} onClick={()=>setAdvanced(v=>!v)}>Personalizar permissões <span>{draft.permissions.length} selecionadas <ChevronRight size={15}/></span></button>
     {advanced&&<div className="team-permissions">{staffPermissionGroups.map(group=><fieldset key={group.label}><legend>{group.label}</legend>{group.entries.map(p=><label className="team-switch" key={p.id}><span><strong>{p.label}</strong>{staging&&<small>{staffStagingScopes[p.id]}</small>}</span><input type="checkbox" checked={draft.permissions.includes(p.id)} onChange={e=>{setTemplate('personalizado');setDraft(v=>({...v,permissions:toggleStaffPermission(v.permissions,p.id,e.target.checked)}))}}/><span className="team-track" aria-hidden="true"/></label>)}</fieldset>)}</div>}
     {staging&&draft.revision>0&&<p className="team-note"><LockKeyhole size={16}/> Salvar alterações invalida o vínculo anterior. Gere um novo convite para reativar.</p>}
     <p className="team-note"><LockKeyhole size={16}/>{staging?'O funcionário receberá acesso somente após resgatar seu convite.':'O perfil permanecerá pendente, sem conceder acesso.'}</p>
     </>}
    </>:<><label>E-mail cadastrado<input type="email" required maxLength={320} value={draft.email} placeholder="email@exemplo.com" onChange={e=>setDraft(v=>({...v,email:e.target.value}))}/></label><label>Tipo de acesso<select aria-label="Tipo de acesso" value={role} onChange={e=>setRole(e.target.value)}><option value="lojista">Lojista</option><option value="gestor">Gestor</option></select></label><p className="team-note"><LockKeyhole size={16}/> Esta pessoa precisa ter uma conta cadastrada. O acesso ao painel não é restrito às permissões de funcionário.</p></>}
    {error&&<p role="alert" className="team-feedback error">{error}</p>}
    </div>
    <div className="team-dialog-footer"><button type="button" className="secondary" disabled={busy} onClick={closeEditor}>Cancelar</button><button className="team-primary" disabled={busy||!canSave||kind==='staff'&&!ready}>{busy?'Salvando…':kind==='management'?'Vincular acesso':staging?'Salvar funcionário':'Salvar perfil pendente'}</button></div>
   </form>
  </dialog>}
 </section>
}
