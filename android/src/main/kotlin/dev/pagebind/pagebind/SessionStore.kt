package dev.pagebind.pagebind

import android.content.Context
import java.io.File
import java.util.UUID

internal data class SessionLimits(
    val maxInputBytesPerFile: Long,
    val maxPixelDimension: Int,
)

internal data class PendingCameraCapture(
    val sessionId: String,
    val itemId: String,
    val rawFilePath: String,
    val createdAtMs: Long,
)

internal class SessionStore(private val context: Context) {
    private val rootDir: File
        get() = File(context.cacheDir, "pagebind_sessions")

    private val prefs
        get() = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private val sessionLimits = mutableMapOf<String, SessionLimits>()

    fun createSession(
        maxInputBytesPerFile: Long,
        maxPixelDimension: Int,
        staleSessionMaxAgeMs: Long,
    ): Pair<String, File> {
        purgeStaleSessions(staleSessionMaxAgeMs)
        val sessionId = UUID.randomUUID().toString()
        val dir = sessionDir(sessionId)
        ensureSubdirs(dir)
        sessionLimits[sessionId] = SessionLimits(maxInputBytesPerFile, maxPixelDimension)
        return sessionId to dir
    }

    fun getLimits(sessionId: String): SessionLimits {
        return sessionLimits[sessionId] ?: SessionLimits(
            maxInputBytesPerFile = 25L * 1024L * 1024L,
            maxPixelDimension = 16000,
        )
    }

    fun sessionDir(sessionId: String): File {
        val safeId = sanitizeSegment(sessionId)
        return File(rootDir, safeId)
    }

    fun rawDir(sessionId: String): File = File(sessionDir(sessionId), "raw")

    fun thumbsDir(sessionId: String): File = File(sessionDir(sessionId), "thumbs")

    fun preparedDir(sessionId: String): File = File(sessionDir(sessionId), "prepared")

    fun ensureSubdirs(dir: File) {
        File(dir, "raw").mkdirs()
        File(dir, "thumbs").mkdirs()
        File(dir, "prepared").mkdirs()
    }

    fun findRawFile(sessionId: String, itemId: String): File? {
        val safeItem = sanitizeSegment(itemId)
        val dir = rawDir(sessionId)
        if (!dir.exists()) return null
        return dir.listFiles()?.firstOrNull { it.nameWithoutExtension == safeItem || it.name == safeItem }
    }

    fun removeItem(sessionId: String, itemId: String) {
        val safeItem = sanitizeSegment(itemId)
        rawDir(sessionId).listFiles()?.filter { it.nameWithoutExtension == safeItem }?.forEach { it.delete() }
        File(thumbsDir(sessionId), "$safeItem.jpg").delete()
        File(preparedDir(sessionId), "$safeItem.jpg").delete()
    }

    fun clearSession(sessionId: String) {
        val dir = sessionDir(sessionId)
        listOf("raw", "thumbs", "prepared").forEach { sub ->
            File(dir, sub).deleteRecursively()
        }
        ensureSubdirs(dir)
    }

    fun disposeSession(sessionId: String) {
        sessionLimits.remove(sessionId)
        sessionDir(sessionId).deleteRecursively()
    }

    fun purgeStaleSessions(maxAgeMs: Long): Int {
        val root = rootDir
        if (!root.exists()) return 0
        val cutoff = System.currentTimeMillis() - maxAgeMs
        var purged = 0
        root.listFiles()?.forEach { child ->
            if (child.isDirectory && child.lastModified() < cutoff) {
                if (child.deleteRecursively()) {
                    purged++
                }
            }
        }
        val pending = getPendingCameraCapture()
        if (pending != null && pending.createdAtMs < cutoff) {
            clearPendingCameraCapture()
        }
        return purged
    }

    fun savePendingCameraCapture(pending: PendingCameraCapture) {
        prefs.edit()
            .putString(KEY_SESSION_ID, pending.sessionId)
            .putString(KEY_ITEM_ID, pending.itemId)
            .putString(KEY_RAW_PATH, pending.rawFilePath)
            .putLong(KEY_CREATED_AT, pending.createdAtMs)
            .apply()
    }

    fun getPendingCameraCapture(): PendingCameraCapture? {
        val sessionId = prefs.getString(KEY_SESSION_ID, null) ?: return null
        val itemId = prefs.getString(KEY_ITEM_ID, null) ?: return null
        val rawPath = prefs.getString(KEY_RAW_PATH, null) ?: return null
        val createdAt = prefs.getLong(KEY_CREATED_AT, 0L)
        return PendingCameraCapture(sessionId, itemId, rawPath, createdAt)
    }

    fun clearPendingCameraCapture() {
        prefs.edit().clear().apply()
    }

    fun hasRecoverableCameraFile(): Boolean {
        val pending = getPendingCameraCapture() ?: return false
        val file = File(pending.rawFilePath)
        return file.exists() && file.length() > 0L
    }

    companion object {
        private const val PREFS_NAME = "dev.pagebind.pagebind.pending_camera"
        private const val KEY_SESSION_ID = "session_id"
        private const val KEY_ITEM_ID = "item_id"
        private const val KEY_RAW_PATH = "raw_path"
        private const val KEY_CREATED_AT = "created_at"

        fun sanitizeSegment(value: String): String {
            return value.replace(Regex("[^a-zA-Z0-9._-]"), "_")
        }

        fun sanitizeDisplayName(raw: String?, fallback: String): String {
            val base = raw?.substringAfterLast('/')?.substringAfterLast('\\')?.trim()
            if (base.isNullOrEmpty()) return fallback
            return base.replace(Regex("[\\x00-\\x1F<>:\"/\\\\|?*]"), "_").take(120)
        }
    }
}
