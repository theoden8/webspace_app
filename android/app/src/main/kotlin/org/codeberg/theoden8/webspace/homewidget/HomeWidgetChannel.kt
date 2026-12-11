package org.codeberg.theoden8.webspace.homewidget

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.concurrent.Executors
import org.codeberg.theoden8.webspace.AppLog

/** The `home_widgets` channel (HSW-001): the app's snapshot and icons in,
 * written off the main thread in the order sent, then every widget redrawn. */
object HomeWidgetChannel {
    private const val NAME = "org.codeberg.theoden8.webspace/home_widgets"

    /** One writer, so snapshots land in the order Dart sent them. */
    private val writer = Executors.newSingleThreadExecutor()

    fun register(messenger: BinaryMessenger, context: Context) {
        val app = context.applicationContext
        val main = Handler(Looper.getMainLooper())
        MethodChannel(messenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "publish" -> {
                    val snapshot = call.argument<String>("snapshot")
                    if (snapshot == null) {
                        result.error("INVALID_ARGS", "snapshot is required", null)
                        return@setMethodCallHandler
                    }
                    val icons = (call.argument<Map<String, ByteArray>>("icons")).orEmpty()
                    writer.execute {
                        val written = try {
                            HomeWidgetStore.write(app, snapshot, icons)
                            null
                        } catch (e: IOException) {
                            AppLog.failed(AppLog.Tag.shortcut, "writing the home widget snapshot", e)
                            e.message ?: "write failed"
                        }
                        main.post {
                            if (written == null) {
                                HomeWidgetProvider.refreshAll(app)
                                result.success(true)
                            } else {
                                result.error("WRITE_FAILED", written, null)
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
}
