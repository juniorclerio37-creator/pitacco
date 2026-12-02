"""Separate pending/error/empty merchant startup states; avoid token-refresh reloads."""
from pathlib import Path
p=Path('web/src.jsx')
s=p.read_text(encoding='utf-8')
def change(old,new):
 global s
 assert s.count(old)==1, f'Startup anchor {old[:100]}: {s.count(old)}'
 s=s.replace(old,new,1)
s="import {startupRead} from './merchantStartup.mjs';\nimport './merchant-startup.css';\n"+s
change("const currentStoreScope=React.useRef({storeId:selected,userId:session?.user?.id});","""const [startup,setStartup]=useState({userId:null,profile:'loading',stores:'loading'}),[startupRetry,setStartupRetry]=useState(0);
const startupScope=React.useRef(null),storeRequest=React.useRef(null);
const currentStoreScope=React.useRef({storeId:selected,userId:session?.user?.id});""")
change("""useEffect(()=>{if(!session){setProfile(null);setStores([]);setSelected('');return}let active=true;(async()=>{const{data,error}=await supabase.from('profiles').select('*').eq('id',session.user.id).single();if(active){setProfile(data);if(error)setMessage(error.message)}})();return()=>{active=false}},[session]);""","""useEffect(()=>{
 const userId=session?.user?.id;
 const scope={userId};startupScope.current=scope;
 if(!userId){setProfile(null);setStores([]);setSelected('');clearStoreData();setMyCourier(null);return}
 setStartup({userId,profile:'loading',stores:'loading'});
 setProfile(null);setStores([]);setSelected('');clearStoreData();setMyCourier(null);setMessage('');
 currentStoreScope.current={storeId:'',userId};
 const valid=()=>startupScope.current===scope&&currentStoreScope.current.userId===userId;
 startupRead(signal=>supabase.from('profiles').select('*').eq('id',userId).single().abortSignal(signal))
  .then(({data})=>{if(!valid())return;if(data?.id!==userId)throw Error('Perfil indisponível');setProfile(data);setStartup(old=>({...old,profile:'ready'}))})
  .catch(()=>{if(valid())setStartup(old=>({...old,profile:'error'}))});
 // Membership is authorized by the server RPC; no dependency on the profile query.
 loadStores().catch(()=>{});
 return()=>{if(startupScope.current===scope)startupScope.current=null};
},[session?.user?.id,startupRetry]);""")
change("""async function loadStores(){
 if(!session?.user?.id)return;
 const userId=session.user.id;
 const {data,error}=await supabase.rpc('pitacco_my_merchant_stores');
 if(currentStoreScope.current.userId!==userId)return;
 if(error)throw error;
 const rows=Array.isArray(data)?data:[];
 const old=currentStoreScope.current.storeId;
 const next=nativeAvailable()?windowsStore(storage,userId,rows,old):rows.some(store=>store.id===old)?old:rows[0]?.id||'';
 setStores(rows);
 if(old!==next){currentStoreScope.current={storeId:next,userId};clearStoreData();setIncidentCount(0);setSelected(next)}
 if(nativeAvailable()&&next)saveWindowsStore(storage,userId,next);
}""","""async function loadStores(){
 if(!session?.user?.id)return;
 const userId=session.user.id,scope=startupScope.current;
 if(!scope||scope.userId!==userId)return;
 if(storeRequest.current?.scope===scope)return storeRequest.current.promise;
 const valid=()=>startupScope.current===scope&&currentStoreScope.current.userId===userId;
 const request={scope};
 request.promise=(async()=>{
  try{
   const {data}=await startupRead(signal=>supabase.rpc('pitacco_my_merchant_stores').abortSignal(signal));
   if(!valid())return;
   if(!Array.isArray(data))throw Error('Resposta de estabelecimentos indisponível');
   const rows=data,old=currentStoreScope.current.storeId;
   const next=nativeAvailable()?windowsStore(storage,userId,rows,old):rows.some(store=>store.id===old)?old:rows[0]?.id||'';
   setStores(rows);
   if(old!==next){currentStoreScope.current={storeId:next,userId};clearStoreData();setIncidentCount(0);setSelected(next)}
   if(nativeAvailable()&&next)saveWindowsStore(storage,userId,next);
   setStartup(state=>({...state,stores:'ready'}));
  }catch(error){if(valid())setStartup(state=>({...state,stores:state.stores==='ready'?'ready':'error'}));throw error}
  finally{if(storeRequest.current===request)storeRequest.current=null}
 })();
 storeRequest.current=request;return request.promise;
}""")
change("""useEffect(()=>{if(profile&&session?.user?.id===profile.id){loadStores().catch(e=>{if(currentStoreScope.current.userId===session.user.id)setMessage(e.message||String(e))});loadCourier()}},[profile,session?.user?.id]);""","""useEffect(()=>{if(profile?.role==='entregador'&&session?.user?.id===profile.id)loadCourier()},[profile?.id,profile?.role,session?.user?.id]);""")
# Preserve existing data loads, but token refresh alone no longer repeats delivery and identity reads.
change("useEffect(()=>{if(session&&profile)loadDeliveries()},[session,profile,selected]);","useEffect(()=>{if(session?.user?.id===profile?.id&&profile&&selected||profile?.role==='entregador'&&session?.user?.id===profile.id)loadDeliveries()},[session?.user?.id,profile?.id,profile?.role,selected]);")
change("if(!supabase)return <SetupConnection/>;","""if(!supabase)return <SetupConnection/>;
if(session&&(startup.userId!==session.user.id||startup.profile!=='ready'||startup.stores!=='ready')){
 const failed=startup.userId===session.user.id&&(startup.profile==='error'||startup.stores==='error');
 return <main className="merchant-startup" aria-busy={!failed}>
  <img src="/pitacco-brand-013.svg" alt="Pitacco"/>
  {failed?<><h2>Não foi possível carregar suas lojas</h2><p role="alert">Não conseguimos consultar seus estabelecimentos agora. Seu vínculo pode estar intacto.</p><button type="button" onClick={()=>setStartupRetry(n=>n+1)}>Tentar novamente</button><button type="button" className="secondary" onClick={()=>supabase.auth.signOut()}>Sair da conta</button></>:<><span className="merchant-startup-spinner" aria-hidden="true"/><h2>Carregando seu estabelecimento</h2><p role="status">Estamos consultando sua conta e suas lojas.</p></>}
 </main>;
}""")
p.write_text(s,encoding='utf-8')
