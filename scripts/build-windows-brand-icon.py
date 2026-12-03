"""Configure the Tauri-generated official bag icon for the native executable and installer."""
from pathlib import Path
import json,struct
p=Path('web/src-tauri/icons/icon.ico')
data=p.read_bytes()
reserved,kind,count=struct.unpack_from('<HHH',data)
assert reserved==0 and kind==1 and count>=3,'Windows icon missing expected resolutions'
sizes={data[6+i*16] or 256 for i in range(count)}
assert {16,32,256}.issubset(sizes),sizes
config=Path('web/src-tauri/tauri.conf.json')
data=json.loads(config.read_text(encoding='utf-8'))
data['bundle']['icon']=['icons/icon.ico']
nsis=data['bundle'].setdefault('windows',{}).setdefault('nsis',{})
if nsis is None:
    nsis={}
    data['bundle']['windows']['nsis']=nsis
nsis['installerIcon']='icons/icon.ico'
config.write_text(json.dumps(data,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
print('Official bag icon verified for native Windows executable and installer:',sorted(sizes))
