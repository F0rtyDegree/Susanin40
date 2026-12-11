package by.fortydegree.susanin40

import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.util.TypedValue
import android.view.Gravity
import android.view.WindowManager
import android.widget.TextView
import androidx.core.app.NotificationCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.Locale

class MainActivity : FlutterActivity() {
    private val methodChannelName = "by.fortydegree.susanin40/gps_control"
    private val eventChannelName = "by.fortydegree.susanin40/gps_stream"
    private val ttsChannelName = "by.fortydegree.susanin40/tts"
    private val incomingGpxChannelName = "by.fortydegree.susanin40/incoming_gpx"
    private val overlayChannelName = "by.fortydegree.susanin40/overlay"

    private var locationManager: LocationManager? = null
    private var eventSink: EventChannel.EventSink? = null
    private var isListening = false
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var pendingGpxPath: String? = null
    private var incomingGpxChannel: MethodChannel? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private var overlayView: TextView? = null
    private var hideOverlayRunnable: Runnable? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
        pendingGpxPath?.let { path ->
            incomingGpxChannel?.invokeMethod("onGpxReceived", path)
            pendingGpxPath = null
        }
    }

    private val locationListener = object : LocationListener {
        override fun onLocationChanged(location: Location) {
            val payload = hashMapOf<String, Any>(
                "lat" to location.latitude,
                "lon" to location.longitude,
                "accuracy" to location.accuracy.toDouble(),
                "timeMs" to location.time
            )
            eventSink?.success(payload)
        }

        @Deprecated("Deprecated in Java")
        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
        override fun onProviderEnabled(provider: String) {}
        override fun onProviderDisabled(provider: String) {}
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager

        tts = TextToSpeech(this) { status ->
            if (status == TextToSpeech.SUCCESS) {
                val res = tts?.setLanguage(Locale("ru", "RU"))
                ttsReady = res != TextToSpeech.LANG_MISSING_DATA &&
                    res != TextToSpeech.LANG_NOT_SUPPORTED
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ttsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "speak" -> {
                        val text = call.argument<String>("text") ?: ""
                        if (ttsReady && text.isNotEmpty()) {
                            tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, "susanin_nav")
                        }
                        result.success(null)
                    }
                    "stop" -> {
                        tts?.stop()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, eventChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, methodChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startGps" -> {
                        val minTimeMs = (call.argument<Number>("minTimeMs")?.toLong()) ?: 1000L
                        startNativeGps(minTimeMs, result)
                    }
                    "stopGps" -> {
                        stopNativeGps()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        incomingGpxChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, incomingGpxChannelName).apply {
            setMethodCallHandler { call, result ->
                if (call.method == "consumeInitialGpx") {
                    val path = pendingGpxPath
                    pendingGpxPath = null
                    result.success(path)
                } else {
                    result.notImplemented()
                }
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, overlayChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canDrawOverlays" -> {
                        val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            Settings.canDrawOverlays(this)
                        } else {
                            true
                        }
                        result.success(allowed)
                    }
                    "requestOverlayPermission" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(this)) {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:$packageName")
                            )
                            startActivity(intent)
                        }
                        result.success(null)
                    }
                    "showBanner" -> {
                        val text = call.argument<String>("text") ?: ""
                        if (text.isNotEmpty()) {
                            showFloatingBanner(text)
                        }
                        result.success(null)
                    }
                    "hideBanner" -> {
                        removeFloatingBanner()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun showFloatingBanner(text: String) {
        val canOverlay = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(this)
        } else {
            true
        }

        if (!canOverlay) {
            showHeadsUpNotification(text)
            return
        }

        try {
            val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
            removeFloatingBanner()

            val density = resources.displayMetrics.density
            val padH = (18 * density).toInt()
            val padV = (12 * density).toInt()

            val bg = GradientDrawable().apply {
                setColor(Color.parseColor("#E61A1A1A"))
                cornerRadius = 14 * density
                setStroke((1.5f * density).toInt(), Color.parseColor("#FF42A5F5"))
            }

            val tv = TextView(applicationContext).apply {
                this.text = text
                setTextColor(Color.WHITE)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f)
                setTypeface(Typeface.DEFAULT_BOLD)
                gravity = Gravity.CENTER
                setPadding(padH, padV, padH, padV)
                background = bg
            }

            val layoutType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            } else {
                @Suppress("DEPRECATION")
                WindowManager.LayoutParams.TYPE_PHONE
            }

            val params = WindowManager.LayoutParams(
                WindowManager.LayoutParams.WRAP_CONTENT,
                WindowManager.LayoutParams.WRAP_CONTENT,
                layoutType,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                PixelFormat.TRANSLUCENT
            ).apply {
                gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
                y = (48 * density).toInt()
            }

            wm.addView(tv, params)
            overlayView = tv

            val runnable = Runnable { removeFloatingBanner() }
            hideOverlayRunnable = runnable
            mainHandler.postDelayed(runnable, 3500L)
        } catch (_: Exception) {
            showHeadsUpNotification(text)
        }
    }

    private fun removeFloatingBanner() {
        hideOverlayRunnable?.let { mainHandler.removeCallbacks(it) }
        hideOverlayRunnable = null
        overlayView?.let { view ->
            try {
                val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
                wm.removeView(view)
            } catch (_: Exception) {}
        }
        overlayView = null
    }

    private fun showHeadsUpNotification(text: String) {
        val channelId = "susanin40_cue_heads_up"
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId,
                "Подсказки навигации",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                setSound(null, null)
                enableVibration(false)
            }
            nm.createNotificationChannel(channel)
        }

        val notification = NotificationCompat.Builder(this, channelId)
            .setSmallIcon(android.R.drawable.ic_dialog_map)
            .setContentTitle("Susanin 40°")
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setTimeoutAfter(4000L)
            .build()

        nm.notify(4002, notification)
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        val uri: Uri? = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
            }
            else -> null
        }

        if (uri != null) {
            val copiedPath = copyUriToCache(uri)
            if (copiedPath != null) {
                pendingGpxPath = copiedPath
            }
        }
    }

    private fun copyUriToCache(uri: Uri): String? {
        return try {
            val destFile = File(cacheDir, "incoming_route.gpx")
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(destFile).use { output ->
                    input.copyTo(output)
                }
            } ?: return null
            if (destFile.exists() && destFile.length() > 0) {
                destFile.absolutePath
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    @SuppressLint("MissingPermission")
    private fun startNativeGps(minTimeMs: Long, result: MethodChannel.Result) {
        val lm = locationManager
        if (lm == null) {
            result.error("NO_LM", "LocationManager недоступен", null)
            return
        }
        try {
            if (isListening) {
                lm.removeUpdates(locationListener)
            }
            if (!lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                result.error("GPS_DISABLED", "Включите GPS в настройках устройства", null)
                return
            }
            lm.requestLocationUpdates(
                LocationManager.GPS_PROVIDER,
                minTimeMs,
                0f,
                locationListener,
                Looper.getMainLooper()
            )
            isListening = true
            result.success(null)
        } catch (e: SecurityException) {
            result.error("PERMISSION_DENIED", "Нет разрешения на геолокацию: ${e.message}", null)
        } catch (e: Exception) {
            result.error("GPS_START_ERROR", "Ошибка запуска GPS: ${e.message}", null)
        }
    }

    private fun stopNativeGps() {
        if (isListening) {
            locationManager?.removeUpdates(locationListener)
            isListening = false
        }
    }

    override fun onDestroy() {
        removeFloatingBanner()
        stopNativeGps()
        tts?.stop()
        tts?.shutdown()
        super.onDestroy()
    }
}
