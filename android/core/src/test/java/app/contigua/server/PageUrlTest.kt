package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** [SHARE-20] which webpage addresses the phone may send to the Mac (`PageUrl`). */
class PageUrlTest {

    /** [SHARE-20] a web URL is kept whole: path, query and fragment. */
    @Test
    fun webUrlsAreSentAsTheyAre() {
        assertEquals("https://example.org/news?id=7#top", PageUrl.accept("https://example.org/news?id=7#top"))
        assertEquals("http://example.org/", PageUrl.accept("http://example.org/"))
        assertEquals("https://example.org", PageUrl.accept("https://example.org"))
        assertEquals("https://example.org:8443/a/b", PageUrl.accept("https://example.org:8443/a/b"))
        assertEquals("https://[2001:db8::1]/x", PageUrl.accept("https://[2001:db8::1]/x"))
    }

    /** [SHARE-20] surrounding whitespace is trimmed; the scheme's case does not matter. */
    @Test
    fun trimmedAndAnySchemeCase() {
        assertEquals("https://example.org/a", PageUrl.accept("  https://example.org/a \n"))
        assertEquals("HTTPS://Example.ORG/Path", PageUrl.accept("HTTPS://Example.ORG/Path"))
        assertEquals("Http://example.org/", PageUrl.accept("Http://example.org/"))
    }

    /** [SHARE-20] only http and https leave the phone. */
    @Test
    fun everyOtherSchemeIsRefused() {
        for (raw in listOf(
            "browser-native://newtab/",
            "about:blank",
            "file:///sdcard/page.html",
            "content://media/external/1",
            "data:text/html,hi",
            "javascript:alert(1)",
            "intent://example.org#Intent;scheme=https;end",
            "ftp://example.org/file",
            "mailto:someone@example.org",
        )) {
            assertNull(raw, PageUrl.accept(raw))
        }
    }

    /** [SHARE-20] http(s) needs `//` and a host. */
    @Test
    fun aWebUrlNeedsAHost() {
        assertNull(PageUrl.accept("https:example.org"))
        assertNull(PageUrl.accept("https:///path"))
        assertNull(PageUrl.accept("https://"))
        assertNull(PageUrl.accept("https://user@/x"))
        assertNull(PageUrl.accept("https://[]/x"))
        assertNull(PageUrl.accept("https://[::1/x"))
    }

    /** [SHARE-20] a loopback host, in every written form, is never sent. */
    @Test
    fun loopbackHostsAreRefused() {
        for (raw in listOf(
            "http://localhost/",
            "http://LOCALHOST:3000/app",
            "http://localhost./",
            "http://dev.localhost/x",
            "http://127.0.0.1/",
            "http://127.1.2.3:8080/admin",
            "http://127.1/",
            "http://0.0.0.0/",
            "http://user:pw@127.0.0.1/",
            "http://[::1]/",
            "http://[0:0:0:0:0:0:0:1]/",
            "http://[::]/",
            "http://[::ffff:127.0.0.1]/",
            "http://::1/",
        )) {
            assertNull(raw, PageUrl.accept(raw))
        }
    }

    /** [SHARE-20] the person's own network is allowed: private LAN addresses and `.local` hosts. */
    @Test
    fun lanAndLocalHostsAreAllowed() {
        for (raw in listOf(
            "http://192.168.1.1/",
            "http://10.0.0.5:8080/status",
            "http://172.16.0.4/",
            "http://172.31.255.1/x",
            "http://myhost.local/",
            "https://127example.org/",
        )) {
            assertEquals(raw, PageUrl.accept(raw))
        }
    }

    /** [SHARE-20] a reading that is not exact needs a path: no bare host, no search words. */
    @Test
    fun aNonExactReadingNeedsAPath() {
        assertEquals("https://example.org/news", PageUrl.accept("example.org/news", exact = false))
        assertEquals("https://example.org:8080/x", PageUrl.accept("example.org:8080/x", exact = false))
        assertEquals("https://192.168.1.1/admin", PageUrl.accept("192.168.1.1/admin", exact = false))
        assertEquals("https://myhost.local/x", PageUrl.accept("myhost.local/x", exact = false))
        assertEquals("https://example.org/a", PageUrl.accept("https://example.org/a", exact = false))
        assertNull(PageUrl.accept("example.org", exact = false))
        assertNull(PageUrl.accept("example.org/", exact = false))
        assertNull(PageUrl.accept("https://example.org", exact = false))
        assertNull(PageUrl.accept("https://example.org/", exact = false))
        assertNull(PageUrl.accept("weather", exact = false))
        assertNull(PageUrl.accept("weather today", exact = false))
        assertNull(PageUrl.accept("localhost/x", exact = false))
        assertNull(PageUrl.accept("127.0.0.1/x", exact = false))
        assertNull(PageUrl.accept("[::1]/x", exact = false))
        assertNull(PageUrl.accept("-bad-.org/x", exact = false))
        assertNull(PageUrl.accept("example.123/x", exact = false))
    }

    /** [SHARE-20] without a scheme an exact reading is not a URL. */
    @Test
    fun anExactReadingNeedsAScheme() {
        assertNull(PageUrl.accept("example.org/news"))
        assertNull(PageUrl.accept("example.org:8080/x"))
    }

    /** [SHARE-20] at most 8 KiB after trimming. */
    @Test
    fun theEightKibCap() {
        val head = "https://example.org/"
        val fits = head + "a".repeat(LinkPolicy.MAX_BYTES - head.length)
        assertEquals(fits, PageUrl.accept(fits))
        assertNull(PageUrl.accept(fits + "a"))
        // Bytes, not characters: a multi-byte path counts in UTF-8.
        val wide = head + "é".repeat((LinkPolicy.MAX_BYTES - head.length) / 2 + 1)
        assertNull(PageUrl.accept(wide))
    }

    /** [SHARE-20] whitespace or control characters inside refuse the URL. */
    @Test
    fun whitespaceAndControlCharactersAreRefused() {
        assertNull(PageUrl.accept(null))
        assertNull(PageUrl.accept(""))
        assertNull(PageUrl.accept("   "))
        assertNull(PageUrl.accept("https://example.org/a b"))
        assertNull(PageUrl.accept("https://example.org/a\tb"))
        assertNull(PageUrl.accept("https://example.org/\u0000"))
        assertNull(PageUrl.accept("https://example.org/\u007f"))
        assertNull(PageUrl.accept("https://example.org/a b"))
    }
}
