package app.contigua.app

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.net.Uri
import android.os.Binder
import android.os.Bundle
import android.util.Log
import app.contigua.server.ShellAdoptClient

/**
 * Where a root shim's UID-2000 child hands its binder to the app (issue #287).
 * It answers one `call`, `adopt`, and only for the shell user with the live
 * nonce ([ShellAdoption]); it serves no data. Registered beside Shizuku's own
 * provider with the same permission. The log carries the closed result and the
 * caller's UID, never the nonce.
 */
class ShellAdoptProvider : ContentProvider() {

    override fun onCreate(): Boolean = true

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        val uid = Binder.getCallingUid()
        val result = ShellAdoption.Default.accept(
            callingUid = uid,
            method = method,
            nonce = extras?.getString(ShellAdoptClient.EXTRA_NONCE),
            binder = extras?.getBinder(ShellAdoptClient.EXTRA_BINDER),
        )
        Log.i(TAG, "shell adopt: ${result.token} uid=$uid") // log-ok: closed tokens
        return Bundle().apply {
            putBoolean(KEY_OK, result == ShellAdoption.AcceptResult.ACCEPTED)
            putString(KEY_REASON, result.token)
        }
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? = null

    override fun getType(uri: Uri): String? = null

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0

    private companion object {
        const val TAG = "ContiguaApp"
        const val KEY_OK = "ok"
        const val KEY_REASON = "reason"
    }
}
