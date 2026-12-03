package br.com.pitacco.pedidos;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.media.AudioAttributes;
import android.net.Uri;
import android.os.Build;
import com.google.firebase.messaging.FirebaseMessagingService;
import com.google.firebase.messaging.RemoteMessage;
import java.util.Map;
import java.util.UUID;

/**
 * Candidate merchant-only data ingress. Not activated until the authenticated
 * device registration and token revocation contract is deployed. No printer,
 * order acceptance, customer contact, or payment operation is reachable here.
 */
public final class MerchantOrderMessagingService extends FirebaseMessagingService {
 static final String PREFS="merchant-order-push";
 static final String CHANNEL="pitacco_merchant_orders_v1";
 private static final long MAX_AGE=10*60*1000L;
 static final Object LOCK=new Object();
 @Override public void onMessageReceived(RemoteMessage message){
  if(message.getNotification()!=null)return; // data-only: no double system notification
  deliver(this,message.getData());
 }
 @Override public void onNewToken(String token){
  // A token refresh invalidates the old registration. A future authenticated
  // registration handshake must confirm the new token before enabling alerts.
  synchronized(LOCK){
   SharedPreferences p=getSharedPreferences(PREFS,MODE_PRIVATE);
   String digest=MerchantPushRegistration.hash(token);
   SharedPreferences.Editor edit=p.edit();
   if(!digest.equals(p.getString("token_hash","")))edit.remove("registration").remove("expires");
   if(!digest.equals(p.getString("pending_hash","")))edit.remove("pending_nonce").remove("pending_until");
   edit.commit();
  }
 }
 private static boolean validUuid(String s){try{return s!=null&&UUID.fromString(s).toString().equals(s);}catch(Exception e){return false;}}
 // Foreground audio and FCM use the same persistent ledger, even if push
 // is not enabled. Keep only a short deduplication window; no receipt data.
 static boolean claimForeground(Context c,String store,String order){
  synchronized(LOCK){
   if(!validUuid(store)||!validUuid(order))return false;
   SharedPreferences prefs=c.getSharedPreferences(PREFS,Context.MODE_PRIVATE);
   long now=System.currentTimeMillis();
   String key="seen:"+store+":"+order;
   if(prefs.contains(key))return false;
   SharedPreferences.Editor edit=prefs.edit();
   for(Map.Entry<String,?> e:prefs.getAll().entrySet())if(e.getKey().startsWith("seen:")&&e.getValue() instanceof Long&&(Long)e.getValue()<now-2*24*60*60*1000L)edit.remove(e.getKey());
   return edit.putLong(key,now).commit();
  }
 }
 static boolean deliver(Context c,Map<String,String> data){
  synchronized(LOCK){
   if(!"merchant_order_arrival_v1".equals(data.get("kind")))return false;
   String store=data.get("store_id"),order=data.get("order_id"),registration=data.get("registration_id");
   if(!validUuid(store)||!validUuid(order)||!validUuid(registration))return false;
   long now=System.currentTimeMillis(),created;
   try{created=Long.parseLong(data.get("created_ms"));}catch(Exception e){return false;}
   if(created>now+60000||created<now-MAX_AGE)return false;
   SharedPreferences prefs=c.getSharedPreferences(PREFS,Context.MODE_PRIVATE);
   // The authenticated registration handshake sets a short-lived local scope.
   if(!store.equals(prefs.getString("store",""))||!registration.equals(prefs.getString("registration",""))||prefs.getLong("expires",0)<=now)return false;
   if(Build.VERSION.SDK_INT>=33&&c.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED)return false;
   NotificationManager nm=(NotificationManager)c.getSystemService(Context.NOTIFICATION_SERVICE);
   if(nm==null||!nm.areNotificationsEnabled())return false;
   String key="seen:"+store+":"+order;
   if(prefs.contains(key))return false;
   int soundId=c.getResources().getIdentifier("merchant_order_alert","raw",c.getPackageName());
   if(soundId==0)return false; // do not silently replace the approved sound
   Uri sound=Uri.parse("android.resource://"+c.getPackageName()+"/"+soundId);
   NotificationChannel channel=new NotificationChannel(CHANNEL,"Novos pedidos",NotificationManager.IMPORTANCE_HIGH);
   channel.setSound(sound,new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build());
   channel.setLockscreenVisibility(Notification.VISIBILITY_PRIVATE);
   nm.createNotificationChannel(channel);
   if(nm.getNotificationChannel(CHANNEL).getImportance()==NotificationManager.IMPORTANCE_NONE)return false;
   SharedPreferences.Editor edit=prefs.edit();
   for(Map.Entry<String,?> entry:prefs.getAll().entrySet())if(entry.getKey().startsWith("seen:")&&entry.getValue() instanceof Long&&(Long)entry.getValue()<now-2*24*60*60*1000L)edit.remove(entry.getKey());
   // Save before showing: a crash can lose an alert, but must not replay it.
   if(!edit.putLong(key,now).commit())return false;
   PendingIntent open=PendingIntent.getActivity(c,0,new Intent(c,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP|Intent.FLAG_ACTIVITY_SINGLE_TOP),PendingIntent.FLAG_UPDATE_CURRENT|PendingIntent.FLAG_IMMUTABLE);
   Notification n=new Notification.Builder(c,CHANNEL).setSmallIcon(android.R.drawable.ic_dialog_info)
    .setContentTitle("Pitacco Pedidos").setContentText("Você tem um novo pedido. Abra o aplicativo para conferir.")
    .setContentIntent(open).setAutoCancel(true).setOnlyAlertOnce(true).setVisibility(Notification.VISIBILITY_PRIVATE).build();
   nm.notify("order:"+store+":"+order,1,n);return true;
  }
 }
}
