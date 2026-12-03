package app.contigua.app

/**
 * The pure half of the phone's pairing timers (docs/specs/phone-app.md PHONE-8,
 * docs/specs/pairing.md PAIR-6 and PAIR-17): the prompt's "Expires in m:ss"
 * line, the code as TalkBack reads it, and the scanned QR's wait row.
 */
object PairingCountdown {
    /** The prompt answers `pair_timeout` after this long (PAIR-6). */
    const val PROMPT_TTL_MS = 120_000L

    /** Whole seconds left until [expiresAtMs], rounded up and never negative. */
    fun remainingSeconds(nowMs: Long, expiresAtMs: Long): Long {
        val left = expiresAtMs - nowMs
        if (left <= 0) return 0
        return (left + 999) / 1_000
    }

    /** `107` → `1:47`, `5` → `0:05`. */
    fun format(seconds: Long): String {
        val s = seconds.coerceAtLeast(0)
        return "${s / 60}:${(s % 60).toString().padStart(2, '0')}"
    }

    /** The remaining-time line's value for [expiresAtMs] at [nowMs]. */
    fun remaining(nowMs: Long, expiresAtMs: Long): String = format(remainingSeconds(nowMs, expiresAtMs))

    /** `482913` → `4 8 2 9 1 3`: TalkBack reads digits, never "four hundred…". */
    fun spokenDigits(code: String): String = code.filter { it.isDigit() }.toList().joinToString(" ")

    /**
     * How much of a wait of [ttlMs] that started at [startedAtMs] is left at
     * [nowMs], from 1 (just started) to 0 (expired).
     */
    fun fractionLeft(nowMs: Long, startedAtMs: Long, ttlMs: Long): Float {
        if (ttlMs <= 0) return 0f
        val left = (startedAtMs + ttlMs - nowMs).coerceIn(0L, ttlMs)
        return left.toFloat() / ttlMs.toFloat()
    }

    /** A wait that started at [startedAtMs] still counts at [nowMs]. */
    fun isLive(nowMs: Long, startedAtMs: Long, ttlMs: Long): Boolean = nowMs - startedAtMs in 0..ttlMs
}
