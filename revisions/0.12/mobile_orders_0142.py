"""Dedicated Android order workspace; reuse the actual merchant operations."""
from pathlib import Path
p=Path('web/src.jsx')
s=p.read_text(encoding='utf-8')
assert s.count('function App(){')==1
s=s.replace('function App(){','function MerchantApp(){',1)
s="import MobileOrdersApp from './MobileOrdersApp.jsx';\n"+s
s+="""
function App(){
 const mobileOrders=new URLSearchParams(location.search).get('pedidos_app')==='1'&&navigator.userAgent.includes('PitaccoPedidos/');
 return mobileOrders?<MobileOrdersApp client={supabase}/>:<MerchantApp/>;
}
"""
p.write_text(s,encoding='utf-8')
p=Path('web/Operations.jsx')
s=p.read_text(encoding='utf-8')
def change(old,new):
 global s
 assert s.count(old)==1, f'Mobile orders anchor changed: {old[:100]} ({s.count(old)})'
 s=s.replace(old,new,1)
change("navigationSection='',navigationKey})","navigationSection='',navigationKey,mobileOrders=false})")
change("onNewOrder={desktop&&manager?()=>onNavigate('Novo Pedido'):undefined}","onNewOrder={(desktop||mobileOrders)&&manager?()=>onNavigate('Novo Pedido'):undefined}")
change("popupLayout={desktop} deliveries={deliveryRows}","popupLayout={desktop||mobileOrders} deliveries={deliveryRows}")
change("onReprint={id=>{if(desktop){void act(()=>reprint(id));return;}","onReprint={id=>{if(mobileOrders){if(window.confirm('Solicitar uma nova via ao dispositivo de impressão da loja?'))void act(()=>reprint(id));return;}if(desktop){void act(()=>reprint(id));return;}")
change("manualPrint={!desktop}","manualPrint={!desktop&&!mobileOrders}")
change("manager&&!desktop&&view==='Pedidos'&&navigationSection!=='history'&&<WindowsConnectionStatus","manager&&!desktop&&!mobileOrders&&view==='Pedidos'&&navigationSection!=='history'&&<WindowsConnectionStatus")
p.write_text(s,encoding='utf-8')
