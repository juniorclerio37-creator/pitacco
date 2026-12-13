// Route only the authorized production store to its isolated service.
// Do not retry a PIN, or fall back to the sandbox on transport failures.
// The host independently verifies the session and delivery ownership.
const PROD_STORE="8732707e-e0e4-47af-b930-3e7d2d9042b9";
const PROD_URL="https://api.pitacco.com.br/99food/production/courier";
export async function invoke99FoodCourier(sb,delivery,body,apiKey,fetcher=fetch){
 if(delivery?.source!=="99food"||delivery.id!==body?.delivery_id)return {data:null,error:true};
 if(delivery.store_id!==PROD_STORE){
  return sb.functions.invoke("pitacco-99food-courier-code",{body});
 }
 try{
  const {data,error}=await sb.auth.getSession();
  const token=data?.session?.access_token;
  if(error||!token||!apiKey)return {data:null,error:true};
  const response=await fetcher(PROD_URL,{method:"POST",headers:{
   authorization:"Bearer "+token,apikey:apiKey,"content-type":"application/json"
  },body:JSON.stringify(body),redirect:"error",cache:"no-store",signal:AbortSignal.timeout(45000)});
  if(!response.ok)return {data:null,error:true};
  const result=await response.json();
  if(!["ready","confirmed","invalid_code","reconciliation_required","not_sent","attempts_exhausted"].includes(result?.status))return {data:null,error:true};
  return {data:result,error:null};
 }catch{return {data:null,error:true};}
}
