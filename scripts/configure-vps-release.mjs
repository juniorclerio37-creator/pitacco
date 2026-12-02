// Release-only guard: self-hosted public credentials, never service-role credentials.
// Run after compiling static assets and before Wrangler deploy.
import {readFileSync,writeFileSync,readdirSync,statSync} from 'node:fs';
import {join} from 'node:path';
const legacyHost='https://mdevzehqcpcgxspwbiyz.supabase.co';
const legacyKey='sb_publishable_JLIp1y5II26GrztrKDNIyQ_ryETrCuj';
const config=JSON.parse(readFileSync(new URL('../config/vps-public.json',import.meta.url),'utf8'));
const host='https://api.pitacco.com.br';
if(config.endpoint!==host)throw Error('Unexpected production endpoint');
export function productionKey(override=process.env.PITACCO_VPS_ANON_KEY){return validatePublicKey(override?.trim()||config.publishableKey);}
export function validatePublicKey(key){
 if(typeof key!=='string'||key===legacyKey)throw Error('Configure PITACCO_VPS_ANON_KEY for the VPS, not the legacy project.');
 if(/^sb_publishable_[A-Za-z0-9_-]+$/.test(key))return key;
 if(!/^eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(key))throw Error('Missing or invalid VPS public anon key');
 let payload;try{payload=JSON.parse(Buffer.from(key.split('.')[1],'base64url').toString('utf8'))}catch{throw Error('Invalid public JWT')}
 if(payload.role!=='anon')throw Error('Only the anon role can be used in frontend releases');
 return key;
}
export function rewritePublicConfig(text,key){
 return text.replaceAll(legacyHost,host).replaceAll(legacyKey,validatePublicKey(key));
}
function* walk(dir){for(const name of readdirSync(dir)){const p=join(dir,name);if(statSync(p).isDirectory())yield* walk(p);else if(/\.(html|js|mjs|css|json|jsonc|map|webmanifest)$/i.test(p))yield p;}}
export function configure(target,key){
 validatePublicKey(key);
 if(!['site','admin'].includes(target))throw Error('Expected site or admin');
 const dir=target==='site'?'web/dist':'web/dist-admin', cfg=target==='site'?'wrangler.jsonc':'wrangler.admin.jsonc';
 let seen=false;
 for(const file of [...walk(dir),cfg]){
  const old=readFileSync(file,'utf8'),fresh=rewritePublicConfig(old,key);
  if(fresh.includes(host)&&fresh.includes(key))seen=true;
  if(fresh!==old)writeFileSync(file,fresh);
  if(fresh.includes('mdevzehqcpcgxspwbiyz.supabase.co')||fresh.includes(legacyKey))throw Error('Legacy backend reference remains in '+file);
 }
 if(!seen)throw Error('VPS endpoint and public key were not found in release');
 console.log('VPS release configured; no legacy backend references in checked assets.');
}
if(process.argv[1]?.endsWith('configure-vps-release.mjs'))configure(process.argv[2],productionKey());
