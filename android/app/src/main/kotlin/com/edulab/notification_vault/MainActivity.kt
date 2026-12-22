package com.edulab.notification_vault

import android.app.Activity
import android.app.ActivityOptions
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.view.WindowManager
import androidx.core.app.NotificationManagerCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val db by lazy { VaultDb.get(this) }
    private var exportResult: MethodChannel.Result? = null
    private var exportCsv = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setSecure(db.setting("app_lock") == "1")
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "vault").setMethodCallHandler(::onCall)
        EventChannel(messenger, "vault/changes").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    CaptureService.onChange = { events.success(null) }
                }

                override fun onCancel(arguments: Any?) {
                    CaptureService.onChange = null
                }
            },
        )
    }

    override fun onDestroy() {
        if (isFinishing) CaptureService.onChange = null
        worker.shutdown()
        super.onDestroy()
    }

    private fun onCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "list" -> query(result) { db.list(call.arguments as Map<*, *>) }
            "detail" -> query(result) { db.detail(call.long("id")) }
            "apps" -> query(result) { db.apps() }
            "launchableApps" -> query(result) { AppInfo.launchable(this) }
            "icon" -> query(result) {
                val pkg = call.argument<String>("package")!!
                db.icon(pkg) ?: AppInfo.icon(this, pkg)
            }
            "stats" -> query(result) { db.stats() }
            "delete" -> query(result) { db.delete(call.long("id")) }
            "deleteChat" -> query(result) {
                db.deleteChat(
                    call.argument<String>("key")!!, call.argument<String>("title")!!,
                    call.long("time"), call.long("id"),
                )
            }
            "setStarred" -> query(result) {
                db.setStarred(call.long("id"), call.argument<Boolean>("on")!!)
                null
            }
            "openOriginal" -> result.success(
                openOriginal(call.argument<String>("package")!!, call.argument<String>("key")!!),
            )
            "deleteAll" -> query(result) { db.deleteAll(); null }
            "applyRetention" -> query(result) { db.applyRetention(force = true) }
            "setCaptured" -> query(result) {
                val pkg = call.argument<String>("package")!!
                if (db.needsAppInfo(pkg)) {
                    db.saveApp(pkg, AppInfo.label(this, pkg), AppInfo.icon(this, pkg))
                }
                db.setCaptured(pkg, call.argument<Boolean>("on")!!)
                null
            }
            "setAllCaptured" -> query(result) {
                db.setAllCaptured(call.argument<Boolean>("on")!!)
                null
            }
            "getSetting" -> query(result) { db.setting(call.argument<String>("name")!!) }
            "setSetting" -> query(result) {
                val name = call.argument<String>("name")!!
                val value = call.argument<String>("value")
                db.setSetting(name, value)
                if (name == "app_lock") runOnUiThread { setSecure(value == "1") }
                null
            }
            "status" -> result.success(status())
            "openListenerSettings" -> result.success(openListenerSettings())
            "requestIgnoreBattery" -> result.success(
                open(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, packageUri())) ||
                    open(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)),
            )
            "openAppSettings" -> result.success(
                open(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, packageUri())),
            )
            "share" -> {
                val send = Intent(Intent.ACTION_SEND).setType("text/plain")
                    .putExtra(Intent.EXTRA_TEXT, call.argument<String>("text"))
                result.success(open(Intent.createChooser(send, null)))
            }
            "export" -> startExport(call.argument<Boolean>("csv")!!, result)
            else -> result.notImplemented()
        }
    }

    private fun MethodCall.long(name: String) = argument<Number>(name)!!.toLong()

    /** Runs [block] off the main thread and answers on it. */
    private fun query(result: MethodChannel.Result, block: () -> Any?) = worker.execute {
        val outcome = runCatching(block)
        runOnUiThread {
            outcome.fold({ result.success(it) }, { result.error("vault", it.message, null) })
        }
    }

    private fun status(): Row {
        val granted = packageName in NotificationManagerCompat.getEnabledListenerPackages(this)
        if (granted && !CaptureService.connected) {
            // Some phones do not restart the listener after killing the app; ask for it again.
            runCatching { NotificationListenerService.requestRebind(CaptureService.component(this)) }
        }
        return mapOf(
            "granted" to granted,
            "connected" to CaptureService.connected,
            "batteryExempt" to
                getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName),
        )
    }

    private fun openListenerSettings(): Boolean {
        if (Build.VERSION.SDK_INT >= 30) {
            val detail = Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS).putExtra(
                Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,
                CaptureService.component(this).flattenToString(),
            )
            if (open(detail)) return true
        }
        return open(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
    }

    private fun openOriginal(pkg: String, key: String): Boolean {
        val exact = CaptureService.contentIntent(key)
        if (exact != null) {
            try {
                // From Android 14 the sender has to allow the other app to come to the front.
                val options = if (Build.VERSION.SDK_INT >= 34) {
                    ActivityOptions.makeBasic().setPendingIntentBackgroundActivityStartMode(
                        ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED,
                    ).toBundle()
                } else {
                    null
                }
                exact.send(this, 0, null, null, null, null, options)
                return true
            } catch (_: PendingIntent.CanceledException) {
                // Fall through to the app itself.
            }
        }
        return packageManager.getLaunchIntentForPackage(pkg)?.let(::open) ?: false
    }

    private fun packageUri() = Uri.fromParts("package", packageName, null)

    private fun open(intent: Intent): Boolean = try {
        startActivity(intent)
        true
    } catch (_: ActivityNotFoundException) {
        false
    } catch (_: SecurityException) {
        false
    }

    private fun setSecure(on: Boolean) {
        val flag = WindowManager.LayoutParams.FLAG_SECURE
        if (on) window.addFlags(flag) else window.clearFlags(flag)
    }

    // ---- export: the user picks the place, so no storage permission is needed ----------------

    private fun startExport(csv: Boolean, result: MethodChannel.Result) {
        if (exportResult != null) return result.error("busy", "An export is already running", null)
        exportResult = result
        exportCsv = csv
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
            .setType(if (csv) "text/csv" else "application/json")
            .putExtra(Intent.EXTRA_TITLE, "notification-vault.${if (csv) "csv" else "json"}")
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, EXPORT_REQUEST)
        } catch (_: ActivityNotFoundException) {
            exportResult = null
            result.error("vault", "No file picker on this phone", null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != EXPORT_REQUEST) return
        val result = exportResult ?: return
        exportResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) return result.success(null)
        query(result) {
            val out = contentResolver.openOutputStream(uri, "wt") ?: error("Cannot write that file")
            Exporter.export(db, out, exportCsv)
        }
    }

    private companion object {
        const val EXPORT_REQUEST = 4711
    }
}
