package com.edulab.notification_vault

import org.json.JSONObject
import java.io.OutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

object Exporter {
    private val columns = listOf(
        "id", "time", "app", "package", "title", "sender", "text", "big_text", "sub_text",
        "removed", "removed_time", "is_message", "starred", "channel_id", "category", "sbn_key",
    )
    private val flags = setOf("removed", "is_message", "starred")

    /** Writes the whole vault to [out] row by row and returns the number of rows. */
    fun export(db: VaultDb, out: OutputStream, csv: Boolean): Int {
        val iso = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ssXXX", Locale.US)
        var count = 0
        out.bufferedWriter().use { w ->
            // The byte order mark makes Excel read the file as UTF-8.
            w.write(if (csv) "\uFEFF" + columns.joinToString(",") + "\r\n" else "[")
            db.forEachRow { raw ->
                val row = raw + mapOf(
                    "time" to iso.format(Date(raw["post_time"] as Long)),
                    "removed_time" to (raw["removed_time"] as? Long)?.let { iso.format(Date(it)) },
                )
                if (csv) {
                    w.write(columns.joinToString(",") { cell(row[it]) } + "\r\n")
                } else {
                    val json = JSONObject()
                    columns.forEach {
                        json.put(it, (if (it in flags) row[it] == 1L else row[it]) ?: JSONObject.NULL)
                    }
                    w.write((if (count == 0) "\n" else ",\n") + json)
                }
                count++
            }
            if (!csv) w.write("\n]\n")
        }
        return count
    }

    private fun cell(value: Any?): String {
        val text = value?.toString() ?: return ""
        // Anyone can send a notification, so do not let a spreadsheet run one as a formula.
        val formula = text.isNotEmpty() && (text[0] in "=@\t\r" ||
            (text[0] in "+-" && !text.drop(1).all { it.isDigit() || it in " .,()-" }))
        val safe = if (formula) "'$text" else text
        return if (safe.any { it in ",\"\r\n" }) "\"" + safe.replace("\"", "\"\"") + "\"" else safe
    }
}
