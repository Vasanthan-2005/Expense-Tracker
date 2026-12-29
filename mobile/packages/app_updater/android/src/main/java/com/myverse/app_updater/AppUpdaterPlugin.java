package com.myverse.app_updater;

import android.app.Activity;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.util.Log;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/** The Android side of the updater: versions, checksums and the system's package installer. */
public final class AppUpdaterPlugin implements FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private static final String TAG = "AppUpdater";
    private static final Handler MAIN = new Handler(Looper.getMainLooper());

    /** The plugin of the engine that shows the app, not of one that works in the background. */
    @Nullable
    private static AppUpdaterPlugin visible;

    private Context context;
    private MethodChannel channel;
    private ExecutorService worker;
    @Nullable
    private Activity activity;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        context = binding.getApplicationContext();
        worker = Executors.newSingleThreadExecutor();
        channel = new MethodChannel(binding.getBinaryMessenger(), "com.myverse.app_updater");
        channel.setMethodCallHandler(this);
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
        worker.shutdown();
        if (visible == this) visible = null;
    }

    @Override
    public void onAttachedToActivity(@NonNull ActivityPluginBinding binding) {
        activity = binding.getActivity();
        visible = this;
    }

    @Override
    public void onReattachedToActivityForConfigChanges(@NonNull ActivityPluginBinding binding) {
        onAttachedToActivity(binding);
    }

    @Override
    public void onDetachedFromActivityForConfigChanges() {
        activity = null;
    }

    @Override
    public void onDetachedFromActivity() {
        activity = null;
    }

    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        String text = call.arguments instanceof String ? (String) call.arguments : "";
        switch (call.method) {
            case "installed" -> inBackground(result, this::installed);
            case "readState" -> inBackground(result, () -> state().getString("state", null));
            case "writeState" -> inBackground(result, () -> {
                state().edit().putString("state", text).apply();
                return null;
            });
            case "updatesFolder" -> inBackground(result, () -> folder().getPath());
            case "freeBytes" -> inBackground(result, () -> folder().getUsableSpace());
            case "sha256" -> inBackground(result, () -> sha256(new File(text)));
            case "inspect" -> inBackground(result, () -> inspect(new File(text)));
            case "canInstall" -> result.success(Build.VERSION.SDK_INT < Build.VERSION_CODES.O
                    || context.getPackageManager().canRequestPackageInstalls());
            case "openInstallSettings" -> openInstallSettings(result);
            case "install" -> inBackground(result, () -> {
                install(new File(text));
                return null;
            });
            default -> result.notImplemented();
        }
    }

    /** Reading and hashing a large file would freeze the app on the main thread. */
    private void inBackground(MethodChannel.Result result, Callable<Object> work) {
        worker.execute(() -> {
            try {
                Object value = work.call();
                MAIN.post(() -> result.success(value));
            } catch (Exception e) {
                Log.w(TAG, e);
                MAIN.post(() -> result.error("app_updater", String.valueOf(e.getMessage()), null));
            }
        });
    }

    private SharedPreferences state() {
        return context.getSharedPreferences("app_updater", Context.MODE_PRIVATE);
    }

    private File folder() throws IOException {
        File folder = new File(context.getCacheDir(), "app_updates");
        if (!folder.isDirectory() && !folder.mkdirs()) throw new IOException("No folder for updates");
        return folder;
    }

    private Object installed() throws PackageManager.NameNotFoundException {
        PackageInfo info = context.getPackageManager().getPackageInfo(context.getPackageName(), 0);
        Map<String, Object> app = new HashMap<>();
        app.put("packageName", info.packageName);
        app.put("versionName", String.valueOf(info.versionName));
        app.put("versionCode", versionCode(info));
        return app;
    }

    private static String sha256(File file) throws Exception {
        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        try (InputStream in = new FileInputStream(file)) {
            byte[] buffer = new byte[256 * 1024];
            for (int n; (n = in.read(buffer)) > 0; ) digest.update(buffer, 0, n);
        }
        StringBuilder hex = new StringBuilder(64);
        for (byte b : digest.digest()) hex.append(String.format("%02x", b));
        return hex.toString();
    }

    @Nullable
    private Object inspect(File file) throws PackageManager.NameNotFoundException {
        PackageManager packages = context.getPackageManager();
        PackageInfo apk = packages.getPackageArchiveInfo(file.getPath(), signerFlag());
        if (apk == null) return null;
        Set<Signature> theirs = signers(apk);
        Set<Signature> ours = signers(packages.getPackageInfo(context.getPackageName(), signerFlag()));
        Map<String, Object> contents = new HashMap<>();
        contents.put("packageName", apk.packageName);
        contents.put("versionCode", versionCode(apk));
        // Some Android versions do not read the signature of a file.
        contents.put("sameSigner", theirs.isEmpty() || ours.isEmpty() ? null : theirs.equals(ours));
        return contents;
    }

    @SuppressWarnings("deprecation")
    private static int signerFlag() {
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
                ? PackageManager.GET_SIGNING_CERTIFICATES
                : PackageManager.GET_SIGNATURES;
    }

    @SuppressWarnings("deprecation")
    private static Set<Signature> signers(PackageInfo info) {
        Signature[] found = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
                ? (info.signingInfo == null ? null : info.signingInfo.getApkContentsSigners())
                : info.signatures;
        return found == null ? new HashSet<>() : new HashSet<>(Arrays.asList(found));
    }

    @SuppressWarnings("deprecation")
    private static long versionCode(PackageInfo info) {
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.P ? info.getLongVersionCode() : info.versionCode;
    }

    private void openInstallSettings(MethodChannel.Result result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            result.success(null);
            return;
        }
        Intent intent = new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:" + context.getPackageName()));
        try {
            start(intent);
            result.success(null);
        } catch (Exception e) {
            result.error("app_updater", e.getMessage(), null);
        }
    }

    private void install(File file) throws IOException {
        PackageInstaller installer = context.getPackageManager().getPackageInstaller();
        for (PackageInstaller.SessionInfo old : installer.getMySessions()) {
            try {
                installer.abandonSession(old.getSessionId());
            } catch (SecurityException ignored) {
                // Already finished.
            }
        }
        PackageInstaller.SessionParams params =
                new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL);
        params.setAppPackageName(context.getPackageName());
        params.setSize(file.length());
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED);
        }
        int id = installer.createSession(params);
        try (PackageInstaller.Session session = installer.openSession(id)) {
            try (InputStream in = new FileInputStream(file);
                 OutputStream out = session.openWrite("base.apk", 0, file.length())) {
                byte[] buffer = new byte[256 * 1024];
                for (int n; (n = in.read(buffer)) > 0; ) out.write(buffer, 0, n);
                session.fsync(out);
            }
            // Mutable, because Android adds the outcome to it. It names this app's own receiver.
            int flags = PendingIntent.FLAG_UPDATE_CURRENT
                    | (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S ? PendingIntent.FLAG_MUTABLE : 0);
            Intent outcome = new Intent(context, InstallResultReceiver.class);
            session.commit(PendingIntent.getBroadcast(context, id, outcome, flags).getIntentSender());
        } catch (IOException | RuntimeException e) {
            installer.abandonSession(id);
            throw e;
        }
    }

    private void start(Intent intent) {
        if (activity != null) {
            activity.startActivity(intent);
        } else {
            context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        }
    }

    /** Opens Android's own question whether to install the update. */
    static void askUser(Context context, @Nullable Intent confirm) {
        try {
            if (confirm == null) throw new IllegalStateException("Android gave nothing to confirm");
            if (visible != null) {
                visible.start(confirm);
            } else {
                context.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            }
        } catch (RuntimeException e) {
            Log.w(TAG, e);
            report("failed");
        }
    }

    static void report(String outcome) {
        MAIN.post(() -> {
            if (visible != null) visible.channel.invokeMethod("installResult", outcome);
        });
    }
}
