package app.contigua.app

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import androidx.core.content.FileProvider
import app.contigua.BuildConfig
import app.contigua.R
import app.contigua.server.FILE_PROVIDER_AUTHORITY
import app.contigua.server.Session
import app.contigua.server.failureClasses
import app.contigua.ui.DeckUiState
import java.io.File

/**
 * Export diagnostics (PHONE-25): the home's one action. It writes the report
 * (Diagnostics.kt says what may be in it) to the app's own shared cache folder
 * and hands it to the system share sheet; nothing is sent until the person
 * picks a target.
 */
object DiagnosticsExport {
    private const val TAG = "ContiguaApp"
    private const val PREFIX = "contigua-phone-diagnostics"

    fun platform(ctx: Context): PhoneDiagnosticsPlatform = PhoneDiagnosticsPlatform(
        appVersion = BuildConfig.VERSION_NAME,
        versionCode = BuildConfig.VERSION_CODE.toLong(),
        androidRelease = Build.VERSION.RELEASE ?: "unknown",
        sdkInt = Build.VERSION.SDK_INT,
        abi = Build.SUPPORTED_ABIS.firstOrNull() ?: "unknown",
        wireProtocol = Session.PROTOCOL_VERSION,
        shellState = ShizukuClient.stateToken(),
        shellFailure = DeckState.shellFailure,
        serviceRunning = DeckState.serviceRunning,
        batteryExempt = BatteryExemption.isExempt(ctx),
        listenerGranted = NotifyAccess.isGranted(ctx),
    )

    /** The report for the home's current state. */
    fun report(ctx: Context, ui: DeckUiState, epochMs: Long = System.currentTimeMillis()): String {
        val (entries, capacity, dropped) = DiagnosticsLog.snapshot()
        return DiagnosticsReport.render(diagnosticsSnapshot(ui, platform(ctx)), entries, capacity, dropped, epochMs)
    }

    /** Writes the report under `cache/shared/` (file_paths.xml) and opens the share sheet. */
    fun share(ctx: Context, ui: DeckUiState) {
        val now = System.currentTimeMillis()
        val text = report(ctx, ui, now)
        val file = runCatching { write(File(ctx.cacheDir, "shared"), DiagnosticsReport.fileName(now), text) }
            .onFailure { Log.i(TAG, "diagnostics: write failed: ${failureClasses(it)}") } // log-ok: class names only
            .getOrNull()
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, ctx.getString(R.string.diagnostics_subject))
            // The text itself as a fallback for a target that cannot open a file.
            putExtra(Intent.EXTRA_TEXT, text)
            file?.let {
                val uri = FileProvider.getUriForFile(ctx, FILE_PROVIDER_AUTHORITY, it)
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newRawUri(null, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        }
        val chooser = Intent.createChooser(send, ctx.getString(R.string.diagnostics_share_title))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (file != null) chooser.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        runCatching { ctx.startActivity(chooser) }
            .onFailure { Log.i(TAG, "diagnostics: share failed: ${failureClasses(it)}") } // log-ok: class names only
        Log.i(TAG, "diagnostics: exported bytes=${text.length} file=${file != null}") // log-ok: counts and a flag
    }

    /** One report at a time: an older one in the folder is replaced. */
    internal fun write(dir: File, name: String, text: String): File {
        dir.mkdirs()
        dir.listFiles { f -> f.name.startsWith(PREFIX) }?.forEach { it.delete() }
        return File(dir, name).apply { writeText(text, Charsets.UTF_8) }
    }
}
