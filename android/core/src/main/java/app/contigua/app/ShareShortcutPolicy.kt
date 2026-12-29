package app.contigua.app

/** One long-lived sharing shortcut (SHARE-22): its id and what the share sheet calls it. */
data class ShareShortcut(val id: String, val label: String)

/**
 * Direct Share's rule (docs/specs/share-clipboard.md SHARE-22), free of Android
 * types: the platform side (`ShareShortcuts` in `:app`) publishes exactly the
 * shortcuts this returns, removes any other, and only when the answer changes.
 */
object ShareShortcutPolicy {
    /** The one shortcut's id while no Mac is connected. */
    const val SHORTCUT_ID = "send-to-mac"

    /** Before a connected Mac's client id in its own shortcut's id. */
    private const val MAC_PREFIX = "$SHORTCUT_ID:"

    /** The sharing category `res/xml/shortcuts.xml` declares for ShareActivity. */
    const val CATEGORY = "app.contigua.share.SEND_TO_MAC"

    const val GENERIC_LABEL = "Send to Mac"

    /**
     * While at least one Mac is paired and Allow connections is on: "Send to
     * <Mac name>" for each connected Mac, "Send to Mac" while none is.
     * Otherwise nothing.
     */
    fun plan(pairedMacs: Int, allowConnections: Boolean, connected: List<ConnectedMac>): List<ShareShortcut> {
        if (pairedMacs <= 0 || !allowConnections) return emptyList()
        if (connected.isEmpty()) return listOf(ShareShortcut(SHORTCUT_ID, GENERIC_LABEL))
        return connected.map { mac ->
            val name = mac.name.trim()
            ShareShortcut(MAC_PREFIX + mac.clientId, if (name.isEmpty()) GENERIC_LABEL else "Send to $name")
        }
    }

    /** The client id of the Mac a picked shortcut names (SHARE-39); null when it names none. */
    fun macOf(shortcutId: String?): String? =
        shortcutId?.takeIf { it.startsWith(MAC_PREFIX) }?.removePrefix(MAC_PREFIX)?.takeIf { it.isNotEmpty() }
}
