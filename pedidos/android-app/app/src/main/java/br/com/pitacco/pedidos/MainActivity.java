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
 private static final String ORIGIN="https://app.pitacco.com.br";
 private static final String START=ORIGIN+"/app/?pitacco_pedidos=1";
 private final ExecutorService worker=Executors.newSingleThreadExecutor();
 private WebView web;
 @Override public void onCreate(Bundle saved){
  super.onCreate(saved);
  getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
  if(!WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)){
   TextView message=new TextView(this);message.setText("Atualize o Android System WebView para utilizar o Pitacco Pedidos.");setContentView(message);return;
  }
  web=new WebView(this);setContentView(web);
  if(Build.VERSION.SDK_INT>=35)web.setOnApplyWindowInsetsListener((v,insets)->{android.graphics.Insets bars=insets.getInsets(android.view.WindowInsets.Type.systemBars());v.setPadding(bars.left,bars.top,bars.right,bars.bottom);return insets;});
  WebSettings settings=web.getSettings();
  settings.setJavaScriptEnabled(true);settings.setDomStorageEnabled(true);settings.setAllowFileAccess(false);settings.setAllowContentAccess(false);settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
  settings.setJavaScriptCanOpenWindowsAutomatically(false);
  settings.setSupportMultipleWindows(false);
  settings.setMediaPlaybackRequiresUserGesture(false);
  settings.setUserAgentString(settings.getUserAgentString()+" PitaccoPedidos/1.0.0");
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
   worker.execute(()->{
    JSONObject response=new JSONObject();try{
     JSONObject input=new JSONObject(data);response.put("id",input.getString("id"));
     String command=input.getString("command");
     if(java.util.Arrays.asList("pushState","pushClear","pushPrepare","pushActivate","claimAlert").contains(command)){
      if("pushPrepare".equals(command)&&Build.VERSION.SDK_INT>=33&&checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED){
       runOnUiThread(()->requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},53));
       throw new IllegalStateException("Autorize notificações e toque em ativar novamente.");
      }
      response.put("data",push.run(command,input.optJSONObject("args")));response.put("ok",true);
     }else{
     // No automatic order spool: only explicit manual copy and local configuration.
     if(!java.util.Arrays.asList("device","paired","routes","setRoute","test","manualCopy").contains(command)&&!java.util.Arrays.asList("jobStatus","prepare","send").contains(command))throw new IllegalStateException("Impressão automática Android ainda não habilitada.");
     if("paired".equals(command)&&Build.VERSION.SDK_INT>=31&&checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT)!=PackageManager.PERMISSION_GRANTED){
      runOnUiThread(()->requestPermissions(new String[]{Manifest.permission.BLUETOOTH_CONNECT},52));
      throw new IllegalStateException("Autorize Dispositivos próximos e tente novamente.");
     }
     response.put("data",engine.run(command,input.optJSONObject("args")));response.put("ok",true);
     }
    }catch(Exception e){try{response.put("ok",false);response.put("error",e.getMessage()==null?"Operação indisponível":e.getMessage());}catch(Exception ignored){}}
    runOnUiThread(()->{try{reply.postMessage(response.toString());}catch(Exception ignored){}});
   });
  });
  web.loadUrl(START);
 }
 private static boolean trusted(Uri u){return u!=null&&"https".equals(u.getScheme())&&"app.pitacco.com.br".equals(u.getHost())&&(u.getPort()==-1||u.getPort()==443)&&u.getUserInfo()==null;}
 @Override public void onBackPressed(){if(web!=null&&web.canGoBack())web.goBack();else super.onBackPressed();}
 @Override public void onDestroy(){worker.shutdown();if(web!=null){web.destroy();web=null;}super.onDestroy();}
}
