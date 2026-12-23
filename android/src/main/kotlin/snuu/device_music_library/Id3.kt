package snuu.device_music_library

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream

/*
 * Minimal ID3v2.3 / ID3v2.4 reader that extracts the embedded cover image
 * (APIC frame). It only reads what it needs: frames other than APIC are
 * skipped without being loaded, so a large tag does not cost memory.
 *
 * Not supported: ID3v2.2 (PIC frames), compressed or encrypted frames.
 * Corrupt or truncated tags never throw; the result is simply null.
 */

private const val MAX_TAG_BYTES = 16 * 1024 * 1024
private const val PICTURE_TYPE_FRONT_COVER = 3

/** A picture found in an APIC frame. [type] is the ID3 picture type byte. */
internal class Id3Picture(val type: Int, val mimeType: String, val data: ByteArray)

/** Returns the bytes of the best embedded cover, or null. */
internal fun readId3Cover(input: InputStream): ByteArray? = readId3Picture(input)?.data

/**
 * Reads the ID3v2 tag at the start of [input] and returns the front cover
 * (picture type 3) when there is one, otherwise the first picture.
 */
internal fun readId3Picture(input: InputStream): Id3Picture? {
    val header = ByteArray(10)
    if (!readFully(input, header)) return null
    if (header[0] != 'I'.code.toByte() ||
        header[1] != 'D'.code.toByte() ||
        header[2] != '3'.code.toByte()
    ) {
        return null
    }
    val major = header[3].toInt() and 0xFF
    if (major != 3 && major != 4) return null
    val flags = header[5].toInt() and 0xFF
    for (i in 6..9) {
        if ((header[i].toInt() and 0x80) != 0) return null // size is "sync-safe"
    }
    val tagSize = synchsafe(header, 6)
    if (tagSize <= 0 || tagSize > MAX_TAG_BYTES) return null

    val tagUnsynchronised = (flags and 0x80) != 0
    if (major == 3 && tagUnsynchronised) {
        // v2.3 applies unsynchronisation to the whole tag, so undo it first.
        val body = ByteArray(tagSize)
        val read = readUpTo(input, body)
        val clean = deUnsynchronise(body.copyOf(read))
        return parseFrames(ByteArrayInputStream(clean), clean.size, major, flags, false)
    }
    return parseFrames(input, tagSize, major, flags, major == 4 && tagUnsynchronised)
}

private fun parseFrames(
    input: InputStream,
    tagSize: Int,
    major: Int,
    flags: Int,
    allFramesUnsynchronised: Boolean,
): Id3Picture? {
    var remaining = tagSize

    if ((flags and 0x40) != 0) { // extended header
        val ext = ByteArray(4)
        if (remaining < 4 || !readFully(input, ext)) return null
        // v2.4: the size includes these 4 bytes. v2.3: it does not.
        val extra = if (major == 4) synchsafe(ext, 0) - 4 else bigEndianInt(ext, 0)
        if (extra < 0 || extra > remaining - 4 || !skipFully(input, extra.toLong())) return null
        remaining -= 4 + extra
    }

    val frameHeader = ByteArray(10)
    var best: Id3Picture? = null
    while (remaining >= 10) {
        if (!readFully(input, frameHeader)) break
        remaining -= 10
        if (frameHeader[0].toInt() == 0) break // padding
        if (!isFrameId(frameHeader)) break

        // Frame header: id (4), size (4), flags (2). Size is sync-safe in v2.4.
        val frameSize = if (major == 4) synchsafe(frameHeader, 4) else bigEndianInt(frameHeader, 4)
        if (frameSize < 0 || frameSize > remaining) break
        remaining -= frameSize

        val isPicture = String(frameHeader, 0, 4, Charsets.ISO_8859_1) == "APIC"
        if (!isPicture || frameSize > MAX_TAG_BYTES) {
            if (!skipFully(input, frameSize.toLong())) break
            continue
        }

        val body = ByteArray(frameSize)
        if (!readFully(input, body)) break
        val picture = parseApic(major, frameHeader[9].toInt() and 0xFF, allFramesUnsynchronised, body)
            ?: continue
        if (picture.type == PICTURE_TYPE_FRONT_COVER) return picture
        if (best == null) best = picture
    }
    return best
}

private fun parseApic(
    major: Int,
    formatFlags: Int,
    allFramesUnsynchronised: Boolean,
    rawBody: ByteArray,
): Id3Picture? {
    var offset = 0
    var unsynchronised = allFramesUnsynchronised
    if (major == 4) {
        if ((formatFlags and 0x0C) != 0) return null // compressed or encrypted
        if ((formatFlags and 0x40) != 0) offset += 1 // grouping identity byte
        if ((formatFlags and 0x01) != 0) offset += 4 // data length indicator
        if ((formatFlags and 0x02) != 0) unsynchronised = true
    } else {
        if ((formatFlags and 0xC0) != 0) return null // compressed or encrypted
        if ((formatFlags and 0x20) != 0) offset += 1 // grouping identity byte
    }
    if (offset >= rawBody.size) return null

    var body = if (offset == 0) rawBody else rawBody.copyOfRange(offset, rawBody.size)
    if (unsynchronised) body = deUnsynchronise(body)
    if (body.size < 4) return null

    // text encoding (1) | MIME type, NUL-terminated | picture type (1) |
    // description, terminated per encoding | image data
    val encoding = body[0].toInt() and 0xFF
    var p = 1
    while (p < body.size && body[p].toInt() != 0) p++
    if (p >= body.size) return null
    val mimeType = String(body, 1, p - 1, Charsets.ISO_8859_1)
    p++
    if (p >= body.size) return null
    val pictureType = body[p].toInt() and 0xFF
    p++

    if (encoding == 1 || encoding == 2) { // UTF-16: terminated by 00 00
        while (p + 1 < body.size && !(body[p].toInt() == 0 && body[p + 1].toInt() == 0)) p += 2
        p += 2
    } else { // ISO-8859-1 or UTF-8: terminated by 00
        while (p < body.size && body[p].toInt() != 0) p++
        p += 1
    }
    if (p >= body.size) return null
    if (mimeType == "-->") return null // the "image" is only a URL

    return Id3Picture(pictureType, mimeType, body.copyOfRange(p, body.size))
}

/** Undoes ID3 unsynchronisation: every 0xFF 0x00 pair becomes 0xFF. */
internal fun deUnsynchronise(data: ByteArray): ByteArray {
    val out = ByteArrayOutputStream(data.size)
    var i = 0
    while (i < data.size) {
        val b = data[i]
        out.write(b.toInt())
        i += if (b == 0xFF.toByte() && i + 1 < data.size && data[i + 1] == 0.toByte()) 2 else 1
    }
    return out.toByteArray()
}

private fun isFrameId(header: ByteArray): Boolean {
    for (i in 0..3) {
        val c = header[i].toInt()
        val valid = (c >= 'A'.code && c <= 'Z'.code) || (c >= '0'.code && c <= '9'.code)
        if (!valid) return false
    }
    return true
}

internal fun synchsafe(b: ByteArray, o: Int): Int =
    ((b[o].toInt() and 0x7F) shl 21) or
        ((b[o + 1].toInt() and 0x7F) shl 14) or
        ((b[o + 2].toInt() and 0x7F) shl 7) or
        (b[o + 3].toInt() and 0x7F)

internal fun bigEndianInt(b: ByteArray, o: Int): Int =
    ((b[o].toInt() and 0xFF) shl 24) or
        ((b[o + 1].toInt() and 0xFF) shl 16) or
        ((b[o + 2].toInt() and 0xFF) shl 8) or
        (b[o + 3].toInt() and 0xFF)

/** Fills [buffer] completely. Returns false if the stream ends first. */
private fun readFully(input: InputStream, buffer: ByteArray): Boolean =
    readUpTo(input, buffer) == buffer.size

/** Reads until [buffer] is full or the stream ends; returns the bytes read. */
private fun readUpTo(input: InputStream, buffer: ByteArray): Int {
    var total = 0
    while (total < buffer.size) {
        val n = input.read(buffer, total, buffer.size - total)
        if (n < 0) break
        total += n
    }
    return total
}

private fun skipFully(input: InputStream, count: Long): Boolean {
    var left = count
    while (left > 0) {
        val skipped = input.skip(left)
        if (skipped > 0) {
            left -= skipped
        } else {
            if (input.read() < 0) return false
            left--
        }
    }
    return true
}
