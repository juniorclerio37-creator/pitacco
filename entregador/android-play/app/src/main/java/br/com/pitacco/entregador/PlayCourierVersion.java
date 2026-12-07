package br.com.pitacco.entregador;

import android.app.Activity;
import android.content.pm.PackageInfo;
import org.json.JSONObject;

/** Play-only substitute. No APK downloader, installer or external update intent. */
final class CourierAppUpdater {
    interface Respond { void send(String message); }
    private final Activity activity;
    CourierAppUpdater(Activity activity) { this.activity = activity; }

    public String installedVersion() {
        try {
            PackageInfo info = activity.getPackageManager().getPackageInfo(activity.getPackageName(), 0);
            return "play:" + (info.versionName == null ? "0.0.0" : info.versionName);
        } catch (Exception ignored) { return "play:0.0.0"; }
    }
    public void install(JSONObject ignored, Respond callback) {
        callback.send("update:error:As atualizações desta edição são feitas exclusivamente pela Google Play.");
    }
    public void onResume() {}
    public void close() {}
}
