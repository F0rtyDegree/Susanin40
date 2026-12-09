package by.fortydegree.susanin40

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Looper
import android.speech.tts.TextToSpeech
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

    private var locationManager: LocationManager? = null
    private var eventSink: EventChannel.EventSink? = null
    private var isListening = false
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var pendingGpxPath: String? = null
    private var incomingGpxChannel: MethodChannel? = null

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
        stopNativeGps()
        tts?.stop()
        tts?.shutdown()
        super.onDestroy()
    }
}
