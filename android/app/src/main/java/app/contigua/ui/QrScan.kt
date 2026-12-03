package app.contigua.ui

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.platform.LocalContext
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning

/**
 * How a scan ended (docs/specs/pairing.md PAIR-17): the person backing out of
 * the scanner is not an error and says nothing; a scanner that failed, or a
 * code with no text, says "Couldn't scan the code.".
 */
sealed interface QrScanResult {
    data class Scanned(val raw: String) : QrScanResult
    data object Cancelled : QrScanResult
    data object Failed : QrScanResult
}

/** A scanner success with no text is a failed scan, not a cancel. */
fun scannedResult(raw: String?): QrScanResult =
    if (raw.isNullOrEmpty()) QrScanResult.Failed else QrScanResult.Scanned(raw)

/** Opens the Google code-scanner UI and hands back how the scan ended. */
@Composable
fun rememberQrScanLauncher(onResult: (QrScanResult) -> Unit): () -> Unit {
    val context = LocalContext.current
    val latestOnResult by rememberUpdatedState(onResult)
    val scanner = remember(context) { codeScanner(context) }
    return remember(scanner) {
        {
            scanner.startScan()
                .addOnSuccessListener { barcode -> latestOnResult(scannedResult(barcode.rawValue)) }
                .addOnCanceledListener { latestOnResult(QrScanResult.Cancelled) }
                .addOnFailureListener { latestOnResult(QrScanResult.Failed) }
            Unit
        }
    }
}

private fun codeScanner(context: Context) = GmsBarcodeScanning.getClient(
    context,
    GmsBarcodeScannerOptions.Builder()
        .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
        .build(),
)
