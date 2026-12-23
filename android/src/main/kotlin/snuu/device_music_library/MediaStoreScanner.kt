package snuu.device_music_library

import android.content.ContentUris
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.util.JsonWriter
import java.io.File
import java.io.StringWriter

/** Reads the audio library from the MediaStore. Safe to call from any thread. */
internal class MediaStoreScanner(private val context: Context) {

    private class Query(val selection: String?, val args: Array<String>?)

    /**
     * Returns all matching songs as one JSON array string, sorted by title.
     *
     * The JSON is streamed to a [JsonWriter] so no per-song objects are built.
     * Missing tags are written as they are (null as an empty string); the Dart
     * side normalises them.
     */
    fun songsJson(minDurationMs: Long, onlyMusic: Boolean): String {
        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.DISPLAY_NAME,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.ALBUM_ID,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.DATE_ADDED,
            MediaStore.Audio.Media.DATE_MODIFIED,
            MediaStore.Audio.Media.YEAR,
            MediaStore.Audio.Media.TRACK,
            MediaStore.Audio.Media.MIME_TYPE,
            MediaStore.Audio.Media.SIZE,
            MediaStore.Audio.Media.DATA,
        )
        val out = StringWriter(256 * 1024)
        val writer = JsonWriter(out)

        openCursor(projection, buildQuery(minDurationMs, onlyMusic), "${MediaStore.Audio.Media.TITLE} ASC").use { c ->
            val idCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val titleCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
            val nameCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DISPLAY_NAME)
            val artistCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
            val albumCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
            val albumIdCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM_ID)
            val durationCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
            val addedCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_ADDED)
            val modifiedCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_MODIFIED)
            val yearCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.YEAR)
            val trackCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.TRACK)
            val mimeCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.MIME_TYPE)
            val sizeCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.SIZE)
            val dataCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATA)

            writer.beginArray()
            while (c.moveToNext()) {
                val id = c.getLong(idCol)
                val displayName = c.getString(nameCol) ?: ""
                val rawTitle = c.getString(titleCol)
                val rawTrack = c.getInt(trackCol)
                writer.beginObject()
                writer.name("id").value(id)
                writer.name("title").value(if (rawTitle.isNullOrBlank()) displayName else rawTitle)
                writer.name("displayName").value(displayName)
                writer.name("artist").value(c.getString(artistCol) ?: "")
                writer.name("album").value(c.getString(albumCol) ?: "")
                writer.name("albumId").value(c.getLong(albumIdCol))
                writer.name("duration").value(c.getLong(durationCol))
                writer.name("uri").value(
                    ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, id).toString(),
                )
                writer.name("dateAdded").value(c.getLong(addedCol) * 1000L)
                writer.name("dateModified").value(c.getLong(modifiedCol) * 1000L)
                writer.name("year").value(c.getInt(yearCol))
                // TRACK encodes disc * 1000 + track number.
                writer.name("track").value(if (rawTrack > 0) rawTrack % 1000 else 0)
                writer.name("mimeType").value(c.getString(mimeCol) ?: "")
                writer.name("size").value(c.getLong(sizeCol))
                writer.name("folder").value(folderOf(c.getString(dataCol)))
                writer.endObject()
            }
            writer.endArray()
        }
        writer.close()
        return out.toString()
    }

    /** Folders that contain matching songs, with the number of songs in each. */
    fun folders(minDurationMs: Long, onlyMusic: Boolean): List<Map<String, Any>> {
        val counts = HashMap<String, Int>()
        val projection = arrayOf(MediaStore.Audio.Media.DATA)
        openCursor(projection, buildQuery(minDurationMs, onlyMusic), null).use { c ->
            val dataCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATA)
            while (c.moveToNext()) {
                val folder = folderOf(c.getString(dataCol))
                if (folder.isEmpty()) continue
                counts[folder] = (counts[folder] ?: 0) + 1
            }
        }
        return counts.map { (path, count) -> mapOf<String, Any>("path" to path, "count" to count) }
    }

    /**
     * Cheap fingerprint of the library state and of the query options: on
     * Android 11+ it uses the MediaStore generation number, before that the
     * song count and the newest DATE_MODIFIED.
     *
     * The exact format is a contract: apps persist the value and compare it on
     * the next start, so it must stay byte-for-byte identical across releases.
     */
    fun signature(minDurationMs: Long, onlyMusic: Boolean): String {
        val query = buildQuery(minDurationMs, onlyMusic)
        val sb = StringBuilder()

        val version = try {
            MediaStore.getVersion(context)
        } catch (e: Throwable) {
            ""
        }
        sb.append(version).append('|')
        sb.append(minDurationMs).append('|')
        sb.append(if (onlyMusic) 1 else 0).append('|')

        val generation = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            MediaStore.getGeneration(context, MediaStore.VOLUME_EXTERNAL)
        } else {
            -1L
        }
        sb.append(generation).append('|')

        openCursor(arrayOf(MediaStore.Audio.Media.DATE_MODIFIED), query, null).use { c ->
            sb.append(c.count).append('|')
            if (generation < 0) {
                val col = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_MODIFIED)
                var newest = 0L
                while (c.moveToNext()) {
                    val v = c.getLong(col)
                    if (v > newest) newest = v
                }
                sb.append(newest)
            }
        }
        return sb.toString()
    }

    private fun buildQuery(minDurationMs: Long, onlyMusic: Boolean): Query {
        val clauses = ArrayList<String>()
        val args = ArrayList<String>()
        if (onlyMusic) clauses.add("${MediaStore.Audio.Media.IS_MUSIC} != 0")
        if (minDurationMs > 0) {
            clauses.add("${MediaStore.Audio.Media.DURATION} >= ?")
            args.add(minDurationMs.toString())
        }
        if (clauses.isEmpty()) return Query(null, null)
        return Query(clauses.joinToString(" AND "), args.toTypedArray())
    }

    /** Opens a cursor or throws; a null cursor is a failed query, not "no data". */
    private fun openCursor(projection: Array<String>, query: Query, sortOrder: String?): Cursor {
        val uri: Uri = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        return context.contentResolver.query(uri, projection, query.selection, query.args, sortOrder)
            ?: throw IllegalStateException("MediaStore returned no cursor for $uri")
    }

    private fun folderOf(path: String?): String {
        if (path.isNullOrEmpty()) return ""
        return File(path).parent ?: ""
    }
}
