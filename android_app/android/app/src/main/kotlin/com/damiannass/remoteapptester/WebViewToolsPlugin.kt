package com.damiannass.remoteapptester

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.webviewflutter.WebViewFlutterAndroidExternalApi
import java.io.ByteArrayOutputStream
import kotlin.math.min

/**
 * Narzędzia podglądu stron (ekran PreviewScreen):
 * - `screenshot` — zrzut widocznej części WebView (do zgłoszenia problemu; tylko na żądanie
 *   użytkownika, nic nie jest zapisywane na telefonie),
 * - `requestLocation` — zgoda Androida na lokalizację, pytana dopiero wtedy, gdy strona
 *   w podglądzie poprosi o `navigator.geolocation` i użytkownik się zgodzi.
 */
class WebViewToolsPlugin(
    private val engine: FlutterEngine,
    private val activity: Activity,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val LOCATION_REQUEST = 47
        private const val MAX_WIDTH = 1080f
        private const val MAX_PNG_BYTES = 5 * 1024 * 1024
        private var pendingLocation: MethodChannel.Result? = null

        /** Wynik okna zgody Androida (MainActivity.onRequestPermissionsResult). */
        fun onLocationResult(granted: Boolean) {
            pendingLocation?.success(granted)
            pendingLocation = null
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "screenshot" -> screenshot(call, result)
            "requestLocation" -> requestLocation(result)
            else -> result.notImplemented()
        }
    }

    private fun screenshot(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<Number>("id")?.toLong()
        val webView = id?.let { WebViewFlutterAndroidExternalApi.getWebView(engine, it) }
        if (webView == null || webView.width <= 0 || webView.height <= 0) {
            result.error("no_webview", "WebView niedostępny", null)
            return
        }
        try {
            val scale = min(1f, MAX_WIDTH / webView.width)
            val bitmap = Bitmap.createBitmap(
                (webView.width * scale).toInt().coerceAtLeast(1),
                (webView.height * scale).toInt().coerceAtLeast(1),
                Bitmap.Config.ARGB_8888,
            )
            val canvas = Canvas(bitmap)
            canvas.scale(scale, scale)
            // WebView rysuje dokument we własnych współrzędnych — widoczna część zaczyna się od scrollX/Y.
            canvas.translate(-webView.scrollX.toFloat(), -webView.scrollY.toFloat())
            webView.draw(canvas)
            var out = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            if (out.size() > MAX_PNG_BYTES) {
                out = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.JPEG, 85, out)
            }
            bitmap.recycle()
            result.success(out.toByteArray())
        } catch (e: Throwable) {
            result.error("screenshot_failed", e.message, null)
        }
    }

    private fun requestLocation(result: MethodChannel.Result) {
        val fine = activity.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION)
        val coarse = activity.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION)
        if (fine == PackageManager.PERMISSION_GRANTED || coarse == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        pendingLocation?.success(false)
        pendingLocation = result
        activity.requestPermissions(
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION),
            LOCATION_REQUEST,
        )
    }
}
