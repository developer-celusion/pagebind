package dev.pagebind.pagebind

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.graphics.Paint
import android.media.ExifInterface
import android.os.Build
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

internal enum class ImageFormat {
    JPEG,
    PNG,
    WEBP,
    HEIC,
    UNKNOWN,
}

internal data class ImageBounds(
    val width: Int,
    val height: Int,
    val format: ImageFormat,
)

internal data class PreparedImageResult(
    val jpegPath: String,
    val width: Int,
    val height: Int,
    val sizeBytes: Long,
)

internal object ImageProcessor {
    private const val THUMBNAIL_MAX_EDGE = 320

    fun detectFormat(file: File): ImageFormat {
        val header = ByteArray(16)
        val read = FileInputStream(file).use { it.read(header) }
        if (read < 4) return ImageFormat.UNKNOWN

        // JPEG: FF D8 FF
        if (header[0] == 0xFF.toByte() &&
            header[1] == 0xD8.toByte() &&
            header[2] == 0xFF.toByte()
        ) {
            return ImageFormat.JPEG
        }

        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if (read >= 8 &&
            header[0] == 0x89.toByte() &&
            header[1] == 0x50.toByte() &&
            header[2] == 0x4E.toByte() &&
            header[3] == 0x47.toByte()
        ) {
            return ImageFormat.PNG
        }

        // WebP: RIFF....WEBP
        if (read >= 12 &&
            header[0] == 'R'.code.toByte() &&
            header[1] == 'I'.code.toByte() &&
            header[2] == 'F'.code.toByte() &&
            header[3] == 'F'.code.toByte() &&
            header[8] == 'W'.code.toByte() &&
            header[9] == 'E'.code.toByte() &&
            header[10] == 'B'.code.toByte() &&
            header[11] == 'P'.code.toByte()
        ) {
            return ImageFormat.WEBP
        }

        // HEIC / HEIF: ....ftyp(heic|heix|hevc|hevx|mif1|msf1)
        if (read >= 12 &&
            header[4] == 'f'.code.toByte() &&
            header[5] == 't'.code.toByte() &&
            header[6] == 'y'.code.toByte() &&
            header[7] == 'p'.code.toByte()
        ) {
            val brand = String(header, 8, 4, Charsets.US_ASCII)
            if (brand in setOf("heic", "heix", "hevc", "hevx", "mif1", "msf1")) {
                return ImageFormat.HEIC
            }
        }

        return ImageFormat.UNKNOWN
    }

    fun inspectBounds(file: File): ImageBounds? {
        val format = detectFormat(file)
        if (format == ImageFormat.UNKNOWN) return null
        if (format == ImageFormat.HEIC && Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return ImageBounds(0, 0, ImageFormat.HEIC)
        }

        if (format == ImageFormat.HEIC && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            var w = 0
            var h = 0
            val source = ImageDecoder.createSource(file)
            ImageDecoder.decodeDrawable(source) { _, info, _ ->
                w = info.size.width
                h = info.size.height
            }
            if (w <= 0 || h <= 0) return null
            return ImageBounds(w, h, format)
        }

        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, opts)
        if (opts.outWidth <= 0 || opts.outHeight <= 0) return null

        val exifOrientation = readExifOrientation(file)
        val swapped = exifOrientation == ExifInterface.ORIENTATION_ROTATE_90 ||
            exifOrientation == ExifInterface.ORIENTATION_ROTATE_270 ||
            exifOrientation == ExifInterface.ORIENTATION_TRANSPOSE ||
            exifOrientation == ExifInterface.ORIENTATION_TRANSVERSE

        val width = if (swapped) opts.outHeight else opts.outWidth
        val height = if (swapped) opts.outWidth else opts.outHeight
        return ImageBounds(width, height, format)
    }

    fun createThumbnail(rawFile: File, thumbOut: File): Boolean {
        return try {
            val bitmap = decodeDownsampled(
                file = rawFile,
                maxLongestEdge = THUMBNAIL_MAX_EDGE,
                applyExif = true,
            ) ?: return false
            val resized = resizeIfNeeded(bitmap, THUMBNAIL_MAX_EDGE)
            if (resized !== bitmap) bitmap.recycle()
            val flattened = flattenAndStyle(resized, grayscale = false)
            if (flattened !== resized) resized.recycle()
            FileOutputStream(thumbOut).use { out ->
                flattened.compress(Bitmap.CompressFormat.JPEG, 75, out)
            }
            flattened.recycle()
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun prepareForPdf(
        rawFile: File,
        outFile: File,
        maxLongestEdgePx: Int?,
        quality: Int,
        grayscale: Boolean,
        rotationQuarterTurns: Int,
    ): PreparedImageResult {
        val decoded = decodeDownsampled(
            file = rawFile,
            maxLongestEdge = maxLongestEdgePx,
            applyExif = true,
        ) ?: throw IllegalStateException("Unable to decode image.")

        val rotated = rotateBitmap(decoded, rotationQuarterTurns)
        if (rotated !== decoded) decoded.recycle()

        val resized = if (maxLongestEdgePx != null) {
            resizeIfNeeded(rotated, maxLongestEdgePx)
        } else {
            rotated
        }
        if (resized !== rotated) rotated.recycle()

        val styled = flattenAndStyle(resized, grayscale = grayscale)
        if (styled !== resized) resized.recycle()

        val finalWidth = styled.width
        val finalHeight = styled.height

        outFile.parentFile?.mkdirs()
        FileOutputStream(outFile).use { out ->
            styled.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(1, 100), out)
        }
        styled.recycle()

        return PreparedImageResult(
            jpegPath = outFile.absolutePath,
            width = finalWidth,
            height = finalHeight,
            sizeBytes = outFile.length(),
        )
    }

    private fun decodeDownsampled(
        file: File,
        maxLongestEdge: Int?,
        applyExif: Boolean,
    ): Bitmap? {
        val format = detectFormat(file)
        if (format == ImageFormat.HEIC && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val source = ImageDecoder.createSource(file)
            return ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                if (maxLongestEdge != null) {
                    val w = info.size.width
                    val h = info.size.height
                    val longest = max(w, h)
                    if (longest > maxLongestEdge) {
                        val scale = maxLongestEdge.toFloat() / longest.toFloat()
                        decoder.setTargetSize(
                            max(1, (w * scale).roundToInt()),
                            max(1, (h * scale).roundToInt()),
                        )
                    }
                }
            }
        }

        val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, boundsOpts)
        if (boundsOpts.outWidth <= 0 || boundsOpts.outHeight <= 0) return null

        var sampleSize = 1
        if (maxLongestEdge != null) {
            val longest = max(boundsOpts.outWidth, boundsOpts.outHeight)
            while (longest / (sampleSize * 2) >= maxLongestEdge) {
                sampleSize *= 2
            }
        }

        val decodeOpts = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val bitmap = BitmapFactory.decodeFile(file.absolutePath, decodeOpts) ?: return null
        if (!applyExif) return bitmap

        val orientation = readExifOrientation(file)
        val oriented = applyExifOrientation(bitmap, orientation)
        if (oriented !== bitmap) bitmap.recycle()
        return oriented
    }

    private fun readExifOrientation(file: File): Int {
        return try {
            ExifInterface(file.absolutePath).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
        } catch (_: Throwable) {
            ExifInterface.ORIENTATION_NORMAL
        }
    }

    private fun applyExifOrientation(bitmap: Bitmap, orientation: Int): Bitmap {
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.postScale(-1f, 1f)
            }
            else -> return bitmap
        }
        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
    }

    private fun rotateBitmap(bitmap: Bitmap, quarterTurns: Int): Bitmap {
        val normalized = ((quarterTurns % 4) + 4) % 4
        if (normalized == 0) return bitmap
        val matrix = Matrix().apply { postRotate(normalized * 90f) }
        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
    }

    private fun resizeIfNeeded(bitmap: Bitmap, maxLongestEdge: Int): Bitmap {
        val longest = max(bitmap.width, bitmap.height)
        if (longest <= maxLongestEdge) return bitmap // Never upscale
        val scale = maxLongestEdge.toFloat() / longest.toFloat()
        val targetW = max(1, (bitmap.width * scale).roundToInt())
        val targetH = max(1, (bitmap.height * scale).roundToInt())
        return Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
    }

    private fun flattenAndStyle(bitmap: Bitmap, grayscale: Boolean): Bitmap {
        if (!bitmap.hasAlpha() && !grayscale && bitmap.config == Bitmap.Config.ARGB_8888) {
            return bitmap
        }
        val out = Bitmap.createBitmap(bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        canvas.drawColor(Color.WHITE)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        if (grayscale) {
            val cm = ColorMatrix().apply { setSaturation(0f) }
            paint.colorFilter = ColorMatrixColorFilter(cm)
        }
        canvas.drawBitmap(bitmap, 0f, 0f, paint)
        return out
    }
}
