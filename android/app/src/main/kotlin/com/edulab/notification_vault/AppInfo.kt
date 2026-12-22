package com.edulab.notification_vault

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import androidx.core.graphics.drawable.toBitmap
import java.io.ByteArrayOutputStream

object AppInfo {
    fun label(context: Context, pkg: String): String = runCatching {
        val pm = context.packageManager
        pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
    }.getOrDefault(pkg)

    fun icon(context: Context, pkg: String): ByteArray? = runCatching {
        val bitmap = context.packageManager.getApplicationIcon(pkg).toBitmap(128, 128)
        ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            .toByteArray()
    }.getOrNull()

    /** Apps with a launcher icon, so that one can be switched before it ever notifies. */
    fun launchable(context: Context): List<Row> {
        val pm = context.packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        return pm.queryIntentActivities(intent, 0).map { it.activityInfo.applicationInfo }
            .distinctBy { it.packageName }
            .filter { it.packageName != context.packageName }
            .map { mapOf("package" to it.packageName, "label" to it.loadLabel(pm).toString()) }
    }
}
