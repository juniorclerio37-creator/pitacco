package br.com.pitacco.pedidos;

import android.content.Context;
import android.content.SharedPreferences;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothSocket;
import android.util.Base64;
import android.util.AtomicFile;
import java.io.File;
import java.io.FileOutputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.UUID;
import org.json.JSONArray;
import org.json.JSONObject;

final class PrintEngine {
 private final Context context;
 private final SharedPreferences settings,ledger;
 private final File spool;
 private static final UUID SPP=UUID.fromString("00001101-0000-1000-8000-00805f9b34fb");
 PrintEngine(Context c){context=c.getApplicationContext();settings=context.getSharedPreferences("pedidos-print-settings",0);ledger=context.getSharedPreferences("pedidos-print-ledger",0);spool=new File(context.getFilesDir(),"print-spool");if(!spool.exists())spool.mkdirs();}
 private String uuid(JSONObject a,String key)throws Exception{String value=a.getString(key);if(!UUID.fromString(value).toString().equals(value.toLowerCase(java.util.Locale.ROOT)))throw new IllegalArgumentException("Identificador inválido");return value.toLowerCase(java.util.Locale.ROOT);}
 private String sector(JSONObject a)throws Exception{String s=a.getString("sector");if(s.isEmpty()||s.length()>80)throw new IllegalArgumentException("Setor inválido");return s;}
 private void save(SharedPreferences p,String key,String value){if(!p.edit().putString(key,value).commit())throw new IllegalStateException("Não foi possível salvar a fila local.");}
 private JSONObject routes(String store)throws Exception{return new JSONObject(settings.getString("routes:"+store,"{}"));}
 private BluetoothAdapter adapter(){BluetoothManager manager=(BluetoothManager)context.getSystemService(Context.BLUETOOTH_SERVICE);return manager==null?null:manager.getAdapter();}
 private static boolean localIp(String a){
  String[] n=a.split("\\.",-1);if(n.length!=4)return false;int[] p=new int[4];
  try{for(int i=0;i<4;i++){if(!n[i].matches("[0-9]{1,3}"))return false;p[i]=Integer.parseInt(n[i]);if(p[i]>255)return false;}}catch(Exception e){return false;}
  return p[0]==10||(p[0]==192&&p[1]==168)||(p[0]==172&&p[1]>=16&&p[1]<=31);
 }
 private JSONObject validateRoute(String type,String address)throws Exception{
  if("wifi".equals(type)){if(!localIp(address))throw new IllegalArgumentException("Informe o IPv4 local da impressora.");}
  else if("bluetooth".equals(type)){if(!BluetoothAdapter.checkBluetoothAddress(address.toUpperCase(java.util.Locale.ROOT)))throw new IllegalArgumentException("Endereço Bluetooth inválido.");address=address.toUpperCase(java.util.Locale.ROOT);}
  else throw new IllegalArgumentException("Conexão inválida");
  return new JSONObject().put("type",type).put("address",address);
 }
 private String status(String key){String state=ledger.getString(key,"");return "sending".equals(state)?"uncertain":state;}
 private AtomicFile file(String key){return new AtomicFile(new File(spool,key+".json"));}
 private void writeFile(AtomicFile file,JSONObject data)throws Exception{FileOutputStream out=file.startWrite();try{out.write(data.toString().getBytes(StandardCharsets.UTF_8));file.finishWrite(out);}catch(Exception e){file.failWrite(out);throw e;}}
 private static byte[] raster(String encoded){
  String[] p=encoded.split(":",4);if(p.length!=4||!"PITACCO_RASTER_V1".equals(p[0]))throw new IllegalArgumentException("Comanda gráfica inválida");
  int width=Integer.parseInt(p[1]),height=Integer.parseInt(p[2]);if((width!=384&&width!=576)||height<1||height>16000)throw new IllegalArgumentException("Papel inválido");
  byte[] bitmap=Base64.decode(p[3],Base64.DEFAULT);if(bitmap.length!=width/8*height)throw new IllegalArgumentException("Comanda incompleta");
  java.io.ByteArrayOutputStream bytes=new java.io.ByteArrayOutputStream();bytes.write(27);bytes.write(64);
  int stride=width/8;
  for(int row=0;row<height;row+=256){int h=Math.min(256,height-row);byte[] header={(byte)29,(byte)118,(byte)48,0,(byte)(stride&255),(byte)(stride>>8),(byte)(h&255),(byte)(h>>8)};bytes.write(header,0,header.length);bytes.write(bitmap,row*stride,h*stride);}
  bytes.write(10);bytes.write(10);bytes.write(10);
  return bytes.toByteArray();
 }
 private void transmit(JSONObject route,byte[] bytes)throws Exception{
  String type=route.getString("type"),address=route.getString("address");
  validateRoute(type,address);
  if("wifi".equals(type)){
   try(Socket socket=new Socket()){socket.connect(new InetSocketAddress(address,9100),5000);socket.getOutputStream().write(bytes);socket.getOutputStream().flush();}
  }else{
   BluetoothAdapter a=adapter();if(a==null||!a.isEnabled())throw new IllegalStateException("Bluetooth indisponível.");
   BluetoothDevice target=null;for(BluetoothDevice d:a.getBondedDevices())if(address.equals(d.getAddress()))target=d;
   if(target==null)throw new IllegalStateException("Pareie a impressora nas configurações do Android.");
   try(BluetoothSocket socket=target.createRfcommSocketToServiceRecord(SPP)){socket.connect();OutputStream out=socket.getOutputStream();out.write(bytes);out.flush();}
  }
 }
 // Explicit user-initiated discovery only; never print or change a saved route.
 // Use the active Wi-Fi network, not cellular, VPN or arbitrary addresses.
 private JSONArray discoverWifi()throws Exception{
  android.net.ConnectivityManager cm=(android.net.ConnectivityManager)context.getSystemService(Context.CONNECTIVITY_SERVICE);
  android.net.Network network=cm==null?null:cm.getActiveNetwork();
  android.net.NetworkCapabilities caps=network==null?null:cm.getNetworkCapabilities(network);
  if(caps==null||!caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI)||caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_VPN))
   throw new IllegalStateException("Conecte o celular ao mesmo Wi-Fi da impressora e tente novamente. Se necessário, use o IP manual.");
  android.net.LinkProperties link=cm.getLinkProperties(network);
  if(link==null)throw new IllegalStateException("Não foi possível identificar a rede Wi-Fi.");
  android.net.LinkAddress selected=null;
  for(android.net.LinkAddress candidate:link.getLinkAddresses()){
   if(candidate.getAddress() instanceof java.net.Inet4Address&&localIp(candidate.getAddress().getHostAddress())&&candidate.getPrefixLength()>=8&&candidate.getPrefixLength()<=30){selected=candidate;break;}
  }
  if(selected==null)throw new IllegalStateException("Rede IPv4 local indisponível. Informe o IP manualmente.");
  byte[] ip=selected.getAddress().getAddress();
  long own=0;for(byte octet:ip)own=(own<<8)|(octet&255);
  // Even on larger networks, never search more than the current /24.
  int prefix=Math.max(24,selected.getPrefixLength());
  long mask=(0xffffffffL<<(32-prefix))&0xffffffffL;
  long first=(own&mask)+1,last=(own|(~mask&0xffffffffL))-1;
  java.util.concurrent.ExecutorService pool=java.util.concurrent.Executors.newFixedThreadPool(12);
  java.util.List<java.util.concurrent.Callable<String>> tasks=new java.util.ArrayList<>();
  for(long host=first;host<=last;host++){
   if(host==own)continue;
   final long value=host;
   final String address=((value>>24)&255)+"."+((value>>16)&255)+"."+((value>>8)&255)+"."+(value&255);
   if(!localIp(address))continue;
   tasks.add(()->{
    // TCP connection only: no payload, no port enumeration, no printing.
    try(Socket socket=network.getSocketFactory().createSocket()){
     socket.connect(new InetSocketAddress(address,9100),400);return address;
    }catch(java.io.IOException|SecurityException e){return null;}
   });
  }
  JSONArray found=new JSONArray();
  try{
   for(java.util.concurrent.Future<String> probe:pool.invokeAll(tasks,14000,java.util.concurrent.TimeUnit.MILLISECONDS)){
    if(probe.isCancelled())continue;
    String address=probe.get();
    if(address!=null)found.put(new JSONObject().put("address",address).put("name","Possível impressora"));
   }
  }finally{pool.shutdownNow();}
  if(!network.equals(cm.getActiveNetwork()))throw new IllegalStateException("A rede mudou durante a busca. Tente novamente.");
  return found;
 }
 synchronized Object run(String command,JSONObject args)throws Exception{
  if(args==null)args=new JSONObject();
  if("discoverWifi".equals(command))return discoverWifi();
  if("device".equals(command)){String id=settings.getString("device","");if(id.isEmpty()){id=UUID.randomUUID().toString();save(settings,"device",id);}return id;}
  if("paired".equals(command)){JSONArray result=new JSONArray();BluetoothAdapter a=adapter();if(a==null||!a.isEnabled())throw new IllegalStateException("Bluetooth desligado ou indisponível. Ative-o para listar impressoras.");for(BluetoothDevice d:a.getBondedDevices())result.put(new JSONObject().put("name",d.getName()).put("address",d.getAddress()));return result;}
  String store=uuid(args,"storeId");
  if("routes".equals(command))return routes(store);
  if("setRoute".equals(command)){JSONObject r=routes(store);int width=args.optInt("width",80);if(width!=58&&width!=80)throw new IllegalArgumentException("Papel inválido");r.put(sector(args),validateRoute(args.getString("type"),args.getString("address")).put("width",width));save(settings,"routes:"+store,r.toString());return r;}
  if("test".equals(command)){
   JSONObject route=routes(store).getJSONObject(sector(args));
   String encoded=args.getString("raster");int width=route.optInt("width",80);
   if(!encoded.startsWith("PITACCO_RASTER_V1:"+(width==58?384:576)+":"))throw new IllegalArgumentException("Largura da comanda divergente da configuração.");
   transmit(route,raster(encoded));return "submitted";
  }
  if("manualCopy".equals(command)){
   // A separate namespace; never interacts with the server queue or its job IDs.
   String request=uuid(args,"requestId"),key="copy_"+store+"_"+request;
   String prior=status(key);
   if(!prior.isEmpty())return prior;
   if(!"balcao".equals(sector(args)))throw new IllegalArgumentException("Segunda via disponível somente na impressora principal.");
   JSONObject route=routes(store).getJSONObject("balcao");
   String encoded=args.getString("raster");
   int width=route.optInt("width",80);
   if(!encoded.startsWith("PITACCO_RASTER_V1:"+(width==58?384:576)+":"))throw new IllegalArgumentException("Largura da comanda divergente da configuração.");
   byte[] bytes=raster(encoded);
   save(ledger,key,"sending");
   try{transmit(route,bytes);save(ledger,key,"submitted");return "submitted";}
   catch(Exception e){save(ledger,key,"uncertain");return "uncertain";}
  }
  String job=uuid(args,"jobId"),key=store+"_"+job;
  String state=status(key);
  if("jobStatus".equals(command))return state;
  if("prepare".equals(command)){
   if(!state.isEmpty())return state;
   String sector=sector(args),encoded=args.getString("raster");raster(encoded);
   JSONObject route=routes(store).getJSONObject(sector);
   int width=route.optInt("width",80);
   if(!encoded.startsWith("PITACCO_RASTER_V1:"+(width==58?384:576)+":"))throw new IllegalArgumentException("Largura da comanda divergente da configuração.");
   writeFile(file(key),new JSONObject().put("sector",sector).put("raster",encoded).put("route",route));
   save(ledger,key,"ready");return "ready";
  }
  if("send".equals(command)){
   if("submitted".equals(state)||"uncertain".equals(state))return state;
   if(!"ready".equals(state))throw new IllegalStateException("Trabalho não preparado.");
   JSONObject payload=new JSONObject(new String(file(key).readFully(),StandardCharsets.UTF_8));
   if(!payload.getString("sector").equals(sector(args)))throw new IllegalStateException("Setor divergente.");
   byte[] bytes=raster(payload.getString("raster"));
   // Persist before any bytes can reach the printer. A crash is uncertain, never retried automatically.
   save(ledger,key,"sending");
   try{transmit(payload.getJSONObject("route"),bytes);save(ledger,key,"submitted");file(key).delete();return "submitted";}
   catch(Exception e){save(ledger,key,"uncertain");file(key).delete();return "uncertain";}
  }
  throw new IllegalArgumentException("Comando não permitido");
 }
}
