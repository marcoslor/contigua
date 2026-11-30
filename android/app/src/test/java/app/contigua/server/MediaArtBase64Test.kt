package app.contigua.server

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.util.Base64
import kotlin.random.Random

/**
 * `media.art` checks the picture's size with the JVM's MIME decoder, which the
 * session uses so it needs no platform types; it replaced the platform's
 * `Base64.DEFAULT` decode. These cases pin that both accept and refuse the
 * same strings for everything the app's encoder makes (`NO_WRAP`) and for
 * wrapped, spaced and broken input.
 *
 * Non-canonical padding is the one place they differ ("xx= =" and "xxx=="):
 * the app's encoder never writes it, and the session forwards the string it
 * was given either way, so only the size check could see it.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class MediaArtBase64Test {

    private fun platform(data: String): ByteArray? =
        runCatching { android.util.Base64.decode(data, android.util.Base64.DEFAULT) }.getOrNull()

    private fun session(data: String): ByteArray? =
        runCatching { Base64.getMimeDecoder().decode(data) }.getOrNull()

    private fun assertSame(data: String) {
        val expected = platform(data)
        val actual = session(data)
        if (expected == null) {
            assertEquals("refused by the platform: '$data'", null, actual)
        } else {
            assertArrayEquals("decoded by the platform: '$data'", expected, actual)
        }
    }

    @Test
    fun `everything the app's encoder makes decodes the same`() {
        val random = Random(309)
        for (size in (0..96) + listOf(255, 256, 257, 4_096, 262_144)) {
            val bytes = random.nextBytes(size)
            for (flags in listOf(android.util.Base64.NO_WRAP, android.util.Base64.DEFAULT)) {
                val data = android.util.Base64.encodeToString(bytes, flags)
                assertArrayEquals("size $size flags $flags", bytes, session(data))
                assertSame(data)
            }
        }
    }

    @Test
    fun `wrapped, spaced and stray characters are skipped by both`() {
        listOf(
            "QUJD\nREVG", "QUJD\r\nREVG\r\n", " QUJD REVG ", "QU*JD!RE~VG", "QUJDREVGRw==\n",
            "QUJDREVGRw", "QUJDREVGR0g", "QUJ\tDREVGR0g=", "",
        ).forEach(::assertSame)
    }

    @Test
    fun `broken input is refused by both`() {
        listOf(
            "A", "QUJDR", "AB=", "A=", "=", "====", "=QUJD", "QUJD=", "QQ==QQ", "QUI=Q", "QQ=Q",
        ).forEach(::assertSame)
    }
}
