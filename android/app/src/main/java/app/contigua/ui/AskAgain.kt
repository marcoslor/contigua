package app.contigua.ui

/** Quicker than a person can read a question, let alone answer it. */
private const val UNSEEN_MS = 400L

/**
 * Whether Android refused a permission without showing its question, as it
 * does after two refusals (PHONE-3): the button has to lead somewhere else
 * then. [explains] is `shouldShowRequestPermissionRationale` before and after:
 * true as long as Android would still ask.
 */
internal fun refusedUnseen(granted: Boolean, explainedBefore: Boolean, explains: Boolean, tookMs: Long): Boolean =
    !granted && !explainedBefore && !explains && tookMs < UNSEEN_MS

/** What Allow does for Shizuku's permission. */
internal enum class ShizukuAsk { NOTHING, PROMPT, OPEN_SHIZUKU }

/**
 * [permission] is null while Shizuku cannot answer, which is not a refusal.
 * One that was [refusedForGood] shows no prompt again: only its own app can undo it.
 */
internal fun shizukuAsk(permission: Boolean?, refusedForGood: Boolean): ShizukuAsk = when {
    permission != false -> ShizukuAsk.NOTHING
    refusedForGood -> ShizukuAsk.OPEN_SHIZUKU
    else -> ShizukuAsk.PROMPT
}
