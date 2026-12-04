package dev.pagebind.pagebind

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ext.SdkExtensions
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min

class PagebindPlugin :
    FlutterPlugin,
    MethodCallHandler,
    ActivityAware,
    PluginRegistry.ActivityResultListener,
    PluginRegistry.RequestPermissionsResultListener {

    private lateinit var channel: MethodChannel
    private lateinit var appContext: Context
    private lateinit var store: SessionStore

    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private var activityBinding: ActivityPluginBinding? = null
    private var activity: Activity? = null

    private var pendingRequest: PendingRequest? = null

    private sealed class PendingRequest(val result: Result) {
        class Camera(
            result: Result,
            val sessionId: String,
            val itemId: String,
            val rawFile: File,
            val contentUri: Uri,
        ) : PendingRequest(result)

        class Picker(
            result: Result,
            val sessionId: String,
            val source: String,
            val limit: Int?,
        ) : PendingRequest(result)

        class SaveAs(
            result: Result,
            val pdfPath: String,
        ) : PendingRequest(result)
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        store = SessionStore(appContext)
        channel = MethodChannel(binding.binaryMessenger, "dev.pagebind.pagebind/methods")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        executor.shutdown()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        attachActivity(binding)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        attachActivity(binding)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        detachActivity()
    }

    override fun onDetachedFromActivity() {
        detachActivity()
    }

    private fun attachActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        activity = binding.activity
        binding.addActivityResultListener(this)
        binding.addRequestPermissionsResultListener(this)
    }

    private fun detachActivity() {
        activityBinding?.removeActivityResultListener(this)
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "createSession" -> handleCreateSession(call, result)
            "captureFromCamera" -> handleCaptureFromCamera(call, result)
            "pickImages" -> handlePickImages(call, result)
            "pickFiles" -> handlePickFiles(call, result)
            "hasLostData" -> result.success(store.hasRecoverableCameraFile())
            "recoverLostData" -> handleRecoverLostData(call, result)
            "prepareImageForPdf" -> handlePrepareImageForPdf(call, result)
            "removeItem" -> handleRemoveItem(call, result)
            "clearSession" -> handleClearSession(call, result)
            "disposeSession" -> handleDisposeSession(call, result)
            "purgeStaleSessions" -> handlePurgeStaleSessions(call, result)
            "saveAs" -> handleSaveAs(call, result)
            else -> result.notImplemented()
        }
    }

    private fun handleCreateSession(call: MethodCall, result: Result) {
        val maxBytes = (call.argument<Number>("maxInputBytesPerFile")?.toLong()) ?: (25L * 1024L * 1024L)
        val maxPixels = (call.argument<Number>("maxPixelDimension")?.toInt()) ?: 16000
        val maxAgeMs = (call.argument<Number>("staleSessionMaxAgeMs")?.toLong()) ?: (24L * 3600L * 1000L)

        executor.execute {
            val (sessionId, dir) = store.createSession(maxBytes, maxPixels, maxAgeMs)
            postSuccess(
                result,
                mapOf(
                    "sessionId" to sessionId,
                    "sessionDir" to dir.absolutePath,
                ),
            )
        }
    }

    private fun handleCaptureFromCamera(call: MethodCall, result: Result) {
        val currentActivity = activity
        if (currentActivity == null) {
            result.error("cameraUnavailable", "No foreground activity available.", null)
            return
        }
        if (pendingRequest != null) {
            result.error("requestInProgress", "Another camera or picker request is active.", null)
            return
        }
        if (!appContext.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) {
            result.error("cameraUnavailable", "Device has no camera hardware.", null)
            return
        }

        val sessionId = call.argument<String>("sessionId") ?: ""
        val itemId = UUID.randomUUID().toString()
        val rawDir = store.rawDir(sessionId).apply { mkdirs() }
        val rawFile = File(rawDir, "$itemId.jpg")
        val authority = "${appContext.packageName}.pagebind.fileprovider"
        val contentUri = FileProvider.getUriForFile(appContext, authority, rawFile)

        val request = PendingRequest.Camera(result, sessionId, itemId, rawFile, contentUri)
        pendingRequest = request
        store.savePendingCameraCapture(
            PendingCameraCapture(
                sessionId = sessionId,
                itemId = itemId,
                rawFilePath = rawFile.absolutePath,
                createdAtMs = System.currentTimeMillis(),
            ),
        )
        launchCamera(currentActivity, request)
    }

    private fun launchCamera(currentActivity: Activity, request: PendingRequest.Camera) {
        val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
            putExtra(MediaStore.EXTRA_OUTPUT, request.contentUri)
            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        try {
            currentActivity.startActivityForResult(intent, REQ_CAMERA)
        } catch (_: SecurityException) {
            // Host app declared CAMERA permission without runtime grant.
            ActivityCompat.requestPermissions(
                currentActivity,
                arrayOf(Manifest.permission.CAMERA),
                REQ_CAMERA_PERMISSION,
            )
        } catch (_: ActivityNotFoundException) {
            pendingRequest = null
            store.clearPendingCameraCapture()
            request.rawFile.delete()
            request.result.error("cameraUnavailable", "No camera app is available.", null)
        }
    }

    private fun handlePickImages(call: MethodCall, result: Result) {
        val currentActivity = activity
        if (currentActivity == null) {
            result.error("unknown", "No foreground activity available.", null)
            return
        }
        if (pendingRequest != null) {
            result.error("requestInProgress", "Another camera or picker request is active.", null)
            return
        }

        val sessionId = call.argument<String>("sessionId") ?: ""
        val limit = call.argument<Number>("limit")?.toInt()
        pendingRequest = PendingRequest.Picker(result, sessionId, "photoPicker", limit)

        val intent = if (isSystemPhotoPickerAvailable()) {
            Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                type = "image/*"
                if (limit == null || limit > 1) {
                    val osMax = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        MediaStore.getPickImagesMaxLimit()
                    } else {
                        100
                    }
                    val capped = if (limit != null) min(limit, osMax) else osMax
                    if (capped > 1) {
                        putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, capped)
                    }
                }
            }
        } else {
            Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "image/*"
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, limit == null || limit > 1)
            }
        }

        try {
            currentActivity.startActivityForResult(intent, REQ_PICKER)
        } catch (_: ActivityNotFoundException) {
            pendingRequest = null
            result.error("readFailed", "No photo picker is available.", null)
        }
    }

    private fun handlePickFiles(call: MethodCall, result: Result) {
        val currentActivity = activity
        if (currentActivity == null) {
            result.error("unknown", "No foreground activity available.", null)
            return
        }
        if (pendingRequest != null) {
            result.error("requestInProgress", "Another camera or picker request is active.", null)
            return
        }

        val sessionId = call.argument<String>("sessionId") ?: ""
        val limit = call.argument<Number>("limit")?.toInt()
        pendingRequest = PendingRequest.Picker(result, sessionId, "documentPicker", limit)

        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                arrayOf("image/jpeg", "image/png", "image/webp", "image/heic", "image/heif"),
            )
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, limit == null || limit > 1)
        }

        try {
            currentActivity.startActivityForResult(intent, REQ_PICKER)
        } catch (_: ActivityNotFoundException) {
            pendingRequest = null
            result.error("readFailed", "No document picker is available.", null)
        }
    }

    private fun handleRecoverLostData(call: MethodCall, result: Result) {
        val sessionId = call.argument<String>("sessionId") ?: ""
        executor.execute {
            val pending = store.getPendingCameraCapture()
            store.clearPendingCameraCapture()
            if (pending == null) {
                postSuccess(result, emptyList<Map<String, Any?>>())
                return@execute
            }

            val oldFile = File(pending.rawFilePath)
            if (!oldFile.exists() || oldFile.length() <= 0L) {
                oldFile.delete()
                postSuccess(result, emptyList<Map<String, Any?>>())
                return@execute
            }

            val itemId = UUID.randomUUID().toString()
            val targetRaw = File(store.rawDir(sessionId).apply { mkdirs() }, "$itemId.jpg")
            if (!oldFile.renameTo(targetRaw)) {
                oldFile.copyTo(targetRaw, overwrite = true)
                oldFile.delete()
            }

            val imported = importRawFile(
                sessionId = sessionId,
                itemId = itemId,
                rawFile = targetRaw,
                source = "recovered",
                displayName = "camera_recovered.jpg",
            )
            if (imported.item != null) {
                postSuccess(result, listOf(imported.item))
            } else {
                targetRaw.delete()
                postSuccess(result, emptyList<Map<String, Any?>>())
            }
        }
    }

    private fun handlePrepareImageForPdf(call: MethodCall, result: Result) {
        val sessionId = call.argument<String>("sessionId") ?: ""
        val itemId = call.argument<String>("itemId") ?: ""
        val rotation = call.argument<Number>("rotationQuarterTurns")?.toInt() ?: 0
        val compressionMap = call.argument<Map<String, Any?>>("compression") ?: emptyMap()
        val maxLongestEdge = (compressionMap["maxLongestEdgePx"] as? Number)?.toInt()
        val quality = (compressionMap["quality"] as? Number)?.toInt() ?: 75
        val grayscale = compressionMap["grayscale"] as? Boolean ?: false

        executor.execute {
            val rawFile = store.findRawFile(sessionId, itemId)
            if (rawFile == null || !rawFile.exists()) {
                postError(result, "readFailed", "Source image for page is no longer available.")
                return@execute
            }

            try {
                val outFile = File(store.preparedDir(sessionId), "${SessionStore.sanitizeSegment(itemId)}.jpg")
                val prepared = ImageProcessor.prepareForPdf(
                    rawFile = rawFile,
                    outFile = outFile,
                    maxLongestEdgePx = maxLongestEdge,
                    quality = quality,
                    grayscale = grayscale,
                    rotationQuarterTurns = rotation,
                )
                postSuccess(
                    result,
                    mapOf(
                        "jpegPath" to prepared.jpegPath,
                        "width" to prepared.width,
                        "height" to prepared.height,
                        "sizeBytes" to prepared.sizeBytes,
                    ),
                )
            } catch (_: OutOfMemoryError) {
                postError(result, "fileTooLarge", "Image is too large to process.")
            } catch (_: Throwable) {
                postError(result, "unsupportedFormat", "Failed to process image.")
            }
        }
    }

    private fun handleRemoveItem(call: MethodCall, result: Result) {
        val sessionId = call.argument<String>("sessionId") ?: ""
        val itemId = call.argument<String>("itemId") ?: ""
        executor.execute {
            store.removeItem(sessionId, itemId)
            postSuccess(result, null)
        }
    }

    private fun handleClearSession(call: MethodCall, result: Result) {
        val sessionId = call.argument<String>("sessionId") ?: ""
        executor.execute {
            store.clearSession(sessionId)
            postSuccess(result, null)
        }
    }

    private fun handleDisposeSession(call: MethodCall, result: Result) {
        val sessionId = call.argument<String>("sessionId") ?: ""
        executor.execute {
            store.disposeSession(sessionId)
            postSuccess(result, null)
        }
    }

    private fun handlePurgeStaleSessions(call: MethodCall, result: Result) {
        val maxAgeMs = call.argument<Number>("maxAgeMs")?.toLong() ?: (24L * 3600L * 1000L)
        executor.execute {
            val count = store.purgeStaleSessions(maxAgeMs)
            postSuccess(result, count)
        }
    }

    private fun handleSaveAs(call: MethodCall, result: Result) {
        val currentActivity = activity
        if (currentActivity == null) {
            result.error("unknown", "No foreground activity available.", null)
            return
        }
        if (pendingRequest != null) {
            result.error("requestInProgress", "Another request is active.", null)
            return
        }

        val pdfPath = call.argument<String>("pdfPath") ?: ""
        val fileName = call.argument<String>("fileName") ?: "document.pdf"
        if (!File(pdfPath).exists()) {
            result.error("readFailed", "PDF file is no longer available.", null)
            return
        }

        pendingRequest = PendingRequest.SaveAs(result, pdfPath)
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "application/pdf"
            putExtra(Intent.EXTRA_TITLE, fileName)
        }
        try {
            currentActivity.startActivityForResult(intent, REQ_SAVE_AS)
        } catch (_: ActivityNotFoundException) {
            pendingRequest = null
            result.error("readFailed", "No document saver is available.", null)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQ_CAMERA_PERMISSION) return false
        val req = pendingRequest as? PendingRequest.Camera ?: return false
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        val currentActivity = activity
        if (granted && currentActivity != null) {
            launchCamera(currentActivity, req)
        } else {
            pendingRequest = null
            store.clearPendingCameraCapture()
            req.rawFile.delete()
            req.result.error("permissionDenied", "Camera permission was denied.", null)
        }
        return true
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        val req = pendingRequest ?: return false
        when (requestCode) {
            REQ_CAMERA -> {
                if (req !is PendingRequest.Camera) return false
                pendingRequest = null
                store.clearPendingCameraCapture()
                if (resultCode != Activity.RESULT_OK || !req.rawFile.exists() || req.rawFile.length() == 0L) {
                    req.rawFile.delete()
                    req.result.success(emptyList<Map<String, Any?>>())
                    return true
                }
                executor.execute {
                    val imported = importRawFile(
                        sessionId = req.sessionId,
                        itemId = req.itemId,
                        rawFile = req.rawFile,
                        source = "camera",
                        displayName = "camera_${req.itemId.take(8)}.jpg",
                    )
                    if (imported.item != null) {
                        postSuccess(req.result, listOf(imported.item))
                    } else {
                        req.rawFile.delete()
                        postError(
                            req.result,
                            imported.errorCode ?: "unsupportedFormat",
                            imported.errorReason ?: "Captured image could not be decoded.",
                        )
                    }
                }
                return true
            }

            REQ_PICKER -> {
                if (req !is PendingRequest.Picker) return false
                pendingRequest = null
                if (resultCode != Activity.RESULT_OK || data == null) {
                    req.result.success(
                        mapOf(
                            "added" to emptyList<Map<String, Any?>>(),
                            "rejected" to emptyList<Map<String, Any?>>(),
                        ),
                    )
                    return true
                }

                val uris = extractUris(data, req.limit)
                executor.execute {
                    val added = mutableListOf<Map<String, Any?>>()
                    val rejected = mutableListOf<Map<String, Any?>>()

                    for ((index, uri) in uris.withIndex()) {
                        val displayName = resolveDisplayName(uri, "image_${index + 1}")
                        val itemId = UUID.randomUUID().toString()
                        val rawDir = store.rawDir(req.sessionId).apply { mkdirs() }
                        val rawFile = File(rawDir, "$itemId.bin")

                        val copied = copyUriToFile(uri, rawFile, store.getLimits(req.sessionId).maxInputBytesPerFile)
                        if (copied != null) {
                            rawFile.delete()
                            rejected.add(
                                mapOf(
                                    "displayName" to displayName,
                                    "reason" to copied.second,
                                    "code" to copied.first,
                                ),
                            )
                            continue
                        }

                        val imported = importRawFile(
                            sessionId = req.sessionId,
                            itemId = itemId,
                            rawFile = rawFile,
                            source = req.source,
                            displayName = displayName,
                        )
                        if (imported.item != null) {
                            added.add(imported.item)
                        } else {
                            rawFile.delete()
                            rejected.add(
                                mapOf(
                                    "displayName" to displayName,
                                    "reason" to (imported.errorReason ?: "Unsupported image."),
                                    "code" to (imported.errorCode ?: "unsupportedFormat"),
                                ),
                            )
                        }
                    }

                    postSuccess(
                        req.result,
                        mapOf(
                            "added" to added,
                            "rejected" to rejected,
                        ),
                    )
                }
                return true
            }

            REQ_SAVE_AS -> {
                if (req !is PendingRequest.SaveAs) return false
                pendingRequest = null
                val destUri = data?.data
                if (resultCode != Activity.RESULT_OK || destUri == null) {
                    req.result.success(false)
                    return true
                }
                executor.execute {
                    try {
                        appContext.contentResolver.openOutputStream(destUri)?.use { out ->
                            FileInputStream(File(req.pdfPath)).use { input ->
                                input.copyTo(out)
                            }
                        } ?: throw IllegalStateException("Output stream null")
                        postSuccess(req.result, true)
                    } catch (_: Throwable) {
                        postError(req.result, "readFailed", "Could not save PDF to the selected destination.")
                    }
                }
                return true
            }
        }
        return false
    }

    private data class ImportOutcome(
        val item: Map<String, Any?>? = null,
        val errorCode: String? = null,
        val errorReason: String? = null,
    )

    private fun importRawFile(
        sessionId: String,
        itemId: String,
        rawFile: File,
        source: String,
        displayName: String,
    ): ImportOutcome {
        val limits = store.getLimits(sessionId)
        val sizeBytes = rawFile.length()
        if (sizeBytes <= 0L) {
            return ImportOutcome(errorCode = "readFailed", errorReason = "File is empty.")
        }
        if (sizeBytes > limits.maxInputBytesPerFile) {
            return ImportOutcome(errorCode = "fileTooLarge", errorReason = "File exceeds byte size limit.")
        }

        val bounds = ImageProcessor.inspectBounds(rawFile)
            ?: return ImportOutcome(errorCode = "unsupportedFormat", errorReason = "Unsupported or corrupt image format.")

        if (bounds.format == ImageFormat.HEIC && Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return ImportOutcome(
                errorCode = "unsupportedFormat",
                errorReason = "HEIC/HEIF requires Android 9 (API 28) or higher.",
            )
        }

        if (max(bounds.width, bounds.height) > limits.maxPixelDimension) {
            return ImportOutcome(errorCode = "fileTooLarge", errorReason = "Image pixel dimensions exceed limit.")
        }

        val thumbFile = File(store.thumbsDir(sessionId).apply { mkdirs() }, "$itemId.jpg")
        if (!ImageProcessor.createThumbnail(rawFile, thumbFile)) {
            return ImportOutcome(errorCode = "unsupportedFormat", errorReason = "Could not decode image thumbnail.")
        }

        return ImportOutcome(
            item = mapOf(
                "id" to itemId,
                "source" to source,
                "displayName" to displayName,
                "thumbnailPath" to thumbFile.absolutePath,
                "width" to bounds.width,
                "height" to bounds.height,
                "originalBytes" to sizeBytes,
            ),
        )
    }

    private fun copyUriToFile(uri: Uri, dest: File, maxBytes: Long): Pair<String, String>? {
        return try {
            appContext.contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(dest).use { out ->
                    val buffer = ByteArray(16 * 1024)
                    var total = 0L
                    while (true) {
                        val n = input.read(buffer)
                        if (n <= 0) break
                        total += n
                        if (total > maxBytes) {
                            return "fileTooLarge" to "File exceeds maximum allowed size."
                        }
                        out.write(buffer, 0, n)
                    }
                }
            } ?: return "readFailed" to "Could not open selected file."
            null
        } catch (_: Throwable) {
            "readFailed" to "Could not read file from provider."
        }
    }

    private fun extractUris(data: Intent, limit: Int?): List<Uri> {
        val uris = mutableListOf<Uri>()
        val clip = data.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i).uri?.let { uris.add(it) }
            }
        } else {
            data.data?.let { uris.add(it) }
        }
        return if (limit != null && limit > 0) uris.take(limit) else uris
    }

    private fun resolveDisplayName(uri: Uri, fallback: String): String {
        var name: String? = null
        try {
            appContext.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) name = cursor.getString(idx)
                    }
                }
        } catch (_: Throwable) {
        }
        return SessionStore.sanitizeDisplayName(name, fallback)
    }

    private fun isSystemPhotoPickerAvailable(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) return true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) >= 2
        }
        return false
    }

    private fun postSuccess(result: Result, value: Any?) {
        mainHandler.post { result.success(value) }
    }

    private fun postError(result: Result, code: String, message: String) {
        mainHandler.post { result.error(code, message, null) }
    }

    companion object {
        private const val REQ_CAMERA = 41001
        private const val REQ_PICKER = 41002
        private const val REQ_SAVE_AS = 41003
        private const val REQ_CAMERA_PERMISSION = 41004
    }
}
