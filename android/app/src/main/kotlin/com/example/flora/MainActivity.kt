package com.example.flora

import android.content.Intent
import android.os.Handler
import android.os.Looper
import com.google.ar.core.ArCoreApk
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    /** The Dart call waiting for the AR screen to close. */
    private var pendingArResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // "open": opens Flora's native AR camera (ArActivity). Answers Dart
        // once it closes: "chrome" when the user asked for Chrome's AR
        // instead, otherwise "closed".
        // "availability": whether this phone can do AR — see
        // [reportArAvailability].
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "flora/ar")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "availability" -> reportArAvailability(result, attempt = 0)
                    "open" -> {
                        val modelPath = call.argument<String>("modelPath")
                        if (modelPath == null) {
                            result.error("INVALID_ARG", "modelPath is required", null)
                            return@setMethodCallHandler
                        }
                        pendingArResult?.success("closed")
                        pendingArResult = result
                        val intent = Intent(this, ArActivity::class.java)
                            .putExtra(ArActivity.EXTRA_MODEL_PATH, modelPath)
                            .putExtra(ArActivity.EXTRA_NAME, call.argument<String>("name") ?: "")
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, AR_REQUEST)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    @Deprecated("Deprecated in Java")
    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == AR_REQUEST) {
            pendingArResult?.success(
                if (resultCode == ArActivity.RESULT_OPEN_CHROME) "chrome" else "closed"
            )
            pendingArResult = null
        }
    }

    /**
     * Asks ARCore whether this phone can do AR, and answers Dart with:
     *  - "installed": Google Play Services for AR is here and ready.
     *  - "needs_install": the phone supports AR, but Google Play Services for
     *    AR is missing or too old. Opening AR offers Google's install.
     *  - "unsupported": Google doesn't support AR on this phone model. No
     *    app can show AR on it — Flora's, Chrome's or Google's.
     *  - "unknown": ARCore couldn't tell, usually because it isn't installed
     *    and there's no connection to ask Google.
     *
     * The first answer can be "still checking", so it asks again a few
     * times, 200 ms apart, as Google's guide does.
     */
    private fun reportArAvailability(result: MethodChannel.Result, attempt: Int) {
        val availability = runCatching { ArCoreApk.getInstance().checkAvailability(this) }
            .getOrDefault(ArCoreApk.Availability.UNKNOWN_ERROR)
        if (availability.isTransient && attempt < AVAILABILITY_ATTEMPTS) {
            Handler(Looper.getMainLooper()).postDelayed(
                { reportArAvailability(result, attempt + 1) },
                200,
            )
            return
        }
        result.success(
            when (availability) {
                ArCoreApk.Availability.SUPPORTED_INSTALLED -> "installed"
                ArCoreApk.Availability.SUPPORTED_NOT_INSTALLED,
                ArCoreApk.Availability.SUPPORTED_APK_TOO_OLD -> "needs_install"
                ArCoreApk.Availability.UNSUPPORTED_DEVICE_NOT_CAPABLE -> "unsupported"
                else -> "unknown"
            }
        )
    }

    companion object {
        private const val AR_REQUEST = 4711

        /** About 2 seconds of "still checking" before answering "unknown". */
        private const val AVAILABILITY_ATTEMPTS = 10
    }
}