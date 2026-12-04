package br.com.pitacco.pedidos;

import android.Manifest;
import android.app.Activity;
import android.os.Bundle;
import android.os.Build;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.webkit.*;
import android.view.WindowManager;
import android.widget.TextView;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;
import java.util.Collections;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import org.json.JSONObject;

public final class MainActivity extends Activity {
 private static final String ORIGIN=BuildConfig.PEDIDOS_WEB_ORIGIN;
 private static final String START=ORIGIN+"/app/?pitacco_pedidos=1";
 private final ExecutorService worker=Executors.newSingleThreadExecutor();
 private WebView web;
 private PedidosAppUpdater appUpdater;
 private static final int REQUEST_BT_PERMISSION=52, REQUEST_BT_ENABLE=54;
 private final android.os.Handler bluetoothHandler=new android.os.Handler(android.os.Looper.getMainLooper());
 private static final class PairedRequest{
  final String id;
  final androidx.webkit.JavaScriptReplyProxy reply;
  final PrintEngine engine;
  PairedRequest(String id,androidx.webkit.JavaScriptReplyProxy reply,PrintEngine engine){this.id=id;this.reply=reply;this.engine=engine;}
 }
 private PairedRequest pendingPaired;
 @Override public void onCreate(Bundle saved){
  super.onCreate(saved);
  getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
  if(ORIGIN.isEmpty()){
   TextView message=new TextView(this);message.setText("Ambiente de homologação ainda não configurado. Este APK de teste não acessa a loja em produção.");message.setPadding(32,32,32,32);setContentView(safeContent(message));return;
  }
  if(!WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)){
   TextView message=new TextView(this);message.setText("Atualize o Android System WebView para utilizar o Pitacco Pedidos.");setContentView(safeContent(message));return;
  }
  appUpdater=new PedidosAppUpdater(this);
  web=new WebView(this);setContentView(safeContent(web));
  WebSettings settings=web.getSettings();
  settings.setJavaScriptEnabled(true);settings.setDomStorageEnabled(true);settings.setAllowFileAccess(false);settings.setAllowContentAccess(false);settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
  settings.setJavaScriptCanOpenWindowsAutomatically(false);
  settings.setSupportMultipleWindows(false);
  settings.setMediaPlaybackRequiresUserGesture(false);
  settings.setUserAgentString(settings.getUserAgentString()+" PitaccoPedidos/"+appUpdater.installedVersion());
  web.setWebChromeClient(new WebChromeClient());
  web.setWebViewClient(new WebViewClient(){
   @Override public boolean shouldOverrideUrlLoading(WebView view,WebResourceRequest request){
    if(!request.isForMainFrame())return false;
    Uri u=request.getUrl();
    // Only the explicit full-panel link is opened in the device browser.
    if(request.hasGesture()&&trusted(u)&&"/app/".equals(u.getPath())&&u.getQuery()==null&&u.getFragment()==null){
     try{startActivity(new android.content.Intent(android.content.Intent.ACTION_VIEW,u));}catch(android.content.ActivityNotFoundException ignored){}
     return true;
    }
    return !trusted(u)||!"/app/".equals(u.getPath())||!"1".equals(u.getQueryParameter("pitacco_pedidos"));
   }
   @Override public void onReceivedSslError(WebView view,SslErrorHandler handler,android.net.http.SslError error){handler.cancel();}
  });
  PrintEngine engine=new PrintEngine(this);
  MerchantPushRegistration push=new MerchantPushRegistration(this,engine);
  WebViewCompat.addWebMessageListener(web,"PitaccoPedidosNative",Collections.singleton(ORIGIN),(view,message,source,isMainFrame,reply)->{
   if(!isMainFrame||!trusted(source)||!START.equals(view.getUrl()))return;
   final String data=message.getData();
   if(data==null||data.length()>2200000)return;
   // The device picker is the only path that may ask to turn on Bluetooth.
   // Do not launch permission dialogs or retry printing from the automatic queue.
   try{
    JSONObject request=new JSONObject(data);
    if("paired".equals(request.getString("command"))){
     String id=request.getString("id");
     runOnUiThread(()->beginPaired(id,reply,engine));
     return;
    }
   }catch(org.json.JSONException ignored){}
   worker.execute(()->{
    JSONObject response=new JSONObject();try{
     JSONObject input=new JSONObject(data);response.put("id",input.getString("id"));
     String command=input.getString("command");
     if(java.util.Arrays.asList("pushState","pushClear","pushPrepare","pushActivate","claimAlert").contains(command)){
      if(BuildConfig.DEBUG)throw new IllegalStateException("Notificações de produção indisponíveis no APK de homologação.");
      if("pushPrepare".equals(command)&&Build.VERSION.SDK_INT>=33&&checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED){
       JSONObject pushArgs=input.optJSONObject("args");
       if(pushArgs==null||!pushArgs.optBoolean("renewOnly",false))runOnUiThread(()->requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},53));
       throw new IllegalStateException("Autorize notificações e toque em ativar novamente.");
      }
      response.put("data",push.run(command,input.optJSONObject("args")));response.put("ok",true);
     }else{
     // No automatic order spool: only explicit manual copy and local configuration.
     if(!"discoverWifi".equals(command)&&!java.util.Arrays.asList("device","paired","routes","setRoute","test","manualCopy").contains(command)&&!java.util.Arrays.asList("jobStatus","prepare","send").contains(command))throw new IllegalStateException("Impressão automática Android ainda não habilitada.");
     if("paired".equals(command))throw new IllegalStateException("Use o seletor de impressoras Bluetooth.");
     response.put("data",engine.run(command,input.optJSONObject("args")));response.put("ok",true);
     }
    }catch(Exception e){try{response.put("ok",false);response.put("error",e.getMessage()==null?"Operação indisponível":e.getMessage());}catch(Exception ignored){}}
    runOnUiThread(()->{try{reply.postMessage(response.toString());}catch(Exception ignored){}});
   });
  });
  WebViewCompat.addWebMessageListener(web,"PitaccoPedidosUpdater",Collections.singleton(ORIGIN),(view,message,source,isMainFrame,reply)->{
   if(!isMainFrame||!trusted(source)||!START.equals(view.getUrl())||isFinishing()||isDestroyed())return;
   String request=message.getData();
   if(request==null||request.length()>4096)return;
   if("version".equals(request)){reply.postMessage("version:"+appUpdater.installedVersion());return;}
   if(!request.startsWith("install:"))return;
   if(BuildConfig.DEBUG){reply.postMessage("update:error:Atualização oficial indisponível no APK de homologação.");return;}
   try{
    JSONObject release=new JSONObject(request.substring(8));
    new android.app.AlertDialog.Builder(this)
      .setTitle("Atualizar Pitacco Pedidos?")
      .setMessage("O aplicativo será reiniciado durante a instalação. Escolha um momento em que não esteja registrando ou imprimindo pedidos. O Android solicitará sua confirmação.")
      .setPositiveButton("Baixar atualização",(d,w)->appUpdater.install(release,reply::postMessage))
      .setNegativeButton("Agora não",(d,w)->reply.postMessage("update:postponed"))
      .setOnCancelListener(d->reply.postMessage("update:postponed")).show();
   }catch(Exception e){reply.postMessage("update:error:Dados da atualização inválidos.");}
  });
  web.loadUrl(START);
 }
 private void pairedReply(PairedRequest request,Object result,String error){
  if(web==null||!START.equals(web.getUrl())||isFinishing()||isDestroyed())return;
  try{
   JSONObject response=new JSONObject().put("id",request.id).put("ok",error==null);
   if(error==null)response.put("data",result);else response.put("error",error);
   request.reply.postMessage(response.toString());
  }catch(Exception ignored){}
 }
 private void beginPaired(String id,androidx.webkit.JavaScriptReplyProxy reply,PrintEngine engine){
  if(web==null||!START.equals(web.getUrl())||isFinishing()||isDestroyed())return;
  PairedRequest request=new PairedRequest(id,reply,engine);
  if(pendingPaired!=null){pairedReply(request,null,"Conclua a solicitação de Bluetooth em andamento.");return;}
  pendingPaired=request;
  bluetoothHandler.postDelayed(()->{if(pendingPaired==request)finishPaired("Tempo de autorização esgotado. Toque novamente em listar Bluetooth.");},90000);
  try{
   if(Build.VERSION.SDK_INT>=31&&checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT)!=PackageManager.PERMISSION_GRANTED){
    requestPermissions(new String[]{Manifest.permission.BLUETOOTH_CONNECT},REQUEST_BT_PERMISSION);
   }else continuePaired(true);
  }catch(Exception e){finishPaired("Não foi possível solicitar acesso ao Bluetooth.");}
 }
 private void continuePaired(boolean mayRequestEnable){
  if(pendingPaired==null)return;
  try{
   if(Build.VERSION.SDK_INT>=31&&checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT)!=PackageManager.PERMISSION_GRANTED){
    finishPaired("Permita Dispositivos próximos nas configurações do Android e tente novamente.");return;
   }
   android.bluetooth.BluetoothManager manager=(android.bluetooth.BluetoothManager)getSystemService(BLUETOOTH_SERVICE);
   android.bluetooth.BluetoothAdapter adapter=manager==null?null:manager.getAdapter();
   if(adapter==null){finishPaired("Este aparelho não possui Bluetooth disponível.");return;}
   if(!adapter.isEnabled()){
    if(!mayRequestEnable){finishPaired("Bluetooth ainda desligado. Ative-o e tente novamente.");return;}
    startActivityForResult(new android.content.Intent(android.bluetooth.BluetoothAdapter.ACTION_REQUEST_ENABLE),REQUEST_BT_ENABLE);
    return;
   }
   PairedRequest request=pendingPaired;
   pendingPaired=null;
   bluetoothHandler.removeCallbacksAndMessages(null);
   worker.execute(()->{
    Object result=null;String error=null;
    try{result=request.engine.run("paired",new JSONObject());}
    catch(Exception e){error=e.getMessage()==null?"Não foi possível listar dispositivos pareados.":e.getMessage();}
    Object value=result;String message=error;
    runOnUiThread(()->pairedReply(request,value,message));
   });
  }catch(Exception e){finishPaired("Não foi possível ativar o Bluetooth. Confira as configurações do Android.");}
 }
 private void finishPaired(String message){
  PairedRequest request=pendingPaired;pendingPaired=null;
  bluetoothHandler.removeCallbacksAndMessages(null);
  if(request!=null)pairedReply(request,null,message);
 }
 @Override public void onRequestPermissionsResult(int requestCode,String[] permissions,int[] grantResults){
  super.onRequestPermissionsResult(requestCode,permissions,grantResults);
  if(requestCode==REQUEST_BT_PERMISSION&&pendingPaired!=null){
   if(grantResults.length>0&&grantResults[0]==PackageManager.PERMISSION_GRANTED)continuePaired(true);
   else finishPaired("Permissão de Dispositivos próximos recusada. Autorize nas configurações do Android e tente novamente.");
  }
 }
 @Override protected void onActivityResult(int requestCode,int resultCode,android.content.Intent data){
  super.onActivityResult(requestCode,resultCode,data);
  if(requestCode==REQUEST_BT_ENABLE&&pendingPaired!=null){
   if(resultCode==RESULT_OK)continuePaired(false);
   else finishPaired("Ativação do Bluetooth cancelada. Nenhuma impressão foi enviada.");
  }
 }
 // Keep the actual WebView viewport below the Android status bar and camera cutout.
 // A parent container, not WebView's own padding, controls the available content rectangle.
 private android.widget.FrameLayout safeContent(android.view.View content){
  final int chromeColor=android.graphics.Color.rgb(246,247,250);
  android.view.Window window=getWindow();
  android.widget.FrameLayout root=new android.widget.FrameLayout(this);
  root.setBackgroundColor(chromeColor);
  root.addView(content,new android.widget.FrameLayout.LayoutParams(-1,-1));
  window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
  if(Build.VERSION.SDK_INT>=30){
   window.setDecorFitsSystemWindows(false);
   window.setStatusBarColor(android.graphics.Color.TRANSPARENT);
   window.setNavigationBarColor(android.graphics.Color.TRANSPARENT);
   window.setNavigationBarContrastEnforced(false);
   android.view.WindowInsetsController controller=window.getInsetsController();
   if(controller!=null){
    int light=android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
     |android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
    controller.setSystemBarsAppearance(light,light);
   }
   root.setOnApplyWindowInsetsListener((v,insets)->{
    android.graphics.Insets safe=insets.getInsets(android.view.WindowInsets.Type.systemBars()
     |android.view.WindowInsets.Type.displayCutout()
     |android.view.WindowInsets.Type.ime());
    v.setPadding(safe.left,safe.top,safe.right,safe.bottom);
    return android.view.WindowInsets.CONSUMED;
   });
   root.addOnAttachStateChangeListener(new android.view.View.OnAttachStateChangeListener(){
    @Override public void onViewAttachedToWindow(android.view.View view){view.requestApplyInsets();}
    @Override public void onViewDetachedFromWindow(android.view.View view){}
   });
  }else{
   // Android 8–10: retain normal decor fitting and resize behavior.
   window.setStatusBarColor(chromeColor);
   window.setNavigationBarColor(chromeColor);
   window.getDecorView().setSystemUiVisibility(android.view.View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR
    |android.view.View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);
  }
  return root;
 }
 private static boolean trusted(Uri u){return u!=null&&"https".equals(u.getScheme())&&u.getHost()!=null&&u.getHost().equals(Uri.parse(ORIGIN).getHost())&&(u.getPort()==-1||u.getPort()==443)&&u.getUserInfo()==null;}
 @Override public void onBackPressed(){if(web!=null&&web.canGoBack())web.goBack();else super.onBackPressed();}
 @Override protected void onResume(){super.onResume();if(appUpdater!=null)appUpdater.onResume();}
 @Override public void onDestroy(){if(appUpdater!=null)appUpdater.close();pendingPaired=null;bluetoothHandler.removeCallbacksAndMessages(null);worker.shutdown();if(web!=null){web.destroy();web=null;}super.onDestroy();}
}
