package com.edulab.notification_vault

import android.content.Context
import androidx.sqlite.SQLITE_DATA_BLOB
import androidx.sqlite.SQLITE_DATA_FLOAT
import androidx.sqlite.SQLITE_DATA_INTEGER
import androidx.sqlite.SQLITE_DATA_NULL
import androidx.sqlite.SQLiteConnection
import androidx.sqlite.SQLiteStatement
import androidx.sqlite.driver.bundled.BundledSQLiteDriver
import androidx.sqlite.execSQL
import java.io.File
import java.security.MessageDigest

typealias Row = Map<String, Any?>

/** One thing worth saving: a plain notification, or one message of a chat notification. */
data class Entry(
    val pkg: String,
    val key: String,
    val title: String?,
    val text: String?,
    val bigText: String? = null,
    val subText: String? = null,
    val sender: String? = null,
    val isMessage: Boolean = false,
    /** The key identifies the chat, so a new title means that the chat was renamed. */
    val keyIsChat: Boolean = false,
    /** Sender-side timestamp of a chat message; 0 if the app gave none. */
    val messageTime: Long = 0,
    val postTime: Long,
    val whenTime: Long = 0,
    val channelId: String? = null,
    val category: String? = null,
    val isProgress: Boolean = false,
)

/**
 * The only code that touches the database. Both the capture service and the Flutter UI (through
 * MainActivity's channel) go through here, so the schema lives in exactly one place, and only one
 * copy of SQLite is ever loaded (two copies on one file can corrupt it).
 *
 * SQLite is bundled with the app because Android's own build does not guarantee FTS5.
 */
class VaultDb private constructor(private val file: File) {
    private val writeLock = Any()
    private val readLock = Any()
    private val writer: SQLiteConnection
    private val reader: SQLiteConnection
    private var lastRetentionRun = 0L

    init {
        file.parentFile?.mkdirs()
        val driver = BundledSQLiteDriver()
        writer = driver.open(file.path)
        configure(writer)
        migrate()
        reader = driver.open(file.path)
        configure(reader)
    }

    private fun configure(c: SQLiteConnection) {
        c.rows("PRAGMA busy_timeout=5000")
        c.rows("PRAGMA journal_mode=WAL")
        c.rows("PRAGMA synchronous=NORMAL")
        c.rows("PRAGMA secure_delete=ON")
    }

    /** Schema history. Append a new step and bump [SCHEMA_VERSION]; never edit an old step. */
    private fun migrate() = write { db ->
        val version = db.long("PRAGMA user_version")
        check(version <= SCHEMA_VERSION) { "Database is newer than this app" }
        if (version < 1) SCHEMA_V1.forEach { db.execSQL(it) }
        if (version < 2) SCHEMA_V2.forEach { db.execSQL(it) }
        if (version < 3) SCHEMA_V3.forEach { db.execSQL(it) }
        if (version < 4) SCHEMA_V4.forEach { db.execSQL(it) }
        db.execSQL("PRAGMA user_version=$SCHEMA_VERSION")
    }

    private fun <T> write(block: (SQLiteConnection) -> T): T = synchronized(writeLock) {
        writer.execSQL("BEGIN IMMEDIATE")
        try {
            val result = block(writer)
            writer.execSQL("COMMIT")
            result
        } catch (t: Throwable) {
            runCatching { writer.execSQL("ROLLBACK") }
            throw t
        }
    }

    private fun read(sql: String, vararg args: Any?): List<Row> =
        synchronized(readLock) { reader.rows(sql, *args) }

    // ---- capture ----------------------------------------------------------------------------

    /** Whether the user wants notifications of [pkg]; apps without a choice follow the default. */
    fun isCaptured(pkg: String): Boolean = read(
        "SELECT 1 FROM (SELECT ? AS package) p LEFT JOIN apps a ON a.package=p.package WHERE $CAPTURED",
        pkg,
    ).isNotEmpty()

    /** True when the label and icon of [pkg] were never stored, or are over a week old. */
    fun needsAppInfo(pkg: String): Boolean = read(
        "SELECT 1 FROM apps WHERE package=? AND updated_at>?",
        pkg, System.currentTimeMillis() - 7 * DAY,
    ).isEmpty()

    fun saveApp(pkg: String, label: String, icon: ByteArray?) = write { db ->
        db.run(
            """INSERT INTO apps(package,label,icon,updated_at) VALUES(?,?,?,?)
               ON CONFLICT(package) DO UPDATE SET label=excluded.label,
               icon=COALESCE(excluded.icon,apps.icon), updated_at=excluded.updated_at""",
            pkg, label, icon, System.currentTimeMillis(),
        )
    }

    /** Saves what is new in [entries] and returns how many rows were added or changed. */
    fun save(entries: List<Entry>): Int = write { db ->
        var changed = entries.count { insert(db, it) }
        entries.lastOrNull { it.keyIsChat }?.let {
            // Keep a renamed chat together under its new name.
            db.run(
                "UPDATE notifications SET title=? WHERE is_message=1 AND sbn_key=? AND title<>?",
                it.title, it.key, it.title,
            )
            changed += db.long("SELECT changes()").toInt()
        }
        changed
    }

    private fun insert(db: SQLiteConnection, e: Entry): Boolean {
        // A chat message with a timestamp is unique for ever: apps repeat old messages each time
        // they update the notification. Anything else can only be compared with what is showing.
        val unique = e.isMessage && e.messageTime > 0
        val hash = if (unique) {
            sha256(e.pkg, e.key, e.sender, e.messageTime.toString(), e.text)
        } else {
            sha256(e.pkg, e.key, e.title, e.sender, e.text, e.bigText)
        }
        if (db.rows("SELECT 1 FROM tombstones WHERE hash=?", hash).isNotEmpty()) return false
        if (!unique && isRepost(db, e, hash)) return false
        db.run(
            """INSERT OR IGNORE INTO notifications(package,sbn_key,title,text,big_text,sub_text,
               sender,is_message,is_unique,content_hash,post_time,when_time,saved_time,channel_id,
               category) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
            e.pkg, e.key, e.title, e.text, e.bigText, e.subText, e.sender, e.isMessage, unique,
            hash, e.postTime, e.whenTime, System.currentTimeMillis(), e.channelId, e.category,
        )
        return db.long("SELECT changes()") > 0
    }

    private fun isRepost(db: SQLiteConnection, e: Entry, hash: String): Boolean {
        // Same content and same event time: a repost, even if it was cancelled in between.
        if (e.whenTime > 0 && db.rows(
                "SELECT 1 FROM notifications WHERE sbn_key=? AND content_hash=? AND when_time=?",
                e.key, hash, e.whenTime,
            ).isNotEmpty()
        ) return true
        // Otherwise it is a repost only if this is what the notification already says. Once it has
        // been dismissed, the same text again (a second "Missed call") is a new event.
        val latest = db.rows(
            """SELECT content_hash,title FROM notifications
               WHERE sbn_key=? AND removed=0 ORDER BY id DESC LIMIT 1""", e.key,
        ).firstOrNull() ?: return false
        return latest["content_hash"] == hash || (e.isProgress && latest["title"] == e.title)
    }

    fun markRemoved(key: String): Boolean = write { db ->
        db.run("DELETE FROM tombstones WHERE sbn_key=? AND is_unique=0", key)
        db.run(
            "UPDATE notifications SET removed=1, removed_time=? WHERE sbn_key=? AND removed=0",
            System.currentTimeMillis(), key,
        )
        db.long("SELECT changes()") > 0
    }

    /** After a restart: whatever is no longer showing was removed while we were not running. */
    fun markRemovedExcept(activeKeys: Set<String>) {
        val stale = read(
            """SELECT sbn_key FROM notifications WHERE removed=0
               UNION SELECT sbn_key FROM tombstones WHERE is_unique=0""",
        ).map { it["sbn_key"] as String }.filter { it !in activeKeys }
        stale.forEach { markRemoved(it) }
    }

    // ---- browsing ---------------------------------------------------------------------------

    /**
     * One page, newest first. With `grouped`, a chat is one row: its newest message. With
     * `chatKey` and `chatTitle`, only the messages of that chat, in full.
     */
    fun list(f: Map<*, *>): List<Row> {
        val where = mutableListOf(CAPTURED)
        val args = mutableListOf<Any?>()
        val grouped = f["grouped"] == true
        val inChat = f["chatKey"] != null
        if (inChat) {
            where += "n.is_message=1 AND n.sbn_key=? AND n.title=?"
            args += f["chatKey"]
            args += f["chatTitle"]
        }
        if (f["starred"] == true) where += "n.starred=1"
        if (grouped) {
            // Within a date range, the newest message is the newest one before its end.
            val to = (f["to"] as? Number)?.toLong()
            where += """(n.is_message=0 OR NOT EXISTS(SELECT 1 FROM notifications m
                WHERE m.is_message=1 AND m.sbn_key=n.sbn_key AND m.title=n.title
                AND (m.post_time,m.id)>(n.post_time,n.id)
                ${if (to != null) "AND m.post_time<$to" else ""}))"""
        }
        val packages = (f["packages"] as? List<*>).orEmpty()
        if (packages.isNotEmpty()) {
            where += "n.package IN (${packages.joinToString(",") { "?" }})"
            args.addAll(packages)
        }
        (f["from"] as? Number)?.let { where += "n.post_time>=?"; args += it.toLong() }
        (f["to"] as? Number)?.let { where += "n.post_time<?"; args += it.toLong() }
        val query = (f["query"] as? String)?.trim().orEmpty()
        if (query.isNotEmpty()) {
            val match = ftsQuery(query)
            if (match != null) {
                where += "n.id IN (SELECT rowid FROM notifications_fts WHERE notifications_fts MATCH ?)"
                // Every message of a chat has its title, so in a chat only the rest is searched.
                args += if (inChat) "{text sender} : ($match)" else match
            } else { // Only emoji or punctuation, which FTS does not index.
                val columns = if (inChat) listOf("text") else listOf("title", "text", "big_text")
                where += columns.joinToString(" OR ", "(", ")") { "instr(n.$it,?)" }
                repeat(columns.size) { args += query }
            }
        }
        (f["beforeTime"] as? Number)?.let {
            where += "(n.post_time,n.id)<(?,?)"
            args += it.toLong()
            args += (f["beforeId"] as Number).toLong()
        }
        args += (f["limit"] as? Number)?.toLong() ?: 50L
        return read(
            """SELECT n.id, n.package, COALESCE(a.label,n.package) AS label, n.title,
               ${if (inChat) "n.text" else "substr(COALESCE(n.text,n.big_text),1,300) AS text"},
               n.sender, n.post_time, n.removed, n.starred, n.is_message, n.sbn_key,
               ${if (grouped) CHAT_COUNT else "0"} AS chat_count
               FROM notifications n LEFT JOIN apps a ON a.package=n.package
               WHERE ${where.joinToString(" AND ")}
               ORDER BY n.post_time DESC, n.id DESC LIMIT ?""",
            *args.toTypedArray(),
        )
    }

    fun detail(id: Long): Row? {
        val row = read(
            """SELECT n.*, COALESCE(a.label,n.package) AS label FROM notifications n
               LEFT JOIN apps a ON a.package=n.package WHERE n.id=?""", id,
        ).firstOrNull() ?: return null
        val messages = if (row["is_message"] == 1L) read(
            """SELECT id,sender,text,post_time FROM notifications
               WHERE sbn_key=? AND is_message=1 AND title IS ?
               ORDER BY post_time DESC, id DESC LIMIT 500""",
            row["sbn_key"], row["title"],
        ).reversed() else emptyList()
        return row + ("messages" to messages)
    }

    fun apps(): List<Row> = read(
        """SELECT a.package, a.label, $CAPTURED AS captured, COALESCE(c.n,0) AS count FROM apps a
           LEFT JOIN (SELECT package, COUNT(*) AS n FROM notifications GROUP BY package) c
           ON c.package=a.package ORDER BY count DESC, a.label COLLATE NOCASE""",
    )

    fun icon(pkg: String): ByteArray? =
        read("SELECT icon FROM apps WHERE package=?", pkg).firstOrNull()?.get("icon") as? ByteArray

    fun stats(): Row = mapOf(
        "rows" to read("SELECT COUNT(*) AS n FROM notifications").first()["n"],
        "bytes" to listOf("", "-wal").sumOf { File(file.path + it).length() },
    )

    // ---- deleting and settings --------------------------------------------------------------

    /**
     * Deletes rows, remembering (as a hash only) those an app could post again, so that a deleted
     * message does not come back the next time its notification is updated.
     */
    private fun deleteWhere(where: String, vararg args: Any?): Long = write { db ->
        val now = System.currentTimeMillis()
        db.run("DELETE FROM tombstones WHERE is_unique=1 AND time<?", now - 30 * DAY)
        db.run(
            """INSERT OR REPLACE INTO tombstones(hash,sbn_key,is_unique,time)
               SELECT content_hash,sbn_key,is_unique,$now FROM notifications
               WHERE ($where) AND (removed=0 OR is_unique=1)""", *args,
        )
        db.run("DELETE FROM notifications WHERE $where", *args)
        db.long("SELECT changes()")
    }

    fun delete(id: Long) = deleteWhere("id=?", id)

    /** Deletes a chat up to and including message [id], so one that arrived since then stays. */
    fun deleteChat(key: String, title: String, time: Long, id: Long) = deleteWhere(
        "is_message=1 AND sbn_key=? AND title=? AND (post_time,id)<=(?,?)", key, title, time, id,
    )

    fun setStarred(id: Long, on: Boolean) = write { db ->
        db.run("UPDATE notifications SET starred=? WHERE id=?", on, id)
    }

    fun deleteAll() {
        deleteWhere("1")
        synchronized(writeLock) {
            synchronized(readLock) {
                writer.execSQL("INSERT INTO notifications_fts(notifications_fts) VALUES('rebuild')")
                writer.execSQL("VACUUM")
                writer.rows("PRAGMA wal_checkpoint(TRUNCATE)")
            }
        }
    }

    /** Applies "auto-delete older than N days" to all but starred rows; cheap to call often. Returns rows deleted. */
    fun applyRetention(force: Boolean = false): Long {
        val now = System.currentTimeMillis()
        synchronized(this) {
            if (!force && now - lastRetentionRun < DAY / 4) return 0
            lastRetentionRun = now
        }
        val days = setting("retention_days")?.toLongOrNull() ?: 0
        return if (days > 0) deleteWhere("starred=0 AND post_time<?", now - days * DAY) else 0
    }

    fun setCaptured(pkg: String, on: Boolean) = write { db ->
        db.run("UPDATE apps SET capture=? WHERE package=?", on, pkg)
    }

    /** Sets every app, including ones installed later, until the user chooses again. */
    fun setAllCaptured(on: Boolean) = write { db ->
        db.run("UPDATE apps SET capture=NULL")
        db.run(
            "INSERT OR REPLACE INTO settings(name,value) VALUES('capture_default',?)",
            if (on) "1" else "0",
        )
    }

    fun setting(name: String): String? =
        read("SELECT value FROM settings WHERE name=?", name).firstOrNull()?.get("value") as? String

    fun setSetting(name: String, value: String?) = write { db ->
        db.run("INSERT OR REPLACE INTO settings(name,value) VALUES(?,?)", name, value)
    }

    /** Hands every row to [sink], oldest first, without holding a lock while writing them out. */
    fun forEachRow(sink: (Row) -> Unit) {
        var last = 0L
        while (true) {
            val batch = read(
                """SELECT n.id, n.package, a.label AS app, n.title, n.sender, n.text, n.big_text,
                   n.sub_text, n.post_time, n.removed, n.removed_time, n.is_message, n.starred, n.channel_id,
                   n.category, n.sbn_key FROM notifications n
                   LEFT JOIN apps a ON a.package=n.package WHERE n.id>? ORDER BY n.id LIMIT 500""",
                last,
            )
            if (batch.isEmpty()) return
            batch.forEach(sink)
            last = batch.last()["id"] as Long
        }
    }

    companion object {
        const val DAY = 86_400_000L
        private const val SCHEMA_VERSION = 4

        private const val CHAT_COUNT = "CASE WHEN n.is_message=1 THEN (SELECT COUNT(*) " +
            "FROM notifications m WHERE m.is_message=1 AND m.sbn_key=n.sbn_key " +
            "AND m.title=n.title) ELSE 0 END"

        /** SQL condition on `apps a`: the app's own switch, else the default, else on. */
        private const val CAPTURED = "(COALESCE(a.capture," +
            "(SELECT value<>'0' FROM settings WHERE name='capture_default'),1)=1)"

        private val SCHEMA_V1 = listOf(
            """CREATE TABLE apps(
                 package TEXT PRIMARY KEY, label TEXT NOT NULL, icon BLOB,
                 updated_at INTEGER NOT NULL, excluded INTEGER NOT NULL DEFAULT 0)""",
            """CREATE TABLE notifications(
                 id INTEGER PRIMARY KEY AUTOINCREMENT,
                 package TEXT NOT NULL, sbn_key TEXT NOT NULL,
                 title TEXT, text TEXT, big_text TEXT, sub_text TEXT, sender TEXT,
                 is_message INTEGER NOT NULL, is_unique INTEGER NOT NULL,
                 content_hash TEXT NOT NULL,
                 post_time INTEGER NOT NULL, when_time INTEGER NOT NULL,
                 saved_time INTEGER NOT NULL, channel_id TEXT, category TEXT,
                 removed INTEGER NOT NULL DEFAULT 0, removed_time INTEGER)""",
            "CREATE UNIQUE INDEX notif_unique ON notifications(content_hash) WHERE is_unique=1",
            "CREATE INDEX notif_time ON notifications(post_time, id)",
            "CREATE INDEX notif_package ON notifications(package, post_time, id)",
            "CREATE INDEX notif_key ON notifications(sbn_key, id)",
            "CREATE INDEX notif_showing ON notifications(sbn_key) WHERE removed=0",
            """CREATE TABLE tombstones(
                 hash TEXT PRIMARY KEY, sbn_key TEXT NOT NULL,
                 is_unique INTEGER NOT NULL, time INTEGER NOT NULL)""",
            "CREATE INDEX tombstone_key ON tombstones(sbn_key)",
            "CREATE TABLE settings(name TEXT PRIMARY KEY, value TEXT)",
            // Marks count as word characters so that Hindi vowel signs do not split words.
            """CREATE VIRTUAL TABLE notifications_fts USING fts5(
                 title, text, big_text, sender, content='notifications', content_rowid='id',
                 tokenize="unicode61 remove_diacritics 2 categories 'L* N* Co Mn Mc'")""",
            """CREATE TRIGGER notif_fts_insert AFTER INSERT ON notifications BEGIN
                 INSERT INTO notifications_fts(rowid,title,text,big_text,sender)
                 VALUES(new.id,new.title,new.text,new.big_text,new.sender); END""",
            """CREATE TRIGGER notif_fts_delete AFTER DELETE ON notifications BEGIN
                 INSERT INTO notifications_fts(notifications_fts,rowid,title,text,big_text,sender)
                 VALUES('delete',old.id,old.title,old.text,old.big_text,old.sender); END""",
        )

        /** `capture` is 1 or 0 where the user chose, and NULL where the default applies. */
        private val SCHEMA_V2 = listOf(
            "ALTER TABLE apps ADD COLUMN capture INTEGER",
            "UPDATE apps SET capture=0 WHERE excluded=1",
            "ALTER TABLE apps DROP COLUMN excluded",
        )

        /** Stars, and an index that finds the newest message of a chat. */
        private val SCHEMA_V3 = listOf(
            "ALTER TABLE notifications ADD COLUMN starred INTEGER NOT NULL DEFAULT 0",
            "CREATE INDEX notif_starred ON notifications(post_time, id) WHERE starred=1",
            """CREATE INDEX notif_chat ON notifications(sbn_key, title, post_time, id)
               WHERE is_message=1""",
        )

        /** Titles can change; and Instagram chats saved under the owner's own name are renamed. */
        private val SCHEMA_V4 = listOf(
            """CREATE TRIGGER notif_fts_title AFTER UPDATE OF title ON notifications BEGIN
                 INSERT INTO notifications_fts(notifications_fts,rowid,title,text,big_text,sender)
                 VALUES('delete',old.id,old.title,old.text,old.big_text,old.sender);
                 INSERT INTO notifications_fts(rowid,title,text,big_text,sender)
                 VALUES(new.id,new.title,new.text,new.big_text,new.sender); END""",
            """UPDATE notifications SET title=COALESCE((SELECT m.sender FROM notifications m
                 WHERE m.is_message=1 AND m.sbn_key=notifications.sbn_key
                 AND m.sender NOT IN ('You',notifications.title)
                 ORDER BY m.post_time DESC, m.id DESC LIMIT 1), title)
               WHERE is_message=1 AND package='com.instagram.android'
               AND sbn_key LIKE '%|direct|%'""",
        )

        @Volatile private var instance: VaultDb? = null

        fun get(context: Context): VaultDb = instance ?: synchronized(this) {
            instance ?: VaultDb(context.applicationContext.getDatabasePath("vault.db"))
                .also { instance = it }
        }

        /** Every word must appear; each also matches as a prefix. Null if there are no words. */
        fun ftsQuery(input: String): String? = input.split(Regex("\\s+"))
            .filter { word -> word.any { it.isLetterOrDigit() } }
            .joinToString(" ") { "\"" + it.replace("\"", "\"\"") + "\"*" }
            .ifEmpty { null }

        private fun sha256(vararg parts: String?): String {
            val digest = MessageDigest.getInstance("SHA-256")
            parts.forEach {
                val bytes = (it ?: "").toByteArray()
                digest.update("${if (it == null) -1 else bytes.size}:".toByteArray())
                digest.update(bytes)
            }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }
    }
}

// ---- small helpers over the raw driver ------------------------------------------------------

private fun SQLiteStatement.bindAll(args: Array<out Any?>) = args.forEachIndexed { i, v ->
    when (v) {
        null -> bindNull(i + 1)
        is String -> bindText(i + 1, v)
        is Boolean -> bindLong(i + 1, if (v) 1 else 0)
        is Number -> bindLong(i + 1, v.toLong())
        is ByteArray -> bindBlob(i + 1, v)
        else -> error("Cannot bind ${v.javaClass}")
    }
}

private fun SQLiteConnection.rows(sql: String, vararg args: Any?): List<Row> =
    prepare(sql).use { st ->
        st.bindAll(args)
        val names = st.getColumnNames()
        val out = ArrayList<Row>()
        while (st.step()) {
            val row = LinkedHashMap<String, Any?>()
            names.forEachIndexed { i, name ->
                row[name] = when (st.getColumnType(i)) {
                    SQLITE_DATA_NULL -> null
                    SQLITE_DATA_INTEGER -> st.getLong(i)
                    SQLITE_DATA_FLOAT -> st.getDouble(i)
                    SQLITE_DATA_BLOB -> st.getBlob(i)
                    else -> st.getText(i)
                }
            }
            out += row
        }
        out
    }

private fun SQLiteConnection.run(sql: String, vararg args: Any?) {
    prepare(sql).use { st ->
        st.bindAll(args)
        st.step()
    }
}

private fun SQLiteConnection.long(sql: String): Long = rows(sql).first().values.first() as Long
