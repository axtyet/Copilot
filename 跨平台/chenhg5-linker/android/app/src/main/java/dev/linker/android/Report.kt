package dev.linker.android

import android.content.ClipData
import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter

/**
 * The problem report (GET /v1/diagnostics, as a zip): written to the cache
 * and handed to the app the person picks. Only that app may read it, and
 * only the last one is kept.
 */
object Report {
    private const val DIR = "report" // also in res/xml/report_paths.xml

    /** As the daemon names it (DiagnosticsFilename): "linker-diagnostics-20261229-083000.zip". */
    fun fileName(at: Instant): String =
        "linker-diagnostics-" + DateTimeFormatter.ofPattern("yyyyMMdd-HHmmss").withZone(ZoneOffset.UTC).format(at) + ".zip"

    /** Writes the report and returns the system's share sheet for it. */
    suspend fun share(context: Context, zip: ByteArray): Intent = withContext(Dispatchers.IO) {
        val dir = File(context.cacheDir, DIR).apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val file = File(dir, fileName(Instant.now())).apply { writeBytes(zip) }
        val uri = FileProvider.getUriForFile(context, context.packageName + ".report", file)
        val send = Intent(Intent.ACTION_SEND)
            .setType("application/zip")
            .putExtra(Intent.EXTRA_STREAM, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        // The share sheet takes the permission to read from here.
        send.clipData = ClipData.newRawUri(file.name, uri)
        Intent.createChooser(send, null)
    }
}
