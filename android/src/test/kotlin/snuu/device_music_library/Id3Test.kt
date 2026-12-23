package snuu.device_music_library

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

/** Pure JVM tests for the ID3 cover reader (no Android classes involved). */
class Id3Test {

    // ---- helpers -------------------------------------------------------------------------------

    private fun synchsafeBytes(n: Int) = byteArrayOf(
        ((n shr 21) and 0x7F).toByte(),
        ((n shr 14) and 0x7F).toByte(),
        ((n shr 7) and 0x7F).toByte(),
        (n and 0x7F).toByte(),
    )

    private fun bigEndianBytes(n: Int) = byteArrayOf(
        (n ushr 24).toByte(),
        (n ushr 16).toByte(),
        (n ushr 8).toByte(),
        n.toByte(),
    )

    /** Deterministic image bytes that never contain 0xFF. */
    private fun image(size: Int, seed: Int = 0) = ByteArray(size) { ((it + seed) % 251).toByte() }

    private fun apicBody(
        type: Int,
        image: ByteArray,
        mime: String = "image/jpeg",
        encoding: Int = 0,
        description: ByteArray = byteArrayOf(0), // including its terminator
    ): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(encoding)
        out.write(mime.toByteArray(Charsets.ISO_8859_1))
        out.write(0)
        out.write(type)
        out.write(description)
        out.write(image)
        return out.toByteArray()
    }

    private fun frame(major: Int, id: String, body: ByteArray, formatFlags: Int = 0): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(id.toByteArray(Charsets.ISO_8859_1))
        out.write(if (major == 4) synchsafeBytes(body.size) else bigEndianBytes(body.size))
        out.write(0)
        out.write(formatFlags)
        out.write(body)
        return out.toByteArray()
    }

    private fun tag(major: Int, vararg frames: ByteArray, flags: Int = 0, padding: Int = 0): ByteArray {
        val body = ByteArrayOutputStream()
        frames.forEach { body.write(it) }
        body.write(ByteArray(padding))
        return tagFromBody(major, body.toByteArray(), flags)
    }

    private fun tagFromBody(major: Int, body: ByteArray, flags: Int = 0): ByteArray {
        val out = ByteArrayOutputStream()
        out.write("ID3".toByteArray(Charsets.ISO_8859_1))
        out.write(major)
        out.write(0)
        out.write(flags)
        out.write(synchsafeBytes(body.size))
        out.write(body)
        return out.toByteArray()
    }

    /** Inserts a 0x00 after every 0xFF, which is a valid unsynchronisation. */
    private fun unsynchronise(data: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        for (b in data) {
            out.write(b.toInt())
            if (b == 0xFF.toByte()) out.write(0)
        }
        return out.toByteArray()
    }

    private fun cover(bytes: ByteArray): ByteArray? = readId3Cover(ByteArrayInputStream(bytes))

    // ---- tests ---------------------------------------------------------------------------------

    @Test
    fun readsPictureFromV23Tag() {
        val img = image(40)
        val bytes = tag(3, frame(3, "APIC", apicBody(3, img)))
        assertContentEquals(img, cover(bytes))
    }

    @Test
    fun readsPictureFromV24TagWithLargeSynchsafeSize() {
        // 300 bytes need a different encoding as synchsafe than as big-endian;
        // reading the size from the wrong offset used to break every v2.4 tag.
        val img = image(300)
        val bytes = tag(4, frame(4, "APIC", apicBody(3, img)))
        assertContentEquals(img, cover(bytes))
    }

    @Test
    fun prefersFrontCoverOverEarlierPictures() {
        for (major in intArrayOf(3, 4)) {
            val other = image(20, 1)
            val front = image(25, 2)
            val bytes = tag(
                major,
                frame(major, "APIC", apicBody(0, other)),
                frame(major, "APIC", apicBody(3, front)),
            )
            assertContentEquals(front, cover(bytes), "major=$major")
        }
    }

    @Test
    fun usesFirstPictureWhenThereIsNoFrontCover() {
        val first = image(20, 1)
        val second = image(21, 2)
        val bytes = tag(
            4,
            frame(4, "APIC", apicBody(4, first)),
            frame(4, "APIC", apicBody(5, second)),
        )
        assertContentEquals(first, cover(bytes))
    }

    @Test
    fun skipsOtherFramesAndPadding() {
        val img = image(30)
        val title = frame(3, "TIT2", byteArrayOf(0, 'a'.code.toByte(), 'b'.code.toByte()))
        val bytes = tag(3, title, frame(3, "APIC", apicBody(3, img)), padding = 16)
        assertContentEquals(img, cover(bytes))
    }

    @Test
    fun stopsAtPaddingBeforeAnyPicture() {
        val bytes = tag(3, frame(3, "TIT2", byteArrayOf(0, 65)), padding = 32)
        assertNull(cover(bytes))
    }

    @Test
    fun readsUtf16Description() {
        val img = image(33)
        val description = byteArrayOf(0xFF.toByte(), 0xFE.toByte(), 'a'.code.toByte(), 0, 'b'.code.toByte(), 0, 0, 0)
        val bytes = tag(3, frame(3, "APIC", apicBody(3, img, encoding = 1, description = description)))
        assertContentEquals(img, cover(bytes))
    }

    @Test
    fun readsV23TagThatIsUnsynchronisedAsAWhole() {
        val img = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0, 1, 2, 3)
        val frames = frame(3, "APIC", apicBody(3, img))
        val bytes = tagFromBody(3, unsynchronise(frames), flags = 0x80)
        assertContentEquals(img, cover(bytes))
    }

    @Test
    fun readsV24FrameWithUnsynchronisationFlag() {
        val img = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0, 1, 2, 3)
        val body = unsynchronise(apicBody(3, img))
        val bytes = tag(4, frame(4, "APIC", body, formatFlags = 0x02))
        assertContentEquals(img, cover(bytes))
    }

    @Test
    fun readsV24FrameWithDataLengthIndicator() {
        val img = image(50)
        val raw = apicBody(3, img)
        val body = synchsafeBytes(raw.size) + raw
        val bytes = tag(4, frame(4, "APIC", body, formatFlags = 0x01))
        assertContentEquals(img, cover(bytes))
    }

    @Test
    fun skipsExtendedHeader() {
        val img = image(20)
        // v2.4: synchsafe size (6, includes itself), 1 flag byte count, 1 flag byte.
        val ext4 = synchsafeBytes(6) + byteArrayOf(1, 0)
        val v24 = tagFromBody(4, ext4 + frame(4, "APIC", apicBody(3, img)), flags = 0x40)
        assertContentEquals(img, cover(v24))
        // v2.3: size 6 (excludes itself), 2 flag bytes, 4 bytes padding size.
        val ext3 = bigEndianBytes(6) + byteArrayOf(0, 0) + bigEndianBytes(0)
        val v23 = tagFromBody(3, ext3 + frame(3, "APIC", apicBody(3, img)), flags = 0x40)
        assertContentEquals(img, cover(v23))
    }

    @Test
    fun ignoresCompressedAndEncryptedFrames() {
        val img = image(20)
        val v23 = tag(3, frame(3, "APIC", apicBody(3, img), formatFlags = 0x80))
        assertNull(cover(v23))
        val v24 = tag(4, frame(4, "APIC", apicBody(3, img), formatFlags = 0x08))
        assertNull(cover(v24))
    }

    @Test
    fun rejectsLinkPictures() {
        val bytes = tag(3, frame(3, "APIC", apicBody(3, "http://x/y.jpg".toByteArray(), mime = "-->")))
        assertNull(cover(bytes))
    }

    @Test
    fun returnsNullForInputThatIsNotAnId3Tag() {
        assertNull(cover(ByteArray(0)))
        assertNull(cover(byteArrayOf(1, 2, 3)))
        assertNull(cover("RIFF....WAVE".toByteArray()))
    }

    @Test
    fun returnsNullForUnsupportedVersionAndBadSizes() {
        val frames = frame(3, "APIC", apicBody(3, image(10)))
        assertNull(cover(tagFromBody(2, frames))) // ID3v2.2 is not supported
        val header = tagFromBody(3, frames)
        header[6] = 0x80.toByte() // size bytes must be sync-safe
        assertNull(cover(header))
        assertNull(cover(tagFromBody(3, ByteArray(0)))) // size 0
    }

    @Test
    fun returnsNullForTruncatedTag() {
        val full = tag(3, frame(3, "APIC", apicBody(3, image(200))))
        val truncated = full.copyOf(full.size - 50)
        assertNull(cover(truncated))
    }

    @Test
    fun returnsNullForCorruptFrameSize() {
        val bytes = tag(3, frame(3, "APIC", apicBody(3, image(20))))
        // Frame size field (bytes 14..17) claims far more than the tag holds.
        bytes[14] = 0x7F
        assertNull(cover(bytes))
    }

    @Test
    fun deUnsynchroniseRemovesZeroAfterFF() {
        val input = byteArrayOf(0xFF.toByte(), 0, 5, 0xFF.toByte(), 0xE0.toByte(), 0xFF.toByte(), 0)
        val expected = byteArrayOf(0xFF.toByte(), 5, 0xFF.toByte(), 0xE0.toByte(), 0xFF.toByte())
        assertContentEquals(expected, deUnsynchronise(input))
    }

    @Test
    fun synchsafeAndBigEndianDecode() {
        assertEquals(300, synchsafe(synchsafeBytes(300), 0))
        assertEquals(70000, bigEndianInt(bigEndianBytes(70000), 0))
        assertNotNull(readId3Picture(ByteArrayInputStream(tag(3, frame(3, "APIC", apicBody(3, image(5)))))))
    }
}
