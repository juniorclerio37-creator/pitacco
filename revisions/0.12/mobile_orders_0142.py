"""Mount the Android orders-only experience with the canonical merchant operations."""
from pathlib import Path
p=Path('web/src.jsx')
s=p.read_text(encoding='utf-8')
assert s.count('function App(){')==1
s="import MobileOrders,{ordersAppMode} from './MobileOrders.jsx';\n"+s.replace('function App(){','function MerchantApp(){',1)
s+="\nfunction App(){return ordersAppMode()?<MobileOrders client={supabase}/>:<MerchantApp/>;}\n"
p.write_text(s,encoding='utf-8')
p=Path('web/Operations.jsx')
s=p.read_text(encoding='utf-8')
assert s.count("navigationKey}){")==1
s=s.replace("navigationKey}){","navigationKey,ordersOnly=false}){",1)
assert s.count('const desktop=nativeAvailable(),')==1
s=s.replace('const desktop=nativeAvailable(),','const desktop=!ordersOnly&&nativeAvailable(),',1)
s=s.replace('popupLayout={desktop}','popupLayout={desktop||ordersOnly}',1)
s=s.replace('onNewOrder={desktop&&manager?','onNewOrder={(desktop||ordersOnly)&&manager?',1)
# Never expose browser print or queue requests in the companion.
import re
s,n=re.subn(r'onReprint=\{id=>\{if\(desktop\)\{void act\(\(\)=>reprint\(id\)\);return;\}const order=orders.find\(o=>o.id===id\);if\(order\)printBrowserOrder\(order\);\}\}',"onReprint={ordersOnly?undefined:id=>{if(desktop){void act(()=>reprint(id));return;}const order=orders.find(o=>o.id===id);if(order)printBrowserOrder(order);}}",s,count=1)
assert n==1,'Print callback changed'
s=s.replace("manager&&!desktop&&view==='Pedidos'&&navigationSection!=='history'","manager&&!desktop&&!ordersOnly&&view==='Pedidos'&&navigationSection!=='history'",1)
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
