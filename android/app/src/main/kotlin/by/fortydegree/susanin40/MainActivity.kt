package by.fortydegree.susanin40

import android.annotation.SuppressLint
import android.content.Context
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val methodChannelName = "by.fortydegree.susanin40/gps_control"
    private val eventChannelName = "by.fortydegree.susanin40/gps_stream"

    private var locationManager: LocationManager? = null
    private var eventSink: EventChannel.EventSink? = null
    private var isListening = false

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
        super.onDestroy()
    }
}
