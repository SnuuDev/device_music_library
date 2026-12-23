package snuu.device_music_library

import android.content.ContentResolver
import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.util.Log
import android.util.Size
import java.io.ByteArrayOutputStream
import java.io.InputStream
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Loads a cover image for an audio `content://` URI, trying (in order):
 * the embedded picture, a manual ID3 parse, and the system thumbnail.
 *
 * The result is always a JPEG whose longest side is at most `size` pixels
 * (smaller images are not enlarged), or null. Raw bytes in any other format
 * are never returned.
 */
internal class AlbumArtLoader(private val context: Context) {

    private val resolver: ContentResolver
        get() = context.contentResolver

    fun load(uriString: String, size: Int): ByteArray? {
        return try {
            val uri = Uri.parse(uriString)
            val legacyAlbumId = legacyAlbumArtId(uri)
            if (legacyAlbumId != null) {
                legacyAlbumArt(uri, size)?.let { return it }
                val songUri = findAudioUriForAlbum(legacyAlbumId) ?: return null
                fromAudioUri(songUri, size)
            } else {
                fromAudioUri(uri, size)
            }
        } catch (e: OutOfMemoryError) {
            Log.w(TAG, "out of memory while loading cover for $uriString")
            null
        }
    }

    // content://media/external/audio/albumart/<id> (removed in Android 10, still
    // accepted when a caller passes such a URI).
    private fun legacyAlbumArtId(uri: Uri): Long? {
        if (uri.path?.contains("/audio/albumart/") != true) return null
        return uri.lastPathSegment?.toLongOrNull()
    }

    private fun legacyAlbumArt(artUri: Uri, size: Int): ByteArray? {
        return try {
            resolver.openInputStream(artUri)?.use { input ->
                readLimited(input, MAX_IMAGE_BYTES)?.let { jpegFromBytes(it, size, JPEG_QUALITY) }
            }
        } catch (e: Exception) {
            Log.w(TAG, "legacy albumart failed for $artUri: ${e.message}")
            null
        }
    }

    private fun findAudioUriForAlbum(albumId: Long): Uri? {
        return try {
            resolver.query(
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                arrayOf(MediaStore.Audio.Media._ID),
                "${MediaStore.Audio.Media.ALBUM_ID} = ?",
                arrayOf(albumId.toString()),
                null,
            )?.use { c ->
                if (c.moveToFirst()) {
                    val id = c.getLong(c.getColumnIndexOrThrow(MediaStore.Audio.Media._ID))
                    ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, id)
                } else {
                    null
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "findAudioUriForAlbum failed: ${e.message}")
            null
        }
    }

    private fun fromAudioUri(uri: Uri, size: Int): ByteArray? {
        fromEmbeddedPicture(uri, size)?.let { return it }
        fromId3(uri, size)?.let { return it }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                val bitmap = resolver.loadThumbnail(uri, Size(size, size), null)
                // The system may return a bitmap larger than requested.
                return encodeJpeg(bitmap, size, THUMBNAIL_JPEG_QUALITY)
            } catch (e: Exception) {
                Log.w(TAG, "loadThumbnail failed for $uri: ${e.message}")
            }
        }
        return null
    }

    private fun fromEmbeddedPicture(uri: Uri, size: Int): ByteArray? {
        val mmr = MediaMetadataRetriever()
        return try {
            mmr.setDataSource(context, uri)
            val raw = mmr.embeddedPicture ?: return null
            jpegFromBytes(raw, size, JPEG_QUALITY)
        } catch (e: Exception) {
            Log.w(TAG, "embeddedPicture failed: ${e.message}")
            null
        } finally {
            mmr.release()
        }
    }

    private fun fromId3(uri: Uri, size: Int): ByteArray? {
        return try {
            resolver.openInputStream(uri)?.use { input ->
                readId3Cover(input)?.let { jpegFromBytes(it, size, JPEG_QUALITY) }
            }
        } catch (e: Throwable) {
            Log.w(TAG, "manual ID3 cover read failed: ${e.message}")
            null
        }
    }

    /**
     * Decodes [bytes] at reduced resolution and re-encodes them as JPEG.
     * Returns null when the bytes are not a decodable image.
     */
    private fun jpegFromBytes(bytes: ByteArray, maxSize: Int, quality: Int): ByteArray? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

        val options = BitmapFactory.Options().apply {
            inSampleSize = sampleSizeFor(bounds.outWidth, bounds.outHeight, maxSize)
        }
        val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options) ?: return null
        return encodeJpeg(decoded, maxSize, quality)
    }

    /**
     * Largest power of two that keeps the longest side at or above [target],
     * so decoding saves memory and the exact downscale below stays sharp.
     */
    private fun sampleSizeFor(width: Int, height: Int, target: Int): Int {
        val longest = max(width, height)
        var sample = 1
        while (longest / (sample * 2) >= target) sample *= 2
        return sample
    }

    /**
     * Scales [source] down to [maxSize], flattens transparency onto white and
     * compresses to JPEG. Takes ownership of [source] and recycles every bitmap
     * it creates. Returns null if compression fails.
     */
    private fun encodeJpeg(source: Bitmap, maxSize: Int, quality: Int): ByteArray? {
        var bitmap = source
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                bitmap.config == Bitmap.Config.HARDWARE
            ) {
                val copy = bitmap.copy(Bitmap.Config.ARGB_8888, false) ?: return null
                bitmap.recycle()
                bitmap = copy
            }

            val longest = max(bitmap.width, bitmap.height)
            if (longest > maxSize) {
                val scale = maxSize.toFloat() / longest
                val width = max(1, (bitmap.width * scale).roundToInt())
                val height = max(1, (bitmap.height * scale).roundToInt())
                val scaled = Bitmap.createScaledBitmap(bitmap, width, height, true)
                if (scaled !== bitmap) {
                    bitmap.recycle()
                    bitmap = scaled
                }
            }

            if (bitmap.hasAlpha()) {
                val flat = Bitmap.createBitmap(bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888)
                Canvas(flat).apply {
                    drawColor(Color.WHITE)
                    drawBitmap(bitmap, 0f, 0f, null)
                }
                bitmap.recycle()
                bitmap = flat
            }

            val out = ByteArrayOutputStream(32 * 1024)
            return if (bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)) {
                out.toByteArray()
            } else {
                null
            }
        } finally {
            bitmap.recycle()
        }
    }

    /** Reads at most [limit] bytes; returns null when the stream is longer. */
    private fun readLimited(input: InputStream, limit: Int): ByteArray? {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        var total = 0
        while (true) {
            val n = input.read(buffer)
            if (n < 0) break
            total += n
            if (total > limit) return null
            out.write(buffer, 0, n)
        }
        return out.toByteArray()
    }

    private companion object {
        const val TAG = "DeviceMusicLibrary"
        const val JPEG_QUALITY = 85
        const val THUMBNAIL_JPEG_QUALITY = 90
        const val MAX_IMAGE_BYTES = 16 * 1024 * 1024
    }
}
