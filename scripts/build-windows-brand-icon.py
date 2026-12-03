"""Generate standard Windows icon sizes from the exact original transparent artwork."""
from pathlib import Path
import hashlib,json
from PIL import Image
source=Path('web/public/pitacco-logo.png')
assert hashlib.sha256(source.read_bytes()).hexdigest()=='25eb351e8ded256d0c16b9432796c40b48e7629469a0cd855c4646ba5aa732dc'
art=Image.open(source).convert('RGBA')
bounds=art.getbbox()
assert bounds and art.getchannel('A').getextrema()[0]==0
art=art.crop(bounds)
art.thumbnail((240,240),Image.Resampling.LANCZOS)
canvas=Image.new('RGBA',(256,256),(0,0,0,0))
canvas.alpha_composite(art,((256-art.width)//2,(256-art.height)//2))
path=Path('web/src-tauri/icons/icon.ico')
path.parent.mkdir(parents=True,exist_ok=True)
sizes=[(n,n) for n in (16,24,32,48,64,128,256)]
canvas.save(path,format='ICO',sizes=sizes)
with Image.open(path) as icon:
    assert set(sizes).issubset(icon.ico.sizes()),'Missing Windows icon resolutions'
# Bundle icon is the executable/title-bar/taskbar icon; the NSIS shortcut targets that executable.
config=Path('web/src-tauri/tauri.conf.json')
data=json.loads(config.read_text(encoding='utf-8'))
data['bundle']['icon']=['icons/icon.ico']
nsis=data['bundle'].get('windows',{}).get('nsis')
if isinstance(nsis,dict):
    nsis['installerIcon']='icons/icon.ico'
config.write_text(json.dumps(data,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
print('Original Pitacco artwork verified; Windows icon generated at 7 resolutions.')
