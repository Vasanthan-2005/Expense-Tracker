package com.myverse.app_updater;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInstaller;
import android.os.Build;
import android.util.Log;

/** Hears from Android how an installation is going. */
public final class InstallResultReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        int status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            Intent confirm = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
                    ? intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent.class)
                    : intent.getParcelableExtra(Intent.EXTRA_INTENT);
            AppUpdaterPlugin.askUser(context, confirm);
            return;
        }
        if (status == PackageInstaller.STATUS_SUCCESS) return;
        Log.w("AppUpdater", "Install status " + status + ": "
                + intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE));
        AppUpdaterPlugin.report(switch (status) {
            case PackageInstaller.STATUS_FAILURE_ABORTED -> "aborted";
            case PackageInstaller.STATUS_FAILURE_BLOCKED -> "blocked";
            case PackageInstaller.STATUS_FAILURE_STORAGE -> "storage";
            case PackageInstaller.STATUS_FAILURE_CONFLICT -> "conflict";
            default -> "failed";
        });
    }
}
