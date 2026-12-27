package app.contigua.ui

import app.contigua.ui.theme.CoLook
import app.contigua.ui.theme.CoMarkState

/** The home's colour for a status (PHONE-2, docs/design/one-look.md). */
fun homeLook(status: DeckStatus): CoLook = when (status.state) {
    StatusState.READY -> CoLook.LOOKING
    StatusState.CONNECTED -> CoLook.CONNECTED
    StatusState.ERROR -> CoLook.NEEDS_YOU
    StatusState.NEEDS_ATTENTION ->
        if (status.attention == AttentionKind.CONNECTIONS_OFF) CoLook.PAUSED else CoLook.NEEDS_YOU
}

/**
 * Where the O sits: in the C when connected, gone when no Mac can reach this
 * phone until someone acts, beside the C otherwise.
 */
fun homeMark(status: DeckStatus): CoMarkState = when {
    status.state == StatusState.CONNECTED -> CoMarkState.JOINED
    status.attention == AttentionKind.CONNECTIONS_OFF && status.pausedUntilMs == null -> CoMarkState.GONE
    status.attention == AttentionKind.NOT_VISIBLE -> CoMarkState.GONE
    else -> CoMarkState.APART
}
