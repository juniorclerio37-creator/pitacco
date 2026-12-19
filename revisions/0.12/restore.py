"""Restore preserved 0.11 source and apply incremental, readable revisions."""
import base64,hashlib,pathlib,zipfile,io,shutil
encoded=''.join(p.read_text() for p in sorted(pathlib.Path('source').glob('*.b64')))
data=base64.b64decode(encoded,validate=True)
assert hashlib.sha256(data).hexdigest()=='bd8ad5b51edb6106d6f1b2a9cdecc916950411899a0c5311ce4be37d732ce504'
with zipfile.ZipFile(io.BytesIO(data)) as z:z.extractall('restored')
root=pathlib.Path('restored/Pitacco-v0.11')
for name in ['web','android','docs']:shutil.copytree(root/name,name,dirs_exist_ok=True)
shutil.copytree('updates/0.11.1/web','web',dirs_exist_ok=True)
for name in ['web','android','docs']:shutil.copytree(pathlib.Path('revisions/0.12')/name,name,dirs_exist_ok=True)
for file in ['package.json','package-lock.json','src-tauri/tauri.conf.json','src-tauri/Cargo.toml','src-tauri/Cargo.lock']:
 p=pathlib.Path('web')/file;text=p.read_text()
 if file.endswith('Cargo.lock'):
  for previous in ['0.11.0','0.11.1']:text=text.replace('name = "deliverygestor-desktop"\nversion = "'+previous+'"','name = "deliverygestor-desktop"\nversion = "0.12.0"')
 else:
  for previous in ['0.11.0','0.11.1']:text=text.replace(previous,'0.12.0')
 p.write_text(text)

# Apply the Windows spooler buffer fix after all source overlays.
import subprocess,sys
subprocess.run([sys.executable,'revisions/0.12/fix_printer_122.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/add_printer_ui_013.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/add_test_print_013.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/sync_receipt_templates_013.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/add_advanced_print_013.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/add_fideliza_016.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/reorganize_navigation_017.py'],check=True)
subprocess.run([sys.executable,'revisions/0.12/add_customers_034.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/improve_subscription_018.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/add_menu_studio_019.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/add_store_profile_020.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/add_theme_021.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/add_whatsapp_022.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/apply_approved_receipt_027.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/add_courier_finance_029.py'],check=True)
subprocess.run([sys.executable,'revisions/0.12/receipt_visibility_030.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/printer_experience_031.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/print_device_controls_033.py'],check=True)

# Pitacco 0.13: visual layout of four approved workspaces; preserves business logic.
subprocess.run([sys.executable,'revisions/0.12/apply_four_workspaces_035.py'],check=True)

# Owner-only release center, after navigation and theme overlays.
subprocess.run([sys.executable,'revisions/0.12/add_release_center_036.py'],check=True)

# Native update-check feedback, no unsigned installer execution.
subprocess.run([sys.executable,'revisions/0.12/add_update_check_037.py'],check=True)

# Separate admin and store workspaces, shared Windows executable.
subprocess.run([sys.executable,'revisions/0.12/separate_admin_shell_038.py'],check=True)

# Unified tenant workspaces and human-readable order references.
subprocess.run([sys.executable,'revisions/0.12/polish_store_workspaces_039.py'],check=True)

# Printer failure does not take down the orders feed.
subprocess.run([sys.executable,'revisions/0.12/isolate_print_sync_040.py'],check=True)

# Store logo overlay is deferred until its target is stable; do not block builds.

# Apply the unified store visual hierarchy after all business logic overlays.
subprocess.run([sys.executable,'revisions/0.12/layout_unificado_042.py'],check=True)

# Rebuild workspace structure after legacy overlays, keeping operational components.
# Temporarily disable rebuild_workspaces_043.py: Windows #176 blanks after startup; investigate before re-enabling.

# Notify with bell + voice only for orders arriving after initial synchronization.
subprocess.run([sys.executable,'revisions/0.12/new_order_voice_044.py'],check=True)

# Mount new orders UI with real backend callbacks and isolated styling.
subprocess.run([sys.executable,'revisions/0.12/mount_orders_045.py'],check=True)

# Apply uploaded four-screen design language to live components without demo data.
subprocess.run([sys.executable,'revisions/0.12/adapt_supplied_layout_046.py'],check=True)

# Real courier search and printer sector editing, using existing database tables.
subprocess.run([sys.executable,'revisions/0.12/functional_courier_printer_047.py'],check=True)

# Mount advanced courier rate settings and persisted HTML receipt editor.
subprocess.run([sys.executable,'revisions/0.12/advanced_rates_html_048.py'],check=True)

# Consolidated courier workspace: real data and existing backend operations.
subprocess.run([sys.executable,'revisions/0.12/mount_courier_workspace_049.py'],check=True)

# Windows only: orders, kitchen and printing. Full administration stays on the website.
subprocess.run([sys.executable,'revisions/0.12/windows_orders_only_050.py'],check=True)

# Hosted dashboards use the official public Supabase project and show email/password login.
subprocess.run([sys.executable,'revisions/0.12/hosted_login_051.py'],check=True)

# Explain email confirmation accurately and guide existing accounts to login.
subprocess.run([sys.executable,'revisions/0.12/auth_signup_feedback_052.py'],check=True)

# Compact orange navigation for mobile web; keep desktop and all workflows.
subprocess.run([sys.executable,'revisions/0.12/mobile_orange_nav_053.py'],check=True)

# Compile platform administration as a separate website, outside the store bundle.
subprocess.run([sys.executable,'revisions/0.12/separate_public_portals.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/merchant_reference_layout.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/mount_storefront_settings.py'],check=True)

subprocess.run([sys.executable,'revisions/0.12/ifood_merchant_orders.py'],check=True)

# Modern order intake and a Windows-native chime; preserve the print subsystem.
subprocess.run([sys.executable,'revisions/0.12/windows_order_intake.py'],check=True)

# Final merchant navigation change: keep assistance in its own page and dispatch in Deliveries.
subprocess.run([sys.executable,'revisions/0.12/finalize_merchant_navigation.py'],check=True)

# New storefront design studio only on web, preserving desktop order/print workflow.
subprocess.run([sys.executable,'revisions/0.12/mount_store_design_studio.py'],check=True)

# First-run wizard and server-backed diagnostics; never modifies existing orders.
subprocess.run([sys.executable,'revisions/0.12/mount_launch_wizard.py'],check=True)

# Printer tests remain native-only; website uses explicit browser print dialog.
subprocess.run([sys.executable,'revisions/0.12/finalize_web_manual_print.py'],check=True)

# Confirm printer paper only in Windows; never convert spooler submission to print success.
subprocess.run([sys.executable,'revisions/0.12/add_windows_paper_confirmation.py'],check=True)

# Opening hours: web-only merchant configuration, independent of scheduled-order slots.
subprocess.run([sys.executable,'revisions/0.12/mount_store_opening_hours.py'],check=True)
# Windows keeps every authorized management module and restores the Brendi-style thermal preview.
subprocess.run([sys.executable,'revisions/0.12/enable_windows_modules_preview.py'],check=True)
# Keep Windows operations alive while other modules navigate; show build version and print access.
subprocess.run([sys.executable,'revisions/0.12/windows_navigation_diagnostics_0123.py'],check=True)
# Test-only delivery association in both web and Windows app.
subprocess.run([sys.executable,'revisions/0.12/enable_single_test_courier.py'],check=True)
# Respect iFood's ready vs terminal events; never mark courier delivered from kitchen preparation.
subprocess.run([sys.executable,'revisions/0.12/ifood_not_completed_on_ready.py'],check=True)
# Keep the repaired automatic print queue and reprint feedback visible in the Windows app.
subprocess.run([sys.executable,'revisions/0.12/windows_print_feedback_0126.py'],check=True)
# Natural locally cached studio/neural voice, imported once by the merchant; existing approved bell unchanged.
subprocess.run([sys.executable,'revisions/0.12/windows_natural_voice_0127.py'],check=True)
# Restore reliable merchant Windows alert and offer settings on orders/configuration screens.
subprocess.run([sys.executable,'revisions/0.12/fix_windows_merchant_alert_0128.py'],check=True)
# Embed the sole approved merchant voice and 5 bells into the signed Windows executable.
subprocess.run([sys.executable,'revisions/0.12/embed_merchant_audio_0129.py'],check=True)
# Move all sound controls to Configurações; keep Pedidos focused on cards.
subprocess.run([sys.executable,'revisions/0.12/clean_windows_order_screen_0130.py'],check=True)
# Native Windows order monitor works even when the WebView is minimized.
subprocess.run([sys.executable,'revisions/0.12/native_background_order_alert_0131.py'],check=True)
for relative in ['package.json','package-lock.json','src-tauri/tauri.conf.json','src-tauri/Cargo.toml','src-tauri/Cargo.lock']:
 p=pathlib.Path('web')/relative
 value=p.read_text(encoding='utf-8')
 if relative.endswith('Cargo.lock'):
  value=value.replace('name = "deliverygestor-desktop"\nversion = "0.12.0"', 'name = "deliverygestor-desktop"\nversion = "0.12.35"')
 else:
  value=value.replace('"0.12.0"', '"0.12.35"')
 p.write_text(value,encoding='utf-8')

# Menu importador web: qualquer loja com permissão pode importar sem afetar o app Windows.
subprocess.run([sys.executable,'revisions/0.12/mount_universal_menu_import.py'],check=True)

# Show the new version number in the existing Windows status/diagnostics UI.
ui=pathlib.Path('web/src.jsx')
content=ui.read_text(encoding='utf-8')
if 'Pitacco Windows v0.12.10' in content:
 ui.write_text(content.replace('Pitacco Windows v0.12.10','Pitacco Windows v0.12.35'),encoding='utf-8')

# Shared delivery geometry is advisory in the UI; the server still validates every quote.
shutil.copyfile("supabase/functions/delivery-quote/coverage-geometry.mjs","web/deliveryCoverageGeometry.mjs")

# Approved thermal artwork and font sizes, using the existing spooler queue.
subprocess.run([sys.executable,'revisions/0.12/graphical_receipt_0132.py'],check=True)

# Restore the manager-only Fiado workspace after navigation overlays.
subprocess.run([sys.executable,'revisions/0.12/restore_fiado_navigation.py'],check=True)

# Final shared merchant menu: stable routes, direct internal tabs, favorites and mobile shortcuts.
subprocess.run([sys.executable,'revisions/0.12/merchant_navigation_v2.py'],check=True)

# Approved mobile and desktop merchant redesign.
subprocess.run([sys.executable,'revisions/0.12/merchant_modern_0133.py'],check=True)

# Settings are accessed through the canonical merchant navigation only.
# Remove the old cross-module toolbar after all overlays. Keep route IDs,
# permissions, workspaces and legacy deep links intact.
import re
ui=pathlib.Path('web/src.jsx')
content=ui.read_text(encoding='utf-8')
pattern=r"\{\['Minha Loja','Configurações','Agendamento','Área de entrega','Pagamentos da loja','Aparência do cardápio','Horário de funcionamento'\]\.includes\(tab\)&&active&&<div className=\"store-settings-tabs\"[\s\S]*?</div>\}"
matches=list(re.finditer(pattern,content))
assert len(matches)==1, f'Expected one legacy store settings toolbar, found {len(matches)}'
legacy=matches[0].group()
for target in ['Minha Loja','Configurações','Agendamento','Área de entrega','Pagamentos da loja','Aparência do cardápio','Horário de funcionamento']:
 assert "setTab('"+target+"')" in legacy, f'Unexpected toolbar: {target}'
content=content[:matches[0].start()]+content[matches[0].end():]
ui.write_text(content,encoding='utf-8')

# Shared merchant header action and cross-session canonical store refresh.
subprocess.run([sys.executable,'revisions/0.12/integration_review_0135.py'],check=True)

# Consent and communications are shared by browser and Windows. No merchant AI module is mounted.
subprocess.run([sys.executable,'revisions/0.12/mount_control_center.py'],check=True)

# Isolate tenant transitions after all merchant and native overlays.
subprocess.run([sys.executable,'revisions/0.12/windows_store_switch_0136.py'],check=True)

# Preserve immutable saved print receipts across updates and repeated cloud claims.
subprocess.run([sys.executable,'revisions/0.12/print_replay_0137.py'],check=True)

# Bundle pinned Leaflet instead of injecting external CDN scripts at runtime.
subprocess.run([sys.executable,'revisions/0.12/bundle_leaflet_0138.py'],check=True)

# Keep only the official Pitacco thermal receipt. Remove obsolete merchant
# HTML editor and historical failure-summary panel after all older overlays.
printing=pathlib.Path('web/Operations.jsx')
content=printing.read_text(encoding='utf-8')
editor=r"\{manager&&<PrinterPanelBoundary><ReceiptEditor\b[^>]*?/></PrinterPanelBoundary>\}"
attention=r"\{desktop&&jobs\.some\(j=>\['error','uncertain'\]\.includes\(j\.state\)\)&&<div className=\"panel\"><h3>Atenção à impressão</h3>[\s\S]*?</div>\}"
for pattern in [editor,attention]:
 content,count=re.subn(pattern,'',content)
 assert count==1, f'Unexpected legacy printing panel: {pattern} ({count})'
for name in ['ReceiptEditor','PrinterPanelBoundary']:
 content,count=re.subn(r"^import "+name+r" from ['\"]\./"+name+r"\.jsx['\"];\r?\n",'',content,flags=re.M)
 assert count==1, f'Unexpected legacy printing import: {name}'
printing.write_text(content,encoding='utf-8')

# iFood readiness remains a local kitchen step until the official event returns.
p=pathlib.Path('web/Pedidos.jsx')
s=p.read_text(encoding='utf-8')
old='{stage(o)===\'ready\'&&delivery?.logistics_provider===\'marketplace\'&&<span className="pedidos-partner-wait" role="status">{popupLayout&&<Truck size={17} aria-hidden="true"/>}Aguardando coleta pelo parceiro</span>}'
new='{stage(o)===\'ready\'&&o.source===\'ifood\'&&o.receipt?.ifood_status===\'CONFIRMED\'&&<span role="status">Aguardando confirmação de pronto pelo iFood</span>}{stage(o)===\'ready\'&&delivery?.logistics_provider===\'marketplace\'&&(o.source!==\'ifood\'||o.receipt?.ifood_status!==\'CONFIRMED\')&&<span className="pedidos-partner-wait" role="status">{popupLayout&&<Truck size={17} aria-hidden="true"/>}Aguardando coleta pelo parceiro</span>}'
assert s.count(old)==1, 'iFood ready badge anchor changed'
p.write_text(s.replace(old,new),encoding='utf-8')

# Optional per-store kitchen confirmation.
subprocess.run([sys.executable,'revisions/0.12/ready_confirmation.py'],check=True)

# Merchant startup: bounded reads and correct loading state.
subprocess.run([sys.executable,'revisions/0.12/merchant_startup.py'],check=True)

# Native session retention and official release identification.
subprocess.run([sys.executable,'revisions/0.12/windows_login_release_0139.py'],check=True)

# Optional independent kitchen printing.
subprocess.run([sys.executable,'revisions/0.12/kitchen_print_0140.py'],check=True)

# Windows only: a single direct order creation action in the live board header.
# Do not change cards, order state handling, or the browser sidebar.
p=pathlib.Path('web/Operations.jsx')
s=p.read_text(encoding='utf-8')
old='<Pedidos merchantLayout={!desktop} client={client}'
assert s.count(old)==1, 'Windows new order header mount anchor changed'
p.write_text(s.replace(old,"<Pedidos onNewOrder={desktop&&manager?()=>onNavigate('Novo Pedido'):undefined} merchantLayout={!desktop} client={client}",1),encoding='utf-8')

# Never resume old automatic print jobs before verifying their current order status.
subprocess.run([sys.executable,'revisions/0.12/print_current_orders_0141.py'],check=True)

# Windows-only identity and compact order controls, after legacy overlays.
subprocess.run([sys.executable,'revisions/0.12/windows_brand_compact_0142.py'],check=True)

# Companion app overlay after the Windows-only brand and authenticated spooler health.
subprocess.run([sys.executable,'revisions/0.12/mobile_orders_0142.py'],check=True)

# Read-only metadata for current Windows printer health (no queue or spooler mutation).
subprocess.run([sys.executable,'revisions/0.12/windows_print_indicator_0143.py'],check=True)

# One team workspace, after the historical navigation/auth overlays.
# Retain the server's independent authorization paths for staff and store management.
ui=pathlib.Path('web/src.jsx')
content=ui.read_text(encoding='utf-8')
pattern=r"\{tab==='Equipe'&&active&&manager&&<><StaffAccessProfiles\b[^>]*?/>[^\n]*?Acessos vinculados[^\n]*?</>\}"
matches=list(re.finditer(pattern,content))
assert len(matches)==1, f'Expected one legacy team workspace ({len(matches)})'
replacement="""{tab==='Equipe'&&active&&manager&&<StaffAccessProfiles key={selected} client={supabase} storeId={selected} members={members} currentUserId={session.user.id} currentUserName={profile?.full_name||profile?.email||session.user.email} onMembersChanged={loadDetails}/>}"""
content=content[:matches[0].start()]+replacement+content[matches[0].end():]
ui.write_text(content,encoding='utf-8')

# Isolated OAuth return screen, after legacy app overlays.
ui=pathlib.Path('web/src.jsx')
content=ui.read_text(encoding='utf-8')
anchor=".render(<WorkspaceBoundary><App/></WorkspaceBoundary>);"
assert content.count(anchor)==1, 'Merchant OAuth callback mount anchor changed'
content="import {captureMercadoPagoCallback,MercadoPagoOAuthCallback} from './MerchantMercadoPagoSetup.jsx';\nimport {isMpCallback} from './mercadoPagoOAuthBrowser.mjs';\n"+content
# Provider callback code must not be consumed as a Supabase auth code.
anchor_client='detectSessionInUrl:false}}:undefined):null;'
assert content.count(anchor_client)==1, 'Auth client callback anchor changed'
content=content.replace(anchor_client, 'detectSessionInUrl:false}}:isMpCallback(window.location)?{auth:{detectSessionInUrl:false}}:undefined):null;',1)
content=content.replace(anchor,".render(<WorkspaceBoundary>{captureMercadoPagoCallback()?<MercadoPagoOAuthCallback client={supabase}/>:<App/>}</WorkspaceBoundary>);",1)
ui.write_text(content,encoding='utf-8')

# Explicit sign-out from a native merchant device must not revoke other devices.
ui=pathlib.Path('web/src.jsx')
content=ui.read_text(encoding='utf-8')
content=content.replace('supabase.auth.signOut()', "supabase.auth.signOut(nativeLogin?{scope:'local'}:undefined)")
ui.write_text(content,encoding='utf-8')

# Apply the shared receipt preference after all historical print overlays.
printing=pathlib.Path('web/Operations.jsx')
content=printing.read_text(encoding='utf-8')
content="import StoreDeliveryPrintSwitch from './StoreDeliveryPrintSwitch.jsx';\nimport {openStoreBrowserPrint} from './browserReceipt.mjs';\n"+content
anchor='<h3>Impressão manual no navegador</h3>'
assert content.count(anchor)==1, 'Browser receipt settings anchor changed'
content=content.replace(anchor,anchor+'{manager&&<StoreDeliveryPrintSwitch key={storeId} client={client} storeId={storeId}/>}',1)
anchor='if(order)printBrowserOrder(order);'
assert content.count(anchor)==1, 'Browser print action anchor changed'
content=content.replace(anchor,"if(order)void openStoreBrowserPrint(order,visibleOrderNo(order),storeName,client,storeId).catch(e=>setError(e.message||String(e)));",1)
printing.write_text(content,encoding='utf-8')

# Read-only exact-order refresh after a confirmed 99Food merchant action.
subprocess.run([sys.executable,'revisions/0.12/food99_step_refresh.py'],check=True)


# Production 99Food native logistics: after all historical overlays.
# Existing iFood readiness and dispatch protections remain intact.
p=pathlib.Path('web/Pedidos.jsx')
s=p.read_text(encoding='utf-8')
def replace_native99(old,new):
 global s
 assert s.count(old)==1, f'99Food native logistics anchor changed: {old[:100]}'
 s=s.replace(old,new,1)
s="import {native99FoodBadge,native99FoodLogistics,allowOwnAssignment} from './native99FoodLogistics.mjs';\n"+s
replace_native99("const deliveryType=(order,delivery)=>{\n","const deliveryType=(order,delivery)=>{\n const native=native99FoodBadge(order);if(native)return native;\n")
replace_native99("!iFoodProviderClosed(order)&&delivery?.logistics_provider==='loja'&&delivery.status==='pendente'","!iFoodProviderClosed(order)&&allowOwnAssignment(order,delivery)&&delivery.status==='pendente'")
replace_native99("stage(o)==='ready'&&delivery?.logistics_provider==='marketplace'&&(o.source!=='ifood'","stage(o)==='ready'&&(delivery?.logistics_provider==='marketplace'||native99FoodLogistics(o)==='marketplace')&&(o.source!=='ifood'")
replace_native99("stage(current)==='ready'&&currentDelivery?.logistics_provider==='marketplace'","stage(current)==='ready'&&(currentDelivery?.logistics_provider==='marketplace'||native99FoodLogistics(current)==='marketplace')")
p.write_text(s,encoding='utf-8')


# Route only authorized real 99Food orders into the distinct production queue.
p=pathlib.Path('web/Operations.jsx')
s=p.read_text(encoding='utf-8')
def replace_prod99(old,new):
 global s
 assert s.count(old)==1, f'99Food production action anchor changed: {old[:100]}'
 s=s.replace(old,new,1)
s="import {native99FoodLogistics,canMarkOrderReady,fetchProduction99Capabilities} from './native99FoodLogistics.mjs';\n"+s
replace_prod99(" const rpc=async(name,args)=>",""" const [production99Caps,setProduction99Caps]=useState({store:null,ids:[]});
 const production99Key=orders.filter(o=>o.store_id===storeId&&native99FoodLogistics(o)&&['pending','accepted'].includes(o.status)&&o.preparation_status==='preparing'&&[100,200].includes(o.receipt?.provider_status)).map(o=>o.id).sort().join(',');
 useEffect(()=>{
  let live=true,busy=false;
  setProduction99Caps({store:storeId,ids:[]});
  if(!manager||!storeId||!production99Key)return;
  async function refreshCaps(){
   if(!live||busy)return;busy=true;
   try{
    const ids=await fetchProduction99Capabilities(client,storeId,production99Key.split(','));
    if(live)setProduction99Caps({store:storeId,ids});
   }catch{if(live)setProduction99Caps({store:storeId,ids:[]})}finally{busy=false}
  }
  void refreshCaps();const timer=setInterval(refreshCaps,5000);
  return()=>{live=false;clearInterval(timer)};
 },[client,storeId,manager,production99Key]);
 const production99Allowed=id=>production99Caps.store===storeId&&production99Caps.ids.includes(id);
 async function request99Preparation(order,action){
  if(order?.source!=='99food'||order.store_id!==storeId)throw Error('Pedido indisponível.');
  const production=order.receipt?.environment==='production';
  if(production&&!production99Allowed(order.id))throw Error('Integração de produção ainda não liberada.');
  const result=await rpc(production?'pitacco_99food_production_request':'pitacco_99food_request_preparation',{p_order:order.id,p_action:action});
  if(['review','uncertain'].includes(result?.status))throw Error('A ação 99Food precisa de reconciliação. Não reenvie.');
  return production&&['reserved','acknowledged','committed'].includes(result?.status)?{status:'claimed'}:result;
 }
 const rpc=async(name,args)=>""")
replace_prod99("await rpc('pitacco_99food_request_preparation',{p_order:id,p_action:'confirm'})","await request99Preparation(orders.find(o=>o.id===id&&o.store_id===storeId),'confirm')")
replace_prod99("await rpc('pitacco_99food_request_preparation',{p_order:order.id,p_action:'ready'})","await request99Preparation(order,'ready')")
replace_prod99("if(!order||order.status!=='accepted'||stage(order)!=='preparing')throw Error('Pedido não está mais em preparo.');","if(!order||!canMarkOrderReady(order,stage(order),production99Allowed(order.id)))throw Error('Pedido não está mais apto à confirmação de preparo.');")
replace_prod99("if(!order||order.status!=='accepted'||stage(order)!=='preparing'){setReadyCheck(null);setError('Pedido não está mais em preparo.');return;}","if(!order||!canMarkOrderReady(order,stage(order),production99Allowed(order.id))){setReadyCheck(null);setError('Pedido não está mais apto à confirmação de preparo.');return;}")
replace_prod99("onAccept99Food={id=>act(async()=>{","production99Allowed={production99Allowed} onAccept99Food={id=>act(async()=>{")
p.write_text(s,encoding='utf-8')
p=pathlib.Path('web/Pedidos.jsx')
s=p.read_text(encoding='utf-8')
replace_prod99("onAccept99Food,onAcceptIfood","onAccept99Food,production99Allowed=()=>false,onAcceptIfood")
for name in ('o','current'):
 old=f"{name}.source==='99food'&&{name}.status==='pending'&&{name}.receipt?.provider_sandbox===true&&{name}.receipt?.is_test===true"
 new=f"{name}.source==='99food'&&{name}.status==='pending'&&(({name}.receipt?.provider_sandbox===true&&{name}.receipt?.is_test===true)||production99Allowed({name}.id))"
 replace_prod99(old,new)
# Do not offer Ready for a production order before explicit server capability.
replace_prod99("stage(o)==='preparing'&&<button type=\"button\" className=\"primary pedidos-step-button\"","canMarkOrderReady(o,stage(o),production99Allowed(o.id))&&<button type=\"button\" className=\"primary pedidos-step-button\"")
replace_prod99("stage(current)==='preparing'&&current.status==='accepted'&&<button className=\"primary\"","canMarkOrderReady(current,stage(current),production99Allowed(current.id))&&<button className=\"primary\"")
p.write_text(s,encoding='utf-8')


# Read-only native partner status, scoped to the current merchant board.
p=pathlib.Path('web/Pedidos.jsx')
s=p.read_text(encoding='utf-8')
replace_prod99("import {native99FoodBadge,native99FoodLogistics,allowOwnAssignment}","import {native99FoodBadge,native99FoodLogistics,allowOwnAssignment,partnerStatusLabel,scopedPartnerSnapshots,native99FoodBoardStage,native99FoodRider,canMarkOrderReady}")
replace_prod99("function DeliveryBadge({order,delivery}){","function DeliveryBadge({order,delivery,partnerSnapshot}){\n const partnerLabel=partnerStatusLabel(order,partnerSnapshot);\n if(partnerLabel)return <span className=\"pedidos-delivery-badge\" data-delivery=\"partner\"><Bike size={15} aria-hidden=\"true\"/>{partnerLabel}</span>;")
replace_prod99(" const [actingOrder,setActingOrder]=useState(null);",""" const [partnerView,setPartnerView]=useState({store:null,key:'',rows:{}});
 const partnerKey=[...new Set(orders.filter(o=>o.store_id===storeId&&o.status==='accepted'&&o.preparation_status!=='completed'&&native99FoodLogistics(o)==='marketplace').map(o=>o.id))].sort().join(',');
 useEffect(()=>{
  let stopped=false,running=false;
  if(!client||!storeId||!partnerKey){setPartnerView({store:storeId,key:partnerKey,rows:{}});return;}
  const ids=partnerKey.split(',');
  async function refreshPartner(){
   if(stopped||running)return;running=true;
   try{
    const rows=[];
    for(let i=0;i<ids.length;i+=100){
     const {data,error}=await client.rpc('pitacco_99food_partner_statuses',{p_store:storeId,p_orders:ids.slice(i,i+100)});
     if(stopped||error||!Array.isArray(data))return;
     rows.push(...data);
    }
    if(!stopped)setPartnerView({store:storeId,key:partnerKey,rows:scopedPartnerSnapshots(rows,ids)});
   }catch{}finally{running=false}
  }
  const visible=()=>{if(document.visibilityState==='visible')void refreshPartner()};
  void refreshPartner();const timer=setInterval(visible,3000);
  document.addEventListener('visibilitychange',visible);window.addEventListener('focus',visible);
  return()=>{stopped=true;clearInterval(timer);document.removeEventListener('visibilitychange',visible);window.removeEventListener('focus',visible)};
 },[client,storeId,partnerKey]);
 const requestedPartnerIds=useMemo(()=>new Set(partnerKey.split(',')),[partnerKey]);
 const partnerFor=id=>partnerView.store===storeId&&requestedPartnerIds.has(id)?partnerView.rows[id]:null;
 const stage=useMemo(()=>o=>native99FoodBoardStage(o,baseStage(o),partnerFor(o?.id)),[baseStage,partnerView,storeId,requestedPartnerIds]);
 const [actingOrder,setActingOrder]=useState(null);""")
replace_prod99("<DeliveryBadge order={o} delivery={delivery}/>","<DeliveryBadge order={o} delivery={delivery} partnerSnapshot={partnerFor(o.id)}/>")
replace_prod99("<DeliveryBadge order={current} delivery={currentDelivery}/>","<DeliveryBadge order={current} delivery={currentDelivery} partnerSnapshot={partnerFor(current.id)}/>")
replace_prod99("courierName={couriers.find(courier=>courier.id===currentDelivery?.courier_id)?.name}","partnerRider={native99FoodRider(current,partnerFor(current.id))} courierName={native99FoodLogistics(current)==='marketplace'?undefined:couriers.find(courier=>courier.id===currentDelivery?.courier_id)?.name}")
p.write_text(s,encoding='utf-8')

# Native partner state must drive the board, not just its badge. Apply after
# all historical anchors to preserve the established iFood and own-delivery rules.
replace_prod99(",stage,onAccept,",",stage:baseStage,onAccept,")
replace_prod99("stage(o)==='ready'&&(delivery?.logistics_provider==='marketplace'||native99FoodLogistics(o)==='marketplace')&&(o.source!=='ifood'","stage(o)==='ready'&&(delivery?.logistics_provider==='marketplace'||native99FoodLogistics(o)==='marketplace')&&!partnerStatusLabel(o,partnerFor(o.id))&&(o.source!=='ifood'")
replace_prod99("stage(current)==='ready'&&(currentDelivery?.logistics_provider==='marketplace'||native99FoodLogistics(current)==='marketplace')","stage(current)==='ready'&&(currentDelivery?.logistics_provider==='marketplace'||native99FoodLogistics(current)==='marketplace')&&!partnerStatusLabel(current,partnerFor(current.id))")
p.write_text(s,encoding='utf-8')

# A confirmed native completion is durable and must survive a reload even when
# no local courier record exists. Do not infer completion from kitchen Ready.
p=pathlib.Path('web/orderBoard.mjs')
s=p.read_text(encoding='utf-8')
replace_prod99(" // The kitchen finishing preparation MUST NOT mark a delivery as completed."," // Native 99Food partner completion has an official, durable receipt marker.\n if(order.source==='99food'&&order.status==='accepted'&&order.preparation_status==='completed'&&order.receipt?.environment==='production'&&order.receipt?.provider_sandbox===false&&order.receipt?.is_test===false&&order.receipt?.test===false&&order.receipt?.logistics==='marketplace'&&order.receipt?.provider_status===600&&order.receipt?.provider_native_completion_confirmed_at&&!delivery)return 'completed';\n // The kitchen finishing preparation MUST NOT mark a delivery as completed.")
p.write_text(s,encoding='utf-8')


# #409: load an immutable marketplace logo only after every legacy printer
# overlay has run. Preserve the independent kitchen job and all prior anchors.
p=pathlib.Path('web/printBridge.mjs')
s=p.read_text(encoding='utf-8')
marker="logoImage,highlightStoreDelivery}):"
assert s.count(marker)==1, 'Marketplace receipt rendering anchor changed'
s=s.replace(marker,"logoImage,marketplaceLogo:preferences.printLogo===true?await loadMarketplaceReceiptLogo(client,job):null,highlightStoreDelivery}):",1)
p.write_text("import {loadMarketplaceReceiptLogo} from './marketplaceReceiptLogo.mjs';\n"+s,encoding='utf-8')
