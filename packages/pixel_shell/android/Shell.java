package run.eyg.pixel;

import android.Manifest;
import android.app.Activity;
import android.content.*;
import android.content.pm.PackageManager;
import android.location.LocationManager;
import android.net.Uri;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.wifi.*;
import android.os.*;
import android.provider.MediaStore;
import android.webkit.*;
import org.json.*;
import java.util.TreeSet;
import java.net.URL;
import javax.net.ssl.HttpsURLConnection;
import java.io.InputStream;
import java.io.ByteArrayOutputStream;
import java.util.concurrent.Executors;
import java.util.concurrent.ExecutorService;

public final class Shell extends Activity {
    private WebView web;
    private String effect;
    private JSONObject args;
    private Uri photo;
    private BroadcastReceiver receiver;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final ExecutorService hub = Executors.newFixedThreadPool(2);
    private final ConnectivityManager.NetworkCallback online = new ConnectivityManager.NetworkCallback(){
        private Network validated;
        @Override public void onCapabilitiesChanged(Network n, NetworkCapabilities caps){
            if(caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) && !n.equals(validated)){
                validated=n; runOnUiThread(()->{if(!isDestroyed()) web.evaluateJavascript("window.eygOnline && window.eygOnline()",null);});
            }
        }
        @Override public void onLost(Network n){if(n.equals(validated)) validated=null;}
    };

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        web = new WebView(this);
        web.setImportantForAutofill(android.view.View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        web.getSettings().setJavaScriptEnabled(true);
        web.getSettings().setAllowContentAccess(false);
        web.getSettings().setAllowFileAccessFromFileURLs(false);
        web.getSettings().setAllowUniversalAccessFromFileURLs(false);
        web.getSettings().setBlockNetworkLoads(true);
        web.setWebViewClient(new WebViewClient(){
            @Override public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest r){ return true; }
        });
        web.addJavascriptInterface(new Bridge(), "Android");
        setContentView(web);
        web.loadUrl("file:///android_asset/index.html");
        getSystemService(ConnectivityManager.class).registerDefaultNetworkCallback(online);
    }
    private final class Bridge {
        // Only the ledger and content-addressed module endpoints, never an
        // arbitrary URL. The interpreter checks the CID before evaluation.
        @JavascriptInterface public void hubRead(int id, String path) {
            hub.execute(() -> {
                int status=0; String text=""; HttpsURLConnection c=null;
                try {
                    if (!path.matches("/packages/pull(\\?(since|limit)=[0-9]+(&(since|limit)=[0-9]+)?)?|/modules/b[a-z2-7]+")) throw new IllegalArgumentException();
                    Network network=getSystemService(ConnectivityManager.class).getActiveNetwork();
                    if(network==null) throw new java.io.IOException();
                    c=(HttpsURLConnection)network.openConnection(new URL("https://eyg.run"+path));
                    c.setInstanceFollowRedirects(false); c.setConnectTimeout(8000); c.setReadTimeout(12000);
                    status=c.getResponseCode();
                    if(status==200) try(InputStream in=c.getInputStream(); ByteArrayOutputStream out=new ByteArrayOutputStream()) {
                        byte[] chunk=new byte[8192]; int n;
                        while((n=in.read(chunk))!=-1){if(out.size()+n>4194304) throw new java.io.IOException(); out.write(chunk,0,n);}
                        text=out.toString("UTF-8");
                    }
                } catch(Exception e){status=0;} finally {if(c!=null)c.disconnect();}
                String js="window.eygHubReply("+id+","+status+","+JSONObject.quote(text)+")";
                runOnUiThread(()->{if(!isDestroyed())web.evaluateJavascript(js,null);});
            });
        }
        @JavascriptInterface public void request(String label, String json) {
            runOnUiThread(() -> {
                if(effect != null) return;
                effect = label;
                try {
                    args = new JSONObject(json);
                    String permission;
                    switch(label){
                        case "WifiList": case "WifiConnect": case "WifiScan": permission=Manifest.permission.ACCESS_FINE_LOCATION; break;
                        case "TakePhoto": permission=Manifest.permission.WRITE_EXTERNAL_STORAGE; break;
                        default: fail("Unknown effect"); return;
                    }
                    if(checkSelfPermission(permission)!=PackageManager.PERMISSION_GRANTED)
                        requestPermissions(new String[]{permission}, 1);
                    else dispatch();
                } catch(Exception e){ fail("Invalid request"); }
            });
        }
    }
    @Override public void onRequestPermissionsResult(int code, String[] names, int[] grants){
        super.onRequestPermissionsResult(code,names,grants);
        if(code!=1 || effect==null) return;
        if(grants.length==1 && grants[0]==PackageManager.PERMISSION_GRANTED) dispatch();
        else fail("Permission denied");
    }
    private void dispatch(){
        try {
            if(effect.equals("TakePhoto")){ capture(); return; }
            WifiManager wifi = getApplicationContext().getSystemService(WifiManager.class);
            if(!wifi.isWifiEnabled()){fail("Turn Wi-Fi on in Settings");return;}
            if(!getSystemService(LocationManager.class).isLocationEnabled()){fail("Turn Location on in Settings");return;}
            if(effect.equals("WifiScan")){
                Intent scanner=new Intent("android.settings.WIFI_DPP_ENROLLEE_QR_CODE_SCANNER").setPackage("com.android.settings");
                if(scanner.resolveActivity(getPackageManager())==null){fail("Wi-Fi QR scanner unavailable");return;}
                startActivityForResult(scanner,3);
            } else if(effect.equals("WifiList")) scan(wifi); else connect(wifi);
        } catch(Exception e){ discardPhoto(); fail("Android could not complete the request"); }
    }
    private void scan(WifiManager wifi){
        receiver = new BroadcastReceiver(){ public void onReceive(Context c,Intent i){ networks(wifi); } };
        registerReceiver(receiver,new IntentFilter(WifiManager.SCAN_RESULTS_AVAILABLE_ACTION));
        if(!wifi.startScan()){networks(wifi);return;} // Android throttles scans; use the latest available results.
        handler.postDelayed(()->networks(wifi),12000);
    }
    private void networks(WifiManager wifi){
        try {
            TreeSet<String> names=new TreeSet<>();
            for(ScanResult r:wifi.getScanResults()) if(r.SSID!=null && !r.SSID.isEmpty()) names.add(r.SSID);
            reply("ok",new JSONArray(names));
        } catch(SecurityException e){fail("Location permission required");}
    }
    private static String quoted(String s){return "\""+s.replace("\\","\\\\").replace("\"","\\\"")+"\"";}
    private void connect(WifiManager wifi) throws JSONException {
        String name=args.getString("name"), pass=args.getString("password");
        if(name.isEmpty() || name.getBytes(java.nio.charset.StandardCharsets.UTF_8).length>32){fail("Invalid Wi-Fi name");return;}
        WifiConfiguration config=new WifiConfiguration();config.SSID=quoted(name);
        if(pass.isEmpty()) config.allowedKeyManagement.set(WifiConfiguration.KeyMgmt.NONE);
        else if(pass.matches("[0-9A-Fa-f]{64}")) config.preSharedKey=pass;
        else if(pass.length()>=8 && pass.length()<=63) config.preSharedKey=quoted(pass);
        else {fail("Invalid WPA passphrase length");return;}
        int id=wifi.addNetwork(config);
        if(id<0 || !wifi.enableNetwork(id,true)){fail("Android rejected network configuration");return;}
        awaitConnection(wifi,id,config.SSID,name);
    }
    private void awaitConnection(WifiManager wifi,int id,String ssid,String name){
        final long deadline=SystemClock.elapsedRealtime()+30000;
        handler.post(new Runnable(){public void run(){
            WifiInfo info=wifi.getConnectionInfo();
            if(info!=null && info.getNetworkId()>=0 && (id<0 || info.getNetworkId()==id) && ssid.equals(info.getSSID()) && info.getSupplicantState()==SupplicantState.COMPLETED && info.getIpAddress()!=0){reply("ok",name);return;}
            if(SystemClock.elapsedRealtime()>=deadline){fail("Connection timed out");return;}
            handler.postDelayed(this,500);
        }});
    }
    private void capture(){
        ContentValues values=new ContentValues();
        values.put(MediaStore.Images.Media.DISPLAY_NAME,"EYG-"+System.currentTimeMillis()+".jpg");
        values.put(MediaStore.Images.Media.MIME_TYPE,"image/jpeg");
        photo=getContentResolver().insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI,values);
        if(photo==null){fail("Cannot create photo");return;}
        Intent intent=new Intent(MediaStore.ACTION_IMAGE_CAPTURE);
        intent.putExtra(MediaStore.EXTRA_OUTPUT,photo);
        intent.setClipData(ClipData.newRawUri("Photo",photo));
        intent.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION|Intent.FLAG_GRANT_READ_URI_PERMISSION);
        startActivityForResult(intent,2);
    }
    private void discardPhoto(){if(photo!=null){getContentResolver().delete(photo,null,null);photo=null;}}
    @Override protected void onActivityResult(int code,int result,Intent data){
        super.onActivityResult(code,result,data);
        if(code==3 && "WifiScan".equals(effect)){
            if(result!=RESULT_OK){fail("Wi-Fi scan cancelled");return;}
            // Settings owns the QR payload. Only its selected network identity
            // crosses back to the EYG runtime after association and DHCP.
            WifiConfiguration target=data==null?null:data.getParcelableExtra("wifi_configuration");
            if(target==null || target.SSID==null || target.SSID.isEmpty()){fail("Scanner returned no network name");return;}
            String ssid=target.SSID;
            String name=ssid.length()>1 && ssid.startsWith("\"") && ssid.endsWith("\"")?ssid.substring(1,ssid.length()-1):ssid;
            awaitConnection(getApplicationContext().getSystemService(WifiManager.class),target.networkId,ssid,name);
            return;
        }
        if(code!=2 || photo==null)return;
        if(result==RESULT_OK){String uri=photo.toString();photo=null;reply("ok",uri);}
        else {discardPhoto();fail("Photo cancelled");}
    }
    private void fail(String reason){reply("error",reason);}
    private void cleanup(){handler.removeCallbacksAndMessages(null);if(receiver!=null){unregisterReceiver(receiver);receiver=null;}}
    private void reply(String key,Object value){
        cleanup(); effect=null;args=null;
        JSONObject obj=new JSONObject();try{obj.put(key,value);}catch(JSONException e){throw new IllegalStateException(e);}
        web.evaluateJavascript("window.eygReply("+obj+")",null);
    }
    @Override protected void onDestroy(){cleanup();getSystemService(ConnectivityManager.class).unregisterNetworkCallback(online);hub.shutdownNow();web.removeJavascriptInterface("Android");web.destroy();super.onDestroy();}
}
