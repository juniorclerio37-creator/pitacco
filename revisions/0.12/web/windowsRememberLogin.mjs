// Store the official SDK session only on a trusted device; never retain passwords.
const preference='pitacco-windows-remember-session', emailKey='pitacco-windows-login-email';
export function windowsRememberLogin(storage){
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
   if(remember)write(emailKey,email);else remove(emailKey);
  },
  storage:{
   getItem(k){return remember?read(k)??memory.get(k)??null:memory.get(k)??null},
   setItem(k,v){memory.set(k,v);if(remember)write(k,v);else remove(k)},
   removeItem(k){memory.delete(k);remove(k)}
  }
 }
}
