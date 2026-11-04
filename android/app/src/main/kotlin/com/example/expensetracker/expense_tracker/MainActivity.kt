package com.example.expensetracker.expense_tracker

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {

    private val CHANNEL = "com.example.expense_tracker/bubble"
    private val UPDATE_CHANNEL = "com.example.expense_tracker/app_update"
    private var methodChannel: MethodChannel? = null

    private val expenseReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == FloatingBubbleService.ACTION_EXPENSE_ADDED) {
                methodChannel?.invokeMethod("onExpenseAdded", null)
            }
        }
    }

    private fun isBubbleEnabled(): Boolean {
        val prefs = getSharedPreferences("bubble_prefs", Context.MODE_PRIVATE)
        return prefs.getBoolean("is_enabled", false)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "checkPermission" -> {
                    result.success(checkOverlayPermission())
                }
                "requestPermission" -> {
                    requestOverlayPermission()
                    result.success(true)
                }
                "startBubble" -> {
                    val prefs = getSharedPreferences("bubble_prefs", Context.MODE_PRIVATE)
                    prefs.edit().putBoolean("is_enabled", true).apply()
                    if (checkOverlayPermission()) {
                        val intent = Intent(this, FloatingBubbleService::class.java)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                "stopBubble" -> {
                    val prefs = getSharedPreferences("bubble_prefs", Context.MODE_PRIVATE)
                    prefs.edit().putBoolean("is_enabled", false).apply()
                    FloatingBubbleService.instance?.stopSelfService()
                    val intent = Intent(this, FloatingBubbleService::class.java).apply {
                        action = FloatingBubbleService.ACTION_STOP_BUBBLE
                    }
                    try {
                        startService(intent)
                    } catch (_: Exception) {}
                    try {
                        stopService(intent)
                    } catch (_: Exception) {}
                    result.success(true)
                }
                "isBubbleRunning" -> {
                    result.success(FloatingBubbleService.isRunning && isBubbleEnabled())
                }
                "updateTheme" -> {
                    val themeName = call.argument<String>("theme") ?: "dark"
                    val prefs = getSharedPreferences("bubble_prefs", Context.MODE_PRIVATE)
                    prefs.edit().putString("theme_option", themeName).apply()
                    FloatingBubbleService.instance?.onThemeUpdated(themeName)
                    val intent = Intent(this, FloatingBubbleService::class.java).apply {
                        action = FloatingBubbleService.ACTION_UPDATE_THEME
                        putExtra("theme", themeName)
                    }
                    try {
                        startService(intent)
                    } catch (_: Exception) {}
                    result.success(true)
                }
                "updateCurrency" -> {
                    val symbol = call.argument<String>("currency") ?: "₹"
                    val prefs = getSharedPreferences("bubble_prefs", Context.MODE_PRIVATE)
                    prefs.edit().putString("currency_symbol", symbol).apply()
                    FloatingBubbleService.instance?.onCurrencyUpdated(symbol)
                    result.success(true)
                }
                else -> {
                    result.notImplemented()
                }
            }
        }

        val updateChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATE_CHANNEL)
        updateChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getAppVersion" -> {
                    try {
                        val pInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            packageManager.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0))
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(packageName, 0)
                        }
                        val versionName = pInfo.versionName ?: "1.0.0"
                        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            pInfo.longVersionCode
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(packageName, 0).versionCode.toLong()
                        }
                        result.success(mapOf("versionName" to versionName, "versionCode" to versionCode))
                    } catch (e: Exception) {
                        result.error("VERSION_ERROR", e.localizedMessage, null)
                    }
                }
                "canRequestPackageInstalls" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        result.success(packageManager.canRequestPackageInstalls())
                    } else {
                        result.success(true)
                    }
                }
                "openInstallPermissionSettings" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        try {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")
                            )
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("SETTINGS_ERROR", e.localizedMessage, null)
                        }
                    } else {
                        result.success(true)
                    }
                }
                "installApk" -> {
                    val filePath = call.argument<String>("filePath")
                    if (filePath.isNullOrEmpty()) {
                        result.error("INVALID_PATH", "File path is null or empty", null)
                        return@setMethodCallHandler
                    }
                    val file = File(filePath)
                    if (!file.exists()) {
                        result.error("FILE_NOT_FOUND", "APK file does not exist at $filePath", null)
                        return@setMethodCallHandler
                    }

                    try {
                        val uri = androidx.core.content.FileProvider.getUriForFile(
                            applicationContext,
                            "$packageName.fileprovider",
                            file
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("INSTALL_ERROR", e.localizedMessage, null)
                    }
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        if (!isBubbleEnabled()) {
            if (FloatingBubbleService.isRunning) {
                FloatingBubbleService.instance?.stopSelfService()
                val intent = Intent(this, FloatingBubbleService::class.java).apply {
                    action = FloatingBubbleService.ACTION_STOP_BUBBLE
                }
                try {
                    startService(intent)
                } catch (_: Exception) {}
                try {
                    stopService(intent)
                } catch (_: Exception) {}
            }
        } else if (FloatingBubbleService.isRunning) {
            val intent = Intent(this, FloatingBubbleService::class.java).apply {
                action = FloatingBubbleService.ACTION_HIDE_BUBBLE
            }
            try {
                startService(intent)
            } catch (_: Exception) {}
        }
    }

    override fun onStart() {
        super.onStart()
        val filter = IntentFilter(FloatingBubbleService.ACTION_EXPENSE_ADDED)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            registerReceiver(expenseReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(expenseReceiver, filter)
        }
    }

    override fun onStop() {
        super.onStop()
        try {
            unregisterReceiver(expenseReceiver)
        } catch (_: Exception) {}

        if (isBubbleEnabled()) {
            if (FloatingBubbleService.isRunning) {
                val intent = Intent(this, FloatingBubbleService::class.java).apply {
                    action = FloatingBubbleService.ACTION_SHOW_BUBBLE
                }
                try {
                    startService(intent)
                } catch (_: Exception) {}
            }
        } else {
            if (FloatingBubbleService.isRunning) {
                FloatingBubbleService.instance?.stopSelfService()
                val intent = Intent(this, FloatingBubbleService::class.java).apply {
                    action = FloatingBubbleService.ACTION_STOP_BUBBLE
                }
                try {
                    startService(intent)
                } catch (_: Exception) {}
                try {
                    stopService(intent)
                } catch (_: Exception) {}
            }
        }
    }

    private fun checkOverlayPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(this)
        } else {
            true
        }
    }

    private fun requestOverlayPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(this)) {
            val intent = Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:$packageName")
            )
            startActivity(intent)
        }
    }
}
