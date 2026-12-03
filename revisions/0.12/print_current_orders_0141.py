"""Authorize persisted local print jobs against current server order state before spooler submission."""
from pathlib import Path
import re

p=Path('web/src-tauri/src/queue.rs')
s=p.read_text(encoding='utf-8')
# Keep the existing atomic claim implementation and SQL; wrap its result.
pattern=r'pub fn claim\(db:\s*&mut Connection,\s*store_id:\s*&str\)\s*->\s*Result<Option<Job>,\s*String>\s*\{'
match=list(re.finditer(pattern,s))
# The original queue may use a different local parameter name. Match the actual declaration.
if not match:
 pattern=r'pub fn claim\(\s*([A-Za-z_][A-Za-z_0-9]*):\s*&mut Connection,\s*([A-Za-z_][A-Za-z_0-9]*):\s*&str\s*\)\s*->\s*Result<Option<Job>,\s*String>\s*\{'
 match=list(re.finditer(pattern,s))
assert len(match)==1,'Native queue claim signature changed'
m=match[0]
s=s[:m.start()]+m.group().replace('pub fn claim(', 'fn claim_unchecked(',1)+s[m.end():]
s+=r'''
// No print worker may resume a disk queue until the server has authorized it.
// The short-lived per-process snapshot is intentionally not saved in SQLite.
type PrintAuthorization=(std::time::Instant,std::collections::HashSet<String>);
static CURRENT_PRINT_AUTH:std::sync::OnceLock<std::sync::Mutex<std::collections::HashMap<String,PrintAuthorization>>>=std::sync::OnceLock::new();
pub fn authorize_current_jobs(store_id:&str,ids:Vec<String>)->Result<(),String>{
 let auth=CURRENT_PRINT_AUTH.get_or_init(||std::sync::Mutex::new(std::collections::HashMap::new()));
 auth.lock().map_err(|_|"Autorização de impressão indisponível".to_string())?.insert(store_id.to_string(),(std::time::Instant::now(),ids.into_iter().collect()));
 Ok(())
}
pub fn claim(db:&mut Connection,store_id:&str)->Result<Option<Job>,String>{
 #[cfg(test)]{return claim_unchecked(db,store_id);}
 #[cfg(not(test))]{
  let auth=CURRENT_PRINT_AUTH.get_or_init(||std::sync::Mutex::new(std::collections::HashMap::new()));
  let map=auth.lock().map_err(|_|"Autorização de impressão indisponível".to_string())?;
  let Some((at,ids))=map.get(store_id) else{return Ok(None)};
  if at.elapsed().as_secs()>=15{return Ok(None)}
  loop{
   let Some(job)=claim_unchecked(db,store_id)? else{return Ok(None)};
   if ids.contains(&job.id){return Ok(Some(job))}
   // Keep the receipt and history, but do not send this outdated job to the spooler.
   finish(db,&job.id,"error",Some("Pedido fora da fila automática atual. Solicite nova reimpressão se necessário."),None)?;
  }
 }
}
'''
p.write_text(s,encoding='utf-8')
p=Path('web/src-tauri/src/main.rs')
s=p.read_text(encoding='utf-8')
anchor='#[tauri::command]fn has_saved_print_job('
assert s.count(anchor)==1
s=s.replace(anchor,r'''#[tauri::command]fn authorize_current_print_jobs(state:tauri::State<State>,store_id:String,ids:Vec<String>)->Result<(),String>{
 if store(&state)?!=store_id{return Err("Loja diferente da sessão ativa".into())}
 queue::authorize_current_jobs(&store_id,ids)
}
'''+anchor,1)
assert s.count('enqueue_job,has_saved_print_job,list_jobs')==1
s=s.replace('enqueue_job,has_saved_print_job,list_jobs','enqueue_job,has_saved_print_job,authorize_current_print_jobs,list_jobs',1)
p.write_text(s,encoding='utf-8')

p=Path('web/Operations.jsx')
s=p.read_text(encoding='utf-8')
anchor="      await ingestJobs({jobs:remote||[],device,call:invoke,ack:args=>rpc('ack_print_job',args),storeName,client,storeLogoPath});"
assert s.count(anchor)==1,'Current print ingestion anchor changed'
s=s.replace(anchor,"""      const authorized=await rpc('pitacco_windows_print_authorized_ids',{p_store:storeId,p_device:device});
      if(stopped||!await waitForNativePrintStore())return;
      if(!Array.isArray(authorized))throw Error('Fila atual não confirmada pelo servidor.');
      await invoke('authorize_current_print_jobs',{storeId,ids:authorized});
      await ingestJobs({jobs:(remote||[]).filter(j=>authorized.includes(j.id)),device,call:invoke,ack:args=>rpc('ack_print_job',args),storeName,client,storeLogoPath});""",1)
p.write_text(s,encoding='utf-8')
