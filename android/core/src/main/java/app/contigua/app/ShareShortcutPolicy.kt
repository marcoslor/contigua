package app.contigua.app

/** What the one Direct Share shortcut should be right now (SHARE-22). */
sealed class ShareShortcutPlan {
    /** No shortcut: no Mac is paired, or Allow connections is off. */
    data object Remove : ShareShortcutPlan()

    /** One long-lived sharing shortcut with this label. */
    data class Publish(val label: String) : ShareShortcutPlan()
}

/**
 * Direct Share's rule (docs/specs/share-clipboard.md SHARE-22), free of Android
 * types: the platform side (`ShareShortcuts` in `:app`) publishes or removes
 * the shortcut this returns, and only when the answer changes.
 */
object ShareShortcutPolicy {
    /** The one dynamic shortcut's id. */
    const val SHORTCUT_ID = "send-to-mac"

    /** The sharing category `res/xml/shortcuts.xml` declares for ShareActivity. */
    const val CATEGORY = "app.contigua.share.SEND_TO_MAC"

    const val GENERIC_LABEL = "Send to Mac"

    /**
     * Publish while at least one Mac is paired and Allow connections is on:
     * "Send to <Mac name>" while a Mac is connected, "Send to Mac" otherwise.
     * Anything else removes the shortcut.
     */
    fun plan(pairedMacs: Int, allowConnections: Boolean, connectedMac: String?): ShareShortcutPlan {
        if (pairedMacs <= 0 || !allowConnections) return ShareShortcutPlan.Remove
        val name = connectedMac?.trim().orEmpty()
        return ShareShortcutPlan.Publish(if (name.isEmpty()) GENERIC_LABEL else "Send to $name")
    }
}
