// Publish ONLY the existing courier Worker, with its original static routes and security headers.
import {readFileSync,mkdirSync,writeFileSync} from 'node:fs';
import {productionKey,rewritePublicConfig} from './configure-vps-release.mjs';
import {latestOfficialCourierRelease,courierReleaseLabel,compareCourierVersions} from '../entregador/app-update.mjs';
const paths=["access-rules.mjs","acesso.html","app-update-ui.mjs","app-update.mjs","arrival-proximity.mjs","compact-dashboard.mjs","config.mjs","contact.mjs","delivery-confirmation.mjs","delivery-flow.mjs","dispatch-map.mjs","domain.mjs","gestao.html","identity.mjs","ifood-departure.mjs","index.html","logo-entregador.svg","navigation.mjs","order-details.mjs","painel.css","painel.html","payment-ui.mjs","pedido-detalhe.css","pickup-reminder.mjs","route-sequence.mjs","supabase-client.mjs","own-return-flow.mjs"];
const assets={};
const key=productionKey();
for(const name of paths){
 const body=rewritePublicConfig(readFileSync(new URL('../entregador/'+name,import.meta.url),'utf8'),key);
 if(body.includes('mdevzehqcpcgxspwbiyz.supabase.co'))throw Error('Legacy endpoint: '+name);
 assets['/'+name]=body;
}
// Materialize the verified public release in the page itself, before any JS or CDN loads.
if(process.env.PITACCO_COURIER_RELEASE_JSON){
 const pages=JSON.parse(readFileSync(process.env.PITACCO_COURIER_RELEASE_JSON,'utf8'));
 const release=latestOfficialCourierRelease(pages.flat());
 if(!release)throw Error('No verified official courier APK for production');
 const html=assets['/acesso.html'];
 const previous=html.match(/id="downloadAndroid" href="[^"]+" download="Pitacco-Entregador-([0-9.]+)\.apk"/)?.[1];
 if(!previous||compareCourierVersions(release.version,previous)<0)throw Error('Refusing to downgrade courier fallback');
 const label=courierReleaseLabel(release);
 assets['/acesso.html']=html.replace(/id="downloadAndroid" href="[^"]+" download="[^"]+"/,()=>`id="downloadAndroid" href="${release.url}" download="${release.filename}"`)
 .replace(/(<p id="androidVersion" class="install-info">)[^<]+(<\/p>)/,(_,a,b)=>a+label+b);
 console.log('Official courier fallback:',release.version,release.published_at);
}
for(const [name,body] of Object.entries(assets)){
 for(const match of body.matchAll(/(?:from\s*|import\s*\(\s*|src\s*=\s*|href\s*=\s*)["']\.\/([^"'?#]+)["']/g)){
  if(/\.(mjs|js|html|css|svg)$/.test(match[1])&&!Object.hasOwn(assets,'/'+match[1]))throw Error('Missing courier dependency '+name+' → '+match[1]);
 }
}
for(const [name,marker] of [['/painel.html','Saldo acumulado'],['/painel.html','pitacco_own_return_list'],['/painel.html','return_alert:'],['/pickup-reminder.mjs','pickupEquipmentReminderType'],['/config.mjs','https://api.pitacco.com.br']]){
 if(!assets[name]?.includes(marker))throw Error('Release marker missing: '+marker);
}
const source='const assets = '+JSON.stringify(assets)+';\n'+`export default {async fetch(request){
 const url=new URL(request.url);
 if(!["GET","HEAD"].includes(request.method))return new Response("Method not allowed",{status:405});
 if(["/gestao.html","/gestao"].includes(url.pathname))return Response.redirect("https://app.pitacco.com.br/app/",302);
 const path=url.pathname==="/"?"/acesso.html":url.pathname;
 if(!Object.hasOwn(assets,path))return new Response("Pagina nao encontrada",{status:404,headers:{"Cache-Control":"no-store"}});
 const type=/[.](mjs|js)$/.test(path)?"text/javascript; charset=utf-8":path.endsWith(".css")?"text/css; charset=utf-8":path.endsWith(".svg")?"image/svg+xml; charset=utf-8":"text/html; charset=utf-8";
 return new Response(request.method==="HEAD"?null:assets[path],{headers:{"Content-Type":type,"Cache-Control":"no-store","X-Content-Type-Options":"nosniff","Referrer-Policy":"strict-origin-when-cross-origin","X-Frame-Options":"DENY"}});
}};`;
mkdirSync('web/dist-courier',{recursive:true});
writeFileSync('web/dist-courier/worker.mjs',source);
console.log('Courier production package:',Object.keys(assets).length,'public assets');
