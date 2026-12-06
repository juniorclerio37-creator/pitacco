// Conservative, read-only coordinator for the Pitacco PR #309 release.
// Reports actual workflow behavior; never publishes, changes secrets or writes files.
import {readFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';

const base=new URL('../',import.meta.url);
const read=path=>readFileSync(new URL(path,base),'utf8');
export function auditRelease309({site,admin,pedidos,courier,windows,approval}){
 const issues=[];
 const check=(ok,code,detail)=>{if(!ok)issues.push({code,detail})};
 const text=s=>typeof s==='string'?s:'';
 const siteText=text(site),adminText=text(admin),pedText=text(pedidos),courierText=text(courier),winText=text(windows);
 check(/push:\s*\n\s*branches:\s*\[main\]/.test(siteText),'site_push','O site não possui gatilho reconhecido de push na main; reavaliar sequência de deploy');
 if(/push:\s*\n\s*branches:\s*\[main\]/.test(siteText))
  issues.push({code:'auto_site',detail:'Merge na main inicia deploy de site; não usar merge como etapa de preparação'});
 if(/push:\s*\n\s*branches:\s*\[main\]/.test(adminText))
  issues.push({code:'auto_admin',detail:'Alterações administrativas na main podem iniciar deploy do Control Center'});
 if(/publish-stable:[\s\S]*?if:.*refs\/heads\/main/.test(courierText))
  issues.push({code:'auto_courier',detail:'O Entregador pode publicar release estável após push na main, conforme secrets'});
 if(/publish:[\s\S]*?if:.*refs\/heads\/main/.test(pedText)||
    /publish:[\s\S]*?github\.ref.*refs\/heads\/main/.test(pedText))
  issues.push({code:'auto_pedidos',detail:'Pedidos pode publicar APK assinado no push se release-approval.json permitir'});
 if(/native-release-check:[\s\S]*?publish-installer:[\s\S]*?needs\.native-release-check\.outputs\.changed/.test(winText))
  issues.push({code:'windows_version_gate',detail:'Windows exige mudança de versão nativa e assinatura para publicar instalador'});
 check(approval?.approved===true&&approval?.scope==='Consolidated Pitacco release','pedidos_approval','Aprovação consolidada Pedidos ausente ou inválida');
 if(/pending/i.test(String(approval?.physical_verification||'')))
  issues.push({code:'physical_device_pending',detail:'Verificação física do APK Pedidos ainda consta como pendente'});
 check(/PITACCO_ANDROID_KEYSTORE_BASE64/.test(courierText)&&/PITACCO_ANDROID_CERT_SHA256/.test(courierText),'courier_signing_gate','Não foi possível confirmar as proteções de assinatura do Entregador');
 return {readyForMerge:issues.length===0,productionDeployed:false,issues};
}
if(process.argv[1]&&fileURLToPath(import.meta.url)===fileURLToPath(new URL('file://'+process.argv[1]))){
 const report=auditRelease309({
  site:read('.github/workflows/site-deploy.yml'),
  admin:read('.github/workflows/admin-deploy.yml'),
  pedidos:read('.github/workflows/pedidos-apk.yml'),
  courier:read('.github/workflows/courier-apk.yml'),
  windows:read('.github/workflows/windows.yml'),
  approval:JSON.parse(read('pedidos/android-app/release-approval.json'))
 });
 process.stdout.write(JSON.stringify(report,null,2)+'\n');
 // This tool is a read-only report, not a deployment blocker on its own.
}
