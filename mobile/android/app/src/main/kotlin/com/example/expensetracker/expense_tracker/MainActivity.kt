package com.example.expensetracker.expense_tracker

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    private val CHANNEL = "com.example.expense_tracker/bubble"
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
