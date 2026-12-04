package app.contigua.app

import android.content.ComponentName
import android.content.Context
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import app.contigua.R

/**
 * The Quick Settings tile (docs/specs/phone-app.md PHONE-27): **Contigua**,
 * bound to Allow connections alone. It reads and writes the gate only through
 * [ConnectionsControl], so the home, the shell service and the notification
 * follow a tap exactly as they follow the home switch.
 *
 * Only the system binds it (`BIND_QUICK_SETTINGS_TILE`). It never unlocks the
 * phone: on a secured lock screen a tap that would turn connections on does
 * nothing ([ConnectionsTile.tap]).
 */
class ConnectionsTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        // A pause whose alarm has not landed yet ends here as well.
        ConnectionsControl.checkDue(this)
        render()
    }

    override fun onClick() {
        super.onClick()
        val event = ConnectionsTile.tap(ConnectionsControl.state(this), securelyLocked = isSecure && isLocked)
            ?: return
        ConnectionsControl.send(this, event)
        render()
    }

    private fun render() {
        val tile = qsTile ?: return
        val ui = ConnectionsTile.ui(ConnectionsControl.state(this))
        tile.state = if (ui.active) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = getString(R.string.app_name)
        val subtitle = when (ui.kind) {
            TileKind.ON -> getString(R.string.tile_connections_on)
            TileKind.OFF -> getString(R.string.tile_connections_off)
            TileKind.PAUSED -> getString(R.string.tile_back_on_at, formatResumeTime(this, ui.untilMs ?: 0L))
        }
        tile.subtitle = subtitle
        tile.stateDescription = subtitle
        tile.updateTile()
    }

    companion object {
        /** Ask the system to refresh the tile; every gate change calls this (PHONE-27). */
        fun requestUpdate(ctx: Context) {
            runCatching {
                requestListeningState(ctx, ComponentName(ctx, ConnectionsTileService::class.java))
            }
        }
    }
}
