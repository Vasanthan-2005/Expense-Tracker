package com.example.expensetracker.expense_tracker

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.database.sqlite.SQLiteDatabase
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.DisplayMetrics
import android.view.*
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.app.NotificationCompat
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.*
import kotlin.math.abs

class FloatingBubbleService : Service() {

    private lateinit var windowManager: WindowManager
    private var bubbleView: View? = null
    private var quickExpenseView: View? = null

    private var screenWidth = 0
    private var screenHeight = 0
    private var bubbleSizePx = 0

    private var isExpanded = false
    private var selectedCategoryId = 1
    private var selectedCategoryName = "Petrol"
    private var selectedPaymentMethod = "UPI"

    // Caches to eliminate redundant disk I/O and reduce battery drain
    private var cachedDbFile: File? = null
    private var cachedCategories: List<Pair<Int, String>>? = null

    // Screen state receiver to eliminate GPU compositing while screen is off
    private val screenStateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    // Stop drawing bubble overlay when device screen is turned off
                    bubbleView?.visibility = View.GONE
                }
                Intent.ACTION_SCREEN_ON -> {
                    // Restore bubble if setting is enabled and quick expense is not expanded
                    if (isBubbleEnabled() && !isExpanded) {
                        bubbleView?.visibility = View.VISIBLE
                    }
                }
            }
        }
    }

    companion object {
        var isRunning = false
        var instance: FloatingBubbleService? = null
        const val ACTION_EXPENSE_ADDED = "com.example.expensetracker.expense_tracker.EXPENSE_ADDED"
        const val ACTION_SHOW_BUBBLE = "com.example.expensetracker.expense_tracker.SHOW_BUBBLE"
        const val ACTION_HIDE_BUBBLE = "com.example.expensetracker.expense_tracker.HIDE_BUBBLE"
        const val ACTION_STOP_BUBBLE = "com.example.expensetracker.expense_tracker.STOP_BUBBLE"
        const val ACTION_UPDATE_THEME = "com.example.expensetracker.expense_tracker.UPDATE_THEME"
        private const val CHANNEL_ID = "floating_bubble_channel"
        private const val NOTIFICATION_ID = 1001
        private const val PREFS_NAME = "bubble_prefs"
        private const val KEY_EDGE = "bubble_edge"
        private const val KEY_Y_PERCENT = "bubble_y_percent"
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!isBubbleEnabled() || intent?.action == ACTION_STOP_BUBBLE) {
            stopSelfService()
            return START_NOT_STICKY
        }

        if (intent != null) {
            when (intent.action) {
                ACTION_HIDE_BUBBLE -> {
                    collapseQuickExpense()
                    bubbleView?.visibility = View.GONE
                }
                ACTION_SHOW_BUBBLE -> {
                    if (isBubbleEnabled() && !isExpanded) {
                        bubbleView?.visibility = View.VISIBLE
                    }
                }
                ACTION_UPDATE_THEME -> {
                    val themeName = intent.getStringExtra("theme") ?: getCurrentTheme()
                    onThemeUpdated(themeName)
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onCreate() {
        super.onCreate()
        if (!isBubbleEnabled()) {
            isRunning = false
            stopSelf()
            return
        }

        isRunning = true
        instance = this
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        
        calculateScreenMetrics()
        createNotificationChannel()
        startForeground(NOTIFICATION_ID, buildNotification())

        createBubbleView()

        // Register power-saving screen state listener
        try {
            val screenFilter = IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_SCREEN_ON)
            }
            registerReceiver(screenStateReceiver, screenFilter)
        } catch (_: Exception) {}
    }

    private fun isBubbleEnabled(): Boolean {
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (prefs.contains("is_enabled")) {
            return prefs.getBoolean("is_enabled", false)
        }
        return loadBubbleEnabledFromDb()
    }

    private fun loadBubbleEnabledFromDb(): Boolean {
        try {
            val dbFile = findDatabaseFile() ?: return false
            if (dbFile.exists()) {
                val db = SQLiteDatabase.openDatabase(dbFile.path, null, SQLiteDatabase.OPEN_READONLY)
                val cursor = db.rawQuery("SELECT value FROM settings WHERE key = 'floating_bubble_enabled' LIMIT 1", null)
                if (cursor.moveToFirst()) {
                    val value = cursor.getString(0)
                    cursor.close()
                    db.close()
                    val enabled = value == "true"
                    val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    prefs.edit().putBoolean("is_enabled", enabled).apply()
                    return enabled
                }
                cursor.close()
                db.close()
            }
        } catch (_: Exception) {}
        return false
    }

    fun stopSelfService() {
        isRunning = false
        collapseQuickExpense()
        bubbleView?.visibility = View.GONE
        if (bubbleView != null) {
            try {
                windowManager.removeView(bubbleView)
            } catch (_: Exception) {}
            bubbleView = null
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    private fun calculateScreenMetrics() {
        val displayMetrics = DisplayMetrics()
        windowManager.defaultDisplay.getMetrics(displayMetrics)
        screenWidth = displayMetrics.widthPixels
        screenHeight = displayMetrics.heightPixels
        bubbleSizePx = (42 * displayMetrics.density).toInt()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Quick Add Floating Bubble",
                NotificationManager.IMPORTANCE_MIN
            ).apply {
                description = "Battery-optimized background service for quick expense logging"
                setShowBadge(false)
                enableLights(false)
                enableVibration(false)
            }
            val manager = getSystemService(NotificationManager::class.java)
            manager?.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(): Notification {
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("Expense Tracker Quick Add")
            .setContentText("Tap bubble to quickly log expenses")
            .setSmallIcon(android.R.drawable.ic_input_add)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setVisibility(NotificationCompat.VISIBILITY_SECRET)
            .setOngoing(true)
            .build()
    }

    private fun createBubbleView() {
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val savedEdge = prefs.getString(KEY_EDGE, "right") ?: "right"
        val savedYPercent = prefs.getFloat(KEY_Y_PERCENT, 0.5f)

        val layoutType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }

        val initialX = if (savedEdge == "left") 0 else (screenWidth - bubbleSizePx)
        val initialY = (screenHeight * savedYPercent).toInt()

        // Battery optimized flags: Removed FLAG_LAYOUT_NO_LIMITS, added FLAG_HARDWARE_ACCELERATED
        val params = WindowManager.LayoutParams(
            bubbleSizePx,
            bubbleSizePx,
            layoutType,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = initialX
            y = initialY
        }

        val inflater = getSystemService(Context.LAYOUT_INFLATER_SERVICE) as LayoutInflater
        bubbleView = inflater.inflate(R.layout.bubble_layout, null)

        val colors = getThemeColors(getCurrentTheme())
        updateBubbleStyle(colors)

        var initialTouchX = 0f
        var initialTouchY = 0f
        var initialParamsX = 0
        var initialParamsY = 0
        var lastRenderedX = initialX
        var lastRenderedY = initialY
        var totalDragDistance = 0f

        bubbleView?.setOnTouchListener { _, event ->
            when (event.action) {
                MotionEvent.ACTION_DOWN -> {
                    initialTouchX = event.rawX
                    initialTouchY = event.rawY
                    initialParamsX = params.x
                    initialParamsY = params.y
                    lastRenderedX = params.x
                    lastRenderedY = params.y
                    totalDragDistance = 0f
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = event.rawX - initialTouchX
                    val dy = event.rawY - initialTouchY
                    totalDragDistance += abs(dx) + abs(dy)

                    val newX = (initialParamsX + dx).toInt()
                    val newY = (initialParamsY + dy).toInt()

                    // Throttle micro-jitter updates to reduce WindowManager IPC overhead
                    if (abs(newX - lastRenderedX) >= 2 || abs(newY - lastRenderedY) >= 2) {
                        params.x = newX
                        params.y = newY
                        lastRenderedX = newX
                        lastRenderedY = newY
                        try {
                            windowManager.updateViewLayout(bubbleView, params)
                        } catch (_: Exception) {}
                    }
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (totalDragDistance < 15) {
                        expandQuickExpense(params.y)
                    } else {
                        val snapToRight = (params.x + bubbleSizePx / 2) > (screenWidth / 2)
                        val targetX = if (snapToRight) (screenWidth - bubbleSizePx) else 0
                        params.x = targetX

                        try {
                            windowManager.updateViewLayout(bubbleView, params)
                        } catch (_: Exception) {}

                        val newEdge = if (snapToRight) "right" else "left"
                        val newYPercent = (params.y.toFloat() / screenHeight).coerceIn(0.1f, 0.85f)
                        prefs.edit()
                            .putString(KEY_EDGE, newEdge)
                            .putFloat(KEY_Y_PERCENT, newYPercent)
                            .apply()
                    }
                    true
                }
                else -> false
            }
        }

        try {
            bubbleView?.visibility = View.GONE
            windowManager.addView(bubbleView, params)
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }

    private data class QuickExpenseColors(
        val bgCard: Int,
        val bgInput: Int,
        val border: Int,
        val textPrimary: Int,
        val textSecondary: Int,
        val textHint: Int,
        val accent: Int,
        val buttonUnselectedBg: Int,
        val buttonUnselectedText: Int
    )

    private fun getThemeColors(themeName: String): QuickExpenseColors {
        return when (themeName.lowercase()) {
            "pitchblack", "pitch_black" -> QuickExpenseColors(
                bgCard = Color.parseColor("#121212"),
                bgInput = Color.parseColor("#000000"),
                border = Color.parseColor("#262626"),
                textPrimary = Color.parseColor("#FFFFFF"),
                textSecondary = Color.parseColor("#A3A3A3"),
                textHint = Color.parseColor("#525252"),
                accent = Color.parseColor("#818CF8"),
                buttonUnselectedBg = Color.parseColor("#1E1E1E"),
                buttonUnselectedText = Color.parseColor("#A3A3A3")
            )
            "light" -> QuickExpenseColors(
                bgCard = Color.parseColor("#FFFFFF"),
                bgInput = Color.parseColor("#F1F5F9"),
                border = Color.parseColor("#E2E8F0"),
                textPrimary = Color.parseColor("#0F172A"),
                textSecondary = Color.parseColor("#64748B"),
                textHint = Color.parseColor("#94A3B8"),
                accent = Color.parseColor("#6366F1"),
                buttonUnselectedBg = Color.parseColor("#F8FAFC"),
                buttonUnselectedText = Color.parseColor("#64748B")
            )
            "emerald" -> QuickExpenseColors(
                bgCard = Color.parseColor("#0D2B22"),
                bgInput = Color.parseColor("#061A14"),
                border = Color.parseColor("#154436"),
                textPrimary = Color.parseColor("#ECFDF5"),
                textSecondary = Color.parseColor("#6EE7B7"),
                textHint = Color.parseColor("#047857"),
                accent = Color.parseColor("#10B981"),
                buttonUnselectedBg = Color.parseColor("#061A14"),
                buttonUnselectedText = Color.parseColor("#6EE7B7")
            )
            else -> // "dark" (Default Slate)
                QuickExpenseColors(
                    bgCard = Color.parseColor("#151E30"),
                    bgInput = Color.parseColor("#0F172A"),
                    border = Color.parseColor("#334155"),
                    textPrimary = Color.parseColor("#F8FAFC"),
                    textSecondary = Color.parseColor("#94A3B8"),
                    textHint = Color.parseColor("#475569"),
                    accent = Color.parseColor("#6366F1"),
                    buttonUnselectedBg = Color.parseColor("#0F172A"),
                    buttonUnselectedText = Color.parseColor("#94A3B8")
                )
        }
    }

    private fun getCurrentTheme(): String {
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val prefTheme = prefs.getString("theme_option", null)
        if (!prefTheme.isNullOrEmpty()) {
            return prefTheme
        }
        val (dbTheme, _) = loadSettingsFromDb()
        prefs.edit().putString("theme_option", dbTheme).apply()
        return dbTheme
    }

    private fun getCurrentCurrency(): String {
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val prefCurrency = prefs.getString("currency_symbol", null)
        if (!prefCurrency.isNullOrEmpty()) {
            return prefCurrency
        }
        val (_, dbCurrency) = loadSettingsFromDb()
        prefs.edit().putString("currency_symbol", dbCurrency).apply()
        return dbCurrency
    }

    private fun loadSettingsFromDb(): Pair<String, String> {
        var theme = "dark"
        var currency = "₹"
        try {
            val dbFile = findDatabaseFile() ?: return Pair(theme, currency)
            if (dbFile.exists()) {
                val db = SQLiteDatabase.openDatabase(dbFile.path, null, SQLiteDatabase.OPEN_READONLY)
                val cursor = db.rawQuery("SELECT key, value FROM settings WHERE key IN ('theme_mode', 'currency_symbol')", null)
                while (cursor.moveToNext()) {
                    val key = cursor.getString(0)
                    val value = cursor.getString(1)
                    if (key == "theme_mode" && value.isNotEmpty()) {
                        theme = value
                    } else if (key == "currency_symbol" && value.isNotEmpty()) {
                        currency = value
                    }
                }
                cursor.close()
                db.close()
            }
        } catch (_: Exception) {}
        return Pair(theme, currency)
    }

    private fun updateBubbleStyle(colors: QuickExpenseColors) {
        val bubbleRoot = bubbleView?.findViewById<View>(R.id.bubble_root) ?: return
        val bubbleIcon = bubbleView?.findViewById<ImageView>(R.id.bubble_icon)
        val density = resources.displayMetrics.density

        val bubbleDrawable = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(colors.accent)
            setStroke((1.5f * density).toInt(), Color.parseColor("#33FFFFFF"))
        }
        bubbleRoot.background = bubbleDrawable
        bubbleIcon?.setColorFilter(Color.WHITE)
    }

    private fun styleChipButton(
        btn: Button,
        isSelected: Boolean,
        colors: QuickExpenseColors,
        density: Float
    ) {
        val bgDrawable = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = 10 * density
            if (isSelected) {
                setColor(colors.accent)
                setStroke((1 * density).toInt(), colors.accent)
            } else {
                setColor(colors.buttonUnselectedBg)
                setStroke((1 * density).toInt(), colors.border)
            }
        }
        btn.background = bgDrawable
        btn.setTextColor(if (isSelected) Color.WHITE else colors.buttonUnselectedText)
        btn.stateListAnimator = null
        btn.minHeight = 0
        btn.minimumHeight = 0
    }

    fun onThemeUpdated(themeName: String) {
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit().putString("theme_option", themeName).apply()
        val colors = getThemeColors(themeName)
        updateBubbleStyle(colors)
        if (isExpanded && quickExpenseView != null) {
            applyThemeToQuickExpense(colors)
        }
    }

    fun onCurrencyUpdated(symbol: String) {
        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit().putString("currency_symbol", symbol).apply()
        val tvCurrency = quickExpenseView?.findViewById<TextView>(R.id.tv_currency_symbol)
        tvCurrency?.text = "$symbol "
    }

    private fun applyThemeToQuickExpense(colors: QuickExpenseColors) {
        val view = quickExpenseView ?: return
        val density = resources.displayMetrics.density

        val rootCard = view.findViewById<View>(R.id.quick_expense_root)
        val cardDrawable = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = 18 * density
            setColor(colors.bgCard)
            setStroke((1 * density).toInt(), colors.border)
        }
        rootCard?.background = cardDrawable

        val tvTitle = view.findViewById<TextView>(R.id.tv_quick_expense_title)
        tvTitle?.setTextColor(colors.textPrimary)

        val btnClose = view.findViewById<ImageButton>(R.id.btn_close)
        btnClose?.setColorFilter(colors.textSecondary)

        val containerAmount = view.findViewById<View>(R.id.container_amount_input)
        val inputDrawableAmount = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = 12 * density
            setColor(colors.bgInput)
            setStroke((1 * density).toInt(), colors.border)
        }
        containerAmount?.background = inputDrawableAmount

        val tvCurrency = view.findViewById<TextView>(R.id.tv_currency_symbol)
        val symbol = getCurrentCurrency()
        tvCurrency?.text = "$symbol "
        tvCurrency?.setTextColor(colors.accent)

        val etAmount = view.findViewById<EditText>(R.id.et_amount)
        etAmount?.setTextColor(colors.textPrimary)
        etAmount?.setHintTextColor(colors.textHint)

        val tvPaymentLabel = view.findViewById<TextView>(R.id.tv_payment_method_label)
        tvPaymentLabel?.setTextColor(colors.textSecondary)

        val btnPaymentUpi = view.findViewById<Button>(R.id.btn_payment_upi)
        val btnPaymentCash = view.findViewById<Button>(R.id.btn_payment_cash)
        btnPaymentUpi?.let { styleChipButton(it, selectedPaymentMethod == "UPI", colors, density) }
        btnPaymentCash?.let { styleChipButton(it, selectedPaymentMethod == "Cash", colors, density) }

        val tvCategoryLabel = view.findViewById<TextView>(R.id.tv_category_label)
        tvCategoryLabel?.setTextColor(colors.textSecondary)

        val categoryContainer = view.findViewById<LinearLayout>(R.id.category_container)
        if (categoryContainer != null) {
            for (i in 0 until categoryContainer.childCount) {
                val row = categoryContainer.getChildAt(i) as? LinearLayout ?: continue
                for (j in 0 until row.childCount) {
                    val btn = row.getChildAt(j) as? Button ?: continue
                    val catName = btn.text.toString()
                    styleChipButton(btn, catName == selectedCategoryName, colors, density)
                }
            }
        }

        val containerDesc = view.findViewById<View>(R.id.container_desc_input)
        val inputDrawableDesc = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = 12 * density
            setColor(colors.bgInput)
            setStroke((1 * density).toInt(), colors.border)
        }
        containerDesc?.background = inputDrawableDesc

        val etDescription = view.findViewById<EditText>(R.id.et_description)
        etDescription?.setTextColor(colors.textPrimary)
        etDescription?.setHintTextColor(colors.textHint)

        val btnSave = view.findViewById<Button>(R.id.btn_save)
        val btnSaveDrawable = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = 14 * density
            setColor(colors.accent)
        }
        btnSave?.background = btnSaveDrawable
        btnSave?.setTextColor(Color.WHITE)
        btnSave?.stateListAnimator = null
    }

    private fun expandQuickExpense(bubbleY: Int) {
        if (isExpanded || quickExpenseView != null) return
        isExpanded = true

        bubbleView?.visibility = View.GONE

        val layoutType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }

        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val savedEdge = prefs.getString(KEY_EDGE, "right") ?: "right"
        val colors = getThemeColors(getCurrentTheme())

        val density = resources.displayMetrics.density
        val cardWidthPx = (310 * density).toInt()

        val params = WindowManager.LayoutParams(
            cardWidthPx,
            WindowManager.LayoutParams.WRAP_CONTENT,
            layoutType,
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or
                WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or (if (savedEdge == "left") Gravity.START else Gravity.END)
            x = (8 * density).toInt()
            y = (60 * density).toInt()
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE or WindowManager.LayoutParams.SOFT_INPUT_STATE_UNCHANGED
        }

        val inflater = getSystemService(Context.LAYOUT_INFLATER_SERVICE) as LayoutInflater
        quickExpenseView = inflater.inflate(R.layout.quick_expense_layout, null)

        val etAmount = quickExpenseView?.findViewById<EditText>(R.id.et_amount)
        val etDescription = quickExpenseView?.findViewById<EditText>(R.id.et_description)
        val btnClose = quickExpenseView?.findViewById<ImageButton>(R.id.btn_close)
        val btnSave = quickExpenseView?.findViewById<Button>(R.id.btn_save)
        val btnPaymentUpi = quickExpenseView?.findViewById<Button>(R.id.btn_payment_upi)
        val btnPaymentCash = quickExpenseView?.findViewById<Button>(R.id.btn_payment_cash)
        val container = quickExpenseView?.findViewById<LinearLayout>(R.id.category_container)

        selectedPaymentMethod = "UPI"

        fun updatePaymentButtons() {
            val curColors = getThemeColors(getCurrentTheme())
            btnPaymentUpi?.let { styleChipButton(it, selectedPaymentMethod == "UPI", curColors, density) }
            btnPaymentCash?.let { styleChipButton(it, selectedPaymentMethod == "Cash", curColors, density) }
        }

        btnPaymentUpi?.setOnClickListener {
            selectedPaymentMethod = "UPI"
            updatePaymentButtons()
        }

        btnPaymentCash?.setOnClickListener {
            selectedPaymentMethod = "Cash"
            updatePaymentButtons()
        }

        val activeCategories = loadActiveCategoriesFromDb()
        if (activeCategories.isNotEmpty() && activeCategories.none { it.second == selectedCategoryName }) {
            selectedCategoryName = activeCategories.first().second
            selectedCategoryId = activeCategories.first().first
        }

        container?.removeAllViews()
        val allCategoryButtons = mutableListOf<Triple<Button, Int, String>>()

        activeCategories.chunked(3).forEach { rowList ->
            val rowLayout = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply {
                    bottomMargin = (6 * density).toInt()
                }
            }

            rowList.forEachIndexed { index, (catId, catName) ->
                val btn = Button(this).apply {
                    text = catName
                    textSize = 11f
                    maxLines = 1
                    ellipsize = android.text.TextUtils.TruncateAt.END
                    setPadding((4 * density).toInt(), 0, (4 * density).toInt(), 0)

                    layoutParams = LinearLayout.LayoutParams(
                        0,
                        (36 * density).toInt(),
                        1f
                    ).apply {
                        if (index > 0) marginStart = (4 * density).toInt()
                        if (index < rowList.size - 1) marginEnd = (4 * density).toInt()
                    }
                }

                allCategoryButtons.add(Triple(btn, catId, catName))

                btn.setOnClickListener {
                    selectedCategoryName = catName
                    selectedCategoryId = catId
                    val curColors = getThemeColors(getCurrentTheme())
                    allCategoryButtons.forEach { (b, _, cName) ->
                        styleChipButton(b, cName == selectedCategoryName, curColors, density)
                    }
                }

                rowLayout.addView(btn)
            }

            container?.addView(rowLayout)
        }

        // Apply theme styling across all elements
        applyThemeToQuickExpense(colors)

        btnClose?.setOnClickListener {
            collapseQuickExpense()
        }

        btnSave?.setOnClickListener {
            val amountText = etAmount?.text?.toString()?.trim() ?: ""
            val noteText = etDescription?.text?.toString()?.trim() ?: ""
            val valDouble = amountText.toDoubleOrNull()
            if (valDouble != null && valDouble > 0) {
                saveExpenseToDatabase(valDouble, selectedCategoryName, noteText)
                collapseQuickExpense()
            }
        }

        try {
            windowManager.addView(quickExpenseView, params)

            Handler(Looper.getMainLooper()).postDelayed({
                etAmount?.requestFocus()
                val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
                imm.showSoftInput(etAmount, InputMethodManager.SHOW_IMPLICIT)
            }, 100)

        } catch (e: Exception) {
            e.printStackTrace()
        }
    }

    private fun loadActiveCategoriesFromDb(): List<Pair<Int, String>> {
        cachedCategories?.let { if (it.isNotEmpty()) return it }

        val result = mutableListOf<Pair<Int, String>>()
        try {
            val dbFile = findDatabaseFile() ?: return getFallbackCategories()
            val db = SQLiteDatabase.openDatabase(dbFile.path, null, SQLiteDatabase.OPEN_READONLY)
            val cursor = db.rawQuery("SELECT id, name FROM categories ORDER BY sort_order ASC, id ASC", null)
            while (cursor.moveToNext()) {
                val id = cursor.getInt(0)
                val name = cursor.getString(1)
                result.add(id to name)
            }
            cursor.close()
            db.close()
        } catch (e: Exception) {
            e.printStackTrace()
        }
        val finalCats = if (result.isEmpty()) getFallbackCategories() else result
        cachedCategories = finalCats
        return finalCats
    }

    private fun getFallbackCategories(): List<Pair<Int, String>> {
        return listOf(
            1 to "Petrol",
            2 to "Groceries",
            3 to "Medicine",
            4 to "Veg & Fruits",
            5 to "Travel",
            6 to "Transfer",
            7 to "Dress",
            8 to "Investment",
            9 to "Insurance",
            10 to "Misc"
        )
    }

    private fun collapseQuickExpense() {
        if (!isExpanded) return
        
        val etAmount = quickExpenseView?.findViewById<EditText>(R.id.et_amount)
        if (etAmount != null) {
            val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
            imm.hideSoftInputFromWindow(etAmount.windowToken, 0)
        }

        if (quickExpenseView != null) {
            try {
                windowManager.removeView(quickExpenseView)
            } catch (_: Exception) {}
            quickExpenseView = null
        }

        isExpanded = false
        if (isBubbleEnabled()) {
            bubbleView?.visibility = View.VISIBLE
        } else {
            bubbleView?.visibility = View.GONE
        }
    }

    private fun saveExpenseToDatabase(amountDouble: Double, categoryName: String, description: String = "") {
        try {
            val dbFile = findDatabaseFile() ?: return
            dbFile.parentFile?.mkdirs()

            val db = SQLiteDatabase.openOrCreateDatabase(dbFile, null)
            val now = Date()
            val nowMillis = now.time

            val dateFormat = SimpleDateFormat("yyyy-MM-dd", Locale.US)
            val timeFormat = SimpleDateFormat("HH:mm", Locale.getDefault())

            val categoryId = resolveCategoryId(db, categoryName)
            val accountId = resolvePaymentAccountId(db, selectedPaymentMethod)

            val values = ContentValues().apply {
                put("amount", (amountDouble * 100).toLong())
                put("category_id", categoryId)
                put("account_id", accountId)
                put("note", if (description.isNotEmpty()) description else "Quick Add via Bubble")
                put("date", dateFormat.format(now))
                put("time", timeFormat.format(now))
                put("created_at", nowMillis)
                put("updated_at", nowMillis)
            }

            val rowId = db.insert("expenses", null, values)
            if (rowId > 0) {
                enqueueExpenseSync(db, rowId, values, nowMillis)
            }
            db.close()

            sendBroadcast(Intent(ACTION_EXPENSE_ADDED))
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }

    private fun enqueueExpenseSync(
        db: SQLiteDatabase,
        expenseId: Long,
        values: ContentValues,
        nowMillis: Long
    ) {
        try {
            val tableCursor = db.rawQuery(
                "SELECT name FROM sqlite_master WHERE type='table' AND name='sync_queue' LIMIT 1",
                null
            )
            val hasSyncQueue = tableCursor.moveToFirst()
            tableCursor.close()
            if (!hasSyncQueue) return

            val payloadJson = JSONObject().apply {
                put("id", expenseId)
                put("amount", values.getAsLong("amount"))
                put("category_id", values.getAsInteger("category_id"))
                put("account_id", values.getAsInteger("account_id"))
                put("note", values.getAsString("note") ?: "")
                put("date", values.getAsString("date") ?: "")
                put("time", values.getAsString("time") ?: "00:00")
                put("created_at", values.getAsLong("created_at"))
                put("updated_at", values.getAsLong("updated_at"))
            }.toString()

            val queueValues = ContentValues().apply {
                put("entity_type", "expense")
                put("entity_key", expenseId.toString())
                put("operation", "upsert")
                put("payload", payloadJson)
                put("status", "pending")
                put("attempts", 0)
                put("created_at", nowMillis)
                put("updated_at", nowMillis)
            }
            db.insert("sync_queue", null, queueValues)
        } catch (_: Exception) {}
    }

    private fun resolveCategoryId(db: SQLiteDatabase, categoryName: String): Int {
        try {
            val cursor = db.rawQuery(
                "SELECT id FROM categories WHERE LOWER(name) = ? OR LOWER(name) LIKE ? ORDER BY id ASC LIMIT 1",
                arrayOf(categoryName.lowercase(), "%${categoryName.lowercase()}%")
            )
            if (cursor.moveToFirst()) {
                val id = cursor.getInt(0)
                cursor.close()
                return id
            }
            cursor.close()
        } catch (_: Exception) {}

        return selectedCategoryId
    }

    private fun resolvePaymentAccountId(db: SQLiteDatabase, paymentMethod: String): Int {
        try {
            if (paymentMethod.contains("Cash", ignoreCase = true)) {
                val cursor = db.rawQuery(
                    "SELECT id FROM accounts WHERE LOWER(name) LIKE '%cash%' ORDER BY id ASC LIMIT 1",
                    null
                )
                if (cursor.moveToFirst()) {
                    val id = cursor.getInt(0)
                    cursor.close()
                    return id
                }
                cursor.close()
            } else {
                val cursor = db.rawQuery(
                    "SELECT id FROM accounts WHERE is_default = 1 OR LOWER(name) LIKE '%upi%' OR LOWER(name) LIKE '%bank%' ORDER BY is_default DESC, id ASC LIMIT 1",
                    null
                )
                if (cursor.moveToFirst()) {
                    val id = cursor.getInt(0)
                    cursor.close()
                    return id
                }
                cursor.close()
            }
        } catch (_: Exception) {}

        return resolveDefaultAccountId(db)
    }

    private fun resolveDefaultAccountId(db: SQLiteDatabase): Int {
        try {
            val cursor = db.rawQuery(
                "SELECT id FROM accounts WHERE is_default = 1 LIMIT 1",
                null
            )
            if (cursor.moveToFirst()) {
                val id = cursor.getInt(0)
                cursor.close()
                return id
            }
            cursor.close()

            val fallbackCursor = db.rawQuery("SELECT id FROM accounts ORDER BY id ASC LIMIT 1", null)
            if (fallbackCursor.moveToFirst()) {
                val id = fallbackCursor.getInt(0)
                fallbackCursor.close()
                return id
            }
            fallbackCursor.close()
        } catch (_: Exception) {}

        return 1
    }

    private fun findDatabaseFile(): File? {
        cachedDbFile?.let { if (it.exists()) return it }

        val appFlutterDb = File(filesDir.parentFile, "app_flutter/expense_tracker.db")
        if (appFlutterDb.exists()) {
            cachedDbFile = appFlutterDb
            return appFlutterDb
        }

        val docDb = File(filesDir, "expense_tracker.db")
        if (docDb.exists()) {
            cachedDbFile = docDb
            return docDb
        }

        val sysDb = getDatabasePath("expense_tracker.db")
        if (sysDb.exists()) {
            cachedDbFile = sysDb
            return sysDb
        }

        val parentDb = File(filesDir.parentFile, "databases/expense_tracker.db")
        if (parentDb.exists()) {
            cachedDbFile = parentDb
            return parentDb
        }

        appFlutterDb.parentFile?.mkdirs()
        cachedDbFile = appFlutterDb
        return appFlutterDb
    }

    override fun onDestroy() {
        isRunning = false
        instance = null
        try {
            unregisterReceiver(screenStateReceiver)
        } catch (_: Exception) {}
        if (quickExpenseView != null) {
            try {
                windowManager.removeView(quickExpenseView)
            } catch (_: Exception) {}
            quickExpenseView = null
        }
        if (bubbleView != null) {
            try {
                windowManager.removeView(bubbleView)
            } catch (_: Exception) {}
            bubbleView = null
        }
        super.onDestroy()
    }
}
