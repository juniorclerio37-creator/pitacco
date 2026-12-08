import {readdir,readFile,writeFile} from 'node:fs/promises';
import {validateConnection} from '../web/config.mjs';

const productionUrl='https://mdevzehqcpcgxspwbiyz.supabase.co';
const productionKey='sb_publishable_JLIp1y5II26GrztrKDNIyQ_ryETrCuj';
const url=(process.env.VITE_SUPABASE_URL||'').trim().replace(/\/$/,'');
const key=(process.env.VITE_SUPABASE_ANON_KEY||'').trim();
const productionHosts=new Set(['mdevzehqcpcgxspwbiyz.supabase.co','api.pitacco.com.br']);
let host='';try{host=new URL(url).hostname.toLowerCase().replace(/\.$/,'')}catch{}
if(validateConnection(url,key)||productionHosts.has(host)||key===productionKey){
 throw Error('Configure a URL e a chave pública de um Supabase de homologação diferente da produção.');
}
if(process.argv[2]==='apply'){
 const root='web/dist-homologacao';
 const banner='<div role="status" style="background:#7c2d12;color:white;padding:.65rem;text-align:center;font:600 1rem system-ui">Ambiente de homologação</div>';
 const paths=await readdir(root,{recursive:true});
 for(const path of paths.filter(path=>path.endsWith('.html'))){
  const original=await readFile(root+'/'+path,'utf-8');
  const updated=original.replaceAll(productionUrl,url).replaceAll(productionKey,key)
   .replace(/<body\b[^>]*>/i,body=>body+banner);
  await writeFile(root+'/'+path,updated);
 }
 // The shared commercial display is a static module, not a Vite input.
 // Rewrite only this known module, never blanket-rewrite the JS bundle.
 const offerModule='assets/public-plan-display.mjs';
 if(paths.includes(offerModule)){
  const original=await readFile(root+'/'+offerModule,'utf-8');
  const updated=original.replaceAll(productionUrl,url).replaceAll(productionKey,key);
  if(!updated.includes(url)||!updated.includes(key))throw Error('O módulo de planos não aponta para a homologação.');
  await writeFile(root+'/'+offerModule,updated);
 }
 const contents=await Promise.all(paths.filter(path=>/\.(html|m?js)$/.test(path)).map(path=>readFile(root+'/'+path,'utf-8')));
 if(contents.some(content=>content.includes(productionUrl)||content.includes(productionKey)||/https:\/\/api\.pitacco\.com\.br(?:[/:?#]|["'`]|$)/i.test(content))){
  throw Error('O build de homologação contém uma conexão de produção.');
 }
 for(const path of ['cardapio/index.html','acompanhar/index.html','cadastro/index.html']){
  if(!(await readFile(root+'/'+path,'utf-8')).includes(url))throw Error('A página '+path+' não aponta para o Supabase de homologação.');
 }
}
