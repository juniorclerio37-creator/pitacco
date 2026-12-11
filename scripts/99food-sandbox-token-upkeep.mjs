#!/usr/bin/env node
// Private one-shot sandbox credential renewal. No changes to receiver state.
import {execFileSync} from 'node:child_process';
import {renewSandboxToken} from '../supabase/functions/_shared/99food-sandbox-token-upkeep.mjs';
const scope={environment:'sandbox',storeId:'1481c0c6-5b87-4737-9d1a-96ae5c1615d9',appId:'5764607563784521776',shopId:'5764620088700830453',appShopId:'10001',revision:3};
if(process.argv.length!==3||!['--check','--once'].includes(process.argv[2])){console.error('USO: node scripts/99food-sandbox-token-upkeep.mjs --check|--once');process.exit(2);}
const params=[scope.storeId,scope.appId,scope.shopId,scope.appShopId,scope.revision];
const docker=(argv,input)=>execFileSync('docker',argv,{input,encoding:'utf8',stdio:['pipe','pipe','pipe'],timeout:12000,maxBuffer:1024*1024}).trim();
const literal=v=>{
 if(typeof v==='number'&&Number.isSafeInteger(v))return String(v);
 if(typeof v==='string'&&v.length<=5600&&(/^[A-Za-z0-9_-]+$/.test(v)||/^\d{4}-\d\d-\d\d[T ]\d\d:\d\d:\d\d(?:\.\d{1,6})?(?:Z|[+-]\d\d(?::\d\d)?)$/.test(v)))return "'"+v+"'";
 throw Error('parameter_invalid');
};
const query=(sql,p=params)=>{
 if(!/^SELECT\b/.test(sql)||sql.includes(';'))throw Error('invalid_query');
 const bound=sql.replace(/\$(\d+)/g,(_,n)=>literal(p[Number(n)-1]));
 try{return JSON.parse(docker(['exec','-i','-e','PGOPTIONS=-c statement_timeout=8000 -c lock_timeout=2000','supabase-db','psql','-X','-w','-qAt','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1'],"SELECT coalesce(json_agg(row_to_json(q)),'[]'::json) FROM ("+bound+") q;\n"))[0];}
 catch{throw Error('database_unavailable')}
};
const inspect=async()=>query("SELECT EXISTS(SELECT 1 FROM pitacco_99food_sandbox.account a JOIN pitacco_private.food99_intake_pilots p ON p.store_id=a.store_id AND p.enabled WHERE a.store_id=$1::uuid AND a.app_id=$2 AND a.shop_id=$3 AND a.app_shop_id=$4 AND a.revision=$5 AND a.enabled AND EXISTS(SELECT 1 FROM pitacco_99food_sandbox.enrollment e WHERE e.store_id=a.store_id)) AS ready,COALESCE((SELECT expiration_raw FROM pitacco_99food_sandbox.token_cache WHERE store_id=$1::uuid AND revision=$5),0) AS expiration");
try{
 if(process.argv[2]==='--check'){
  const p=await inspect();console.log('99FOOD_TOKEN_PREFLIGHT',JSON.stringify({ready:p?.ready===true,seconds:Math.max(0,Number(p?.expiration??0)-Math.floor(Date.now()/1000))}));console.log('SEM_POST_SEM_GRAVACAO');
 }else{
  const r=await renewSandboxToken({scope,enabled:true},{
   inspect,reserve:async()=>query("SELECT pitacco_private.food99_reserve_token_upkeep($1::uuid,$2,$3,$4,$5::integer) AS lease")?.lease,
   getMasterKey:async()=>docker(['exec','supabase-edge-functions','printenv','PITACCO_INTEGRATION_MASTER_KEY'],''),
   commit:async({lease,cipher,expiration})=>query("SELECT pitacco_private.food99_commit_token_upkeep($1::uuid,$2,$3,$4,$5::integer,$6::timestamptz,$7,$8::bigint) AS ok",[...params,lease,cipher,expiration])?.ok===true
  });
  console.log('99FOOD_TOKEN_UPKEEP',r.status);
  if(r.status==='review')process.exitCode=1;
 }
}catch{console.error('99FOOD_TOKEN_UPKEEP_BLOQUEADO');process.exitCode=1;}
