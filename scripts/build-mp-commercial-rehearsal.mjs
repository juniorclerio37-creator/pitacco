import {readFile,mkdir,writeFile} from 'node:fs/promises';
import {createHash} from 'node:crypto';
import {pathToFileURL} from 'node:url';
import path from 'node:path';
import {extractTransactionBody} from './build-unified-migration-bundle.mjs';
export const commercialSqlFiles=Object.freeze([
 'mercado-pago-commercial-oauth-enrollment.sql',
 'mercado-pago-commercial-pix-intents.sql',
 'mercado-pago-commercial-order-gate.sql',
 'mercado-pago-commercial-checkout-preparation.sql',
 'mercado-pago-commercial-checkout-finalization.sql',
 'mercado-pago-commercial-webhook.sql',
 'mercado-pago-commercial-rollout-scope.sql'
]);
const digest=s=>createHash('sha256').update(s).digest('hex');
export async function loadCommercialRehearsal({revision,read=name=>readFile(new URL('../docs/sql/'+name,import.meta.url),'utf8')}={}){
 if(!/^[a-f0-9]{40}$/.test(revision||''))throw Error('invalid_revision');
 const files=[];
 for(const name of commercialSqlFiles){
  const content=await read(name);
  files.push({name,sha256:digest(content),body:extractTransactionBody(content)});
 }
 const guard=[
  "do $check$ begin",
  " if exists(select 1 from pitacco_private.mp_commercial_oauth_release where enabled)",
  " or exists(select 1 from pitacco_private.mp_commercial_pix_release where enabled)",
  " or exists(select 1 from pitacco_private.mp_oauth_renewal_release where enabled) then",
  "  raise exception 'Commercial release must remain disabled';",
  " end if;",
  "end $check$;"
 ].join('\n');
 const body=files.map(f=>'-- '+f.name+' sha256='+f.sha256+'\n'+f.body).join('\n\n');
 const sql='-- REHEARSAL ONLY: restored isolated database, never production.\nBEGIN;\nSET LOCAL lock_timeout = \'5s\';\nSET LOCAL statement_timeout = \'120s\';\n'+body+'\n'+guard+'\nROLLBACK;\n';
 return {sql,manifest:{revision,scope:'mercado-pago-commercial-overlay',productionApproved:false,rollbackOnly:true,requiresRestoredIsolatedDatabase:true,requiresExistingProductionOAuthPilotSchema:true,files:files.map(({name,sha256})=>({name,sha256})),sha256:digest(sql)}};
}
if(process.argv[1]&&pathToFileURL(path.resolve(process.argv[1])).href===import.meta.url){
 const [revision,output]=process.argv.slice(2);
 if(!output)throw Error('output_directory_required');
 const {sql,manifest}=await loadCommercialRehearsal({revision});
 await mkdir(output,{recursive:true});
 await writeFile(path.join(output,'rehearsal-only.sql'),sql,{flag:'wx'});
 await writeFile(path.join(output,'manifest.json'),JSON.stringify(manifest,null,2)+'\n',{flag:'wx'});
 console.log('Prepared commercial rehearsal only:',manifest.files.length,'SQL files.');
}
