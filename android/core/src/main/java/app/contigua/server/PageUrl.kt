package app.contigua.server

/**
 * Which webpage address the phone may send to the Mac (SHARE-23,
 * docs/PROTOCOL.md "Current webpage"). Pure, so every rule is a JVM test.
 *
 * The browser's own report is trusted for what page it shows, not for what is
 * safe to hand on: only `http`/`https` with a host leave the phone, never a
 * loopback host (a page served by an app on this phone means nothing on the
 * Mac), and never anything with whitespace or control characters. A private
 * LAN address or a `.local` host is the person's own network and is allowed.
 */
object PageUrl {

    /**
     * The URL to send, or null when it must not be sent.
     *
     * @param exact true when the browser itself reported the address (its
     *   assist content). A reading that is not exact must also carry a path
     *   after its host — a bare host or a search box's words are never sent —
     *   and a dotted host or IP literal without a scheme gets `https://`.
     */
    fun accept(raw: String?, exact: Boolean = true): String? {
        val url = raw?.trim() ?: return null
        if (url.isEmpty() || url.toByteArray(Charsets.UTF_8).size > LinkPolicy.MAX_BYTES) return null
        if (url.any { it.isWhitespace() || it.isISOControl() }) return null
        val scheme = explicitScheme(url)
        if (scheme != null) {
            val lower = scheme.lowercase()
            if (lower != "http" && lower != "https") return null
            val rest = url.substring(scheme.length + 1)
            if (!rest.startsWith("//")) return null
            val parts = split(rest.substring(2)) ?: return null
            if (refusedHost(parts.host)) return null
            if (!exact && !hasPath(parts.tail)) return null
            return url
        }
        // No scheme: only a fallback reading may be completed, never an exact one.
        if (exact) return null
        val parts = split(url) ?: return null
        if (!plausibleHost(parts.host)) return null
        if (refusedHost(parts.host)) return null
        if (!hasPath(parts.tail)) return null
        return "https://$url"
    }

    private class Parts(val host: String, val tail: String)

    /**
     * The scheme when [url] starts with one. `example.com:8080/x` is a host and
     * a port, not a scheme: a dotted prefix counts as a scheme only before `//`.
     */
    private fun explicitScheme(url: String): String? {
        val colon = url.indexOf(':')
        if (colon <= 0) return null
        val candidate = url.substring(0, colon)
        if (!candidate[0].isAsciiLetter()) return null
        if (!candidate.all { it.isAsciiLetter() || it in '0'..'9' || it in "+-." }) return null
        if ('.' in candidate && !url.startsWith("//", colon + 1)) return null
        return candidate
    }

    /** Splits `authority[/path][?query][#fragment]`; null when the host is empty. */
    private fun split(afterSlashes: String): Parts? {
        val end = afterSlashes.indexOfFirst { it == '/' || it == '?' || it == '#' }
            .let { if (it < 0) afterSlashes.length else it }
        val authority = afterSlashes.substring(0, end)
        val hostPort = authority.substringAfterLast('@')
        val host = if (hostPort.startsWith("[")) {
            val close = hostPort.indexOf(']')
            if (close < 0) return null
            hostPort.substring(0, close + 1)
        } else {
            hostPort.substringBefore(':')
        }
        if (host.isEmpty() || host == "[]") return null
        return Parts(host, afterSlashes.substring(end))
    }

    /** Something after the host besides a lone `/`. */
    private fun hasPath(tail: String): Boolean = tail.isNotEmpty() && tail != "/"

    /** A scheme-less host must look like one: an IP literal or a dotted name. */
    private fun plausibleHost(host: String): Boolean {
        if (host.startsWith("[")) return ipv6(host.removeSurrounding("[", "]")) != null
        if (ipv4(host) != null) return true
        val labels = host.trimEnd('.').split('.')
        if (labels.size < 2) return false
        return labels.all { label ->
            label.isNotEmpty() && label.length <= 63 &&
                label.all { it.isAsciiLetter() || it in '0'..'9' || it == '-' } &&
                !label.startsWith('-') && !label.endsWith('-')
        } && labels.last().any { it.isAsciiLetter() }
    }

    private fun refusedHost(rawHost: String): Boolean {
        val host = rawHost.lowercase().trimEnd('.')
        if (host.isEmpty()) return true
        if (host == "localhost" || host.endsWith(".localhost")) return true
        if (host.startsWith("[")) {
            val inner = host.removeSurrounding("[", "]").substringBefore('%')
            val bytes = ipv6(inner) ?: return false
            return refusedV6(bytes)
        }
        // A numeric dotted host in any short form (`127.1`) is still loopback.
        if (host.all { it in '0'..'9' || it == '.' }) {
            val first = host.substringBefore('.').toIntOrNull()
            if (first == 127) return true
            if (host.split('.').all { it.isEmpty() || it.trimStart('0').isEmpty() }) return true
        }
        return false
    }

    private fun refusedV6(b: ByteArray): Boolean {
        val zeroTo = { n: Int -> (0 until n).all { b[it].toInt() == 0 } }
        // ::1 and :: (unspecified).
        if (zeroTo(15) && (b[15].toInt() == 1 || b[15].toInt() == 0)) return true
        // IPv4-mapped ::ffff:a.b.c.d with a loopback or unspecified v4.
        if (zeroTo(10) && b[10].toInt() == -1 && b[11].toInt() == -1) {
            val first = b[12].toInt() and 0xFF
            if (first == 127) return true
            if ((12..15).all { b[it].toInt() == 0 }) return true
        }
        return false
    }

    /** Four dotted decimal octets, else null. */
    private fun ipv4(host: String): IntArray? {
        val parts = host.split('.')
        if (parts.size != 4) return null
        val out = IntArray(4)
        for ((i, p) in parts.withIndex()) {
            if (p.isEmpty() || p.length > 3 || !p.all { it in '0'..'9' }) return null
            val v = p.toInt()
            if (v > 255) return null
            out[i] = v
        }
        return out
    }

    /** RFC 4291 text form (with `::` and a trailing dotted v4) as 16 bytes, else null. */
    private fun ipv6(text: String): ByteArray? {
        if (text.isEmpty() || text.count { it == ':' } < 2) return null
        var body = text
        var tailV4: IntArray? = null
        val lastColon = body.lastIndexOf(':')
        if ('.' in body.substring(lastColon + 1)) {
            tailV4 = ipv4(body.substring(lastColon + 1)) ?: return null
            body = body.substring(0, lastColon + 1) + "0:0"
        }
        val halves = body.split("::")
        if (halves.size > 2) return null
        fun groups(s: String): List<Int>? {
            if (s.isEmpty()) return emptyList()
            return s.split(':').map { g ->
                if (g.isEmpty() || g.length > 4 || !g.all { it in '0'..'9' || it.lowercaseChar() in 'a'..'f' }) return null
                g.toInt(16)
            }
        }
        val head = groups(halves[0]) ?: return null
        val tail = if (halves.size == 2) groups(halves[1]) ?: return null else emptyList()
        val all = if (halves.size == 2) {
            val fill = 8 - head.size - tail.size
            if (fill < 1) return null
            head + List(fill) { 0 } + tail
        } else {
            head
        }
        if (all.size != 8) return null
        val out = ByteArray(16)
        for ((i, g) in all.withIndex()) {
            out[i * 2] = (g shr 8).toByte()
            out[i * 2 + 1] = g.toByte()
        }
        if (tailV4 != null) for (i in 0 until 4) out[12 + i] = tailV4[i].toByte()
        return out
    }

    private fun Char.isAsciiLetter(): Boolean = this in 'a'..'z' || this in 'A'..'Z'
}
