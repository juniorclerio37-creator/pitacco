package br.com.pitacco.pedidos;

import android.content.Context;
import android.content.SharedPreferences;
import android.app.NotificationManager;
import com.google.android.gms.tasks.Tasks;
import com.google.firebase.FirebaseApp;
import com.google.firebase.messaging.FirebaseMessaging;
import java.util.UUID;
import java.util.concurrent.TimeUnit;
import java.security.MessageDigest;
import java.nio.charset.StandardCharsets;
import org.json.JSONObject;

/** Only the exact trusted merchant WebView may invoke this bridge. */
final class MerchantPushRegistration {
 private final Context context;
 private final PrintEngine engine;
 MerchantPushRegistration(Context c,PrintEngine e){context=c.getApplicationContext();engine=e;}
 private SharedPreferences prefs(){return context.getSharedPreferences(MerchantOrderMessagingService.PREFS,Context.MODE_PRIVATE);}
 private static String uuid(JSONObject a,String key)throws Exception{
  String s=a.getString(key);if(!UUID.fromString(s).toString().equals(s))throw new IllegalArgumentException("Identificador inválido");return s;
 }
 static String hash(String token){
  try{byte[] data=MessageDigest.getInstance("SHA-256").digest(token.getBytes(StandardCharsets.UTF_8));StringBuilder out=new StringBuilder();for(byte b:data)out.append(String.format(java.util.Locale.ROOT,"%02x",b&255));return out.toString();}catch(Exception e){throw new IllegalStateException("Registro indisponível");}
 }
 private JSONObject state(SharedPreferences p)throws Exception{
  return new JSONObject().put("deviceId",engine.run("device",new JSONObject())).put("storeId",p.getString("store",""))
   .put("userId",p.getString("user","")).put("registrationId",p.getString("registration","")).put("expiresMs",p.getLong("expires",0));
 }
 Object run(String command,JSONObject args)throws Exception{
  if(args==null)args=new JSONObject();
  if("pushState".equals(command)){synchronized(MerchantOrderMessagingService.LOCK){return state(prefs());}}
  if("pushClear".equals(command)){synchronized(MerchantOrderMessagingService.LOCK){
   SharedPreferences p=prefs();JSONObject old=state(p);
   if(!p.edit().remove("store").remove("user").remove("registration").remove("expires").remove("token_hash").remove("pending_nonce").remove("pending_store").remove("pending_user").remove("pending_hash").remove("pending_until").commit())throw new IllegalStateException("Não foi possível desativar alertas");
   return old;
  }}
  if("claimAlert".equals(command))return MerchantOrderMessagingService.claimForeground(context,uuid(args,"storeId"),uuid(args,"orderId"));
  if("pushPrepare".equals(command)){
   String store=uuid(args,"storeId"),user=uuid(args,"userId");
   NotificationManager nm=(NotificationManager)context.getSystemService(Context.NOTIFICATION_SERVICE);
   if(nm==null||!nm.areNotificationsEnabled())throw new IllegalStateException("Autorize notificações nas configurações do Android.");
   if(FirebaseApp.getApps(context).isEmpty()&&FirebaseApp.initializeApp(context)==null)throw new IllegalStateException("Firebase deste aplicativo ainda não configurado.");
   String token=Tasks.await(FirebaseMessaging.getInstance().getToken(),15,TimeUnit.SECONDS);
   if(token==null||token.length()<32)throw new IllegalStateException("Registro Firebase indisponível.");
   synchronized(MerchantOrderMessagingService.LOCK){
    SharedPreferences p=prefs();String nonce=UUID.randomUUID().toString();
    if(!p.edit().putString("pending_nonce",nonce).putString("pending_store",store).putString("pending_user",user).putString("pending_hash",hash(token)).putLong("pending_until",System.currentTimeMillis()+120000).commit())throw new IllegalStateException("Registro indisponível.");
    return new JSONObject().put("nonce",nonce).put("token",token).put("deviceId",engine.run("device",new JSONObject()));
   }
  }
  if("pushActivate".equals(command)){synchronized(MerchantOrderMessagingService.LOCK){
   SharedPreferences p=prefs();
   String store=uuid(args,"storeId"),user=uuid(args,"userId"),reg=uuid(args,"registrationId"),nonce=uuid(args,"nonce");
   long expiry=args.getLong("expiresMs"),now=System.currentTimeMillis();
   if(!nonce.equals(p.getString("pending_nonce",""))||!store.equals(p.getString("pending_store",""))||!user.equals(p.getString("pending_user",""))||p.getLong("pending_until",0)<=now||expiry<=now||expiry>now+25*60*60*1000L)throw new IllegalStateException("Registro expirado ou fora da sessão.");
   if(!p.edit().putString("store",store).putString("user",user).putString("registration",reg).putLong("expires",expiry).putString("token_hash",p.getString("pending_hash","")).remove("pending_nonce").remove("pending_until").remove("pending_store").remove("pending_user").remove("pending_hash").commit())throw new IllegalStateException("Registro indisponível.");
   return state(p);
  }}
  throw new IllegalArgumentException("Comando não permitido");
 }
}
