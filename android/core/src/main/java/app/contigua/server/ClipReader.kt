package app.contigua.server

/**
 * Who may read the primary clip for this process (ISS-27, SHARE-19).
 *
 * AOSP's `getPrimaryClip` checks that the caller's UID owns the package it
 * names; at UID 2000 the process owns `com.android.shell`, while root (UID 0)
 * owns no package at all and every read clears the clip. [Direct] is the shell
 * user, [Helper] a reader already running as the shell user, and [Off] no read
 * at all with the reason the log names.
 */
sealed interface ClipReader {
    data object Direct : ClipReader
    data object Helper : ClipReader
    data class Off(val reason: String) : ClipReader
}

/** The real shell user (Shizuku's non-root mode). */
const val SHELL_UID = 2000

/**
 * The one reader policy. Pure: the caller's UID and whether a helper is ready
 * decide everything, and [ClipReader.Off] never falls back to a direct read.
 */
fun clipReader(uid: Int, helperAvailable: Boolean): ClipReader = when {
    uid == SHELL_UID -> ClipReader.Direct
    uid == 0 && helperAvailable -> ClipReader.Helper
    uid == 0 -> ClipReader.Off("uid 0, no helper")
    else -> ClipReader.Off("uid $uid")
}

/** `Context.DEVICE_ID_DEFAULT`: the phone's own device. */
const val DEVICE_ID_DEFAULT = 0

/** The name Contigua gives its window device (WIN-75); never shown to the person. */
const val WINDOW_DEVICE_NAME = "Contigua"

/** One virtual device as a clipboard read sees it: its id, name and clipboard policy. */
data class ClipDeviceCandidate(val id: Int, val name: String?, val sharesClipboard: Boolean)

/**
 * The device a clipboard read names (SHARE-19, #472). On a locked phone the
 * system hides the clip from a read naming the phone's own device, and never
 * from one naming a virtual device; Contigua's window device shares the phone's
 * clipboard, so a read naming it gets the phone's clip without unlocking
 * anything. Only that device counts: one with its own clipboard would answer
 * with a different clip. With none, the read names the phone's own device.
 */
fun clipReadDevice(devices: List<ClipDeviceCandidate>): Int =
    devices.firstOrNull { it.id != DEVICE_ID_DEFAULT && it.name == WINDOW_DEVICE_NAME && it.sharesClipboard }
        ?.id ?: DEVICE_ID_DEFAULT
