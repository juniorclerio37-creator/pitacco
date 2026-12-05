// The SDK owns token rotation and revocation. "Salvar login" only remembers the email.
// Keep the historical preference and storage keys, so installed sessions survive updates.
export function windowsRememberLogin(storage,device='windows'){
 const prefix=device==='android'?'pitacco-orders':'pitacco-windows';
 const preference=prefix+'-remember-session',emailKey=prefix+'-login-email';
 const memory=new Map();
 const read=k=>{try{return storage?.getItem(k)??null}catch{return null}};
 const write=(k,v)=>{try{storage?.setItem(k,v)}catch{}};
 const remove=k=>{try{storage?.removeItem(k)}catch{}};
 let remember=read(preference)!=='0';
 return {
  get remember(){return remember},
  get email(){return remember?read(emailKey)||'':''},
  choose(value,email){
   remember=!!value;write(preference,remember?'1':'0');
   if(remember)write(emailKey,String(email||'').trim());else remove(emailKey);
  },
  storage:{
   getItem(k){
    try{if(storage)return storage.getItem(k)??null}catch{}
    return memory.get(k)??null;
   },
   setItem(k,v){memory.set(k,v);write(k,v)},
   removeItem(k){memory.delete(k);remove(k)}
  }
 }
}
