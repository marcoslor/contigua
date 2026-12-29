package app.contigua.app

import app.contigua.server.ChatId

/**
 * Pure builders for the device events the app's notification listener pushes to
 * the shell service (`pushDeviceEvent`, docs/design/notify.md). JVM-testable: no
 * Android types. The shell service validates the same rules again before the
 * message reaches the wire.
 */
object NotifyEvents {

    /** Per-string cap; anything longer is dropped, never truncated mid-message. */
    const val MAX_CHARS = 8 * 1024
    const val MAX_PKG = 255

    /** Actions on the Mac banner: the phone's own buttons and a reply field. */
    const val MAX_ACTIONS = 3
    const val MAX_ACTION_TITLE = 64
    /** A reply sent back from the Mac; over this the listener refuses it. */
    const val MAX_REPLY_CHARS = 4 * 1024

    /** The Live Update chip's own cap (docs/design/notify.md). */
    const val MAX_CHIP = 16

    /** Ids one `notify.snapshot` may name; the Mac keeps at most 200 banners. */
    const val MAX_SNAPSHOT_IDS = 200

    /**
     * `Notification.FLAG_PROMOTED_ONGOING`: the system promoted this ongoing
     * notification into an Android 16 Live Update. Kept as a literal so the
     * rule is JVM-tested; the constant itself is API 36.
     */
    const val FLAG_PROMOTED_ONGOING = 0x00040000

    /** `Notification.FLAG_ONLY_ALERT_ONCE`: the app asks for one alert per key. */
    const val FLAG_ONLY_ALERT_ONCE = 0x00000008

    /** `Notification.FLAG_GROUP_SUMMARY`: this notification summarises its group. */
    const val FLAG_GROUP_SUMMARY = 0x00000200

    /** `Notification.GROUP_ALERT_*`: which member of a group may alert (row 13). */
    const val GROUP_ALERT_ALL = 0
    const val GROUP_ALERT_SUMMARY = 1
    const val GROUP_ALERT_CHILDREN = 2

    /**
     * A summary forwarded on its own alerts unless the app asked for a
     * children-only group (row 13, NOTIFY-20). Children keep their own
     * decision: a child that supersedes the summary still alerts.
     */
    fun summaryAlerts(groupAlertBehavior: Int): Boolean = groupAlertBehavior != GROUP_ALERT_CHILDREN

    /** `NotificationManager.IMPORTANCE_*`, read from the channel's ranking (rows 5/20). */
    const val IMPORTANCE_MIN = 1
    const val IMPORTANCE_LOW = 2
    const val IMPORTANCE_DEFAULT = 3
    const val IMPORTANCE_HIGH = 4
    const val IMPORTANCE_MAX = 5

    /** The marker a debug build's test poster puts on its own notifications. */
    const val DEBUG_POSTER_EXTRA = "app.contigua.debug.poster"

    /** Notifications from these packages never leave the phone (debug poster excepted). */
    val skippedPackages = setOf("app.contigua")

    /**
     * One of the phone notification's actions as the Mac could see it. Built by
     * the listener from `Notification.Action`; kept free of Android types so the
     * selection and cap rules are JVM-tested.
     */
    data class ActionCandidate(
        /** The index in the phone's own `Notification.actions`. */
        val index: Int,
        val title: String?,
        val hasIntent: Boolean,
        /** The action carries a free-form RemoteInput. */
        val reply: Boolean,
        /** A system-generated ("contextual") smart action. */
        val contextual: Boolean,
    )

    private fun capped(s: String): String? = if (s.isNotEmpty() && s.length <= MAX_CHARS) s else null

    private fun validPackage(pkg: String): String? =
        if (pkg.isNotEmpty() && pkg.length <= MAX_PKG && pkg.none { !it.isLetterOrDigit() && it !in "._-" }) pkg else null

    /**
     * The actions worth advertising: a title and a PendingIntent, not a
     * contextual smart action, at most [MAX_ACTIONS], titles trimmed and capped.
     * The advertised index stays the one in the phone's array so `notify.action`
     * names exactly what the person pressed.
     */
    fun selectActions(candidates: List<ActionCandidate>): List<ActionCandidate> {
        val selected = ArrayList<ActionCandidate>(MAX_ACTIONS)
        for (candidate in candidates) {
            if (selected.size == MAX_ACTIONS) break
            if (candidate.contextual || !candidate.hasIntent) continue
            val title = candidate.title?.trim()?.take(MAX_ACTION_TITLE) ?: continue
            if (title.isEmpty()) continue
            selected += candidate.copy(title = title)
        }
        return selected
    }

    /** The `actions` field of `notify.post`; empty when there is nothing to show. */
    fun actionWire(actions: List<ActionCandidate>): List<Map<String, Any?>> =
        actions.map { action ->
            buildMap {
                put("i", action.index)
                put("title", action.title ?: "")
                if (action.reply) put("reply", true)
            }
        }

    /** The reason a reply text is refused, or null when it may go out. */
    fun actionTextRefusal(text: String?, reply: Boolean): String? = when {
        text == null || text.isEmpty() -> null
        !reply -> "not a reply action"
        text.length > MAX_REPLY_CHARS -> "text cap"
        else -> null
    }

    /** The advertised index the Mac named, or null when it never offered it. */
    fun actionAt(actions: List<ActionCandidate>, index: Int): ActionCandidate? =
        actions.firstOrNull { it.index == index }

    /** A notification that is ongoing or no-clear is not the person's to dismiss. */
    fun canDismiss(ongoing: Boolean, noClear: Boolean): Boolean = !ongoing && !noClear

    /**
     * An ongoing notification is forwarded only when Android promoted it into a
     * Live Update (docs/design/notify.md). Everything else ongoing is service
     * chrome, as before part 2.
     */
    fun promoted(flags: Int, ongoing: Boolean): Boolean =
        ongoing && flags and FLAG_PROMOTED_ONGOING != 0

    /**
     * Whether a post may present a banner on the Mac (NOTIFY-19), the same way
     * Android decides to alert: the first post of a key always does, an update
     * does unless the app asked for one alert ([FLAG_ONLY_ALERT_ONCE]), the
     * title and text did not change since the last forwarded post, or the only
     * thing that moved was a progress bar ([progressOnly]).
     */
    fun alerts(
        firstPost: Boolean,
        onlyAlertOnce: Boolean,
        contentChanged: Boolean,
        progressOnly: Boolean,
    ): Boolean = firstPost || (!onlyAlertOnce && contentChanged && !progressOnly)

    /**
     * An update only moves a bar (NOTIFY-19): both posts carry a progress bar
     * and the title stayed, so "12 MB of 50 MB" → "13 MB of 50 MB" is not news.
     * The post that drops the bar has no bar, so it is not progress-only.
     */
    fun progressOnly(
        previousHadBar: Boolean,
        hadBar: Boolean,
        previousTitleHash: String?,
        titleHash: String,
    ): Boolean = previousHadBar && hadBar && previousTitleHash == titleHash

    /**
     * A LOW or MIN channel never presents (rows 5/20): Android's shade shows it
     * in the silent section, so the Mac lists it quietly rather than dropping
     * it. DEFAULT and above keep today's rules; an unknown ranking does too.
     */
    fun quietByImportance(importance: Int?): Boolean = importance != null && importance <= IMPORTANCE_LOW

    /**
     * What a notification is about (NOTIFY-27), from Android's own category and
     * its messaging style. Null when the app does not say, or says something the
     * Mac treats like any other.
     */
    fun kind(category: String?, conversation: Boolean): String? = when (category) {
        "email" -> "mail"
        "msg" -> "message"
        "missed_call" -> "call"
        "reminder", "event", "alarm" -> "reminder"
        else -> if (conversation) "message" else null
    }

    /** The wire's `app` (NOTIFY-31): one line of at most [MAX_APP_NAME] characters, or nothing. */
    fun appName(label: String): String? = label.map { if (it.isISOControl()) ' ' else it }.joinToString("")
        .trim().take(MAX_APP_NAME).trimEnd().takeIf { it.isNotEmpty() }

    const val MAX_APP_NAME = 64

    /**
     * The kind of post its app sorts it under (NOTIFY-33): Android's channel, as
     * a one-way id and its name. A chat's own channel is no kind: its name is a
     * person's. Null then, and when it has no name to show.
     */
    data class Channel(val id: String, val name: String)

    fun channel(
        pkg: String,
        channelId: String?,
        name: String?,
        /** Android tied the channel to one conversation. */
        ofConversation: Boolean,
        /** The post is a chat's: [names] are its title and its people. */
        chat: Boolean,
        names: List<String?>,
    ): Channel? {
        if (channelId.isNullOrEmpty() || ofConversation) return null
        val clean = name?.let(::appName) ?: return null
        if (chat && names.any { it != null && sameName(it, clean) }) return null
        return Channel(digest("channel", pkg, channelId), clean)
    }

    /** An app that makes a channel per chat names it after the chat, more or less. */
    private fun sameName(a: String, b: String): Boolean {
        val x = a.trim()
        val y = b.trim()
        return x.isNotEmpty() && y.isNotEmpty() && (x.contains(y, ignoreCase = true) || y.contains(x, ignoreCase = true))
    }

    /** How long `notify.snooze` may put a notification away (NOTIFY-34). */
    const val MIN_SNOOZE_MS = 60_000L
    const val MAX_SNOOZE_MS = 48 * 60 * 60_000L

    val KINDS: Set<String> = setOf("message", "call", "mail", "reminder")

    /** 64 bits of SHA-256 over the content: updates are compared by this, never by text. */
    fun contentHash(title: String?, text: String?): String = digest("content", title.orEmpty(), text.orEmpty())

    /** 64 bits of SHA-256 over the title alone (the progress tick rule). */
    fun titleHash(title: String?): String = digest("title", title.orEmpty())

    /**
     * The wire's `group`: 64 bits of SHA-256 over the package and the Android
     * group key, which apps fill with a chat or a folder name — the key itself
     * never leaves the phone (NOTIFY-20, privacy).
     */
    fun groupHash(pkg: String, groupKey: String): String = digest("group", pkg, groupKey)

    private fun digest(domain: String, vararg parts: String): String {
        val sha = java.security.MessageDigest.getInstance("SHA-256")
        sha.update(domain.toByteArray(Charsets.UTF_8))
        for (part in parts) {
            // A separator keeps "ab"+"c" and "a"+"bc" apart.
            sha.update(0)
            sha.update(part.toByteArray(Charsets.UTF_8))
        }
        return sha.digest().take(8).joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }

    /**
     * A ProgressStyle fraction: `progress / max`, clamped. `max` is the style's
     * own maximum, which is the sum of the segment lengths for a segmented
     * style. Null when there is no usable maximum (indeterminate or absent).
     */
    fun progressFraction(progress: Int, max: Int): Double? {
        if (max <= 0 || progress < 0) return null
        return (progress.toDouble() / max).coerceIn(0.0, 1.0)
    }

    /**
     * The `live` field of `notify.post`, or null when the notification says
     * nothing about its progress (a promoted notification with a plain title is
     * still live, so it gets at least the empty marker from the caller).
     */
    fun liveWire(
        progress: Double?,
        chip: String?,
        chronoMs: Long?,
        countDown: Boolean,
    ): Map<String, Any?>? {
        val cleanChip = chip?.trim()?.take(MAX_CHIP)?.takeIf { it.isNotEmpty() }
        val cleanProgress = progress?.takeIf { it.isFinite() }?.coerceIn(0.0, 1.0)
        val cleanChrono = chronoMs?.takeIf { it > 0L }
        if (cleanProgress == null && cleanChip == null && cleanChrono == null) return null
        return buildMap {
            cleanProgress?.let { put("progress", it) }
            cleanChip?.let { put("chip", it) }
            cleanChrono?.let { put("chrono", it) }
            if (countDown && cleanChrono != null) put("countDown", true)
        }
    }

    /**
     * Our own package's notifications are not forwarded, except a debug build's
     * test poster (never in release), so the emulator/E2E can exercise the
     * listener with notifications it created itself.
     */
    fun debugPoster(pkg: String, flagged: Boolean, debugBuild: Boolean): Boolean =
        debugBuild && flagged && pkg == "app.contigua"

    /**
     * One posted notification. Null when the message would be empty or a string
     * broke a cap: the phone never sends malformed events instead of policing
     * them at the other end. `alert` (NOTIFY-19) is required on every post;
     * `group` (NOTIFY-20) only for a notification that has a group.
     */
    fun notificationEvent(
        id: String,
        pkg: String,
        title: String?,
        text: String?,
        when_: Long,
        alert: Boolean,
        actions: List<ActionCandidate> = emptyList(),
        ongoing: Boolean = false,
        debugPoster: Boolean = false,
        live: Map<String, Any?>? = null,
        group: String? = null,
        kind: String? = null,
        quiet: Boolean = false,
        /** The app's own id of the conversation; only its one-way [ChatId] leaves (NOTIFY-28). */
        shortcut: String? = null,
        channel: Channel? = null,
        /** The person marked its conversation as a priority one (NOTIFY-35). */
        priority: Boolean = false,
        /** The phone's Do Not Disturb kept it silent (NOTIFY-36). */
        held: Boolean = false,
    ): Map<String, Any?>? {
        val validPkg = validPackage(pkg) ?: return null
        if (id.isEmpty() || id.length > 64) return null
        if (id.any { !it.isLetterOrDigit() && it !in "-._" }) return null
        if (validPkg in skippedPackages && !debugPoster) return null
        val cleanTitle = title?.let(::capped)
        val cleanText = text?.let(::capped)
        // A notification with neither a title nor text has nothing to show; a
        // silent carrier Ridge otherwise only produces noise on the Mac.
        if (cleanTitle == null && cleanText == null) return null
        return buildMap {
            put("t", "notify.post")
            put("id", id)
            put("pkg", validPkg)
            cleanTitle?.let { put("title", it) }
            cleanText?.let { put("text", it) }
            if (when_ > 0L) put("when", when_)
            put("alert", alert)
            if (ongoing) put("ongoing", true)
            live?.let { put("live", it) }
            group?.let { put("group", it) }
            kind?.let { put("kind", it) }
            if (quiet) put("quiet", true)
            shortcut?.takeIf { it.isNotEmpty() }?.let { put("chat", ChatId.of(validPkg, it)) }
            channel?.let {
                put("channel", it.id)
                put("channelName", it.name)
            }
            if (priority) put("priority", true)
            if (held) put("held", true)
            val wire = actionWire(actions)
            if (wire.isNotEmpty()) put("actions", wire)
        }
    }

    fun removedEvent(id: String): Map<String, Any?>? =
        if (id.isEmpty() || id.length > 64 || id.any { !it.isLetterOrDigit() && it !in "-._" }) null else mapOf("t" to "notify.remove", "id" to id)

    /**
     * `notify.snapshot` (NOTIFY-1/PATH-6): the ids the phone's active set still
     * holds, sent once after the snapshot's own posts. The Mac drops every row
     * and banner this list does not name. Ids are bounded and each one is the
     * opaque token a `notify.post` carried, never content.
     */
    fun snapshotEvent(ids: List<String>): Map<String, Any?> = mapOf(
        "t" to "notify.snapshot",
        "ids" to ids.asSequence()
            .filter { it.isNotEmpty() && it.length <= 64 }
            .filter { id -> id.all { it.isLetterOrDigit() || it in "-._" } }
            .distinct()
            .take(MAX_SNAPSHOT_IDS)
            .toList(),
    )

    /**
     * The chosen session's state; null clears Now Playing. `positionMs` is the
     * session's position at send time; the Mac advances it with `rate`. `key`,
     * `canSeek` and the volume pair are the "Media part 2" fields: an older Mac
     * ignores them, an older phone never sends them.
     */
    fun mediaState(
        playing: Boolean,
        pkg: String?,
        title: String?,
        artist: String?,
        album: String?,
        durationMs: Long?,
        positionMs: Long?,
        rate: Double,
        key: String? = null,
        canSeek: Boolean = false,
        volume: Int? = null,
        volumeMax: Int? = null,
    ): Map<String, Any?> = buildMap {
        put("t", "media.state")
        put("playing", playing)
        validPackage(pkg.orEmpty())?.let { put("pkg", it) }
        MediaControl.validKey(key)?.let { put("key", it) }
        title?.let(::capped)?.takeIf { it.isNotEmpty() }?.let { put("title", it) }
        artist?.let(::capped)?.takeIf { it.isNotEmpty() }?.let { put("artist", it) }
        album?.let(::capped)?.takeIf { it.isNotEmpty() }?.let { put("album", it) }
        durationMs?.takeIf { it > 0 }?.let { put("durationMs", it) }
        positionMs?.takeIf { it >= 0 }?.let { put("positionMs", it) }
        if (playing) put("rate", rate)
        if (canSeek) put("canSeek", true)
        val max = volumeMax?.takeIf { it > 0 }
        if (max != null) {
            put("volumeMax", max)
            volume?.let { put("volume", it.coerceIn(0, max)) }
        }
    }

    /** Transport, seek and volume commands; anything else is not a command. */
    fun validMediaCommand(action: String): String? =
        action.takeIf { it in MediaControl.actions }
}

/** A package+group's forwarding phase (NOTIFY-20). */
enum class NotifyGroupPhase { EMPTY, CHILDREN, SUMMARY }

/** One package+group's state: the forwarded children, or its summary (NOTIFY-20). */
data class NotifyGroupState(
    val phase: NotifyGroupPhase = NotifyGroupPhase.EMPTY,
    val children: Set<String> = emptySet(),
    val summaryId: String? = null,
) {
    /**
     * The child set after a post of `id`: a known child keeps its place (a chat
     * updates its one notification per message, which is not a new child), and
     * the oldest id is dropped past [MAX_CHILDREN] like the other maps.
     */
    fun withChild(id: String): NotifyGroupState {
        val next = LinkedHashSet(children)
        next.remove(id)
        next.add(id)
        while (next.size > MAX_CHILDREN) {
            val oldest = next.firstOrNull() ?: break
            next.remove(oldest)
        }
        return copy(phase = NotifyGroupPhase.CHILDREN, children = next, summaryId = null)
    }

    /** The state after `id` left; the group is empty when no child is left. */
    fun withoutChild(id: String): NotifyGroupState {
        val next = LinkedHashSet(children)
        next.remove(id)
        return if (next.isEmpty()) NotifyGroupState() else copy(children = next)
    }

    companion object {
        /** More forwarded children than the forwarded-id map keeps. */
        const val MAX_CHILDREN = 200
    }
}

/** What happened to one notification of a group. */
sealed interface NotifyGroupEvent {
    /** A child of the group was posted by its app (an update of one too). */
    data class ChildPosted(val id: String) : NotifyGroupEvent
    /** A forwarded child left (the app, the person or a timeout). */
    data class ChildGone(val id: String) : NotifyGroupEvent
    /** The app posted the group's summary. */
    data class SummaryPosted(val id: String) : NotifyGroupEvent
    /** A forwarded summary left. */
    data object SummaryGone : NotifyGroupEvent
}

/** What the listener must do with a group notification. */
sealed interface NotifyGroupAction {
    /** Send the post. */
    data object Forward : NotifyGroupAction
    /** Keep it on the phone: its children are on the Mac already. */
    data object Skip : NotifyGroupAction
    /** Send `notify.remove` for a forwarded summary a child just superseded. */
    data class RemoveSummary(val id: String) : NotifyGroupAction
}

/**
 * The phone's per-package-group forwarding machine (NOTIFY-20): a summary would
 * land a second banner on top of its children, so it is forwarded only while
 * the group has none, and a child that arrives after a summary takes it away
 * first. Pure, so every transition is JVM-tested; the listener performs the
 * returned actions.
 */
object NotifyGroups {

    fun transition(
        state: NotifyGroupState,
        event: NotifyGroupEvent,
    ): Pair<NotifyGroupState, List<NotifyGroupAction>> = when (event) {
        is NotifyGroupEvent.ChildPosted -> when (state.phase) {
            NotifyGroupPhase.EMPTY -> state.withChild(event.id) to listOf(NotifyGroupAction.Forward)
            NotifyGroupPhase.CHILDREN -> state.withChild(event.id) to listOf(NotifyGroupAction.Forward)
            NotifyGroupPhase.SUMMARY -> state.withChild(event.id) to
                listOfNotNull(state.summaryId?.let { NotifyGroupAction.RemoveSummary(it) }, NotifyGroupAction.Forward)
        }
        is NotifyGroupEvent.ChildGone -> when (state.phase) {
            NotifyGroupPhase.CHILDREN -> state.withoutChild(event.id) to emptyList()
            NotifyGroupPhase.EMPTY, NotifyGroupPhase.SUMMARY -> state to emptyList()
        }
        is NotifyGroupEvent.SummaryPosted -> when (state.phase) {
            NotifyGroupPhase.EMPTY -> NotifyGroupState(NotifyGroupPhase.SUMMARY, emptySet(), event.id) to
                listOf(NotifyGroupAction.Forward)
            NotifyGroupPhase.SUMMARY -> state.copy(summaryId = event.id) to listOf(NotifyGroupAction.Forward)
            NotifyGroupPhase.CHILDREN -> state to listOf(NotifyGroupAction.Skip)
        }
        is NotifyGroupEvent.SummaryGone -> when (state.phase) {
            NotifyGroupPhase.SUMMARY -> NotifyGroupState() to emptyList()
            NotifyGroupPhase.EMPTY, NotifyGroupPhase.CHILDREN -> state to emptyList()
        }
    }
}
