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
 synchronized Object run(String command,JSONObject args)throws Exception{
  if(args==null)args=new JSONObject();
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
