import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
const html=readFileSync(new URL('../marketing/cadastro.html',import.meta.url),'utf8');
const source=html.match(/<script type="module">([\s\S]*?)<\/script>/)[1].replace(/^\s*import[^\n]*\n/,'\n');
const tick=()=>new Promise(resolve=>setImmediate(resolve));
function setup({hash='',draft={},initial=null,verified=true,offerRevision='2026-11-24-v4',rate=200,livre=false}={}){
 const elements=new Map(),data=new Map(Object.entries(draft));let session=initial;const calls=[];let revision=offerRevision,bps=rate;
 const user={email:'fixture@example.invalid',email_confirmed_at:verified?'2026-12-02T00:00:00Z':null};
 const get=id=>{if(!elements.has(id)){const classes=new Set(['login','confirmation','notice','completionFields'].includes(id)?['hidden']:[]);elements.set(id,{value:'',textContent:'',required:false,disabled:false,events:{},focus(){},setAttribute(){},querySelector(){return {textContent:''}},classList:{add:c=>classes.add(c),remove:c=>classes.delete(c),contains:c=>classes.has(c),toggle(c,b){if(b)classes.add(c);else classes.delete(c)}},addEventListener(n,fn){this.events[n]=fn}})}return elements.get(id)};
 const location={hash,search:'',pathname:'/cadastro/',origin:'https://pitacco.com.br',assign:url=>calls.push(['redirect',url])};
 const auth={getSession:async()=>({data:{session},error:null}),getUser:async()=>({data:{user},error:null}),signUp:async args=>{calls.push(['signup',args]);return {data:{session:null},error:null}},signOut:async args=>{calls.push(['signout',args]);session=null;return {error:null}},signInWithPassword:async args=>{calls.push(['login',args]);if(!verified)return {error:{code:'email_not_confirmed'}};session={user};return {data:{session},error:null}},resend:async args=>{calls.push(['resend',args]);return {error:null}}};
 const client={auth,rpc:async(n,args)=>{if(n==='pitacco_public_plan_offer')return {data:{terms_version:revision,plans:[{code:'free',commission_basis_points:bps,available:true},{code:'complete',commission_basis_points:0,available:true,...(livre?{pricing_model:'merchant_chosen',minimum_monthly_cents:2990,suggested_monthly_cents:5990}:{})}]},error:null};calls.push(['rpc',n,args]);return {data:{store_id:'fixture'},error:null}},functions:{invoke:async()=>({})}};
 vm.runInNewContext(source,{URLSearchParams,location,history:{replaceState(){calls.push(['clean-url'])}},window:{location},document:{getElementById:get},sessionStorage:{getItem:k=>data.get(k)||null,setItem:(k,v)=>data.set(k,v),removeItem:k=>data.delete(k)},createClient:()=>client,setTimeout:()=>0,console});
 return {get,calls,data,changeOffer:(v,r)=>{revision=v;bps=r},submit:async id=>{await get(id).events.submit({preventDefault(){}});await tick()},click:async id=>{await get(id).events.click();await tick()}};
}
const fill=h=>{for(const [k,v] of Object.entries({store:'Fixture loja',document:'52998224725',signupPlan:'free',email:'fixture@example.invalid',password:'test-password-123',name:'Fixture'}))h.get(k).value=v};
const draft={'pitacco-pending-store':'Fixture loja','pitacco-pending-document':'52998224725','pitacco-pending-plan':'free','pitacco-pending-email':'fixture@example.invalid','pitacco-pending-revision':'2026-11-24-v4'};
test('new signup shows waiting screen, not login or provisioning',async()=>{const h=setup();await tick();fill(h);await h.submit('signupForm');assert.equal(h.get('confirmation').classList.contains('hidden'),false);assert.equal(h.get('login').classList.contains('hidden'),true);assert.equal(h.calls.filter(c=>c[0]==='rpc').length,0);assert.equal(h.get('password').value,'');assert.equal(h.data.get('pitacco-pending-email'),'fixture@example.invalid');await h.click('resendBtn');assert.equal(h.calls.filter(c=>c[0]==='resend').length,1)});
test('confirmation callback removes temporary session and waits for explicit password login',async()=>{const h=setup({hash:'#type=signup&access_token=fixture',draft,initial:{user:{email:'fixture@example.invalid'}}});await tick();assert.equal(h.get('loginTitle').textContent,'E-mail confirmado!');assert.equal(h.calls.filter(c=>c[0]==='signout').length,1);assert.equal(h.calls.filter(c=>c[0]==='rpc').length,0);h.get('loginPassword').value='test-password-123';await h.submit('loginForm');assert.equal(h.calls.filter(c=>c[0]==='login').length,1);assert.equal(h.calls.filter(c=>c[0]==='rpc').length,1);assert.ok(h.calls.some(c=>c[0]==='redirect'&&c[1]==='/configuracao/'))});
test('unconfirmed login returns to waiting screen and never creates store',async()=>{const h=setup({draft,verified:false});await tick();await h.click('confirmedBtn');h.get('loginPassword').value='test-password-123';await h.submit('loginForm');assert.equal(h.get('confirmation').classList.contains('hidden'),false);assert.equal(h.calls.filter(c=>c[0]==='rpc').length,0)});
test('expired callback does not claim verified success',async()=>{const h=setup({hash:'#error_code=otp_expired',draft});await tick();assert.equal(h.get('confirmation').classList.contains('hidden'),false);assert.match(h.get('notice').textContent,/não pôde ser confirmado/);assert.equal(h.calls.filter(c=>c[0]==='rpc').length,0)});
test('callback on another device does not invent store details',async()=>{const h=setup({hash:'#type=signup&access_token=fixture',initial:{user:{email:'fixture@example.invalid'}}});await tick();h.get('loginPassword').value='test-password-123';await h.submit('loginForm');assert.equal(h.get('completionFields').classList.contains('hidden'),false);assert.equal(h.calls.filter(c=>c[0]==='rpc').length,0)});

test('updated offer requires explicit plan selection again after confirmation',async()=>{const h=setup({draft,offerRevision:'flex-rate-new',rate:350});await tick();await h.click('confirmedBtn');h.get('loginPassword').value='test-password-123';await h.submit('loginForm');assert.equal(h.calls.filter(c=>c[0]==='rpc').length,0);assert.equal(h.get('completePlan').value,'');assert.equal(h.get('completionFields').classList.contains('hidden'),false);h.get('completePlan').value='free';await h.submit('loginForm');const call=h.calls.find(c=>c[0]==='rpc');assert.equal(call[2].p_revision,'flex-rate-new');assert.equal(h.get('flexSignupRate').textContent,'3,5%')});

test('Livre custom amount survives email confirmation and is sent in integer cents',async()=>{
 const h=setup({livre:true});await tick();fill(h);h.get('signupPlan').value='complete';h.get('signupLivreChoice').value='custom';h.get('signupLivreInput').value='87,45';
 await h.submit('signupForm');assert.equal(h.data.get('pitacco-pending-monthly'),'8745');
 const resumed=setup({livre:true,draft:Object.fromEntries(h.data),hash:'#type=signup&access_token=fixture',initial:{user:{email:'fixture@example.invalid'}}});await tick();
 resumed.get('loginPassword').value='test-password-123';await resumed.submit('loginForm');
 const call=resumed.calls.find(c=>c[0]==='rpc');assert.equal(call[1],'pitacco_register_livre_store');assert.equal(call[2].p_monthly_cents,8745);
});
test('Livre rejects below minimum and more than two decimal places before signup',async()=>{
 for(const value of ['29,89','29,901','1e5','-29,90','']){
  const h=setup({livre:true});await tick();fill(h);h.get('signupPlan').value='complete';h.get('signupLivreChoice').value='custom';h.get('signupLivreInput').value=value;
  await h.submit('signupForm');assert.equal(h.calls.filter(c=>c[0]==='signup').length,0);assert.match(h.get('notice').textContent,/29,90/);
 }
});
test('Livre minimum is accepted and original Flex payload stays free of price',async()=>{
 const h=setup({livre:true});await tick();fill(h);h.get('signupPlan').value='complete';h.get('signupLivreChoice').value='29,90';await h.submit('signupForm');assert.equal(h.data.get('pitacco-pending-monthly'),'2990');
 const f=setup({livre:true,draft});await tick();await f.click('confirmedBtn');await f.submit('loginForm');const call=f.calls.find(c=>c[0]==='rpc');assert.equal(call[1],'pitacco_register_store_plan');assert.equal(call[2].p_monthly_cents,undefined);
});
