"""Mount the Android orders-only experience with the canonical merchant operations."""
from pathlib import Path
p=Path('web/src.jsx')
s=p.read_text(encoding='utf-8')
assert s.count('function App(){')==1
s="import MobileOrders,{ordersAppMode} from './MobileOrders.jsx';\n"+s.replace('function App(){','function MerchantApp(){',1)
s="import {mobileDiagnosticFetch} from './mobileConnectionDiagnostics.mjs';\n"+s
a0="const nativeLogin=nativeAvailable()?windowsRememberLogin(storage):null;"
assert s.count(a0)==1,'Expected native session adapter'
s=s.replace(a0,"const nativeLogin=nativeAvailable()?windowsRememberLogin(storage):ordersAppMode()&&mobileNative()?windowsRememberLogin(storage,'android'):null;",1)
a='createClient(url,key,nativeLogin?'
assert s.count(a)==1,'Expected shared API client'
s=s.replace(a,"createClient(url,key,ordersAppMode()?{global:{fetch:mobileDiagnosticFetch()},auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:false,...(nativeLogin?{storage:nativeLogin.storage}:{})}}:nativeLogin?",1)
s="import StaffSessionGate from './StaffSessionGate.jsx';\nimport StaffInviteJoin from './StaffInviteJoin.jsx';\nimport {mobileNative} from './mobilePrintBridge.mjs';\n"+s
s+="\nfunction App(){const legacy=()=>ordersAppMode()?<MobileOrders client={supabase} nativeLogin={nativeLogin}/>:<MerchantApp/>;if(import.meta.env.VITE_PITACCO_STAFF_STAGING!=='1'||!supabase)return legacy();if(!nativeAvailable()&&!ordersAppMode()&&new URLSearchParams(location.search).get('pitacco_staff_join')==='1')return <StaffInviteJoin client={supabase}/>;return <StaffSessionGate client={supabase} legacy={legacy} nativeLogin={nativeLogin} ordersDevice={ordersAppMode()&&mobileNative()&&!nativeAvailable()}/>;}\n"
p.write_text(s,encoding='utf-8')
p=Path('web/Operations.jsx')
s=p.read_text(encoding='utf-8')
assert s.count("navigationKey}){")==1
s=s.replace("navigationKey}){","navigationKey,ordersOnly=false,onMobileArrivals,onMobileCopy,onMobileStatus}){",1)
assert s.count('const desktop=nativeAvailable(),')==1
s=s.replace('const desktop=nativeAvailable(),','const desktop=!ordersOnly&&nativeAvailable(),',1)
s=s.replace('popupLayout={desktop}','popupLayout={desktop||ordersOnly} mobileLayout={ordersOnly}',1)
s=s.replace('onNewOrder={desktop&&manager?','onNewOrder={(desktop||ordersOnly)&&manager?',1)
# Never expose browser print or Windows queue requests in the companion.
import re
s,n=re.subn(r'onReprint=\{id=>\{if\(desktop\)\{void act\(\(\)=>reprint\(id\)\);return;\}const order=orders.find\(o=>o.id===id\);if\(order\)printBrowserOrder\(order\);\}\}',"onReprint={ordersOnly?(onMobileCopy?id=>{const order=orders.find(o=>o.id===id);if(order?.status==='accepted')onMobileCopy(id,visibleOrderNo(order));}:undefined):id=>{if(desktop){void act(()=>reprint(id));return;}const order=orders.find(o=>o.id===id);if(order)printBrowserOrder(order);}}",s,count=1)
assert n==1,'Print callback changed'
s=s.replace("manager&&!desktop&&view==='Pedidos'&&navigationSection!=='history'","manager&&!desktop&&!ordersOnly&&view==='Pedidos'&&navigationSection!=='history'",1)
# Only the companion uses its own sequential recorded alert. Keep Windows and ordinary web audio unchanged.
a="}else if(audio.current?.state==='running'){"
assert s.count(a)==1,'Order arrival audio branch changed'
s=s.replace(a,"}else if(ordersOnly){onMobileArrivals?.(fresh);}else if(audio.current?.state==='running'){",1)
# The companion has its own sound toggle and connection indicator in the gear/header.
a="{manager&&!desktop&&['Painel','Pedidos'].includes(view)&&soundControl}"
assert s.count(a)==1,'Legacy web sound toggle changed'
s=s.replace(a,"{manager&&!desktop&&!ordersOnly&&['Painel','Pedidos'].includes(view)&&soundControl}",1)
a="{!(desktop&&view==='Pedidos')&&<div className=\"connection-bar\">"
assert s.count(a)==1,'Connection banner changed'
s=s.replace(a,"{!ordersOnly&&!(desktop&&view==='Pedidos')&&<div className=\"connection-bar\">",1)
a=' const rpc=async(name,args)=>'
assert s.count(a)==1,'Operations RPC anchor changed'
s=s.replace(a," const [mobileSyncError,setMobileSyncError]=useState('');\n useEffect(()=>{if(ordersOnly)onMobileStatus?.({storeId,status,error:mobileSyncError})},[ordersOnly,onMobileStatus,storeId,status,mobileSyncError]);\n"+a,1)
# Separate polling failures from user action failures on Android only.
a="    setStatus(supplemental?"
assert s.count(a)==1,'Order refresh success changed'
s=s.replace(a,"    if(ordersOnly)setMobileSyncError('');\n"+a,1)
a="setStatus('Sincronização pendente · nova tentativa automática');setError(e.message||String(e));"
assert s.count(a)==1,'Order refresh failure changed'
s=s.replace(a,"setStatus('Sincronização pendente · nova tentativa automática');if(ordersOnly)setMobileSyncError('Não foi possível atualizar os pedidos. Nova tentativa automática em instantes.');else setError(e.message||String(e));",1)
p.write_text(s,encoding='utf-8')
p=Path('web/Pedidos.jsx')
s=p.read_text(encoding='utf-8')
# Hide all manual print actions where a callback is not supplied.
lines=s.splitlines()
for i,line in enumerate(lines):
 if 'className="secondary pedidos-card-print"' in line and 'onReprint(o.id)' in line:
  if line.lstrip().startswith('<button'):lines[i]=line.replace('<button','{onReprint&&<button',1)+'}'
  else:lines[i]=line.replace("stage(o)==='completed'&&","onReprint&&stage(o)==='completed'&&",1)
 if "{current.status==='accepted'&&<button" in line and 'onReprint(current.id)' in line:lines[i]=line.replace("{current.status===","{onReprint&&current.status===",1)
p.write_text('\n'.join(lines)+'\n',encoding='utf-8')

# Reuse precisely the original bell generated by the Windows build and the
# approved voice source, including in web-only builds (no FFmpeg required).
import base64,hashlib,shutil
target=Path('web/mobile-order-audio')
target.mkdir(exist_ok=True)
shutil.copyfile('web/src-tauri/src/order-alert.wav',target/'bell.wav')
voice=base64.b64decode(Path('revisions/0.12/approved-merchant-voice.opus.b64').read_text(encoding='ascii').strip(),validate=True)
assert hashlib.sha256(voice).hexdigest()=='df56b901ec979ffbe5367b930f2e77c7972320094e10ece83d82ec4de065a7b5'
(target/'voice.ogg').write_bytes(voice)
