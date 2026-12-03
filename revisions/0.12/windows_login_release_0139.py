"""Use the official Windows session adapter and opt-in session retention."""
from pathlib import Path
p=Path('web/src.jsx')
s=p.read_text(encoding='utf-8')
def change(old,new):
 global s
 assert s.count(old)==1, f'Windows login anchor {old[:80]}: {s.count(old)}'
 s=s.replace(old,new,1)
s="import {windowsRememberLogin} from './windowsRememberLogin.mjs';\n"+s
change("const supabase=url&&key?createClient(url,key):null;", """const nativeLogin=nativeAvailable()?windowsRememberLogin(storage):null;
const supabase=url&&key?createClient(url,key,nativeLogin?{auth:{storage:nativeLogin.storage,persistSession:true,autoRefreshToken:true,detectSessionInUrl:false}}:undefined):null;""")
change(" const registering = authMode === 'register';",""" const registering = authMode === 'register';
 if(nativeLogin&&!registering)nativeLogin.choose(form.get('rememberLogin')==='on',email);""")
# Existing login fields have been preserved by all merchant overlays.
change('<input type="email" name="email" placeholder="E-mail" required/>','<input type="email" name="email" placeholder="E-mail" autoComplete="username" defaultValue={nativeLogin?.email||\'\'} required/>')
change('<button disabled={loading}>{authMode===\'login\'?\'Entrar\':\'Cadastrar\'}</button>',"""{nativeLogin&&authMode==='login'&&<label className="windows-remember-login"><input type="checkbox" name="rememberLogin" defaultChecked={nativeLogin.remember}/> Salvar login neste computador</label>}<button disabled={loading}>{authMode==='login'?'Entrar':'Cadastrar'}</button>""")
p.write_text(s,encoding='utf-8')
css=Path('web/style.css')
css.write_text(css.read_text(encoding='utf-8')+'\n.windows-remember-login{display:flex;align-items:center;gap:8px;font-size:14px;text-align:left}.windows-remember-login input{width:18px;height:18px;margin:0;flex:none}\n',encoding='utf-8')
